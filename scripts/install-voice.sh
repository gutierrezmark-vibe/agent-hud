#!/bin/bash
# Installs the local Kokoro voice for AgentHUD into ~/.claude/agent-hud/tts:
# a private Python venv + ~336 MB of model files from github.com/thewh1teagle/kokoro-onnx.
set -euo pipefail
cd "$(dirname "$0")/.."
T=~/.claude/agent-hud/tts
mkdir -p "$T"
cp voice/kokoro_server.py "$T/"
UV=$(command -v uv || true); [ -z "$UV" ] && [ -x ~/.local/bin/uv ] && UV=~/.local/bin/uv
if [ ! -x "$T/venv/bin/python" ]; then
  if [ -n "$UV" ]; then
    "$UV" venv --python 3.12 "$T/venv"
  elif python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' 2>/dev/null; then
    python3 -m venv "$T/venv"
  else
    echo "Voice needs Python 3.10+ or uv. Install uv (https://docs.astral.sh/uv/), then rerun scripts/install-voice.sh."
    echo "AgentHUD still works and uses the macOS voice until then."
    exit 0
  fi
fi
if [ -n "$UV" ]; then "$UV" pip install --python "$T/venv/bin/python" -q kokoro-onnx numpy
else "$T/venv/bin/python" -m pip install -q kokoro-onnx numpy; fi
R=https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0
for f in kokoro-v1.0.onnx voices-v1.0.bin; do
  if [ ! -s "$T/$f" ]; then
    echo "Downloading $f…"
    curl -fL --progress-bar -o "$T/$f.part" "$R/$f"
    mv "$T/$f.part" "$T/$f"
  fi
done
echo "Kokoro voice installed. AgentHUD starts it automatically."
