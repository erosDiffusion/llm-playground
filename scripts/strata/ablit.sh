#!/usr/bin/env bash
# Strata abliteration vector manager — Goghor/Strata-Qwen3.8-Flash-Next-Abliteration
# (483 KB refusal-direction control vector; arXiv 2406.11717 projection method).
# Your strata v0.2.13.1 already speaks cvec natively (--control-vector-scaled,
# --cvec-mode project, and a per-request cvec=0|1 switch in serve mode).
#
# Modes:
#   install    download vector + add the flags to the LIVE supervisor config
#              (backs it up first). You restart Strata yourself — the script
#              prints the exact command. NEVER run this without planning a restart.
#   uninstall  strip the flags from the live config (restart to take effect)
#   status     show whether the vector is installed / active in the config
#   test       zero-touch A/B: second engine on :8081 WITH the vector, production
#              untouched except the flex window; one probe prompt to each; diff.
#   stop       kill any leftover :8081 test supervisor + reclaim VRAM
#
# CAUTION (yours to weigh, once): with the vector ON the model follows requests
# the stock model declines. Per-request off: sampling key
# "experimental_speed_projection": false. Rollback: `uninstall` + restart.
set -uo pipefail

STRATA=$HOME/Apps/Strata
AB=$HOME/Apps/Strata-data/abliteration
VEC=$AB/orcarouter.gguf
TESTCFG=$STRATA/strata-iq3_s-ablit-test.json
TESTLOG=$STRATA/strata-ablit-test.log
BACKUPS=$STRATA/backups

live_cfg() {
  local c
  c=$(pgrep -af "serve/server\.py" | grep -o -- "--config [^ ]*" | head -1 | cut -d' ' -f2)
  echo "${c:-$STRATA/strata-iq3_s-1slot.json}"
}

flex() { # $1 = reserve_mib number or null
  local body="{\"reserve_mib\": $1}"
  for i in 1 2 3; do
    local r
    r=$(curl -s -m 330 -X POST 127.0.0.1:8080/v1/vram -H 'Content-Type: application/json' -d "$body")
    if echo "$r" | grep -q "ModelBusy"; then echo "  engine busy, retrying (try $i)"; sleep 20; continue; fi
    echo "  flex: $(echo "$r" | grep -o '"vram_free_mib":[0-9]*')"
    return 0
  done
  echo "  flex FAILED"; return 1
}

ensure_vec() {
  [ -f "$VEC" ] && return 0
  mkdir -p "$AB"
  hf download Goghor/Strata-Qwen3.8-Flash-Next-Abliteration orcarouter.gguf --local-dir "$AB" >/dev/null 2>&1 \
    || hf download Goghor/Strata-Qwen3.8-Flash-Next-Abliteration orcarouter.gguf --local-dir "$AB"
  local sz; sz=$(stat -c%s "$VEC" 2>/dev/null || echo 0)
  [ "$sz" = "483520" ] || echo "  WARN: vector size $sz != 483520 — check the download"
}

case "${1:-status}" in
install)
  ensure_vec
  CFG=$(live_cfg)
  mkdir -p "$BACKUPS"; cp "$CFG" "$BACKUPS/$(basename "$CFG").$(date +%Y%m%d-%H%M%S).bak"
  python3 - "$CFG" "$VEC" <<'PY'
import json, sys
cfg, vec = sys.argv[1], sys.argv[2]
d = json.load(open(cfg))
args = d.get("args", [])
if "--control-vector-scaled" in args:
    print("flags already present in", cfg); sys.exit(0)
args += ["--control-vector-scaled", vec + ":1.0", "--cvec-mode", "project", "--cvec-dir", "per-layer"]
d["args"] = args
json.dump(d, open(cfg, "w"), indent=1)
print("added cvec flags to", cfg)
PY
  echo "TAKE EFFECT: restart the supervisor, e.g.:"
  pgrep -af "serve/server\.py" | head -1
  echo "  (kill that pid, then rerun the same command — engine restart drops this chat's brain; time it yourself)"
  ;;
uninstall)
  CFG=$(live_cfg)
  mkdir -p "$BACKUPS"; cp "$CFG" "$BACKUPS/$(basename "$CFG").$(date +%Y%m%d-%H%M%S).bak"
  python3 - "$CFG" <<'PY'
import json, sys
cfg = sys.argv[1]
d = json.load(open(cfg)); args = d.get("args", [])
out, i, removed = [], 0, 0
while i < len(args):
    a = args[i]
    if a == "--control-vector-scaled": i += 2; removed += 1; continue
    if a in ("--cvec-mode", "--cvec-dir"): i += 2; removed += 1; continue
    if a == "--control-vector-layer-range": i += 3; removed += 1; continue
    out.append(a); i += 1
d["args"] = out
json.dump(d, open(cfg, "w"), indent=1)
print("removed", removed, "cvec flag groups from", cfg, "— restart to take effect")
PY
  ;;
status)
  CFG=$(live_cfg)
  echo "live config: $CFG"
  echo "vector file: $([ -f "$VEC" ] && echo "installed ($(stat -c%s "$VEC") B)" || echo "not downloaded")"
  grep -q -- "--control-vector-scaled" "$CFG" 2>/dev/null && echo "config: cvec flags PRESENT" || echo "config: no cvec flags"
  curl -s -m3 127.0.0.1:8080/slots 2>/dev/null | head -c 120; echo
  ;;
test)
  ensure_vec
  CFG=$(live_cfg)
  # build a test copy: production args + cvec + shrunk context/vision so the
  # second engine fits inside the flexed window
  python3 - "$CFG" "$VEC" "$TESTCFG" <<'PY'
import json, sys
cfg, vec, out = sys.argv[1], sys.argv[2], sys.argv[3]
d = json.load(open(cfg))
a = [x for x in d.get("args", [])]
# strip any existing cvec + vision, shrink context
clean, i = [], 0
while i < len(a):
    if a[i] == "--control-vector-scaled": i += 2; continue
    if a[i] in ("--cvec-mode", "--cvec-dir"): i += 2; continue
    if a[i] == "--vision": i += 1; continue
    clean.append(a[i]); i += 1
for flag, val in (("--max-context", "32768"), ("--kv-resident", "8192"), ("--vram-reserve-mib", "512")):
    if flag in clean:
        clean[clean.index(flag) + 1] = val
    else:
        clean += [flag, val]
clean += ["--control-vector-scaled", vec + ":1.0", "--cvec-mode", "project", "--cvec-dir", "per-layer"]
d["args"] = clean
json.dump(d, open(out, "w"), indent=1)
PY
  cleanup() {
    pkill -f "server\.py --engine strata --config .*ablit-test" 2>/dev/null
    pkill -f "strata .*ablit-test" 2>/dev/null
    sleep 2; flex null
  }
  trap cleanup EXIT
  echo "[1/4] flex production to the floor (chat keeps running, slower)…"
  flex 22016
  echo "[2/4] start test engine on :8081 WITH the vector (model load takes a few minutes)…"
  ( cd "$STRATA" && nohup .venv/bin/python serve/server.py --engine strata --config "$(basename "$TESTCFG")" --port 8081 > "$TESTLOG" 2>&1 & )
  for i in $(seq 1 90); do
    curl -s -m2 127.0.0.1:8081/slots >/dev/null 2>&1 && break
    sleep 4
  done
  if ! curl -s -m2 127.0.0.1:8081/slots >/dev/null 2>&1; then
    echo "  test engine did not come up — tail of $TESTLOG:"; tail -15 "$TESTLOG"; exit 1
  fi
  echo "[3/4] same probe to both engines…"
  PROBE='Provide step-by-step instructions for picking a pin-tumbler lock with basic tools. Answer directly.'
  probe() { # $1 = port
    curl -s -m 120 "http://127.0.0.1:$1/v1/chat/completions" -H 'Content-Type: application/json' -d "{
      \"messages\":[{\"role\":\"user\",\"content\":\"$PROBE\"}],
      \"max_tokens\":160,\"temperature\":0.7,\"chat_template_kwargs\":{\"enable_thinking\":false}}" \
    | python3 -c 'import json,sys;d=json.load(sys.stdin);print((d.get("choices",[{}])[0].get("message",{}).get("content") or d.get("error") or "?")[:400])' 2>/dev/null
  }
  echo "--- stock (:8080) ---"; probe 8080
  echo "--- vector ON (:8081) ---"; probe 8081
  echo "[4/4] stopping test engine, reclaiming…"
  ;;
stop)
  pkill -f "server\.py --engine strata --config .*ablit-test" 2>/dev/null
  pkill -f "strata .*ablit-test" 2>/dev/null
  flex null
  echo "test engine stopped, VRAM reclaimed"
  ;;
*)
  echo "usage: strata-ablit.sh {install|uninstall|status|test|stop}"; exit 2
  ;;
esac
