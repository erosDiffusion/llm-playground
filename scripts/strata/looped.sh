#!/usr/bin/env bash
# Looped-Qwen3.8-Flash-Next — recurrent-depth overlay (alesha-pro, 2026-12-01).
# A 268 MB FP32 adapter (70.2M params, 0.056% of base) on the FROZEN base pack:
# layers 16..31 run T=1/2/3 recurrent passes at runtime. Needs the Strata fork
# branch feat/looped-qwen4exp (--loop-adapter). Claims: +0.96 pp total / -34.2%
# tokens at 64k; 24k budget eval +20 pp (LiveCodeBench 57.5->77.5 T=2).
# Your IQ3_S GSQ-RCO pack is exactly what the card pairs it with — no new weights.
#
# Modes:
#   get    download the 268 MB adapter to ~/Apps/Strata-data/looped/
#   build  clone+build the Strata fork into ~/Apps/Strata-looped (~15-25 min;
#          does NOT touch ~/Apps/Strata or the running engine)
#   test   flex production to the floor, one-shot T=1 vs T=2 on the SAME pack,
#          print both answers + timing, reclaim. Chat stays alive but slow.
#   stop   kill any stray fork binary + reclaim VRAM
set -uo pipefail

LOOPED_REPO=$HOME/Apps/Strata-looped
ADAPTER_DIR=$HOME/Apps/Strata-data/looped
BRANCH=feat/looped-qwen4exp
URL=https://github.com/alesha-pro/Strata.git
STRATA=$HOME/Apps/Strata

live_cfg() {
  local c
  c=$(pgrep -af "serve/server\.py" | grep -o -- "--config [^ ]*" | head -1 | cut -d' ' -f2)
  echo "${c:-$STRATA/strata-iq3_s-1slot.json}"
}

# pull pack/native/ple/profile paths out of the live config (same weights, no re-download)
cfg_arg() { python3 - "$1" "$2" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]));a=d.get("args",[])
try: print(a[a.index(sys.argv[2])+1])
except ValueError: print("")
PY
}

flex() {
  local body="{\"reserve_mib\": $1}" r
  for i in 1 2 3; do
    r=$(curl -s -m 330 -X POST 127.0.0.1:8080/v1/vram -H 'Content-Type: application/json' -d "$body")
    if echo "$r" | grep -q "ModelBusy"; then sleep 20; continue; fi
    echo "  flex: $(echo "$r" | grep -o '"vram_free_mib":[0-9]*')"; return 0
  done
  echo "  flex FAILED"; return 1
}

case "${1:-help}" in
get)
  mkdir -p "$ADAPTER_DIR"
  hf download alesha-pro/Looped-Qwen3.8-Flash-Next ckpt_final.safetensors ckpt_final.json --local-dir "$ADAPTER_DIR"
  ls -la "$ADAPTER_DIR"
  ;;
build)
  command -v ninja >/dev/null || sudo -n true 2>/dev/null || echo "note: cmake --build uses make if ninja missing"
  [ -d "$LOOPED_REPO/.git" ] || git clone -b "$BRANCH" "$URL" "$LOOPED_REPO"
  cd "$LOOPED_REPO" && git fetch && git checkout "$BRANCH" && git pull --ff-only
  cd engine
  # stock cmake fails "No CMAKE_CUDA_COMPILER could be found" unless nvcc is on PATH
  export CUDACXX="${CUDACXX:-$(ls /usr/local/cuda*/bin/nvcc 2>/dev/null | sort -V | tail -1)}"
  PATH="$(dirname "$CUDACXX"):$PATH"; echo "nvcc: $CUDACXX"
  cmake -B build -G "${GEN:-Ninja}" -DCMAKE_BUILD_TYPE=Release -DSTRATA_ENABLE_CUDA=ON -DSTRATA_BUILD_TESTS=OFF || {
    echo "Ninja unavailable? retry with GEN=make"; exit 1; }
  nice -n 10 cmake --build build --target strata -j "${JOBS:-4}"
  echo "fork built: $LOOPED_REPO/engine/build/strata"
  ;;
test)
  [ -f "$ADAPTER_DIR/ckpt_final.safetensors" ] || "$0" get
  [ -x "$LOOPED_REPO/engine/build/strata" ] || { echo "fork not built — run '$0 build' first (15-25 min)"; exit 1; }
  CFG=$(live_cfg)
  PACK=$(cfg_arg "$CFG" --pack); NATIVE=$(cfg_arg "$CFG" --native); PLE=$(cfg_arg "$CFG" --ple-gguf)
  PROFILE="$LOOPED_REPO/data/expert-profile.bin"
  [ -f "$PROFILE" ] || PROFILE="$STRATA/data/expert-profile.bin"
  PROMPT=$(mktemp /tmp/looped-prompt.XXXX.txt)
  cat > "$PROMPT" <<'EOF'
Write a Python function best_interval(intervals) that returns the maximum number of mutually overlapping intervals at any point, then verify it on three examples. Reason step by step, then give the final code.
EOF
  run() { # $1 = passes
    echo "=== loop-passes $1 ==="
    local t0=$(date +%s)
    nice -n 10 "$LOOPED_REPO/engine/build/strata" \
      --pack "$PACK" --native "$NATIVE" --ple-gguf "$PLE" \
      --expert-profile "$PROFILE" --expert-cache auto --prefill auto \
      --max-context 32768 --kv int8 --vram-reserve-mib 1024 \
      --loop-adapter "$ADAPTER_DIR/ckpt_final.safetensors" --loop-passes "$1" \
      --tokens-file "$PROMPT" --max-new 1024 2>&1 | tail -40
    echo "  (wall: $(( $(date +%s) - t0 )) s)"
  }
  cleanup() { pkill -f "Strata-looped/engine/build/strata" 2>/dev/null; flex null; }
  trap cleanup EXIT
  echo "[1/4] flex production to the floor (chat keeps running, slower)…"
  flex 22016
  echo "[2/4] stock behavior via the fork binary (T=1, exact stock token-for-token)…"
  run 1
  echo "[3/4] looped T=2 (64 effective layers, +~30% compute, -~34% tokens claimed)…"
  run 2
  echo "[4/4] stopping, reclaiming VRAM…"
  ;;
stop)
  pkill -f "Strata-looped/engine/build/strata" 2>/dev/null
  curl -s -m 330 -X POST 127.0.0.1:8080/v1/vram -H 'Content-Type: application/json' -d '{"reserve_mib": null}' | grep -o '"vram_free_mib":[0-9]*'
  echo "stopped"
  ;;
*)
  echo "usage: strata-looped.sh {get|build|test|stop}"; exit 2
  ;;
esac
