#!/bin/bash
# PROMOTE a successful trial to permanent (kernel arg in /etc/default/grub).
# Run as: sudo bash ~/gpu-unlock-recovery/on.sh
set -euo pipefail
ARG="gpu_unlock.targets=0000:01:00.0"
grep -q "$ARG" /etc/default/grub || \
  sed -i "s/GRUB_CMDLINE_LINUX_DEFAULT=\"\(.*\)\"/GRUB_CMDLINE_LINUX_DEFAULT=\"\1 $ARG\"/" /etc/default/grub
update-grub
systemctl disable --now gpu-unlock-guard.service 2>/dev/null || true
rm -f /etc/systemd/system/gpu-unlock-guard.service
rm -f /var/lib/gpu-unlock/attempt /var/lib/gpu-unlock/attempts
echo "promoted permanently; rebooting once"
reboot
