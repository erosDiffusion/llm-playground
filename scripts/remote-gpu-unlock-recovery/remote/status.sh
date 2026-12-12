#!/bin/bash
# Read-only diagnosis of the gpu-unlock state. No sudo needed for most.
echo "== cmdline =="; cat /proc/cmdline
echo "== unlock attempt markers =="; ls -la /var/lib/gpu-unlock/ 2>/dev/null; cat /var/lib/gpu-unlock/* 2>/dev/null
echo "== gpu_unlock kernel log =="; (dmesg 2>/dev/null || journalctl -k -b -q 2>/dev/null) | grep gpu_unlock | tail -15 || echo "(no gpu_unlock lines - module did not run this boot)"
echo "== nvidia module =="; lsmod | grep '^nvidia ' || echo "NVIDIA MODULE NOT LOADED"
echo "== nvidia-smi =="; nvidia-smi --query-gpu=name,driver_version,vbios_version --format=csv,noheader 2>&1 | head -2
echo "== Xid =="; (dmesg 2>/dev/null || journalctl -k -b -q 2>/dev/null) | grep -i "NVRM.*Xid" | tail -5 || echo "(no Xid)"
echo "== guard verdict =="; journalctl -u gpu-unlock-guard -b --no-pager -q 2>/dev/null | tail -5 || true
