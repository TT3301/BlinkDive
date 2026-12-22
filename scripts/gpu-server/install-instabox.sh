#!/usr/bin/env bash
set -euo pipefail

# BlinkDive GPU Server Installer for InstaBox (keeps all heavy files on /data)
# Usage:
#   bash install-instabox.sh [laya|laya-only|qwen3-vl-8b-fp8|qwen3-vl-4b|qwen3-vl-32b-awq|asr-only] [port]
#
# Security defaults:
# - Binds strictly to 127.0.0.1 (no public port exposure; access via encrypted SSH tunnel).
# - Generates a 256-bit BLINKDIVE_API_KEY and a one-time 6-digit pairing code (chmod 600).
# - Keeps venv, Hugging Face cache, tmp, and logs under /data/blinkdive-ai.

MODEL_TIER="${1:-qwen3-vl-8b-fp8}"
PORT="${2:-8000}"
BASE_DIR="/data/blinkdive-ai"
REPO_URL="${BLINKDIVE_REPO_URL:-https://github.com/byte271/BlinkDive.git}"
REPO_BRANCH="${BLINKDIVE_REPO_BRANCH:-main}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

LAYA_MODEL=""
case "$MODEL_TIER" in
  laya)
    VLM_MODEL=""
    LAYA_MODEL="convaiinnovations/laya"
    ASR_MODEL="Qwen/Qwen3-ASR-1.7B"
    EST_VRAM="~6 GB (Laya + ASR)"
    EST_SPEED="~20–60 ms/decision on RTX 5090"
    ;;
  laya-only)
    VLM_MODEL=""
    LAYA_MODEL="convaiinnovations/laya"
    ASR_MODEL=""
    EST_VRAM="~2 GB (Laya only)"
    EST_SPEED="~20–45 ms/decision on RTX 5090"
    ;;
  qwen3-vl-8b-fp8)
    VLM_MODEL="Qwen/Qwen3-VL-8B-Instruct-FP8"
    ASR_MODEL="Qwen/Qwen3-ASR-1.7B"
    EST_VRAM="~14 GB (VLM + ASR)"
    EST_SPEED="~120–320 ms/step on RTX 5090"
    ;;
  qwen3-vl-4b)
    VLM_MODEL="Qwen/Qwen3-VL-4B-Instruct"
    ASR_MODEL="Qwen/Qwen3-ASR-1.7B"
    EST_VRAM="~8–10 GB (VLM + ASR)"
    EST_SPEED="~80–200 ms/step on RTX 5090"
    ;;
  qwen3-vl-32b-awq)
    VLM_MODEL="Qwen/Qwen3-VL-32B-Instruct-AWQ"
    ASR_MODEL="Qwen/Qwen3-ASR-1.7B"
    EST_VRAM="~24–27 GB (VLM + ASR)"
    EST_SPEED="~380–820 ms/step on RTX 5090"
    ;;
  asr-only)
    VLM_MODEL=""
    ASR_MODEL="Qwen/Qwen3-ASR-1.7B"
    EST_VRAM="~4 GB (ASR only)"
    EST_SPEED="~40–110 ms/utterance on RTX 5090"
    ;;
  *)
    echo "Unknown model tier: $MODEL_TIER"
    echo "Valid tiers: laya | laya-only | qwen3-vl-8b-fp8 | qwen3-vl-4b | qwen3-vl-32b-awq | asr-only"
    exit 2
    ;;
esac

if ! [[ "$PORT" =~ ^[0-9]+$ ]] || [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  echo "Invalid port: $PORT (expected 1-65535)"
  exit 2
fi

echo "==> [1/5] Preparing persistent directory on /data: $BASE_DIR"
mkdir -p "$BASE_DIR/hf-cache" "$BASE_DIR/tmp" "$BASE_DIR/logs" "$BASE_DIR/bin"
export HF_HOME="$BASE_DIR/hf-cache"
export TMPDIR="$BASE_DIR/tmp"
export BLINKDIVE_TMP_DIR="$BASE_DIR/tmp"

echo "==> [2/5] Syncing BlinkDive GPU server source"
if [ -f "$SCRIPT_DIR/server.py" ]; then
  cp -f "$SCRIPT_DIR/server.py" "$BASE_DIR/server.py"
  [ -f "$SCRIPT_DIR/blinkdive-cli.py" ] && cp -f "$SCRIPT_DIR/blinkdive-cli.py" "$BASE_DIR/bin/blinkdive"
  [ -f "$SCRIPT_DIR/requirements.txt" ] && cp -f "$SCRIPT_DIR/requirements.txt" "$BASE_DIR/requirements.txt"
else
  REPO_DIR="$BASE_DIR/repo"
  if [ -d "$REPO_DIR/.git" ]; then
    git -C "$REPO_DIR" fetch --depth 1 origin "$REPO_BRANCH" || git -C "$REPO_DIR" fetch --depth 1 origin
    git -C "$REPO_DIR" checkout -f FETCH_HEAD || git -C "$REPO_DIR" pull --ff-only
  else
    git clone --depth 1 --branch "$REPO_BRANCH" "$REPO_URL" "$REPO_DIR" || git clone --depth 1 "$REPO_URL" "$REPO_DIR"
  fi
  cp -f "$REPO_DIR/scripts/gpu-server/server.py" "$BASE_DIR/server.py"
  [ -f "$REPO_DIR/scripts/gpu-server/blinkdive-cli.py" ] && cp -f "$REPO_DIR/scripts/gpu-server/blinkdive-cli.py" "$BASE_DIR/bin/blinkdive"
  [ -f "$REPO_DIR/scripts/gpu-server/requirements.txt" ] && cp -f "$REPO_DIR/scripts/gpu-server/requirements.txt" "$BASE_DIR/requirements.txt"
fi
if [ -f "$BASE_DIR/bin/blinkdive" ]; then
  chmod +x "$BASE_DIR/bin/blinkdive"
  ln -sf "$BASE_DIR/bin/blinkdive" /usr/local/bin/blinkdive 2>/dev/null || sudo -n ln -sf "$BASE_DIR/bin/blinkdive" /usr/local/bin/blinkdive 2>/dev/null || true
  if ! command -v blinkdive >/dev/null 2>&1; then
    grep -q '/data/blinkdive-ai/bin' "$HOME/.bashrc" 2>/dev/null || echo 'export PATH="/data/blinkdive-ai/bin:$PATH"' >> "$HOME/.bashrc"
  fi
fi

echo "==> [3/5] Ensuring Python virtualenv & dependencies on /data"
if [ ! -d "$BASE_DIR/venv" ]; then
  python3 -m venv "$BASE_DIR/venv"
fi
"$BASE_DIR/venv/bin/pip" install --upgrade pip --cache-dir "$BASE_DIR/pip-cache"
if [ -f "$BASE_DIR/requirements.txt" ]; then
  "$BASE_DIR/venv/bin/pip" install -r "$BASE_DIR/requirements.txt" --cache-dir "$BASE_DIR/pip-cache"
else
  "$BASE_DIR/venv/bin/pip" install fastapi uvicorn pydantic pillow torch transformers accelerate qwen-asr --cache-dir "$BASE_DIR/pip-cache"
fi
if [ -n "$LAYA_MODEL" ]; then
  "$BASE_DIR/venv/bin/pip" install "laya[fast,vision]" --cache-dir "$BASE_DIR/pip-cache"
fi
# laya can upgrade transformers; qwen-asr requires the 4.57 line.
"$BASE_DIR/venv/bin/pip" install "transformers==4.57.6" "accelerate==1.12.0" "huggingface_hub==0.36.2" --cache-dir "$BASE_DIR/pip-cache"
"$BASE_DIR/venv/bin/python" -c "import transformers,sys; v=transformers.__version__; sys.exit(0 if v.startswith('4.57.') else f'unexpected transformers {v}')"

echo "==> [4/5] Generating cryptographic bearer token & one-time 6-digit pairing code"
PAIR_ENV="$BASE_DIR/.pairing.env"
umask 077
API_KEY=""
if [ -f "$PAIR_ENV" ]; then
  API_KEY="$(grep '^BLINKDIVE_API_KEY=' "$PAIR_ENV" | head -n 1 | cut -d= -f2- | tr -d '\r')"
fi
if [ -z "$API_KEY" ]; then
  API_KEY="$(python3 -c 'import secrets; print("bdk_" + secrets.token_urlsafe(32))')"
fi
PAIR_CODE="$(python3 -c 'import secrets; print(f"{secrets.randbelow(900000) + 100000}")')"
FINGERPRINT="$(python3 -c "import hashlib, socket; print(hashlib.sha256(('$API_KEY:' + socket.gethostname()).encode()).hexdigest()[:16].upper())")"
PAIR_EXPIRES="$(( $(date +%s) + 900 ))"

cat > "$PAIR_ENV" <<EOF
BLINKDIVE_API_KEY=$API_KEY
BLINKDIVE_PAIR_CODE=$PAIR_CODE
BLINKDIVE_PAIR_EXPIRES=$PAIR_EXPIRES
BLINKDIVE_VLM_MODEL=$VLM_MODEL
BLINKDIVE_LAYA_MODEL=$LAYA_MODEL
BLINKDIVE_ASR_MODEL=$ASR_MODEL
BLINKDIVE_TMP_DIR=$BASE_DIR/tmp
HF_HOME=$BASE_DIR/hf-cache
TMPDIR=$BASE_DIR/tmp
EOF
chmod 600 "$PAIR_ENV"

echo "==> [5/5] Restarting loopback-only server (127.0.0.1:$PORT)"
pkill -f "uvicorn server:app.*--port $PORT" 2>/dev/null || true
sleep 1

set -a
# shellcheck disable=SC1090
source "$PAIR_ENV"
set +a

nohup "$BASE_DIR/venv/bin/uvicorn" server:app \
  --app-dir "$BASE_DIR" \
  --host 127.0.0.1 \
  --port "$PORT" \
  > "$BASE_DIR/logs/server.log" 2>&1 &
PID=$!
echo "$PID" > "$BASE_DIR/server.pid"

ready=0
for _ in $(seq 1 90); do
  if "$BASE_DIR/venv/bin/python" -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:$PORT/health', timeout=2)" >/dev/null 2>&1; then
    ready=1
    break
  fi
  if ! kill -0 "$PID" 2>/dev/null; then
    echo "BlinkDive GPU server exited during startup."
    tail -n 80 "$BASE_DIR/logs/server.log" || true
    exit 1
  fi
  sleep 2
done
if [ "$ready" -ne 1 ]; then
  echo "BlinkDive GPU server did not become ready on 127.0.0.1:$PORT."
  tail -n 80 "$BASE_DIR/logs/server.log" || true
  exit 1
fi

echo ""
echo "================================================================"
echo "  BlinkDive GPU Server Ready (Loopback Encrypted Tunnel Only)"
echo "================================================================"
echo "  Model Tier   : $MODEL_TIER"
echo "  VLM          : ${VLM_MODEL:-'(disabled)'}"
echo "  Laya         : ${LAYA_MODEL:-'(disabled)'}"
echo "  ASR          : ${ASR_MODEL:-'(disabled)'}"
echo "  Est. VRAM    : $EST_VRAM"
echo "  Est. Speed   : $EST_SPEED"
echo "  Bind Address : 127.0.0.1:$PORT  (PID $PID, NO public port)"
echo "  Fingerprint  : $FINGERPRINT"
echo "  Pairing Code : $PAIR_CODE  (one-time, expires in 15 min)"
echo "  Logs         : $BASE_DIR/logs/server.log"
echo "----------------------------------------------------------------"
echo "  Next on your PC:"
echo "    Open BlinkDive -> Settings -> Models -> InstaBox, then click Connect."
echo "================================================================"
