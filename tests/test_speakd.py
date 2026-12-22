"""Tests for speakd.py playback state and stream handling.

Runs the real daemon HTTP/state code with a fake sounddevice output stream and a fake
Kokoro model, so the tests are fast and do not need audio hardware or model files.
"""
import json
import os
import sys
import threading
import time
import types
import unittest
import urllib.request

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PORT = 47999


class FakeStream:
    instances = []
    delay = 0.002
    frames = 512

    def __init__(self, **kw):
        self.cb = kw["callback"]
        self.running = False
        self.closed = False
        self.active = False
        self.loud = 0
        self.total = 0
        self.thread = None
        FakeStream.instances.append(self)

    def start(self):
        self.running = True
        self.active = True
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def _run(self):
        while self.running:
            out = np.zeros((self.frames, 1), np.float32)
            try:
                self.cb(out, self.frames, None, None)
            except Exception as e:  # pragma: no cover - surfaced by the daemon
                print("fake stream callback error:", e, flush=True)
                break
            self.total += 1
            if np.abs(out).max() > 1e-4:
                self.loud += 1
            time.sleep(FakeStream.delay)

    def close(self):
        self.closed = True
        self.active = False
        self.running = False
        if self.thread:
            self.thread.join(timeout=2)


class FakeSd(types.ModuleType):
    fail_opens = 0
    default_output = {"name": "Test Speakers", "index": 0}
    terminate_calls = 0
    initialize_calls = 0

    def __init__(self):
        super().__init__("sounddevice")

    def OutputStream(self, **kw):
        if FakeSd.fail_opens > 0:
            FakeSd.fail_opens -= 1
            raise RuntimeError("Error opening OutputStream")
        return FakeStream(**kw)

    def query_devices(self, kind=None):
        if kind == "output":
            return dict(FakeSd.default_output)
        raise RuntimeError("no device")

    def _terminate(self):
        FakeSd.terminate_calls += 1

    def _initialize(self):
        FakeSd.initialize_calls += 1


class FakeKokoro:
    voices = ["af_heart", "af_bella", "bm_george", "am_adam"]
    calls = []
    fail_next = 0
    samples = 2400

    def __init__(self, model_path, voices_path):
        self.model_path = model_path

    def get_voices(self):
        return list(FakeKokoro.voices)

    def create(self, text, voice, speed=1.0, lang="en-us", **kw):
        if FakeKokoro.fail_next > 0:
            FakeKokoro.fail_next -= 1
            raise RuntimeError("synthesis failed")
        FakeKokoro.calls.append((text, voice, speed, lang))
        n = FakeKokoro.samples
        t = np.arange(n, dtype=np.float32) / 24000.0
        return (0.5 * np.sin(2 * np.pi * 220 * t)).astype(np.float32), 24000


def load_daemon():
    sd = FakeSd()
    kokoro_mod = types.ModuleType("kokoro_onnx")
    kokoro_mod.Kokoro = FakeKokoro
    sys.modules["sounddevice"] = sd
    sys.modules["kokoro_onnx"] = kokoro_mod

    with open(os.path.join(ROOT, "speakd.py"), encoding="utf-8") as handle:
        source = handle.read()
    source = source.replace("PORT, SR = 47811, 24000", f"PORT, SR = {PORT}, 24000")
    mod = types.ModuleType("speakd_test")
    mod.__file__ = os.path.join(ROOT, "speakd.py")
    mod.__dict__["__name__"] = "speakd_test"
    exec(compile(source, mod.__file__, "exec"), mod.__dict__)
    mod.output_device_key = lambda: FakeSd.default_output["index"]
    mod.player.device_key = mod.output_device_key()
    return mod


def post(path, body=""):
    req = urllib.request.Request(f"http://127.0.0.1:{PORT}/{path}", data=body.encode(), method="POST")
    return urllib.request.urlopen(req, timeout=5).read().decode()


def get(path):
    return urllib.request.urlopen(f"http://127.0.0.1:{PORT}/{path}", timeout=5).read().decode()


class SpeakdTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = load_daemon()
        cls.server = cls.mod.ThreadingHTTPServer(("127.0.0.1", PORT), cls.mod.Handler)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        for _ in range(100):
            try:
                get("voices")
                break
            except Exception:
                time.sleep(0.05)
        cls.player = cls.mod.player

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def setUp(self):
        post("stop")
        self.wait_idle()
        self.mod.IDLE_CLOSE_S = 5
        FakeStream.delay = 0.002
        FakeKokoro.samples = 2400
        FakeKokoro.fail_next = 0
        FakeKokoro.calls.clear()
        FakeSd.fail_opens = 0
        FakeSd.default_output = {"name": "Test Speakers", "index": 0}
        with self.player.stream_lock:
            self.player._close()
        self.player.clear()
        self.player.device_key = self.mod.output_device_key()
        FakeStream.instances.clear()

    def wait_idle(self, timeout=5.0):
        deadline = time.time() + timeout
        while time.time() < deadline:
            if get("status") == "idle":
                return True
            time.sleep(0.02)
        return False

    def wait_for(self, predicate, timeout=5.0):
        deadline = time.time() + timeout
        while time.time() < deadline:
            if predicate():
                return True
            time.sleep(0.02)
        return False

    def test_speak_plays_audio_and_status_tracks_it(self):
        post("speak", "Hello world.")
        self.assertEqual(get("status"), "speaking")  # pending is set before /speak returns
        self.assertTrue(self.wait_idle())
        self.assertTrue(FakeStream.instances)
        self.assertGreater(FakeStream.instances[-1].loud, 0)
        self.assertEqual(get("status"), "idle")

    def test_voice_change_applies_before_speak(self):
        post("config", "voice=bm_george&speed=1.25&model=/tmp/none.onnx")
        post("speak", "Hi there.")
        self.assertTrue(self.wait_idle())
        self.assertIn(("Hi there.", "bm_george", 1.25, "en-gb"), FakeKokoro.calls)
        self.assertGreater(FakeStream.instances[-1].loud, 0)

    def test_speed_is_clamped_to_engine_range(self):
        post("config", "voice=af_heart&speed=2.5&model=/tmp/none.onnx")
        post("speak", "Too fast.")
        self.assertTrue(self.wait_idle())
        self.assertEqual(FakeKokoro.calls[-1][2], 2.0)
        post("config", "voice=af_heart&speed=0.1&model=/tmp/none.onnx")
        post("speak", "Too slow.")
        self.assertTrue(self.wait_idle())
        self.assertEqual(FakeKokoro.calls[-1][2], 0.5)

    def test_synthesis_error_does_not_leave_status_speaking(self):
        FakeKokoro.fail_next = 1
        post("speak", "This will fail.")
        self.assertTrue(self.wait_idle(2.0), "status stayed speaking after a synthesis error")
        self.assertEqual(get("status"), "idle")
        post("speak", "This works.")
        self.assertTrue(self.wait_idle())
        self.assertGreater(FakeStream.instances[-1].loud, 0)

    def test_stream_open_failure_does_not_leave_status_speaking(self):
        FakeSd.fail_opens = 10  # more than the retries
        post("speak", "No stream available.")
        self.assertTrue(self.wait_idle(2.0), "status stayed speaking after the stream failed to open")
        self.assertEqual(get("status"), "idle")
        FakeSd.fail_opens = 0
        post("speak", "Now it works.")
        self.assertTrue(self.wait_idle())
        self.assertGreater(FakeStream.instances[-1].loud, 0)

    def test_open_stream_is_reused_without_reinitializing(self):
        post("speak", "First sentence.")
        self.assertTrue(self.wait_idle())
        self.assertEqual(len(FakeStream.instances), 1)
        terminates = FakeSd.terminate_calls
        post("speak", "Second sentence.")
        self.assertTrue(self.wait_idle())
        self.assertEqual(len(FakeStream.instances), 1, "healthy stream on the same device should be reused")
        self.assertEqual(FakeSd.terminate_calls, terminates, "PortAudio must not be reinitialized for each utterance")
        self.assertGreater(FakeStream.instances[0].loud, 0)

    def test_stream_reopens_after_output_device_change(self):
        post("speak", "First sentence.")
        self.assertTrue(self.wait_idle())
        self.assertEqual(len(FakeStream.instances), 1)
        FakeSd.default_output = {"name": "Headphones", "index": 1}
        terminates = FakeSd.terminate_calls
        post("speak", "Second sentence.")
        self.assertTrue(self.wait_idle())
        self.assertEqual(len(FakeStream.instances), 2)
        self.assertGreater(FakeSd.terminate_calls, terminates, "device change should refresh PortAudio")
        self.assertGreater(FakeStream.instances[-1].loud, 0)

    def test_inactive_stream_is_reopened(self):
        post("speak", "First sentence.")
        self.assertTrue(self.wait_idle())
        old = FakeStream.instances[-1]
        old.active = False  # simulate a stream that stopped (e.g. device removed)
        old.running = False
        post("speak", "Second sentence.")
        self.assertTrue(self.wait_idle())
        self.assertEqual(len(FakeStream.instances), 2)
        self.assertGreater(FakeStream.instances[-1].loud, 0)

    def test_pause_then_resume_after_idle_close_plays_again(self):
        self.mod.IDLE_CLOSE_S = 0.05
        FakeStream.delay = 0.02
        FakeKokoro.samples = 4800
        text = ("This is sentence number one for the pause test. "
                "This is sentence number two for the pause test. "
                "This is sentence number three for the pause test. "
                "This is sentence number four for the pause test.")
        post("speak", text)
        time.sleep(0.1)
        post("toggle-pause")
        self.assertEqual(get("status"), "paused")
        # The idle thread closes the stream after IDLE_CLOSE_S while paused.
        self.assertTrue(self.wait_for(lambda: self.player.stream is None, timeout=3.0))
        post("toggle-pause")
        self.assertTrue(self.wait_idle(6.0), "resume did not finish playing")
        self.assertEqual(get("status"), "idle")
        self.assertGreater(FakeStream.instances[-1].loud, 0)

    def test_new_speak_replaces_current_speech(self):
        FakeStream.delay = 0.01
        FakeKokoro.samples = 4800
        post("speak", "First sentence is long enough to still be playing. Second sentence is also long enough.")
        time.sleep(0.05)
        post("speak", "Replacement sentence.")
        self.assertTrue(self.wait_idle(6.0))
        self.assertGreater(FakeStream.instances[-1].loud, 0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
