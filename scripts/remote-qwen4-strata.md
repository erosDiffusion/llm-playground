# Qwen4-35B-A3B on the remote 3080 box (Strata GGUF route)

Installed and proven 2026-12-11. Remote box = `oem@192.168.1.34` (RTX 3080 10GB, 31GiB RAM,
i9-11900K AVX-512, NVMe). This is the **only known harness that runs this model fast on a
≤10GB NVIDIA card**: bare llama.cpp offload reaches only ~15 tok/s on a 3080 (r/LocalLLaMA
2026-12-10); Strata q4-lite CUDA kernels report 70–87 tok/s on an RTX 3060 8GB and
92–135 tok/s on an RTX 5060 8GB community builds. NInfer/Basalt need sm_120/121 → excluded
on Ampere.

## What runs

- Engine: **Strata q4-lite 0.1.77** (prebuilt linux-x86_64-cuda13, no compile), repo tag
  `v0.2.29`, `~/Apps/Strata-q4/strata-repo` (+ `.venv`).
- Model: **`ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-GGUF`** (GSQ 3.25 bpw; draft layer
  blk.40 lives inside the GGUF — no separate MTP needed). Setup fetched its own second shard
  (the PLE/ngram table, named `...UD-Q6_K_XL-00002-of-00002.gguf`, 21.76 GB, Q8_0 table).
- Prepared files: `trunk40-GSQ-RCO-IQ3_XXS.gguf` (15.05 GB) + packs + tokenizer under
  `~/Apps/Strata-q4-data/models/qwen4-35b-a3b/` (setup-managed; `--models-dir` was passed to
  setup; run config lives in the repo `terminal/` dir).
- Run config: `~/Apps/Strata-q4/strata-repo/terminal/strata-qwen4-35b-a3b-gsq-rco-iq3_xxs.json`
  — edited after setup: `"host": "0.0.0.0"`, `"api_key": "1234"`.
- `--ple q4` flag: IGNORED for GSQ builds (their second file is the table).
  `Qwen4-35B-A3B-PLE-Q4.gguf` (11.5 GB) was downloaded anyway → unused on this route, kept
  for a possible future Unsloth-quant build.

## Service (reliable path)

`systemctl --user` unit **`strata-q4.service`** (enabled, Linger=yes → starts at boot):

```
ExecStart=.../.venv/bin/python .../terminal/serve/server.py --engine strata \
  --config .../terminal/strata-qwen4-35b-a3b-gsq-rco-iq3_xxs.json --port 8080
```

**Gotcha (found 2026-12-11):** serve/server.py's `--port` default is **8095** and the CLI
wins over the config's `"port": 8080` — the `--port 8080` flag is REQUIRED in ExecStart.
Engine log: `terminal/strata-qwen4-35b-a3b-gsq-rco-iq3_xxs.log`; supervisor output in
`journalctl --user -u strata-q4.service`. Cold start (load weights + warm windows) ≈ 75–90 s.

Start/stop: `systemctl --user start|stop|restart strata-q4`. Model-level swap without
killing the service: `POST :8080/unload` (frees VRAM+RAM) and `POST :8080/load` (see
round-trip numbers below).

## Measured (probe 2026-12-11, remote + LAN)

| Metric | Value |
|---|---|
| Decode (warm, MTP spec on) | **183 tok/s** remote / 174 tok/s over LAN |
| Prefill | **3525 tok/s** on 7k prompt (short prompts are overhead-bound ~200) |
| Draft acceptance | 258/364 (MTP window ≤3, spec 12) |
| VRAM after full load | ~9.2 GB used, **1061 MiB free** (`--vram-reserve-mib 896`) |
| Expert cache | 3750/10240 slots resident (4.2 GB VRAM), arena 11.5 GB RAM |
| RAM after load | ~21 GiB used (experts 11.3 GiB + KV + arena) |
| Tool calls | ✅ OpenAI `tools` → proper `tool_calls` |
| Vision | ✅ mmproj-BF16 loaded, `red.png` → "red" |
| Context | 131072 (int8 KV, kv-resident 16384) |

## DSH provider (this box)

Profile patch `~/.dsh/profiles/web-lite/cordis.patch.yml` → provider `remote-strata`,
`http://192.168.1.34:8080/v1`, model `qwen4-35b-a3b-gsq-rco-iq3_xxs`, ctx 131072,
apiKeyEnv `STRATA_API_KEY` (=1234, already in `.credentials.yaml`). **Needs a web-GUI
restart** (profile's own patch is read at boot). Then any agent can run
`provider: remote-strata` as a full-context (~45k+) offload subagent — the inkling/studio
8192 cap no longer applies to this route.

## RAM/VRAM discipline (32 GiB box — hard rule)

qwen4-Strata (~21 GiB) and an unsloth-studio llama load (Qwen3.8 13–17 GiB / inkling ~15 GiB)
**cannot be resident together**. Rule: before loading any studio LLM, `POST :8080/unload`;
bring qwen4 back with `POST :8080/load`. ComfyUI image work coexists with qwen4 loaded
(the 896 MiB reserve covers its torch context; big SD/Flux pipelines → prefer unloading
qwen4 first if the flow needs >2 GB VRAM at once). Studio must NOT autoload Qwen3.8 at
boot (it did once; second boot stayed clean).

## Driver note (fixed 2026-12-11)

The box had NVML mismatch (kernel 595.91.07 vs userspace 595.112.07, "Failed to initialize
NVML") after a package update without reboot; CUDA itself still worked. **Reboot** (user OK;
sudo pw in `~/.dsh/remote-box/sudo.pass`, pipe to `sudo -S -p "" reboot`) → 595.112.07
loaded, everything healthy. If it recurs: compare `cat /proc/driver/nvidia/version` with
`dpkg -l | grep nvidia-driver`.

## Inkling-2-Mini (today's other download, for context)

Runs in unsloth studio (hub cache `models--unsloth--Inkling-2-Mini-GGUF` complete: 17.6 GB
UD-Q4_K_XL + mmproj-F16 639 MB + dspark draft). Studio: `--fit on --fit-target 2702` puts
ALL experts in RAM → decode only ~15 tok/s, ctx capped 8192. Usable as a utility subagent
via `remote-unsloth` provider (row added), but qwen4-via-Strata is the better offload agent.
(For contrast: inkling on the local 5090 = 70 tok/s.)

## Tuning levers (if re-tuning)

- Community-proven extras on 8GB cards: `--max-ctx 131072 --kv int8 --kv-resident 20480
  --spec 2 --suffix-draft 3 --adapt-async 1 --pool-workers 6 --vram-reserve-mib 384
  --conversation-cache-mib 512` + env `STRATA_KV_GROW=0`. On THIS box (10GB) setup's
  defaults already reach 183 tok/s; `--vram-reserve-mib` is the knob to widen the ComfyUI
  window (bigger = fewer expert slots = slower decode).
- `--parallel N` (slots) costs VRAM per slot; keep 1.
- Bigger quant (IQ3_S / UD-IQ4_XS) needs more RAM than this box has; IQ3_XXS is the right
  tier here. GSQ-RCO-IQ2_S is the fallback if RAM ever tightens.

## Stopping services does NOT speed it up (probes 2026-12-12 00:0x-00:1x)

| Config | Decode | Prefill | Expert cache |
|---|---|---|---|
| Full mode (autostart state) | 183.1 tok/s | 3525 tok/s | 3750 slots |
| Tiers 1–3 stopped (cruft + ComfyUI + studio via `remote-llm-mode.sh`) | 180.2 | 3415 | 3649 |
| Tiers 1–4 stopped (+ `sudo systemctl stop lightdm` = headless, kills noVNC) | 185.9 | 3568 | 3909 |

All within ±2 % noise: decode is RAM/PCIe-streaming-bound, not VRAM-cache-bound. Stopping
services is a **capacity** lever (frees ~3.5 GiB RAM for a studio-llama swap, or +190 MiB
VRAM headless), never a speed lever. Use `remote-llm-mode.sh` / `remote-full-mode.sh`
(same folder) to toggle tiers 1–3; tier 4 manually (VNC dies with Xorg).

## GPU tensor "unlock" (gpu-unlock) — ENABLED PERMANENTLY since 2026-12-12 (trial -> verified -> promoted)

- **The card is verifiably locked (half-rate tensor)**: torch BF16 8192³ matmul = **54–57
  TFLOPS** (stock driver), vs ~113 full-rate (NVIDIA GeForce segment-cap on
  FP16/BF16/TF32-with-FP32-accumulate). Device `10de:2206` (GA102) is in the project's
  *stable* recipes list.
- `gpu-unlock` v2.0.0 debs (`gpu-unlock-dkms` + firmware) ARE installed (DKMS built for the
  current kernel, initramfs hook present) but **inert**: GRUB line is still `quiet splash`
  — without `gpu_unlock.targets=0000:01:00.0` on the kernel cmdline the module does nothing
  at any boot. `lsmod` confirms not loaded; re-measured 54.4 TFLOPS after install.
- **To enable later (one change + reboot)**: add `gpu_unlock.targets=0000:01:00.0` to
  GRUB_CMDLINE_LINUX_DEFAULT in `/etc/default/grub`, `sudo update-grub`, reboot.
  **Undo**: delete the option (one boot) or `sudo apt purge gpu-unlock-dkms
  gpu-unlock-firmware`; register state resets on a full power-off anyway (nothing flashed).
- Impact if enabled: **+30–55 % image gen** (this box's real use: warm z-image 11.1 s →
  ~7 s), prefill a few %, **LLM decode unchanged** (bandwidth-bound, ~2 % tensor
  utilization). Bit-identical outputs. Risks are boot-time only (firmware procedure before
  nvidia binds; failure = card unbound at boot, recoverable by removing the GRUB line), DKMS
  rebuilds on kernel updates automatically, S3 sleep re-locks (module reapplies on resume).
  Not a voltage/clock change → "burning" is not a real failure mode; power limit stays
  hardware-enforced (this card min=max=320 W).
- z-image baselines for any future A/B (locked state, seed 777777, 1024², 8 steps): cold
  12.2 s (output sha256 starts `726d695b`), warm sampling 11.1 s. ComfyUI result caching
  replays identical graphs in ~0 s — always change the seed to measure.

- **Enabled state (trial+guard flow, 2026-12-12, probe same day)**: GRUB default now carries `gpu_unlock.targets=0000:01:00.0`;
  dmesg ends `gpu_unlock: unlocked`, SS0=0x88888888 held post-FLR, zero Xid. Measured on box (strata loaded, default clocks):
  BF16 8192^3 **113.2** / FP16 **108.6** TFLOPS (locked 54.4); strata prefill 3429, decode 210 tok/s (no regression);
  z-image 1024^2 8-step warm wall **7.4 s** (was 11.1 s), seed-777777 renders bit-identical (sha256 ba0d0b06...).
  THERMAL validation (45 s sustained BF16 torture, same day): peak GPU 70 C vs slowdown 95 / shutdown 98; power touches
  the fixed 320 W cap then SW-power-cap governs (318->225 W, clocks 1650->1260) - identical hardware governor as locked;
  memory speed untouched (VRAM temp N/A on this SKU). Monitor: ~/gpu-unlock-recovery/tempwatch.sh [sec].  Guard unit removed after promotion; kit in ~/gpu-unlock-recovery/ stays (off.sh = instant revert). Reload-order note:
  strata :8080/load FAILS while ComfyUI holds models ("session state allocation failed") -> POST :8188/free first, then /load.
- Recovery kit (placed 2026-12-12, INERT nothing enabled): `scripts/remote-gpu-unlock-recovery/` here + copy on the remote
  at `~/gpu-unlock-recovery/` (status.sh dry-run verified over SSH). Enable = ONE-BOOT trial (`trial.sh` grub-reboot entry;
  default GRUB stays vanilla so any boot failure self-heals) + bounded auto-revert health guard; `off.sh` = the one-command fix.
  CRITICAL: box is Wi-Fi-only (wlp7s0; wired enp6s0 NO CARRIER) -> wired-MAC WoL dead: use reboot, NEVER poweroff during a
  trial; sudo needs a password (optional NOPASSWD sudoers line in the kit README - add at enable time for unattended agent recovery).
  BIOS insurance items still unchecked (see kit README): Restore-on-AC=Power-On, Fast Boot off, primary display = iGPU.
- **DISPLAY COST of the unlock (found 2026-12-13, probe: journalctl -k + Xorg log)**: while unlocked, the 3080's
  display engine is OFF — kernel shows `nv_vbios_call: cannot call the VBIOS. INT10 vector not in ROM` then
  `[drm] Cannot find any crtc or sizes` on 0000:01:00.0. Consequence: Xorg's nvidia driver hangs in screen-probe
  (greeter never starts, monitor black, x11vnc can't attach :0, so noVNC :6080 has nothing on :5900). The VT layer can
  wedge too (fbcon rebinds nvidia->i915, `chvt` blocks). Compute is untouched (ComfyUI + strata ran normally).
  Headless X recipes (UseDisplayDevice None / Xvfb+Xdummy workarounds) were tried the same day: X still hangs on the
  dead display path -> keep-unlock-with-desktop on this card needs the monitor on the motherboard iGPU instead.
- **Standing rule**: unlock ON = headless render box only (no monitor, no X desktop, no VNC). Lost the desktop after
  enabling? Diagnose = `~/gpu-unlock-recovery/status.sh`; fix in one command = `sudo bash ~/gpu-unlock-recovery/off.sh`
  (drops the GRUB flag + reboots; monitor, autologin Cinnamon and VNC :0/5900/6080 all return — verified 2026-12-13,
  screenshot taken over x11vnc itself). Re-arm speed with `on.sh` when a headless setup is acceptable.
- **Same day, unlock + desktop side by side (user request)**: fallback chain installed on the box (user units `boxx11vnc`
  waits for :0 to accept connections and only then binds 5900; `boxxvnc` = TigerVNC Xvnc :1 2560x1440 on 5900 ONLY when
  :0 never comes up; `boxdesktop` = cinnamon2d inside Xvnc; RestartPreventExitStatus=101 keeps the unused chain quiet —
  self-selecting at every boot, no marker needed). Finding: an unlock boot does NOT always kill X — this reboot came up
  with GPU-accelerated lightdm Cinnamon on :0 in headless fallback (x11vnc as usual, user saw the desktop via VNC);
  the morning hang was the VT/fbcon wedge (non-deterministic), so the Xvnc chain is insurance, not the default.
  Physical monitor still dark while unlocked (display engine off) — desktop visible via VNC only; for the monitor, plug
  into the motherboard iGPU. Re-bench with unlock + desktop ON (probe 2026-12-13, ~4 GB free for Comfy after X + strata
  unloaded during the run): BF16 8192³ **112.2** / FP16 **108.5** TFLOPS (vs 54.4 locked, 113.2 headless-unlocked ref);
  z-image 1024² 8-step seed-777777 output **bit-identical** (sha256 `ba0d0b06…` = Dec-12 ref), cold 13.9 s, warm wall
  **7.8–7.9 s** (ref 7.4 s headless / 11.1 s locked); strata decode sanity ~260 tok/s burst (no regression, ref 183–210).
  Bench protocol reminder: identical graph = ComfyUI cache replay in ~0 s — re-seed when timing.

## qwen4 across THIS LAN's engines (why harness beats hardware)

| Engine (all = qwen4-35B-A3B) | Box | Decode | Prefill |
|---|---|---|---|
| llama.cpp UD-IQ4_XS (unsloth studio) | 5090 | 75–110 realistic (~300 easy, 78 cold) | 6.5k |
| Strata q4-lite 0.1.74 Ultra `.strata` (12-04) | 5090 | 195.7 median (228.3 after arena fix) | 1694 (4K 3440) |
| **Strata q4-lite 0.1.77 GGUF GSQ-RCO-IQ3_XXS (this doc)** | **3080** | **183–186** | 3525 |
| NInfer neroued DFlash2/Q8 (12-05) | 5090 | **~1200** (DFlash2 spec + full residency + prefix cache) | — |

Decode tok/s ≈ bytes-touched/token ÷ effective bandwidth × spec-decode amplification — the
harness term (quant weight, draft acceptance, residency) swings the result 16×; the GPU term
(bandwidth) ~2×. That is why the 3080 with 0.1.77 GGUF (spec-12 window, ~71 % acceptance)
keeps pace with the 5090's older 0.1.74 config, and why NInfer with DFlash2 shows what the
real 5090 ceiling looks like. (Local figures from decision-log probes 2026-12-04/05.)
