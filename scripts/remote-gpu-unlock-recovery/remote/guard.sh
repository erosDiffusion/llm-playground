#!/bin/bash
# Auto-revert guard: runs at boot ONLY when a trial flag is present (set by trial.sh).
# If the trial boot is unhealthy, reboots back to vanilla (default entry). Bounded at 3 tries.
F=/var/lib/gpu-unlock/attempt
[ -f "$F" ] || exit 0
age=$(( $(date +%s) - $(cat "$F") ))
[ "$age" -gt 1800 ] && { rm -f "$F"; exit 0; }   # stale flag: ignore
sleep 75
reason=""
lsmod | grep -q '^nvidia ' || reason="nvidia module not loaded"
[ -z "$reason" ] && ! nvidia-smi -L >/dev/null 2>&1 && reason="nvidia-smi failed (card not usable)"
if [ -z "$reason" ]; then
  log=$(dmesg 2>/dev/null | grep gpu_unlock)
  fails=$(echo "$log" | grep -i fail | grep -v "verification failed")
  [ -n "$fails" ] && reason="gpu_unlock reported failure: $fails"
  [ -z "$log" ] && reason="gpu_unlock never ran (silent no-op: check initramfs/param)"
fi
if [ -z "$reason" ]; then
  rm -f "$F"; echo ok > /var/lib/gpu-unlock/trial-ok
  logger -t gpu-unlock-guard "trial healthy -> run ~/gpu-unlock-recovery/on.sh to promote"
  exit 0
fi
n=$(( $(cat /var/lib/gpu-unlock/attempts 2>/dev/null || echo 0) + 1 ))
echo "$n" > /var/lib/gpu-unlock/attempts
echo "$reason" > /var/lib/gpu-unlock/trial-reason
logger -t gpu-unlock-guard "trial FAILED ($n/3): $reason -> reverting to vanilla boot"
if [ "$n" -ge 3 ]; then rm -f "$F"; exit 0; fi   # give up, stay booted, leave evidence
rm -f "$F"
sync; sleep 2; reboot
