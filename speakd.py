"""Local Kokoro TTS daemon on 127.0.0.1:47811.

POST /speak (text body)  stream speech sentence by sentence (replaces current speech)
POST /stop | /pause | /resume | /toggle-pause | /skip
POST /config  voice=af_heart&speed=1.25&model=/abs/path.onnx  (applies from the next sentence)
GET  /status  idle | speaking | paused
GET  /voices  newline-separated English voice ids
"""
import ctypes, queue, re, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs

import numpy as np
import sounddevice as sd
from kokoro_onnx import Kokoro

MODELS = Path(__file__).resolve().parent / "models"
PORT, SR = 47811, 24000
IDLE_CLOSE_S = 5  # close the output stream after this long without speech, so CoreAudio can sleep

VOICES_FILE = str(MODELS / "voices-v1.0.bin")
config = {"voice": "af_heart", "speed": 1.25, "model": str(MODELS / "kokoro-v1.0.int8.onnx")}
model_lock = threading.Lock()  # held while synthesizing or swapping models
model_load_lock = threading.Lock()  # only one background model load at a time


class _AudioObjectPropertyAddress(ctypes.Structure):
    _fields_ = [("mSelector", ctypes.c_uint32), ("mScope", ctypes.c_uint32), ("mElement", ctypes.c_uint32)]


def _coreaudio_output_id():
    """ID of the macOS default output device, read from CoreAudio (not PortAudio's cached list)."""
    if sys.platform != "darwin":
        return None
    try:
        ca = ctypes.CDLL("/System/Library/Frameworks/CoreAudio.framework/CoreAudio")
        selector = 0x644F7574  # kAudioHardwarePropertyDefaultOutputDevice
        addr = _AudioObjectPropertyAddress(selector, 0x676C6F62, 0)  # global scope, main element
        dev = ctypes.c_uint32(0)
        size = ctypes.c_uint32(ctypes.sizeof(dev))
        fn = ca.AudioObjectGetPropertyData
        fn.argtypes = [ctypes.c_uint32, ctypes.POINTER(_AudioObjectPropertyAddress), ctypes.c_uint32,
                       ctypes.c_void_p, ctypes.POINTER(ctypes.c_uint32), ctypes.c_void_p]
        fn.restype = ctypes.c_int32
        err = fn(1, ctypes.byref(addr), 0, None, ctypes.byref(size), ctypes.byref(dev))  # 1 = system object
        return int(dev.value) if err == 0 and dev.value else None
    except Exception:
        return None


def output_device_key():
    """Value that changes when the system default output changes."""
    uid = _coreaudio_output_id()
    if uid is not None:
        return uid
    try:
        info = sd.query_devices(kind="output")
        return (info.get("index"), info.get("name"))
    except Exception:
        return None


def load(model_path: str) -> Kokoro:
    k = Kokoro(model_path, VOICES_FILE)
    k.create("Ready.", voice=config["voice"], speed=config["speed"])  # warm up
    return k


kokoro = load(config["model"])
VOICES = [v for v in kokoro.get_voices() if v[:2] in ("af", "am", "bf", "bm")]


def switch_model(path: str):
    """Load a different model file in the background; keeps the current one until the new one is ready."""
    global kokoro
    if path == config["model"] or not path.endswith(".onnx") or not Path(path).is_file(): return
    with model_load_lock:
        if path == config["model"]: return  # another /config already loaded it
        new = load(path)
        with model_lock:
            kokoro, config["model"] = new, path


class Player:
    """Output stream fed by a queue of sentence buffers; pausing outputs silence.
    The stream is opened on demand and closed after IDLE_CLOSE_S idle: an always-open stream
    keeps coreaudiod and audioanalyticsd busy and drains the battery."""

    def __init__(self):
        self.q: queue.Queue = queue.Queue()
        self.buf = np.zeros(0, np.float32)
        self.paused = False
        self.lock = threading.Lock()
        self.generation = 0  # bumping this cancels the in-flight job
        self.pending = 0     # sentences synthesized or queued but not finished playing
        self.stream = None
        self.stream_lock = threading.Lock()  # separate from self.lock: closing waits for the callback, which takes self.lock
        self.last_active = time.monotonic()
        self.device = None
        self.device_key = output_device_key()
        threading.Thread(target=self._close_when_idle, daemon=True).start()

    @staticmethod
    def _output_device():
        try:
            info = sd.query_devices(kind="output")
            return (info.get("index"), info.get("name"))
        except Exception:
            return None

    def ensure_stream(self):
        """Reuse the open stream while the system default output is unchanged and the stream is
        active; otherwise reopen it on the current default output. Do not reinitialize PortAudio
        for every utterance: repeated terminate/initialize cycles can leave later streams silent."""
        with self.stream_lock:
            key = output_device_key()
            if self.stream is not None and key is not None and key == self.device_key:
                try:
                    if self.stream.active:
                        return
                except Exception:
                    pass
            self._close()
            if self.device_key is not None and key != self.device_key:
                try:
                    sd._terminate(); sd._initialize()  # refresh PortAudio's device list after a device change
                except Exception:
                    pass
                key = output_device_key()
            self.device_key = key
            self.device = self._output_device()
            self.stream = sd.OutputStream(samplerate=SR, channels=1, dtype="float32", callback=self._cb)
            self.stream.start()
            self.last_active = time.monotonic()
            print(f"audio stream opened: {self.device}", flush=True)

    def _close(self):
        if not self.stream: return
        try: self.stream.close()
        except Exception: pass
        self.stream = None

    def _close_when_idle(self):
        while True:
            time.sleep(1)
            with self.stream_lock:
                with self.lock:
                    active = self.pending > 0 and not self.paused
                if active:
                    self.last_active = time.monotonic()
                elif self.stream and time.monotonic() - self.last_active > IDLE_CLOSE_S:
                    self._close()

    def pause(self):
        with self.lock:
            self.paused = True

    def resume(self):
        with self.stream_lock:
            with self.lock:
                self.paused = False
        if self.pending > 0:
            last_error = None
            for _ in range(3):
                try:
                    self.ensure_stream()
                    last_error = None
                    break
                except Exception as e:
                    last_error = e
                    time.sleep(0.1)
            if last_error is not None:
                print(f"audio stream error: {last_error}", flush=True)
                self.clear()  # never leave the UI saying "speaking" with no stream

    def _cb(self, out, frames, *_):
        out.fill(0)
        if self.paused: return
        n = 0
        try:
            with self.lock:
                while n < frames:
                    if not len(self.buf):
                        try: self.buf = self.q.get_nowait()
                        except queue.Empty: break
                        if self.buf is None:  # end-of-sentence marker
                            self.pending -= 1; self.buf = np.zeros(0, np.float32); continue
                    take = min(frames - n, len(self.buf))
                    out[n:n + take, 0] = self.buf[:take]
                    self.buf, n = self.buf[take:], n + take
        except Exception as e:
            print(f"audio callback error: {e}", flush=True)
            with self.lock:
                self.buf = np.zeros(0, np.float32)
                self.q = queue.Queue()
                self.pending = 0

    def begin(self, parts: list) -> int:
        """Reset for a new utterance and mark it pending before it starts (so /status is never idle mid-start)."""
        with self.lock:
            self.generation += 1
            self.q = queue.Queue()
            self.buf = np.zeros(0, np.float32)
            self.pending = len(parts)
            self.paused = False
            return self.generation

    def fail(self, gen: int):
        """Drop a failed utterance so status does not stay stuck on 'speaking' with no audio."""
        with self.lock:
            if gen != self.generation: return
            self.generation += 1
            self.q = queue.Queue()
            self.buf = np.zeros(0, np.float32)
            self.pending = 0
            self.paused = False

    def clear(self):
        with self.lock:
            self.generation += 1
            self.q = queue.Queue(); self.buf = np.zeros(0, np.float32); self.pending = 0
            self.paused = False

    def skip(self):
        with self.lock:  # drop the rest of the current sentence
            self.buf = np.zeros(0, np.float32)
            while True:
                try: item = self.q.get_nowait()
                except queue.Empty: break
                if item is None: self.pending -= 1; break

    @property
    def status(self):
        with self.lock:
            if self.pending <= 0: return "idle"
            return "paused" if self.paused else "speaking"


player = Player()


def chunks(text: str):
    """Split into sentences, merging tiny ones and splitting very long ones on commas."""
    text = re.sub(r"\s+", " ", text).strip()
    out = []
    for s in re.split(r"(?<=[.!?;:])\s+", text):
        while len(s) > 300:
            cut = s.rfind(",", 0, 300) + 1 or s.rfind(" ", 0, 300) + 1 or 300
            out.append(s[:cut]); s = s[cut:].strip()
        if out and len(out[-1]) < 40:
            out[-1] += " " + s
        elif s:
            out.append(s)
    return out


def synth(parts: list, gen: int):
    last_error = None
    for _ in range(3):
        try:
            player.ensure_stream()
            last_error = None
            break
        except Exception as e:
            last_error = e
            time.sleep(0.15)
    if last_error is not None:
        print(f"audio stream error: {last_error}", flush=True)
        player.fail(gen)
        return
    try:
        for c in parts:
            if gen != player.generation: return
            # Stay at most ~2 sentences ahead so voice/speed changes apply quickly.
            while player.q.qsize() > 2 and gen == player.generation:
                threading.Event().wait(0.05)
            voice = config["voice"]
            speed = min(2.0, max(0.5, config["speed"]))  # kokoro rejects speeds outside 0.5–2.0
            with model_lock:
                samples, _ = kokoro.create(c, voice=voice, speed=speed, lang="en-gb" if voice[0] == "b" else "en-us")
            with player.lock:
                if gen != player.generation: return
                player.q.put(samples.astype(np.float32)); player.q.put(None)
    except Exception as e:
        print(f"synthesis error: {e}", flush=True)
        player.fail(gen)


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode("utf-8", "replace")
        p = self.path
        if p == "/speak" and body.strip():
            parts = chunks(body)
            if parts:
                gen = player.begin(parts)
                threading.Thread(target=synth, args=(parts, gen), daemon=True).start()
        elif p == "/stop": player.clear()
        elif p == "/pause": player.pause()
        elif p == "/resume": player.resume()
        elif p == "/toggle-pause":
            if player.paused: player.resume()
            else: player.pause()
        elif p == "/skip": player.skip()
        elif p == "/config":
            q = {k: v[0] for k, v in parse_qs(body).items()}
            if q.get("voice") in VOICES: config["voice"] = q["voice"]
            if "speed" in q: config["speed"] = min(2.0, max(0.5, float(q["speed"])))
            if "model" in q: threading.Thread(target=switch_model, args=(q["model"],), daemon=True).start()
        self._reply("ok")

    def do_GET(self):
        if self.path == "/voices": self._reply("\n".join(VOICES))
        elif self.path == "/model": self._reply(config["model"])
        else: self._reply(player.status)

    def _reply(self, msg: str):
        self.send_response(200); self.end_headers(); self.wfile.write(msg.encode())

    def log_message(self, *_): pass


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
