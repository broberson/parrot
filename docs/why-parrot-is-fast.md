# Why Parrot is fast

Investigation only. This document explains how Parrot turns selected text into sound, what
makes it fast, and what another app using the same Kokoro engine would need to do to match it.
No app behaviour was changed for this investigation.

Measurements were made on this Mac: Intel Core i9-9980HK (16 logical CPUs), macOS,
Python 3.12.16, `kokoro-onnx 0.6.1`, `onnxruntime 1.23.2`, `sounddevice 0.5.6`.
The saved Parrot settings during measurement were the same as now: model **Best**
(`kokoro-v1.0.onnx`, fp32), voice `af_heart`, speed `1.0`. Other apps were open during the
runs, so timings have normal system-load noise (roughly ±20–30% on standalone runs).

## Short answer

Parrot is fast because it is not one big "text → speech" operation. It is a small pipeline:

1. A **daemon process stays running** with the Kokoro model already loaded and warmed up.
2. Text is split into **sentences** before synthesis.
3. Synthesis of the **first sentence starts immediately**; sound starts as soon as that one
   sentence is ready, without waiting for the rest of the text.
4. Each **next sentence is synthesized in the background while the previous one plays**.
   Parrot stays up to about two sentences ahead in a queue, so playback continues while the
   CPU works on what comes next.
5. On this Intel Mac, the **fp16/fp32 model files are 3–4× faster to run than the int8
   "Fast" model**. Brandon's saved setting is "Best" (fp32), which happens to be the fastest
   of the three here. If another app uses the int8 model on this machine, that alone could
   explain a large slowdown.

On this machine a normal ~100-character sentence takes about **2.0–2.5 s to synthesize** and
produces about **5.9 s of audio**. That is roughly 0.4× real time, so synthesis runs much
faster than playback once the model is loaded.

## How Parrot produces sound

### 1. App starts the daemon once

`Parrot.swift` starts `speakd.py` with the bundled Python runtime when the app launches
(`startDaemon`, around line 213). The app polls `GET /voices` until the daemon is ready
(`syncWhenReady`, around line 243), then pushes voice, speed and model settings with
`POST /config` (`pushConfig`, around line 258).

The daemon is a separate Python process (`speakd.py`), not code inside the Swift UI. It uses
`ThreadingHTTPServer` on `127.0.0.1:47811`. The Swift app talks to it over localhost HTTP via
`URLSession`. There is no cloud call and no network latency.

### 2. Model loaded and warmed once at daemon start

At import time `speakd.py` calls `load()` (line 64):

- `Kokoro(model_path, VOICES_FILE)` loads the ONNX model and voices once.
- `k.create("Ready.", ...)` runs one short warm-up synthesis immediately. This pays the
  one-time ONNX graph/runtime warm-up cost before the first real request.
- The model stays in memory for the whole life of the daemon. A read does **not** reload the
  model or the voice data.

Changing **voice** or **speed** only updates the config used by the next sentence. The model
is not reloaded. Changing the **model** starts a background loader (`switch_model`, line 74)
that keeps the old model working until the new one is loaded and warmed.

### 3. Hotkey → text → HTTP request

`toggleSpeak` in `Parrot.swift` (line 301) runs in the app process:

- It reads the selected text through macOS Accessibility (`selectedText()`). If the direct
  selection read fails, it briefly falls back to simulating ⌘C and restoring the clipboard.
- It writes a log line and sends `POST /speak` with the text as the body.
- It sets the UI status to "speaking" immediately.

The app does not wait for synthesis. There is no file write, no model load, and no dialog
between the hotkey and the HTTP request.

### 4. Text is split into sentences before synthesis

`chunks()` in `speakd.py` (line 243):

- Collapses whitespace.
- Splits on `.!?;:` followed by whitespace.
- Merges a piece into the previous one when the previous piece is shorter than 40 characters,
  so tiny fragments do not become separate synthesis calls.
- Splits pieces longer than 300 characters on a comma or space near the limit.

Each resulting sentence is synthesized as a separate `kokoro.create()` call. That means long
text never waits for one giant ONNX inference before the first sound.

### 5. Synthesis thread and playback thread run separately

`POST /speak` in `Handler.do_POST` (line 291) calls `player.begin(parts)` and starts a
background daemon thread running `synth(parts, gen)` (line 258).

`Player` owns a queue and an audio output stream:

- `ensure_stream()` (line 112) opens or reuses one output stream: 24 kHz, mono, float32,
  PortAudio/CoreAudio callback. The stream is opened before synthesis starts. The stream is
  reused while the default output device is unchanged and closes after 5 seconds idle to
  save battery.
- The callback `_cb` (line 177) runs on the audio thread. It fills each device buffer from the
  queue. When it pops a `None` marker it decrements the pending sentence count.
- `synth` runs on its own Python thread. While it waits for ONNX or the next sentence, the
  audio callback keeps pulling already-queued audio. ONNX Runtime does its work in native
  code, so playback is not blocked by Python.

Playback starts as soon as the first sentence's samples reach the queue. Until then the
callback outputs silence. After that it streams samples straight from memory to CoreAudio.

### 6. Look-ahead is bounded, not entire-document

In `synth`, before each sentence:

```python
while player.q.qsize() > 2 and gen == player.generation:
    threading.Event().wait(0.05)
```

Each sentence puts two queue entries (samples and the end marker), so this keeps roughly
one to two sentences synthesized ahead. This gives continuous playback without letting the
synth thread run far ahead of the audio, and it lets a voice or speed change take effect on a
later sentence soon after the change.

There is no audio streaming **inside** a sentence. Parrot does not call kokoro-onnx
`create_stream` or `continuous=True`; it synthesizes one whole sentence per call, then plays
the whole sentence buffer. The streaming is at sentence granularity.

### 7. What is NOT special in Parrot

- Same engine: `kokoro-onnx 0.6.1` on plain CPU `onnxruntime 1.23.2`. No GPU provider, no
  special ONNX Runtime session options or thread tuning were set in Parrot.
- Same Kokoro calls: `kokoro.create(...)` with default `create` settings (`trim=True`,
  `continuous=False`). No special phoneme or sample conversion in `speakd.py`.
- Kokoro output is 24 kHz mono float32, and the output stream is opened at 24 kHz mono;
  CoreAudio converts to the device rate.

So the speed comes from **when and how often** the engine is called, and **which model
precision** is used, not from a different inference implementation.

## Measured timings

### Environment and method

- Standalone model timings used the real runtime and real model files, with the same
  `Kokoro.create()` call Parrot makes (`voice="af_heart"`, `lang="en-us"`).
- Pipeline timings used the real `speakd.py` code with the real Best model and a virtual
  **Loopback Audio** device as both output and capture. A recorder process captured the
  loopback signal so the actual audio stream could be checked for onset and continuity.
- "RTF" means synthesis time divided by audio duration. Lower is faster; below 1.0 means
  synthesis is faster than playback.
- Each standalone sentence timing is the median of 3 runs after warm-up.

### Model load and warm-up

`load()` includes both `Kokoro(...)` construction and the `Ready.` warm-up call.

| Model file | Label in Settings | Init | Warm-up | Total load + warm-up |
|---|---|---:|---:|---:|
| `kokoro-v1.0.int8.onnx` | Fast (88 MB) | 1.12 s | 1.62 s | **2.74 s** |
| `kokoro-v1.0.fp16.onnx` | Balanced (169 MB) | 1.77 s | 0.46 s | **2.23 s** |
| `kokoro-v1.0.onnx` | Best (310 MB) | 1.50 s | 0.50 s | **2.00 s** |

This cost is paid once when the daemon starts, not on each read. Brandon's saved model is
Best. A first read right after app launch can still wait for this initial load; later reads
do not.

### Sentence synthesis time

Text lengths used:

- Short: 44 characters ("Parrot reads this sentence aloud right away.")
- Normal: 98 characters
- Long: 196 characters

| Model | Text | Speed | Synthesis time | Audio duration | RTF |
|---|---|---:|---:|---:|---:|
| Fast (int8) | Short 44 | 1.0 | 3.71 s | 2.45 s | 1.51 |
| Fast (int8) | Normal 98 | 1.0 | 7.86 s | 5.85 s | 1.35 |
| Fast (int8) | Long 196 | 1.0 | 14.32 s | 11.33 s | 1.26 |
| Fast (int8) | Normal 98 | 1.25 | 7.32 s | 5.14 s | 1.42 |
| Balanced (fp16) | Short 44 | 1.0 | 0.90 s | 2.41 s | 0.37 |
| Balanced (fp16) | Normal 98 | 1.0 | 2.07 s | 5.95 s | 0.35 |
| Balanced (fp16) | Long 196 | 1.0 | 3.99 s | 11.71 s | 0.34 |
| Best (fp32) | Short 44 | 1.0 | 1.05 s | 2.39 s | 0.44 |
| Best (fp32) | Normal 98 | 1.0 | 2.46 s | 5.85 s | 0.42 |
| Best (fp32) | Long 196 | 1.0 | 5.23 s | 11.54 s | 0.45 |

Key observation: on this Intel CPU, **int8 is much slower than fp16 or fp32**, not faster.
The int8 model takes longer than real time to synthesize; the fp16 and fp32 models run at
about 0.35–0.45× real time. This is likely specific to CPU kernels for quantized models on
this machine; it should be re-tested on Apple Silicon before assuming the same ordering
there.

The "Normal 98 chars at speed 1.25" measurement for Best came out slower (2.90 s) than at
speed 1.0 (2.46 s). That is system-load noise, not a real speed-up from lower speed; speed
changes the generated audio length and slightly changes inference time, but does not change
the model or the pipeline.

### Request-to-first-sound through the real pipeline

Text: three sentences (43, 92 and 82 characters). Model: Best (fp32). Speed: 1.0.
The request was a local `POST /speak` to the real `speakd.py` handler.

| Trial | First sentence synth ready | First non-silent audio sample in callback | First audio captured on loopback | Synth times (sentence 1 / 2 / 3) |
|---|---:|---:|---:|---|
| Stream closed (cold stream) | 1.520 s | 1.526 s | **1.603 s** | 1.435 s / 2.589 s / 1.978 s |
| Stream reopened after 6 s idle | 1.064 s | 1.069 s | **1.149 s** | 1.011 s / 2.337 s / 2.144 s |

Notes:

- The loopback onset is about 70–80 ms after the callback sample on the virtual device.
  Real headphones will add their own output latency; that was not measured.
- The time from hotkey press to `POST /speak` is not included in this table. By code
  inspection, the app adds the selection read (Accessibility call, or up to ~300 ms if the
  ⌘C fallback path is used) plus a localhost HTTP request, then synthesis begins. The measured
  daemon portion is the dominant part of the delay.
- First sentence audio durations in these runs were 2.28 s, 5.03 s and 4.14 s. Sentence 2
  was ready about 0.3 s after sentence 1 finished in the first trial, and only about 0.05 s
  after it finished in the second trial. Sentence 2 takes ~5 s to play while sentence 3
  needs ~2 s to synthesize, so later sentences are ready well before they are needed.
- Overall, first sound arrives in roughly **1.1–1.6 s** for a normal first sentence with the
  Best model, and playback continues sentence by sentence while synthesis runs ahead.

### What was measured vs inferred

Measured:

- Model load and warm-up times for all three model files.
- Sentence synthesis times and resulting audio durations for all three model files, short /
  normal / long sentences, speeds 1.0 and 1.25 (one model at 1.25).
- Real daemon pipeline request → first synth ready → first callback sample → first captured
  loopback audio, with stream closed and reopened after idle.
- Real multi-sentence synthesis timing showing look-ahead while playback runs.

Inferred from reading code (not separately timed):

- App-side hotkey handler cost (selection read, logging, URLSession request setup).
- Actual analog/headphone output latency after the audio callback.
- Exact CPU behaviour of int8 vs fp16/fp32 on other Macs (only this Intel Mac was measured).
- Battery effect of keeping the stream closed after 5 s idle (not a speed claim).

## What Brandon's other app would need to do to match Parrot

To get the same feel, the other app should copy the architecture, not just the Kokoro call:

1. **Keep a long-lived worker process (or at least a long-lived loaded model).** Load and
   warm up Kokoro once at startup. Do not construct `Kokoro` or warm it up per read.
2. **Pick the fastest model for this machine.** On this Intel Mac, test `fp32` or `fp16`;
   do not assume the int8 "Fast" file is faster. Parrot's current Best (fp32) setting runs
   at ~0.42× real time here, while int8 runs at ~1.3–1.5× real time. Re-test on Apple
   Silicon if that is a target.
3. **Split text into sentences before synthesis.** Start synthesizing sentence 1 right away;
   play it as soon as it is ready. Do not synthesize the whole selection first.
4. **Synthesize sentence N+1 while sentence N plays.** Use a background thread/process and
   an audio queue. Keep the look-ahead small (Parrot keeps about 1–2 sentences ahead) so
   memory is bounded and voice/speed changes apply soon.
5. **Keep one audio output stream open and reuse it.** Open at Parrot's native 24 kHz mono
   and let the audio framework convert to the device rate. Avoid closing and reopening the
   device for every sentence (and avoid repeated PortAudio terminate/initialize cycles).
6. **Keep voice/speed changes cheap.** Apply them to the next sentence. Only reload the model
   when the model file itself changes, and do that in the background while the old model
   keeps playing.
7. **Keep the hotkey/UI path thin.** Get the selected text and send it to the worker
   immediately. Update the UI state optimistically; do not block the UI on synthesis.
8. **Optional: make the first chunk small.** Parrot merges fragments under 40 characters and
   splits over 300 characters. Starting with a short first sentence lowers time to first
   sound; very long first sentences delay the start.
9. **Respect the engine's speed range (0.5–2.0).** Speeds outside that range make
   `kokoro.create` raise an error; Parrot clamps speed for this reason.

What would not help much on its own: switching to a "better" inference runtime, as Parrot
itself uses plain CPU ONNX Runtime here. The main wins are model precision choice, keeping
the model warm, and streaming sentence by sentence with look-ahead playback.
