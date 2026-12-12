#!/bin/bash
# DISABLE gpu-unlock: vanilla config back, trial entry + guard gone.
# Run as: sudo bash ~/gpu-unlock-recovery/off.sh   (idempotent; also the manual fix
# if the box is up but unlock is broken)
set -euo pipefail
sed -i 's/ *gpu_unlock\.targets=[^ "]*//g' /etc/default/grub
rm -f /etc/grub.d/41_gpu_unlock_trial
systemctl disable --now gpu-unlock-guard.service 2>/dev/null || true
rm -f /etc/systemd/system/gpu-unlock-guard.service
rm -f /var/lib/gpu-unlock/attempt /var/lib/gpu-unlock/attempts /var/lib/gpu-unlock/trial-ok /var/lib/gpu-unlock/trial-reason
update-grub
echo "vanilla config; rebooting once"
reboot
