#!/usr/bin/env bash
# remote-full-mode.sh — restore the 3080 box (192.168.1.34) to its autostart
# state: ComfyUI + containerd + unsloth studio back, cruft units back,
# strata-q4 restarted so the shared-VRAM reserve goes back to normal.
# Counterpart of remote-llm-mode.sh. Run from THIS box.
set -u
R="oem@192.168.1.34"
SSH="ssh -o BatchMode=yes $R"
SUDO_PASS=$(cat ~/.dsh/remote-box/sudo.pass)

echo "== starting containerd + ComfyUI (sudo) =="
printf '%s\n' "$SUDO_PASS" | $SSH 'sudo -S -p "" systemctl start containerd && systemctl --user start comfyui 2>/dev/null || sudo -S -p "" true' 2>/dev/null
# comfyui is a SYSTEM service on that box; do it the simple way:
printf '%s\n' "$SUDO_PASS" | $SSH 'sudo -S -p "" systemctl start comfyui'
echo "== starting unsloth studio =="
$SSH 'systemctl --user start unsloth-studio'
echo "== starting cruft units back =="
$SSH 'systemctl --user start evolution-addressbook-factory.service evolution-calendar-factory.service evolution-source-registry.service 2>/dev/null; pkill -u oem -x nemo-desktop >/dev/null 2>&1; setsid -f dbus-launch nemo-desktop >/dev/null 2>&1; true'
echo "== restarting strata-q4 (sized for the shared card again) =="
$SSH 'systemctl --user restart strata-q4'
echo "waiting for model ready ..."
for i in $(seq 1 36); do
  s=$($SSH 'curl -s -m 8 -H "Authorization: Bearer 1234" http://127.0.0.1:8080/v1/models' | grep -o '"value": *"[a-z]*"' | head -1)
  [ "$s" = '"value": "loaded"' ] && break
  sleep 5
done
$SSH 'echo "VRAM:"; nvidia-smi --query-gpu=memory.used,memory.free --format=csv,noheader; echo "ComfyUI:"; curl -s -m 8 http://127.0.0.1:8188/system_stats | grep -o "\"comfyui_version\": *\"[^\"]*\"" | head -1; echo "studio:"; systemctl --user is-active unsloth-studio'
echo "full mode restored."
