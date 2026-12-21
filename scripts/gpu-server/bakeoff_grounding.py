import json
import math
import os
import re
import time
import urllib.request
from typing import Any

import torch
from PIL import Image, ImageDraw
from transformers import AutoModelForImageTextToText, AutoProcessor

os.environ.setdefault("HF_HOME", "/data/blinkdive-ai/hf")
os.environ.setdefault("TMPDIR", "/data/blinkdive-ai/tmp")

W, H = 1280, 720


def build_unlabeled_chrome_scene() -> tuple[Image.Image, list[dict[str, Any]]]:
    img = Image.new("RGB", (W, H), (246, 248, 252))
    d = ImageDraw.Draw(img)

    # Tab bar
    d.rectangle((0, 0, W, 44), fill=(222, 225, 230))
    d.rectangle((12, 8, 240, 44), fill=(255, 255, 255))
    d.text((28, 19), "Docs - Chrome", fill=(30, 30, 30))

    # Target 1: small '+' new tab button (unlabeled)
    plus_box = (252, 10, 282, 40)
    d.ellipse(plus_box, fill=(235, 238, 242), outline=(180, 184, 190))
    d.line((267, 18, 267, 32), fill=(50, 50, 50), width=2)
    d.line((260, 25, 274, 25), fill=(50, 50, 50), width=2)

    # Address bar strip
    d.rectangle((0, 44, W, 92), fill=(255, 255, 255))
    d.line((0, 92, W, 92), fill=(220, 224, 230), width=1)

    # Target 2: reload arrow icon
    reload_box = (20, 52, 54, 84)
    d.arc((27, 58, 47, 78), start=30, end=310, fill=(60, 64, 67), width=2)
    d.polygon([(45, 57), (50, 63), (42, 63)], fill=(60, 64, 67))

    # Address bar
    addr_box = (72, 52, 1180, 84)
    d.rounded_rectangle(addr_box, radius=16, fill=(241, 243, 244))
    d.text((92, 63), "https://example.com/guide", fill=(60, 64, 67))

    # Target 3: three-dots menu icon
    menu_box = (1232, 52, 1266, 84)
    for dy in (60, 68, 76):
        d.ellipse((1247, dy - 2, 1251, dy + 2), fill=(60, 64, 67))

    # Main content: fake search bar + magnifying glass
    d.rounded_rectangle((360, 220, 920, 268), radius=24, fill=(255, 255, 255), outline=(210, 214, 220), width=2)
    search_icon_box = (376, 228, 412, 260)
    d.ellipse((384, 234, 400, 250), outline=(95, 99, 104), width=2)
    d.line((398, 248, 406, 256), fill=(95, 99, 104), width=2)
    d.text((422, 238), "Search videos, articles, or docs", fill=(150, 155, 160))

    # Target 4: Chinese button "立即下載"
    dl_box = (510, 340, 640, 388)
    d.rounded_rectangle(dl_box, radius=8, fill=(26, 115, 232))
    d.text((542, 358), "Download", fill=(255, 255, 255))

    # Target 5: Secondary button "Settings"
    set_box = (660, 340, 770, 388)
    d.rounded_rectangle(set_box, radius=8, fill=(232, 236, 242), outline=(190, 196, 204), width=1)
    d.text((692, 358), "Settings", fill=(32, 33, 36))

    # Target 6: Bottom-right chat/help FAB icon
    help_box = (1180, 620, 1236, 676)
    d.ellipse(help_box, fill=(15, 180, 140))
    d.text((1204, 642), "?", fill=(255, 255, 255))

    targets = [
        {"name": "new_tab_plus", "prompt": "Click the small + button to open a new browser tab.", "box": plus_box},
        {"name": "reload_icon", "prompt": "Click the circular reload page icon next to the address bar.", "box": reload_box},
        {"name": "three_dots_menu", "prompt": "Click the vertical three-dots browser menu icon in the top-right corner.", "box": menu_box},
        {"name": "search_icon", "prompt": "Click the magnifying glass search icon inside the search bar.", "box": search_icon_box},
        {"name": "download_btn", "prompt": "Click the blue Download button.", "box": dl_box},
        {"name": "settings_btn", "prompt": "Click the gray Settings button.", "box": set_box},
        {"name": "help_fab", "prompt": "Click the green circular ? help button at the bottom-right.", "box": help_box},
    ]
    return img, targets


def parse_xy(text: str) -> tuple[float, float] | None:
    # Handle JSON {"x": ..., "y": ...} or UI-TARS start_box='(x,y)' / (x,y)
    m = re.search(r'"x"\s*:\s*([0-9.]+).*?"y"\s*:\s*([0-9.]+)', text, re.S)
    if m:
        return float(m.group(1)), float(m.group(2))
    m = re.search(r'\(\s*([0-9.]+)\s*,\s*([0-9.]+)\s*\)', text)
    if m:
        return float(m.group(1)), float(m.group(2))
    return None


def score_prediction(xy: tuple[float, float] | None, box: tuple[int, int, int, int], coord_mode: str) -> dict[str, Any]:
    if xy is None:
        return {"hit": False, "err_px": 9999.0, "pred_px": None}
    x, y = xy
    if coord_mode == "norm1000":
        px, py = x * W / 1000.0, y * H / 1000.0
    else:
        px, py = x, y
    x1, y1, x2, y2 = box
    cx, cy = (x1 + x2) / 2.0, (y1 + y2) / 2.0
    hit = x1 <= px <= x2 and y1 <= py <= y2
    err = math.hypot(px - cx, py - cy)
    return {"hit": hit, "err_px": round(err, 1), "pred_px": [round(px, 1), round(py, 1)]}


def eval_qwen_server(img: Image.Image, targets: list[dict[str, Any]]) -> dict[str, Any]:
    import base64, io
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    b64 = base64.b64encode(buf.getvalue()).decode("ascii")
    hits = 0
    errors = []
    latencies = []
    rows = []
    for t in targets:
        payload = {
            "model": "Qwen/Qwen3-VL-8B-Instruct-FP8",
            "temperature": 0.0,
            "max_tokens": 64,
            "messages": [
                {
                    "role": "system",
                    "content": 'Locate the UI target in the 1280x720 screenshot. Output ONLY JSON {"x":int,"y":int} in normalized 0..1000 coordinates.',
                },
                {
                    "role": "user",
                    "content": [
                        {"type": "text", "text": t["prompt"]},
                        {"type": "image_url", "image_url": {"url": f"data:image/png;base64,{b64}"}},
                    ],
                },
            ],
        }
        server_url = os.environ.get("BLINKDIVE_SERVER_URL", "http://127.0.0.1:8000").rstrip("/")
        req = urllib.request.Request(
            f"{server_url}/v1/chat/completions",
            data=json.dumps(payload).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        with urllib.request.urlopen(req, timeout=60) as resp:
            res = json.loads(resp.read().decode("utf-8"))
        out = res["choices"][0]["message"]["content"]
        xy = parse_xy(out)
        sc = score_prediction(xy, t["box"], "norm1000")
        hits += int(sc["hit"])
        errors.append(sc["err_px"])
        latencies.append(res["latency_ms"])
        rows.append({"target": t["name"], "raw": out, **sc, "latency_ms": res["latency_ms"]})
    return {"model": "Qwen/Qwen3-VL-8B-Instruct-FP8", "hits": f"{hits}/{len(targets)}", "mean_err_px": round(sum(errors) / len(errors), 1), "mean_ms": round(sum(latencies) / len(latencies), 1), "rows": rows}


def eval_uitars(img: Image.Image, targets: list[dict[str, Any]]) -> dict[str, Any]:
    repo = "ByteDance-Seed/UI-TARS-1.5-7B"
    t0 = time.perf_counter()
    processor = AutoProcessor.from_pretrained(repo)
    model = AutoModelForImageTextToText.from_pretrained(repo, dtype=torch.bfloat16, device_map="cuda:0").eval()
    load_s = round(time.perf_counter() - t0, 2)
    hits = 0
    errors = []
    latencies = []
    rows = []
    for t in targets:
        prompt = (
            "You are a GUI agent. You are given a task and a screenshot. "
            "Output ONLY: Action: click(start_box='(x,y)') using pixel coordinates on the image.\n"
            f"Task: {t['prompt']}"
        )
        messages = [{"role": "user", "content": [{"type": "image", "image": img}, {"type": "text", "text": prompt}]}]
        txt = processor.apply_chat_template(messages, tokenize=False, add_generation_prompt=True)
        inputs = processor(text=[txt], images=[img], return_tensors="pt").to("cuda:0")
        plen = int(inputs.input_ids.shape[1])
        ts = time.perf_counter()
        with torch.inference_mode():
            out_ids = model.generate(**inputs, max_new_tokens=48, do_sample=False)
        ms = round((time.perf_counter() - ts) * 1000, 1)
        out = processor.decode(out_ids[0, plen:], skip_special_tokens=True).strip()
        xy = parse_xy(out)
        # UI-TARS-1.5 outputs resized pixel coords matching input image resolution (W,H)
        sc = score_prediction(xy, t["box"], "pixels")
        hits += int(sc["hit"])
        errors.append(sc["err_px"])
        latencies.append(ms)
        rows.append({"target": t["name"], "raw": out, **sc, "latency_ms": ms})
    return {"model": repo, "load_s": load_s, "hits": f"{hits}/{len(targets)}", "mean_err_px": round(sum(errors) / len(errors), 1), "mean_ms": round(sum(latencies) / len(latencies), 1), "rows": rows}


def main() -> None:
    os.makedirs("/data/blinkdive-ai/eval", exist_ok=True)
    img, targets = build_unlabeled_chrome_scene()
    img.save("/data/blinkdive-ai/eval/unlabeled_chrome.png")
    mode = os.environ.get("BAKEOFF_MODE", "qwen")
    res = eval_qwen_server(img, targets) if mode == "qwen" else eval_uitars(img, targets)
    print(json.dumps(res, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
