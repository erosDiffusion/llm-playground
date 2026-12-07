# scripts/strata/ — Strata brain box kit (local, untracked-in-repo artifacts)

The Strata checkout (`~/Apps/Strata`, upstream `github.com/Niko1221/Strata`) serves the agent brain on :8080
(config `strata-iq3_s.json`, launcher `START-262k.sh`). Upstream updates are applied by tag checkout — these files
are **untracked there**, so they survive checkouts but exist nowhere else. This is their durable copy
(user directive 2026-10-23: protocol + kit in the vault). Upgrade runbook lives in
[`../dsh-strata-upgrade-protocol.md`](../dsh-strata-upgrade-protocol.md) §B; flex API in
[`../strata-vram-flex.md`](../strata-vram-flex.md).

| file | what it does | archived from | date |
| --- | --- | --- | --- |
| `START-262k.sh` | the live launcher: `.venv/bin/python serve/server.py --engine strata --config strata-iq3_s.json --port 8080 --open`, refuses to start if :8080 is taken (262144 ctx, no rope scaling; siblings: `-conv`, `-network`, `-393k` variants live-only) | `~/Apps/Strata/START-262k.sh` (untracked) | 2026-10-23 |
| `warm-build.py` | byte-identical copy of `warm-build-2026-10-13.py` — warms `build/` + `build-vision/` with setup.py's EXACT `build_engine` defs WITHOUT touching `engine/` (locked by the running server), so the swap stop→copy is seconds. Imports setup.py as a module (`main` is `__main__`-guarded), reads `engine/BUILD.json` for archs. Verified working unchanged on v0.2.2 | `~/Apps/Strata/warm-build-2026-10-13.py` (untracked) | 2026-10-23 |
| `swap-strata.sh` | **generalized** engine swap (was the dated `swap-2026-10-21.sh`): SIGINT `serve/server.py` → wait for :8080 free → `sh setup.sh --update` (no-op build + engine copy + stamp; old binaries → `engine/.previous`) → `START_SCRIPT` detached → poll `/health` → log. RUN DETACHED; drops the brain ~90 s–3 min, needs user OK. Env: `START_SCRIPT`, `PORT`, `STRATA_HOME`. Live copy: `~/.dsh/bin/swap-strata.sh` | generalized 2026-10-23 from the applied 2026-10-21 swap (log: brain down 26 s, /health green, 182 tok/s) | 2026-10-23 |
| `strata-upgrade-check.sh` | read-only preflight: lists remote tags + fetches only the target tag ref (`git fetch --tags` breaks after the 2026-10 history rewrite — "would clobber existing tag"), extracts the LIVE engine's launch flags from `/proc/<pid>/cmdline` (fallback: config `args`), greps each in the new tag's source, verifies `serve/server.py` + `setup.py` + `setup.sh` + config keys. No risk to the running brain; self-tested 2026-10-23 (16 live flags vs v0.2.2 and v0.1.39: 0 missing). Live copy: `~/.dsh/bin/strata-upgrade-check.sh` | authored 2026-10-23 (automates the manual 14-flag check of 2026-10-21) | 2026-10-23 |
| `bench-strata.py` | deterministic before/after performance probe: 3 greedy 256-token /v1/chat/completions vs :8080 with per-run nonces, medians of `timings.predicted_per_second` / `prompt_per_second` (llama.cpp names, same fields Strata Control's benchmark reads), JSON out + slots/BUILD.json context. Pure HTTP, safe while the brain is live. Live copy: `~/.dsh/bin/bench-strata.py`, results in `bench-results/` | authored 2026-10-31 (user order: benchmark before/after every Strata upgrade) | 2026-10-31 |
| `UPDATE-2026-10-13.md`, `UPDATE-2026-10-21.md`, `UPDATE-2026-10-27.md` | dated handoff sheets from the three applied upgrades (state, compatibility checks, apply/rollback, gotchas) — kept verbatim as the archaeology trail | `~/Apps/Strata/UPDATE-*.md` (untracked) | 2026-10-27 |
| `ablit.sh` | **refusal-direction abliteration kit**: manages `Goghor/Strata-Qwen3.8-Flash-Next-Abliteration` (483 KB control-vector GGUF, arXiv 2406.11717 projection). Modes `install/uninstall/status/test/stop`: install = download + add `--control-vector-scaled FILE:1.0 --cvec-mode project --cvec-dir per-layer` to the LIVE config (backup; user restarts the engine, script prints the command); `test` = zero-touch A/B — flexes :8080 to the floor, serves a second engine on :8081 WITH the vector, one probe prompt to each, prints both answers, reclaims. v0.2.13.1 already speaks all cvec flags natively (incl. per-request `cvec=0|1` in serve mode / sampling key `experimental_speed_projection:false`). Vector works on any Flash-Next quant/finetune with 2560-wide residual | authored 2026-12-07 from the HF card + live `strata --help` probe (session c586c2f5) | 2026-12-07 |
| `looped.sh` | **Looped-Qwen3.8-Flash-Next kit** (alesha-pro, 2026-12-01): 268 MB FP32 recurrent-depth overlay (70.2M params, frozen base) — layers 16..31 run T=1/2/3 passes at runtime; claims +0.96 pp total/−34.2% tokens @64k, +20 pp LiveCodeBench @24k budget. Modes `get/build/test/stop`: builds the required fork `alesha-pro/Strata` branch `feat/looped-qwen4exp` into `~/Apps/Strata-looped` (production engine untouched), one-shot T=1-vs-T=2 on the SAME IQ3_S pack + flex/reclaim. Stock IQ3_S pack pairs as-is | authored 2026-12-07 from the HF card + GitHub branch probe (session c586c2f5) | 2026-12-07 |

**Applied 2026-11-14:** v0.2.8 → **v0.2.13.1**, engine 0.1.54 → **0.1.59.1** (0.1.59 engines + the Control-only
.arcfix stamp). Preflight clean (18 flags 0 missing, 0 config keys); untracked kit survived checkout; warm-build
CUDA ON arch 120, ggml now vendored (`third_party/llama.cpp` — no llama.cpp download during builds since 0.2.13).
Bench: decode 182.6 → **192.6 tok/s**, prefill 380 → **434** (`bench-results/2026-11-14-*`).
Rollback ARMED MANUALLY again (local-compile swap archives nothing): `engine/.previous` = 0.1.54 rebuilt from
tag v0.2.8 (strata + libstrata_kq.so + hand-written BUILD.json stamp, checked with `engine_version_of`).
**INCIDENT — boot races the dying engine's RAM:** the first swap boot silently took the *resident low-RAM mode*
(experts served via page cache, GPU cache only 4,214 experts/8 GiB instead of 9,612/18.24, `POST /v1/vram`
answers 400 "not with the resident low-RAM mode", decode ~90 tok/s): the crashed attempt-1 engine zombie was
still releasing ~55 GB pinned RAM while engine #2 sized its arena (0.1.55+ waits 120 s zombies + 20 s arena RAM —
still lost). FIX: one more restart with quiet RAM → full mode back (flex probe 9,489/9,612 slots, free 1,986 MiB).
NEW CHECK after every swap: grep `START-262k.log` boot line `filling the GPU's expert cache (N experts` —
N ≈ 9.6k full, ~4.2k = degraded (flex dead, re-start). See also `docs/DETAILS.md` #4051/#5327 in the new tag.

**Applied 2026-10-31:** v0.2.7 → **v0.2.8**, engine 0.1.52 → **0.1.54**.
Preflight clean (18 flags 0 missing, 0 config keys missing); warm-build unchanged (CUDA ON confirmed, ggml
commit = tag tip); detached swap: stop→`setup.sh --update`→launcher OK, engine back ~45 s. Bench (new protocol
step): decode median 200.5 → 199.9 tok/s (best run 201.7 → 217.1), prefill ~391 → ~377 — flat, no regression.
Engine 0.1.54 carries the #4474 expert-cache accounting fix: the auto cache now leaves ~256 MiB for the CUDA
allocations that land after sizing — full cache 9,574 slots ≈ 18.6 GB (with the live `--slots 2` config it was
9,657 pre-upgrade, so the fix re-priced only ~83 slots ≈ 160 MiB; 10,816 is the flag-free number). The reserve
is now honest — flex probe at `reserve_mib:null` reports 2,474 MiB free (≥ 2,048 requested; pre-upgrade the same
config left nvidia-smi at 1,481 MiB free, i.e. ~570 MiB under reserve, engine 0.1.52 + #4474 absence).
Flex down/up round-trip verified (515 slots,
19,369 MiB free at reserve 22016). Lesson in runbook §B.5: do NOT chain post-swap steps onto the detached swap —
the setsid chain was reaped mid-poll with the session's tool scope; post-checks run from the resumed chat.
Opt-in perf knobs of 0.2.8 TESTED on this box, NOT adopted: STRATA_PIPED_MTP inert (pipelined groups need a layer split, /metrics batch_groups stays 1), STRATA_QSA_SLOTS partially inert (fused slots-attention launcher declines on the default CUDA build - qsa_slots_parity exits 77, engine keeps per-row calls; bitwise PASS only with STRATA_ATTN_LANECELL=1), STRATA_WINDOW_MAX_T=16 unreachable (batch-mtp window = 2 rows/slot, 2 slots = 4 rows), STRATA_KVA = approximate by design (rejected on result-quality grounds). No measurable gain, no extra swaps spent. Method note: greedy-output hashing is NOT a stable identity check on this engine - use the kernel parity tests (STRATA_BUILD_TESTS=ON, scratch build dir).

Rollback ARMED MANUALLY: `engine/.previous` holds 0.1.52 (strata+libstrata_kq.so+stamp) - the local-compile swap archived NOTHING (gotcha, runbook step B.8: only unpacked-package installs create .previous; the 2026-10-27 "armed" note was false too; armed same day by rebuilding from v0.2.7).

**Applied 2026-10-27 (first full run through this protocol):** v0.2.2 → **v0.2.7**, engine 0.1.47 → **0.1.52**.
Preflight 18 flags 0 missing; `warm-build.py` worked UNCHANGED on 0.2.7 too (275 targets, 3m27s, brain never
stopped); detached swap: `swap OK` logged, `/health` green, flex + vision + tool-calling all verified after
restarting the chat. Note: a parallel session's 2026-10-23 config change (`--slots 2 --batch-mtp`) is now in the
live launch line — it shrinks the full expert cache 10,816→9,657 slots, and decode measured 147 tok/s under it
vs 182 pre-`--slots` on 0.1.47 (not directly comparable — re-measure with the flags off before blaming the
engine). Rollback still armed: `engine/.previous` holds 0.1.47.

Not archived (deliberately): the tarball `~/backups/strata-update-2026-10-21/` holds a pre-upgrade snapshot of ALL
untracked Strata files (incl. `-conv`/`-393k`/`-network` launchers and the never-installed `/v1/embeddings`
experiment patch `0001-serve-EMBD-*.patch`, which CONFLICTS with 0.2.x — rework by hand if ever wanted).
`ROLLBACK-2026-10-13.sh` is superseded (goes back to the pre-history-rewrite state; history was rewritten upstream
2026-10-06/10-13 — the cleanup recipe lives in upstream `update.sh` + decision log 2026-10-13).

Standing cautions:
- Never stop/restart the brain ad-hoc (user-managed process); the swap script with explicit user OK is the ONLY
  sanctioned stop path. Flexing (`/v1/vram`) never touches the process.
- Packs, models, `strata-iq3_s.json` are never touched by tag checkouts — never re-download on upgrade.
- Rollback always: `python3 setup.py --rollback-engine` (engine ⇄ `engine/.previous`) + `git checkout <old-tag>` +
  launcher (`START-262k.sh` refuses if :8080 still busy — stop the old one first).
