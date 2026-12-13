# Real-time dual-machine dialogue chain (Qwen4 3080 -> TTS 5090)

Provenance: authored 2026-12-13 on this box (RTX 5090) + remote 3080 box.
Canonical source: `/home/oem/Apps/deepseek-workspace/realtime-dialogue-audio/`
(own git repo, initial commit `41b6238`; parent workspace repo ignores the dir).
ComfyUI pack deployed (copy) at `/home/oem/Progetti/ComfyUI/custom_nodes/comfyui-realtime-dialogue`.
All numbers below are live-probe measurements from 2026-12-13.

## What it does

Qwen4 (3080, Strata :8080, model qwen4-35b-a3b) streams **scene events** —
JSONL beats `{"a":action,"s":speech,"d":hint_s}` — each complete line is one
timed event (action+speech paired). The 5090 TTS node (Pocket TTS 18.2M, CPU,
`venv/`) synthesizes each beat and streams it as strict 80 ms / 24 kHz int16
frames (3840 B) over SSE, writes a timed master WAV (240 ms gap between beats)
+ `events_<turn>.jsonl` (start_ms + measured audio_s per scene = Vidu-ready
track), publishes `ComfyUI/input/dialogue_latest.{wav,txt,events.jsonl}`, and
holds each scene's ACTION as a director cue until that scene's **first audio
frame** (sync semantics for the avatar box).

## Topology (why pull, not push)

`ufw` on BOTH boxes blocks inbound high ports, so the 5090 pulls via an ssh
local-forward; the 3080 only ever posts to localhost:

```
3080: sender_qwen4.py -> hub_qwen4.py :8322 (stdlib queue)
        ssh -fN -L 18322:127.0.0.1:8322 oem@192.168.1.34   (run on 5090)
5090: pull_relay.py --hub http://127.0.0.1:18322/drain -> receive_tts_node.py :8321
        SSE /events: turn_start|event|pcm|gap|scene_end|turn_end
        GET /            -> live dashboard (log + waveform + audio)
        POST /talk {prompt,scenes} -> ssh-spawns sender (turn trigger, CORS ok)
```

## Run (per boot)

```bash
cd ~/Apps/deepseek-workspace/realtime-dialogue-audio
# 3080:  ssh oem@192.168.1.34 'cd realtime-dialogue-audio && setsid nohup python3 hub_qwen4.py >hub.log 2>&1 </dev/null &'
ssh -fN -L 18322:127.0.0.1:8322 oem@192.168.1.34
setsid nohup venv/bin/python receive_tts_node.py --port 8321 >node.log 2>&1 </dev/null &
setsid nohup venv/bin/python pull_relay.py --hub http://127.0.0.1:18322/drain >relay.log 2>&1 </dev/null &
./demo_turn.sh "scenario text"          # SCENES=3 default; RENDER=1 adds Vidu S3
curl -s http://127.0.0.1:8321/talk -d '{"prompt":"Aria wakes up...","scenes":3}'
```

Sender on the 3080 lives at `~/realtime-dialogue-audio/sender_qwen4.py`
(sync: `scp sender_qwen4.py oem@192.168.1.34:realtime-dialogue-audio/`).
Strata key = env `STRATA_API_KEY` (LAN dummy key, see remote-qwen4-strata.md).
`inference_mode()` BREAKS pocket-tts streams (inplace error) — node never uses it.

## ComfyUI side (local :8188)

Pack `comfyui-realtime-dialogue` = node **RT Dialogue Turn (trigger)** (queue =
live turn: POST /talk, waits for `.done`, returns AUDIO+transcript+wav_path; ⚡
widget = fire without queue) + node **RT Dialogue Stream** (passive live viewer,
no sockets by design: paints SSE transcript in node body) + "RT Dialogue"
bottom panel (append log + waveform + 🔊). Workflows (drop-PNG, in repo):
`comfyui/realtime_dialogue_onequeue.png` (Queue = full turn → PreviewAudio +
SaveAudio + SaveText), `realtime_dialogue_audio.png` (replay of
input/dialogue_latest.wav), `realtime_dialogue_avatar.png` (Vidu S3 chain,
audio-driven, duration floored to 0.5 s steps <= audio length).
Pack update = `cp -r <repo>/comfyui-realtime-dialogue ComfyUI/custom_nodes/` +
page refresh (web only) or one ComfyUI restart (python). Never restart :8188
without asking — user-managed.

## Verified numbers (2026-12-13 probes)

- Qwen4 3080: TTFT 0.18 s, 147 tok/s. TTS 9950X3D CPU: 5.3x realtime (1w),
  10.3x @4w; first-frame TTA 178 ms; hub drain p50 55 ms @100 ms cadence.
- Scene turn (3 beats): beats at 0/4640/8320 ms, measured audio 4.4/3.44/3.12 s,
  cues held-to-first-frame 264/1515/2133 ms, whole 11.4 s audio streamed ~6.2 s.
- ComfyUI one-queue pass with scene sender: success in 4.0 s (coherent 3-beat
  transcript, timed events file written).
- SSE stream proof: 1 text + 81x80 ms pcm + turn_end decoded to valid 6.48 s wav.
