#!/bin/bash
# ONE-BOOT gpu-unlock trial on the 3080 remote. Boots the trial entry ONCE
# (grub-reboot); ANY failure -> next boot is automatically vanilla config.
# Run as: sudo bash ~/gpu-unlock-recovery/trial.sh
set -euo pipefail
ARG="gpu_unlock.targets=0000:01:00.0"
K=$(uname -r)
UUID=$(sed -n 's/.*root=UUID=\([a-f0-9-]*\).*/\1/p' /proc/cmdline)
[ -n "$UUID" ] || { echo "cannot parse root UUID from cmdline"; exit 1; }

mkdir -p /var/lib/gpu-unlock
date +%s > /var/lib/gpu-unlock/attempt
echo 0 > /var/lib/gpu-unlock/attempts
rm -f /var/lib/gpu-unlock/trial-ok /var/lib/gpu-unlock/trial-reason

cat > /etc/grub.d/41_gpu_unlock_trial <<GRUBEOF
#!/bin/sh
exec tail -n +3 \$0
menuentry 'GPU-unlock trial (one boot)' --class ubuntu --id gpu_unlock_trial {
        search --no-floppy --fs-uuid --set=root $UUID
        linux /boot/vmlinuz-$K root=UUID=$UUID ro quiet splash $ARG
        initrd /boot/initrd.img-$K
}
GRUBEOF
chmod +x /etc/grub.d/41_gpu_unlock_trial
update-grub

cp /home/oem/gpu-unlock-recovery/gpu-unlock-guard.service /etc/systemd/system/
systemctl enable gpu-unlock-guard.service

grub-reboot "GPU-unlock trial (one boot)"
sync
reboot
