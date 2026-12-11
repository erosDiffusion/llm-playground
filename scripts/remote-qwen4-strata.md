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
