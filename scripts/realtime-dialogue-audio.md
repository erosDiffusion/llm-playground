# Real-time dual-machine dialogue chain (Qwen4 3080 -> TTS 5090)

Provenance: authored 2026-12-13 on this box (RTX 5090) + remote 3080 box.
Canonical source: `/home/oem/Apps/deepseek-workspace/realtime-dialogue-audio/`
(own git repo, commits `41b6238`+`0d296b9`+`0fb600a`+`f87c44b`+`721299e`+`aef008a`+`9c4f8d5`+`cfb0370`+`0c8145f`+`c50dad3`+`924aab5`+`f2ef5cf`; parent workspace repo ignores the dir).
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
        GET /            -> player GUI (live log + waveform + audio + REPLAY library:
                            per-scene clips out/scenes/<turn>_<n>.wav written at
                            scene_end; GET /library lists turns+beats,
                            GET /wav/<turn>[/<n>] serves audio, path-sanitized)
        POST /talk {prompt,scenes,voice} -> ssh-spawns sender (turn trigger, CORS ok)
        GET /voices -> 27 predefined voice names + language map (see below)
        POST /stop {turn_id}      -> user stop: close turn now, partial published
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
no sockets by design: paints SSE transcript in node body) + "🎙 RT Dialogue"
DOM drawer (this ComfyUI build has NO registerBottomPanel/sidebar-tab API;
the extension mounts its own fixed bottom-right tab; log + waveform + 🔊).
Frontend widget contract (learned 2026-12-13, headless-Chrome console capture
is the way to see ComfyUI frontend errors): custom widgets need `draw` or the
Vue GraphView renderer throws; geometry differs per renderer — legacy canvas:
`draw(ctx)` + `w.last_pos/last_size`; Vue GraphView (WidgetLegacy row):
`draw(ctx, node, width, y, height)` row-local coords; redraw via
`w.triggerDraw?.() + app.canvas.setDirty(true)`; mouse handler `(e, [x,y], node)`
works on both. ROW SIZING (corrected 2026-12-13, CDP both-mode proof): Vue
GraphView measures rows via litegraph measureWidget -> `w.computeSize(wid)`
makes a FIXED row; `w.computedHeight` is IGNORED by Vue (renderer overwrites it;
only getWidgetBounding reads it — the earlier note here was wrong). The LEGACY
canvas ALWAYS calls draw with fixed height NODE_WIDGET_HEIGHT=20 — custom tall
rows must span themselves: start at the y arg, extend to the NEXT widget's `.y`
(legacy stacks widgets evenly over node height). `region()` in stream.js picks
the renderer by ctx.canvas class (Vue row canvas has 'w-full', graph canvas has
'inset-0 size-full'). mouse hit-test: Vue = e.offsetX/Y row-local CSS px
(rescale by drawW/canvas.clientWidth), legacy = core [x,y] node-local pair —
accept both. The RT Dialogue Stream node body IS the full live player (status
dot, play-audio toggle, grouped colored log with playing-line highlight,
waveform strip) in BOTH modes; replay library stays in the :8321 GUI/drawer,
not in the node. Acceptance harness: headless Chrome :9333 + websocket-client,
flip `Comfy.VueNodes.Enabled` via `app.ui.settings.setSettingValue` (NOT
setSettingValueById), load graph, curl /talk, screenshot. Workflows (drop-PNG, in repo):
`comfyui/realtime_dialogue_onequeue.png` (Queue = full turn → PreviewAudio +
SaveAudio + SaveText), `realtime_dialogue_audio.png` (replay of
input/dialogue_latest.wav), `realtime_dialogue_avatar.png` (Vidu S3 chain,
audio-driven, duration floored to 0.5 s steps <= audio length),
`realtime_dialogue_h3.png|.workflow.json|.api.json` (ONE shot video: RTDialogueTurn
-> node RTDialogueH3Prompt (reads events_<tid>.jsonl + scenes clips; emits
H3-schema prompt with cues as timed <d>[lang] shots, up to 3 scene audios as
independent AUDIO refs -> MiniMaxH3ReferenceToVideo ref_audios.ref_audio_0..2
referenced as <Audio 1..3>, total duration+pad -> ComfyMath length math) +
LoadImage = single starting frame <Picture 1>; built on a COPY of voice2comfy's
workflow_api.json, voice2comfy untouched; H3 standalone ref-audio slots = 8 via
LOCAL PATCH in comfy_extras/nodes_minimax_h3.py (autogrow max 3->8, comment
"local patch" -- RE-APPLY after ComfyUI updates; execute() never capped).
PROVEN end-to-end at 0.5 MP (544x960, 20.75 s h264+aac, ~3 min incl. model load
with Strata floored): turn node inputs scenes 1..8 + feedback -> sender
--feedback = Qwen4 writes ONE beat per request, the 5090 node pushes each
scene_end measurement (audio_s/start_ms) to the 3080 hub (POST /result, GET
/result/<tid>/<scene>) and the sender feeds MEASURED back to Qwen4 before the
next beat -> pacing to real TTS lengths proven; wire node has template widget
({SUBJECT} {EXTRA} {DURATION} {RETENTION} {SHOTS} {SOUNDSCAPE}, SHOTS required)
+ extra_instructions + 8 AUDIO outputs (duration_s = output index 9). Traps:
API-format /prompt does NOT fill optional inputs with widget defaults (node
run() needs python defaults); an unhandled exception in the TTS worker thread
stalls the queue silently (guard result push; per-item try/except added).
REWRITE mode (repo f2ef5cf, PROVEN at 0.5 MP: 5 beats -> 544x960 18.6 s):
wire-node rewrite_instructions non-empty -> the node calls Qwen4 (3080 :8080)
to rewrite beat sheet + user instructions into the full H3 6-section prompt
(look/setting from instructions land in subject_definitions; every beat keeps
exact speech in <d>[lang] "...""</d> at its timestamp + <Audio j> binding);
template field unused then, failure falls back to template path. Turn node
director_template widget = the FULL instruction Qwen4 gets for writing beats
({scenes}/{topic} placeholders; flows /talk -> ssh -> sender --template; a
widget default byte-equal to the built-in keeps feedback mode on its per-beat
prompt). Outputs: SaveVideo prefix _v2c/rtda_turn -> ComfyUI output/_v2c/
(the voice2comfy app's folder) + SaveText _v2c/rtda_prompt sidecar so the
generated H3 prompt is inspectable. More traps: http.client SSE must
SUBSCRIBE before triggering the stream (events broadcast pre-subscribe are
lost) and after ONE socket timeout the response makefile is permanently dead
('cannot read from timed out object') -> break to .done-marker polling, never
keep reading; str.replace-based code patching must ASSERT anchors (silent
miss = sender referenced a.template without argparse arg, died in ssh with
stderr DEVNULL, masqueraded as a network timeout for two runs).
Pack update = `cp -r <repo>/comfyui-realtime-dialogue ComfyUI/custom_nodes/` +
page refresh (web only) or one ComfyUI restart (python). Never restart :8188
without asking — user-managed. Restart gotcha (2026-12-13): pgrep pattern
`main.py --listen` also matches the OLD restart bash wrapper -> SIGINT went to
the wrapper, port stayed bound; match `venv/bin/python main\.py` or use the
known python PID, and verify the port is FREE before relaunching.

Player semantics (graph anchor for the live stream — ComfyUI cannot stream
through the graph): queueing RTDialogueTurn HOLDS execution until the SSE
stream is over AND the turn's audio has played out (`hold_until_played`, default
on; beats + measured durations print to the ComfyUI console, the node's
fire-widget paints the live tail; measured 13.0 s total for an 11.44 s turn).
User stop = ComfyUI Cancel/Interrupt -> node POSTs `/stop {turn_id}`: TTS node
closes the turn immediately (partial wav published), drops late events, clients
get an early `turn_end`. Outputs OPTIONAL — the node alone in a graph is a pure
live show (panel + Stream node read SSE, never the graph). Verified 2026-12-13:
natural hold run success 13.0 s; interrupt run cancelled with no outputs and
partial track published.

## Voice & prosody (verified 2026-12-13, turn tvoice1)
Pocket TTS voices = per-turn `voice` param (node `turn_voice` map, lazy
`model.get_state_for_audio_prompt(name)` cached; ~9 s first load incl HF auth
download, instant after). 27 predefined names
(`pocket_tts.utils.utils._ORIGINS_OF_PREDEFINED_VOICES`; language defaults in
`pocket_tts.default_parameters.DEFAULT_VOICE_FOR_LANGUAGE`: it→giovanni,
es→lola, de→juergen, pt→rafael, fr→estelle, nl→daan, else alba). ANY wav/mp3
path or http/hf URL = zero-shot clone of speaker AND style/prosody
(`get_state_for_audio_prompt` also takes .safetensors states; fixed cloned
voice: `python -m pocket_tts export-voice ref.wav state.safetensors`).
No speed/SSML knobs (temp/EOS constants in default_parameters): **pacing and
inflection = punctuation followed literally** (comma=brief pause, .../—=dramatic
pause, ?=rising, !=energy; short clauses faster); language = text-driven, pick
matching native voice for accent. Sender DEFAULT_PROMPT teaches Qwen4 these.
GATING (probe 2026-12-13): cloning needs the FULL kyutai/pocket-tts weights
which are GATED (403 for the box token, account "Iwannapose", until terms
accepted on the model page); the lib then auto-falls back to a
weights_path_without_voice_cloning variant (predefined voices work, clone
requests raise VOICE_CLONING_UNSUPPORTED -> node warns + uses default).
Accept terms once -> first clone use downloads full weights automatically.
Bare voice filenames resolve in ComfyUI input/ (drop a clone wav there).

## Verified numbers (2026-12-13 probes)

- Qwen4 3080: TTFT 0.18 s, 147 tok/s. TTS 9950X3D CPU: 5.3x realtime (1w),
  10.3x @4w; first-frame TTA 178 ms; hub drain p50 55 ms @100 ms cadence.
- Scene turn (3 beats): beats at 0/4640/8320 ms, measured audio 4.4/3.44/3.12 s,
  cues held-to-first-frame 264/1515/2133 ms, whole 11.4 s audio streamed ~6.2 s.
- ComfyUI one-queue pass with scene sender: success in 4.0 s (coherent 3-beat
  transcript, timed events file written).
- SSE stream proof: 1 text + 81x80 ms pcm + turn_end decoded to valid 6.48 s wav.
