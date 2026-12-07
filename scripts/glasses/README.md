# scripts/glasses/ — SSG-4100GB Bluetooth shutter glasses bridge

Runtime home of the daemon: `~/Apps/deepseek-workspace/work/bt-glasses/MiSTer-3D-Shutter-Glasses-main/emitter/`
(NOT a git tree — that copy IS the live file; this vault copy is the durable backup, archived 2026-12-07).
Start/restart recipe: `voice2comfy/scripts/glasses-up.sh` (docker `bt3test`, --net=host --cap-add=NET_RAW,
python:3.12-alpine; GUI http://127.0.0.1:8321/, UDP contract on 127.0.0.1:8399).

`bt3d_testd.py` = the 3D-display daemon for SSG-4100GB shutters over hci0: answers glasses inquiries/pages
(CoD 0x00043C + Broadcom EIR), runs the connectionless sync train + beacon, and takes live stereo timing
from the voice2comfy phone renderer via UDP: `hello{period_us}` / `switch{eye:"L|R",epoch}` / `bye`.
Beacon re-anchors lens windows to the newest L switch every 80 ms (that is what lets a slightly-off
period, e.g. P=32700 vs a 33.3 ms screen, stay phase-locked).

**Hard-won fixes baked into the archived copy:**
- 2026-12-07: BT-clock extrapolation must be int-cast BEFORE the 28-bit mask —
  `int((clk_ref + float*3200) & 0xFFFF...)` raised `TypeError: float & int` and silently killed the
  beacon thread the moment a phone stereo session started (symptom: glasses pair but show no 3D).
- stale-switch guard: if the newest L epoch is older than 2 s, fall back to the free-running grid
  (paused video no longer drifts the windows).
