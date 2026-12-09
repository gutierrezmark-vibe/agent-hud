"""AgentHUD voice: a tiny local Kokoro TTS server.

POST /tts  {"text": "...", "voice": "bm_george", "speed": 1.0}  ->  audio/wav
GET  /voices                                                     ->  JSON list
Listens on 127.0.0.1 only. The model loads once, so each line takes a fraction of a second.
"""
import io, json, os, sys, wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np
from kokoro_onnx import Kokoro

HERE = os.path.dirname(os.path.abspath(__file__))
PORT = int(os.environ.get("AGENTHUD_TTS_PORT", "47824"))
kokoro = Kokoro(os.path.join(HERE, "kokoro-v1.0.onnx"), os.path.join(HERE, "voices-v1.0.bin"))
VOICES = sorted(kokoro.get_voices())


def wav_bytes(samples: np.ndarray, rate: int) -> bytes:
    pcm = (np.clip(samples, -1, 1) * 32767).astype("<i2")
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate); w.writeframes(pcm.tobytes())
    return buf.getvalue()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _send(self, code, body, ctype):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/voices":
            self._send(200, json.dumps(VOICES).encode(), "application/json")
        else:
            self._send(200, b"ok", "text/plain")

    def do_POST(self):
        if self.path != "/tts" or self.headers.get("X-AgentHUD") is None:
            return self._send(403, b"no", "text/plain")
        try:
            req = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
            text = str(req.get("text", ""))[:600].strip()
            voice = req.get("voice") if req.get("voice") in VOICES else "bm_george"
            speed = float(req.get("speed", 1.0))
            if not text:
                return self._send(400, b"empty", "text/plain")
            lang = "en-gb" if voice.startswith("b") else "en-us"
            samples, rate = kokoro.create(text, voice=voice, speed=max(0.6, min(1.6, speed)), lang=lang)
            self._send(200, wav_bytes(samples, rate), "audio/wav")
        except Exception as e:  # keep serving
            self._send(500, str(e).encode(), "text/plain")


if __name__ == "__main__":
    print(f"kokoro ready on {PORT} with {len(VOICES)} voices", flush=True)
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
