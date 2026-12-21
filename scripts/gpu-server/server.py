import base64
import hashlib
import hmac
import io
import os
import secrets
import shutil
import socket
import tempfile
import threading
import time
from contextlib import asynccontextmanager
from typing import Any

import torch
from fastapi import Depends, FastAPI, File, Form, Header, HTTPException, UploadFile
from PIL import Image, UnidentifiedImageError
from pydantic import BaseModel
from transformers import AutoModelForImageTextToText, AutoProcessor

VLM_REPO = os.environ.get("BLINKDIVE_VLM_MODEL", "Qwen/Qwen3-VL-8B-Instruct-FP8")
ASR_REPO = os.environ.get("BLINKDIVE_ASR_MODEL", "Qwen/Qwen3-ASR-1.7B")
TMP_DIR = os.environ.get("BLINKDIVE_TMP_DIR", "/data/blinkdive-ai/tmp")
HF_CACHE_DIR = os.environ.get("HF_HOME", "/data/blinkdive-ai/hf-cache")
API_KEY = os.environ.get("BLINKDIVE_API_KEY", "").strip()
PAIR_CODE = os.environ.get("BLINKDIVE_PAIR_CODE", "").strip()
PAIR_EXPIRES = int(os.environ.get("BLINKDIVE_PAIR_EXPIRES", "0") or "0")
MAX_PAIR_ATTEMPTS = 5
PAIR_TTL_SECONDS = 300
PAIR_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
pair_state_lock = threading.Lock()
pair_state: dict[str, Any] = {
    "code": PAIR_CODE,
    "expires": PAIR_EXPIRES,
    "attempts": 0,
    "used": False,
}
pair_requests: dict[str, dict[str, Any]] = {}
install_jobs_lock = threading.Lock()
install_jobs: dict[str, dict[str, Any]] = {}
MODEL_CATALOG = [
    {"id": "qwen3-vl-8b-fp8", "vlm": "Qwen/Qwen3-VL-8B-Instruct-FP8", "asr": "Qwen/Qwen3-ASR-1.7B", "vram_gb": 14, "disk_gb": 12, "latency_ms": "120-320"},
    {"id": "qwen3-vl-4b", "vlm": "Qwen/Qwen3-VL-4B-Instruct", "asr": "Qwen/Qwen3-ASR-1.7B", "vram_gb": 9, "disk_gb": 10, "latency_ms": "80-200"},
    {"id": "qwen3-vl-32b-awq", "vlm": "Qwen/Qwen3-VL-32B-Instruct-AWQ", "asr": "Qwen/Qwen3-ASR-1.7B", "vram_gb": 26, "disk_gb": 22, "latency_ms": "380-820"},
    {"id": "asr-only", "vlm": "", "asr": "Qwen/Qwen3-ASR-1.7B", "vram_gb": 4, "disk_gb": 3.5, "latency_ms": "40-110"},
]


def _make_device_code() -> str:
    left = "".join(secrets.choice(PAIR_ALPHABET) for _ in range(4))
    right = "".join(secrets.choice(PAIR_ALPHABET) for _ in range(4))
    return f"{left}-{right}"


def _cleanup_expired_pairs() -> None:
    now = time.time()
    stale = [sid for sid, rec in pair_requests.items() if now > rec["expires"] + 60]
    for sid in stale:
        pair_requests.pop(sid, None)


def _cached_hf_repos() -> list[str]:
    hub = os.path.join(HF_CACHE_DIR, "hub")
    if not os.path.isdir(hub):
        return []
    found: list[str] = []
    try:
        for entry in sorted(os.listdir(hub)):
            if entry.startswith("models--"):
                found.append(entry[len("models--"):].replace("--", "/"))
    except OSError:
        pass
    return found


def server_fingerprint() -> str:
    seed = f"{API_KEY}:{socket.gethostname()}"
    return hashlib.sha256(seed.encode("utf-8")).hexdigest()[:16].upper()
MAX_AUDIO_BYTES = 25 * 1024 * 1024
MAX_IMAGE_BYTES = 10 * 1024 * 1024
Image.MAX_IMAGE_PIXELS = 32_000_000


def verify_auth(authorization: str | None = Header(default=None)) -> None:
    if not API_KEY:
        return
    expected = f"Bearer {API_KEY}"
    if not authorization or not hmac.compare_digest(authorization, expected):
        raise HTTPException(status_code=401, detail="Unauthorized.")


@asynccontextmanager
async def lifespan(_: FastAPI):
    os.makedirs(TMP_DIR, exist_ok=True)
    if os.environ.get("BLINKDIVE_SKIP_AUTOLOAD") != "1":
        load_models()
    yield


app = FastAPI(
    title="BlinkDive Multimodal Server (OpenAI-compatible)",
    version="0.1.0",
    lifespan=lifespan,
)

vlm_lock = threading.Lock()
asr_lock = threading.Lock()
state: dict[str, Any] = {
    "vlm_model": None,
    "vlm_processor": None,
    "asr_model": None,
    "load_seconds": {},
}


def load_models() -> None:
    t0 = time.perf_counter()
    print(f"[load] Loading VLM {VLM_REPO} ...", flush=True)
    processor = AutoProcessor.from_pretrained(VLM_REPO)
    try:
        model = AutoModelForImageTextToText.from_pretrained(
            VLM_REPO,
            dtype="auto",
            device_map="cuda:0",
        ).eval()
    except Exception as fp8_err:
        print(f"[load] FP8 direct load failed ({fp8_err}); retrying bfloat16...", flush=True)
        model = AutoModelForImageTextToText.from_pretrained(
            VLM_REPO,
            dtype=torch.bfloat16,
            device_map="cuda:0",
        ).eval()
    state["vlm_processor"] = processor
    state["vlm_model"] = model
    state["load_seconds"]["vlm"] = round(time.perf_counter() - t0, 2)
    print(f"[load] VLM ready in {state['load_seconds']['vlm']}s", flush=True)

    t1 = time.perf_counter()
    print(f"[load] Loading ASR {ASR_REPO} ...", flush=True)
    from qwen_asr import Qwen3ASRModel

    asr = Qwen3ASRModel.from_pretrained(
        ASR_REPO,
        dtype=torch.bfloat16,
        device_map="cuda:0",
        max_inference_batch_size=4,
        max_new_tokens=256,
    )
    state["asr_model"] = asr
    state["load_seconds"]["asr"] = round(time.perf_counter() - t1, 2)
    print(f"[load] ASR ready in {state['load_seconds']['asr']}s", flush=True)

    # Warm CUDA kernels so the first live request hits steady-state latency.
    warmup_wav = "/data/blinkdive-ai/eval/click_settings.wav"
    if os.path.exists(warmup_wav):
        try:
            t_w = time.perf_counter()
            asr.transcribe(audio=warmup_wav, language=None)
            print(f"[warmup] ASR warmed in {round((time.perf_counter()-t_w)*1000,1)}ms", flush=True)
        except Exception as err:
            print(f"[warmup] ASR warmup skipped: {err}", flush=True)
    try:
        t_v = time.perf_counter()
        tiny_img = Image.new("RGB", (224, 224), (240, 240, 240))
        wp = processor.apply_chat_template(
            [{"role": "user", "content": [{"type": "image", "image": tiny_img}, {"type": "text", "text": "Reply OK"}]}],
            tokenize=False,
            add_generation_prompt=True,
        )
        wi = processor(text=[wp], images=[tiny_img], padding=True, return_tensors="pt").to(model.device)
        with torch.inference_mode():
            model.generate(**wi, max_new_tokens=4, do_sample=False)
        print(f"[warmup] VLM warmed in {round((time.perf_counter()-t_v)*1000,1)}ms", flush=True)
    except Exception as err:
        print(f"[warmup] VLM warmup skipped: {err}", flush=True)


def decode_data_url_image(url: str) -> Image.Image:
    if url.startswith("data:image/") and ";base64," in url:
        _, b64 = url.split(";base64,", 1)
        if len(b64) > (MAX_IMAGE_BYTES * 4) // 3 + 16:
            raise HTTPException(status_code=413, detail="Image payload too large.")
        try:
            raw = base64.b64decode(b64, validate=True)
        except Exception as err:
            raise HTTPException(status_code=400, detail="Invalid base64 image payload.") from err
        if len(raw) > MAX_IMAGE_BYTES:
            raise HTTPException(status_code=413, detail="Image payload too large.")
        try:
            with Image.open(io.BytesIO(raw)) as img:
                return img.convert("RGB")
        except (UnidentifiedImageError, Image.DecompressionBombError, OSError) as err:
            raise HTTPException(status_code=400, detail="Invalid or unsupported image format.") from err
    raise HTTPException(status_code=400, detail="Only base64 data:image/* URLs are supported.")


class ChatRequest(BaseModel):
    model: str = VLM_REPO
    messages: list[dict[str, Any]]
    max_tokens: int = 256
    temperature: float = 0.0


@app.get("/health")
def health() -> dict[str, Any]:
    if not torch.cuda.is_available():
        return {
            "ok": True,
            "gpu": "cpu",
            "vlm_model": VLM_REPO,
            "asr_model": ASR_REPO,
            "load_seconds": state["load_seconds"],
            "vram_allocated_gb": 0.0,
            "vram_reserved_gb": 0.0,
            "vram_total_gb": 0.0,
        }
    mem_alloc = torch.cuda.memory_allocated(0) / (1024**3)
    mem_reserved = torch.cuda.memory_reserved(0) / (1024**3)
    total = torch.cuda.get_device_properties(0).total_memory / (1024**3)
    return {
        "ok": True,
        "gpu": torch.cuda.get_device_name(0),
        "vlm_model": VLM_REPO,
        "asr_model": ASR_REPO,
        "load_seconds": state["load_seconds"],
        "vram_allocated_gb": round(mem_alloc, 2),
        "vram_reserved_gb": round(mem_reserved, 2),
        "vram_total_gb": round(total, 2),
    }


class PairVerifyRequest(BaseModel):
    code: str
    client_name: str = "BlinkDive Desktop"


@app.get("/pair/info")
def pair_info() -> dict[str, Any]:
    with pair_state_lock:
        active = bool(pair_state["code"]) and not pair_state["used"] and (
            pair_state["expires"] == 0 or time.time() <= pair_state["expires"]
        ) and pair_state["attempts"] < MAX_PAIR_ATTEMPTS
        locked = pair_state["attempts"] >= MAX_PAIR_ATTEMPTS
    hw = health()
    return {
        "ok": True,
        "hostname": socket.gethostname(),
        "gpu": hw["gpu"],
        "vram_total_gb": hw["vram_total_gb"],
        "vram_allocated_gb": hw["vram_allocated_gb"],
        "vlm_model": VLM_REPO,
        "asr_model": ASR_REPO,
        "requires_auth": bool(API_KEY),
        "pairing_active": active,
        "pairing_locked": locked,
        "fingerprint_sha256": server_fingerprint(),
        "models_catalog": MODEL_CATALOG,
    }


@app.post("/pair/verify")
def pair_verify(req: PairVerifyRequest) -> dict[str, Any]:
    if not API_KEY:
        raise HTTPException(status_code=400, detail="Server has no BLINKDIVE_API_KEY configured; rerun install-instabox.sh.")
    submitted = (req.code or "").strip()
    if len(submitted) != 6 or not submitted.isdigit():
        raise HTTPException(status_code=400, detail="Expected a 6-digit pairing code.")
    with pair_state_lock:
        if pair_state["attempts"] >= MAX_PAIR_ATTEMPTS:
            raise HTTPException(status_code=429, detail="Pairing locked after too many invalid attempts. Rerun install-instabox.sh.")
        if pair_state["used"] or not pair_state["code"]:
            raise HTTPException(status_code=410, detail="Pairing code already used or disabled.")
        if pair_state["expires"] and time.time() > pair_state["expires"]:
            raise HTTPException(status_code=410, detail="Pairing code expired. Rerun install-instabox.sh.")
        if not hmac.compare_digest(submitted, pair_state["code"]):
            pair_state["attempts"] += 1
            remaining = MAX_PAIR_ATTEMPTS - pair_state["attempts"]
            raise HTTPException(status_code=403, detail=f"Invalid pairing code ({remaining} attempts left).")
        pair_state["used"] = True
        pair_state["code"] = ""
    return {
        "approved": True,
        "session_token": API_KEY,
        "server_fingerprint": server_fingerprint(),
        "hostname": socket.gethostname(),
        "vlm_model": VLM_REPO,
        "asr_model": ASR_REPO,
    }


class PairRequestBody(BaseModel):
    client_name: str = "BlinkDive Desktop"
    code: str | None = None


class PairApproveBody(BaseModel):
    code: str
    approve: bool = True


class ModelInstallBody(BaseModel):
    tier: str


@app.post("/pair/request")
def pair_request(req: PairRequestBody) -> dict[str, Any]:
    with pair_state_lock:
        _cleanup_expired_pairs()
        if len(pair_requests) >= 12:
            raise HTTPException(status_code=429, detail="Too many pending pairing requests. Wait a moment and retry.")
        raw_code = (req.code or "").strip().upper()
        if raw_code and (len(raw_code) != 9 or raw_code[4] != "-" or not all(c in PAIR_ALPHABET for c in raw_code[:4] + raw_code[5:])):
            raise HTTPException(status_code=400, detail="Expected pairing code format XXXX-XXXX.")
        code = raw_code or _make_device_code()
        session_id = "pr_" + secrets.token_urlsafe(16)
        pair_requests[session_id] = {
            "code": code,
            "client_name": (req.client_name or "BlinkDive Desktop")[:80],
            "status": "pending",
            "expires": time.time() + PAIR_TTL_SECONDS,
            "token_delivered": False,
        }
    return {
        "session_id": session_id,
        "code": code,
        "command": f"blinkdive pair - {code}",
        "expires_in": PAIR_TTL_SECONDS,
        "server_fingerprint": server_fingerprint(),
        "hostname": socket.gethostname(),
    }


@app.post("/pair/approve", dependencies=[Depends(verify_auth)])
def pair_approve(req: PairApproveBody) -> dict[str, Any]:
    submitted = (req.code or "").strip().upper()
    if len(submitted) != 9 or submitted[4] != "-":
        raise HTTPException(status_code=400, detail="Invalid code format. Expected XXXX-XXXX.")
    now = time.time()
    matched_rec = None
    with pair_state_lock:
        _cleanup_expired_pairs()
        for rec in pair_requests.values():
            if hmac.compare_digest(rec["code"], submitted):
                matched_rec = rec
                break
        if matched_rec is None:
            raise HTTPException(status_code=404, detail="Pairing code not found or expired.")
        if now > matched_rec["expires"]:
            matched_rec["status"] = "expired"
            raise HTTPException(status_code=410, detail="Pairing code expired.")
        if matched_rec["status"] != "pending":
            raise HTTPException(status_code=409, detail=f"Pairing request already {matched_rec['status']}.")
        matched_rec["status"] = "approved" if req.approve else "cancelled"
        return {
            "status": matched_rec["status"],
            "client_name": matched_rec["client_name"],
            "code": matched_rec["code"],
            "server_fingerprint": server_fingerprint(),
        }


@app.get("/pair/status/{session_id}")
def pair_status(session_id: str) -> dict[str, Any]:
    hw = health()
    with pair_state_lock:
        rec = pair_requests.get(session_id)
        if rec is None:
            raise HTTPException(status_code=404, detail="Pairing session not found.")
        if rec["status"] == "pending" and time.time() > rec["expires"]:
            rec["status"] = "expired"
        status = rec["status"]
        token_out: str | None = None
        if status == "approved" and not rec["token_delivered"] and API_KEY:
            token_out = API_KEY
            rec["token_delivered"] = True
        return {
            "status": status,
            "client_name": rec["client_name"],
            "session_token": token_out,
            "server_fingerprint": server_fingerprint(),
            "hostname": socket.gethostname(),
            "gpu": hw["gpu"],
            "vram_total_gb": hw["vram_total_gb"],
            "vlm_model": VLM_REPO,
            "asr_model": ASR_REPO,
        }


@app.get("/models/list", dependencies=[Depends(verify_auth)])
def list_models() -> dict[str, Any]:
    hw = health()
    cached = _cached_hf_repos()
    disk_free_gb = 0.0
    try:
        usage = shutil.disk_usage("/data" if os.path.isdir("/data") else ".")
        disk_free_gb = round(usage.free / (1024**3), 1)
    except OSError:
        pass
    models_out: list[dict[str, Any]] = []
    if VLM_REPO:
        models_out.append({
            "id": VLM_REPO,
            "role": "VLM",
            "status": "loaded" if state["vlm_model"] is not None else "configured",
        })
    if ASR_REPO:
        models_out.append({
            "id": ASR_REPO,
            "role": "ASR",
            "status": "loaded" if state["asr_model"] is not None else "configured",
        })
    seen = {m["id"] for m in models_out}
    for repo in cached:
        if repo not in seen:
            models_out.append({"id": repo, "role": "Cached", "status": "installed"})
            seen.add(repo)
    with install_jobs_lock:
        jobs = dict(install_jobs)
    return {
        "ok": True,
        "gpu": hw["gpu"],
        "vram_allocated_gb": hw["vram_allocated_gb"],
        "vram_total_gb": hw["vram_total_gb"],
        "disk_free_gb": disk_free_gb,
        "models": models_out,
        "catalog": MODEL_CATALOG,
        "install_jobs": jobs,
    }


def _download_tier_worker(tier: str, repos: list[str]) -> None:
    try:
        from huggingface_hub import snapshot_download

        os.makedirs(HF_CACHE_DIR, exist_ok=True)
        for repo in repos:
            with install_jobs_lock:
                install_jobs[tier] = {"status": "downloading", "repo": repo, "updated_at": int(time.time())}
            snapshot_download(repo_id=repo, cache_dir=os.path.join(HF_CACHE_DIR, "hub"))
        with install_jobs_lock:
            install_jobs[tier] = {"status": "installed", "repo": ", ".join(repos), "updated_at": int(time.time())}
    except Exception as err:
        with install_jobs_lock:
            install_jobs[tier] = {"status": "failed", "error": str(err)[:240], "updated_at": int(time.time())}


@app.post("/models/install", dependencies=[Depends(verify_auth)])
def install_model(req: ModelInstallBody) -> dict[str, Any]:
    preset = next((p for p in MODEL_CATALOG if p["id"] == req.tier.strip()), None)
    if preset is None:
        raise HTTPException(status_code=400, detail="Unsupported model tier.")
    target_dir = "/data" if os.path.isdir("/data") else "."
    free_gb = shutil.disk_usage(target_dir).free / (1024**3)
    needed_gb = float(preset["disk_gb"]) + 2.0
    if free_gb < needed_gb:
        raise HTTPException(status_code=507, detail=f"Insufficient free disk on {target_dir}: {free_gb:.1f} GB free, need ~{needed_gb:.1f} GB.")
    repos = [r for r in (preset["vlm"], preset["asr"]) if r]
    with install_jobs_lock:
        current = install_jobs.get(req.tier)
        if current and current.get("status") == "downloading":
            return {"ok": True, "tier": req.tier, "status": "downloading", "repos": repos}
        install_jobs[req.tier] = {"status": "queued", "repo": repos[0], "updated_at": int(time.time())}
    threading.Thread(target=_download_tier_worker, args=(req.tier, repos), daemon=True).start()
    return {"ok": True, "tier": req.tier, "status": "queued", "repos": repos}


@app.post("/v1/chat/completions", dependencies=[Depends(verify_auth)])
def chat_completions(req: ChatRequest) -> dict[str, Any]:
    t0 = time.perf_counter()
    processor = state["vlm_processor"]
    model = state["vlm_model"]
    if processor is None or model is None:
        raise HTTPException(status_code=503, detail="VLM not loaded.")

    hf_messages: list[dict[str, Any]] = []
    images: list[Image.Image] = []
    for msg in req.messages:
        role = msg.get("role", "user")
        content = msg.get("content", "")
        if isinstance(content, str):
            hf_messages.append({"role": role, "content": [{"type": "text", "text": content}]})
        elif isinstance(content, list):
            parts: list[dict[str, Any]] = []
            for item in content:
                if not isinstance(item, dict):
                    raise HTTPException(status_code=400, detail="Each content item must be an object.")
                kind = item.get("type")
                if kind == "text":
                    parts.append({"type": "text", "text": item.get("text", "")})
                elif kind == "image_url":
                    img_obj = item.get("image_url")
                    img_url = img_obj.get("url") if isinstance(img_obj, dict) else None
                    if not isinstance(img_url, str):
                        raise HTTPException(status_code=400, detail="image_url.url must be a string.")
                    img = decode_data_url_image(img_url)
                    images.append(img)
                    parts.append({"type": "image", "image": img})
            hf_messages.append({"role": role, "content": parts})

    with vlm_lock:
        text_prompt = processor.apply_chat_template(
            hf_messages, tokenize=False, add_generation_prompt=True
        )
        inputs = processor(
            text=[text_prompt],
            images=images if images else None,
            padding=True,
            return_tensors="pt",
        ).to(model.device)

        prompt_tokens = int(inputs.input_ids.shape[1])
        gen_kwargs: dict[str, Any] = {
            "max_new_tokens": max(1, min(req.max_tokens, 1024)),
            "do_sample": req.temperature > 0.0,
        }
        if req.temperature > 0.0:
            gen_kwargs["temperature"] = req.temperature

        with torch.inference_mode():
            output_ids = model.generate(**inputs, **gen_kwargs)

        trimmed = output_ids[0, prompt_tokens:]
        completion_tokens = int(trimmed.shape[0])
        reply = processor.decode(
            trimmed, skip_special_tokens=True, clean_up_tokenization_spaces=False
        ).strip()

    elapsed_ms = round((time.perf_counter() - t0) * 1000, 1)
    return {
        "id": f"chatcmpl-{int(time.time() * 1000)}",
        "object": "chat.completion",
        "model": VLM_REPO,
        "choices": [
            {
                "index": 0,
                "message": {"role": "assistant", "content": reply},
                "finish_reason": "stop",
            }
        ],
        "usage": {
            "prompt_tokens": prompt_tokens,
            "completion_tokens": completion_tokens,
            "total_tokens": prompt_tokens + completion_tokens,
        },
        "latency_ms": elapsed_ms,
    }


@app.post("/v1/audio/transcriptions", dependencies=[Depends(verify_auth)])
def transcribe(
    file: UploadFile = File(...),
    model: str = Form(ASR_REPO),
    language: str | None = Form(None),
) -> dict[str, Any]:
    t0 = time.perf_counter()
    asr = state["asr_model"]
    if asr is None:
        raise HTTPException(status_code=503, detail="ASR not loaded.")

    os.makedirs(TMP_DIR, exist_ok=True)
    data = file.file.read(MAX_AUDIO_BYTES + 1)
    if len(data) > MAX_AUDIO_BYTES:
        raise HTTPException(status_code=413, detail="Audio payload too large.")
    suffix = os.path.splitext(file.filename or "audio.wav")[1] or ".wav"
    with tempfile.NamedTemporaryFile(dir=TMP_DIR, suffix=suffix, delete=False) as tmp:
        tmp.write(data)
        tmp_path = tmp.name

    try:
        lang = None if not language or language.lower() == "auto" else language
        with asr_lock:
            results = asr.transcribe(audio=tmp_path, language=lang)
        first = results[0]
        text = (first.text or "").strip()
        detected_lang = getattr(first, "language", None)
    finally:
        try:
            os.remove(tmp_path)
        except OSError:
            pass

    elapsed_ms = round((time.perf_counter() - t0) * 1000, 1)
    return {
        "text": text,
        "language": detected_lang,
        "model": ASR_REPO,
        "latency_ms": elapsed_ms,
    }
