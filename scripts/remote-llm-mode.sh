#!/usr/bin/env bash
# remote-llm-mode.sh — put the 3080 box (192.168.1.34) into pure-LLM mode:
# stop ComfyUI, unsloth studio (+ its llama), desktop cruft, containerd; restart
# strata-q4 so its expert cache re-sizes to the freed VRAM. Run from THIS box.
# Restore everything with remote-full-mode.sh. (User-authorized 2026-12-11 for
# the qwen4 route; ComfyUI stop/start is otherwise user-managed.)
set -u
R="oem@192.168.1.34"
SSH="ssh -o BatchMode=yes $R"
SUDO_PASS=$(cat ~/.dsh/remote-box/sudo.pass)

echo "== stopping ComfyUI + containerd (sudo) =="
printf '%s\n' "$SUDO_PASS" | $SSH 'sudo -S -p "" systemctl stop comfyui containerd'
echo "== stopping unsloth studio (kills its llama-server children) =="
$SSH 'systemctl --user stop unsloth-studio'
echo "== stopping desktop cruft =="
$SSH 'systemctl --user stop evolution-addressbook-factory.service evolution-calendar-factory.service evolution-source-registry.service gvfs-afc-volume-monitor.service gvfs-gphoto2-volume-monitor.service gvfs-goa-volume-monitor.service 2>/dev/null; pkill -u oem -x mintUpdate; pkill -u oem -x nemo-desktop; pkill -u oem -x blueman-applet; pkill -u oem -f remmina-applet; true'
echo "== restarting strata-q4 (expert cache re-sizes to freed VRAM) =="
$SSH 'systemctl --user restart strata-q4'
echo "waiting for model ready ..."
for i in $(seq 1 36); do
  s=$($SSH 'curl -s -m 8 -H "Authorization: Bearer 1234" http://127.0.0.1:8080/v1/models' | grep -o '"value": *"[a-z]*"' | head -1)
  [ "$s" = '"value": "loaded"' ] && break
  sleep 5
done
$SSH 'echo "VRAM:"; nvidia-smi --query-gpu=memory.used,memory.free --format=csv,noheader; echo "RAM:"; free -g | tail -1; echo "expert cache:"; curl -s -m 8 -H "Authorization: Bearer 1234" http://127.0.0.1:8080/metrics | grep -o "\"expert_slots\":[0-9]*\|\"expert_cache_mib\":[0-9]*\|\"vram_free_mib\":[0-9]*"'
echo "LLM mode active. qwen4-35b-a3b = http://192.168.1.34:8080/v1 (key 1234)."
