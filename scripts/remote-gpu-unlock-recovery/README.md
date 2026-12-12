# gpu-unlock recovery kit — remote 3080 box (192.168.1.34)

Placed 2026-12-12. Remote-side copies live in `oem@192.168.1.34:~/gpu-unlock-recovery/`
(INERT: nothing runs until `trial.sh` is executed — guard unit is only enabled by trial.sh).

## Architecture — why recovery is cheap
- Enable is done as a **ONE-BOOT TRIAL** (`trial.sh` → `grub-reboot` into a generated
  menu entry that carries `gpu_unlock.targets=0000:01:00.0`). The default GRUB entry
  stays vanilla. **Any hard boot failure -> next boot is vanilla automatically.**
- A health **guard** (`gpu-unlock-guard.service`, enabled only during the trial) checks
  75 s after the trial boot: nvidia bound? nvidia-smi OK? dmesg gpu_unlock lines present
  and failure-free? Unhealthy -> it reboots back to vanilla by itself (max 3 tries,
  evidence in `/var/lib/gpu-unlock/trial-reason`). Healthy -> writes `trial-ok`.
- gpu-unlock **flashes nothing** — all changes are volatile GPU registers + one GRUB arg.
  A full power-off resets registers. DKMS/firmware stay installed and harmless.

## Enable sequence (when the user says GO)
1. `sudo timeshift --create --comments pre-gpu-unlock --tags D` (optional but cheap)
2. (one-time, optional but recommended — lets the agent run recovery unattended:)
   `echo 'oem ALL=(ALL) NOPASSWD: /home/oem/gpu-unlock-recovery/*.sh' | sudo tee /etc/sudoers.d/gpu-unlock-recovery`
3. Stop GPU users first (optional): Strata `strata-q4` + ComfyUI queue drain.
4. `sudo bash ~/gpu-unlock-recovery/trial.sh`   (reboots once into the trial)
5. Box back -> `bash ~/gpu-unlock-recovery/status.sh`  → expect gpu_unlock lines + healthy nvidia.
6. Verify payoff (BF16 matmul ~113 TFLOPS vs 54.4 baseline; z-image new seed).
7. `sudo bash ~/gpu-unlock-recovery/on.sh` to promote permanently, or `off.sh` to back out.

## Recovery ladder — in escalating order
- **L0 (automatic):** trial boot dies / panics / loops → power comes back on (button or
  AC) → boots vanilla by itself. Nothing to do.
- **L1 (automatic):** box boots but GPU broken/silent → guard reverts + reboots to
  vanilla within ~2 min (check `/var/lib/gpu-unlock/trial-reason`).
- **L2 (agent, remote):** box is up but unlock misbehaves → tell the agent
  **“the 3080 box is up but the unlock is broken — recover it”** → agent runs
  `recover.sh status` then `recover.sh off` (needs the NOPASSWD line above,
  else the user types the sudo password).
- **L3 (physical):** box unreachable / frozen → at the box: **power button 5 s hold →
  10 s wait → press**. It reboots into vanilla (L0). Then L2 over SSH to inspect.
- **L4 (worst, card off the bus — only ever seen in issue #311 with S3):** PSU off 30 s
  → on (registers reset) → L2. Kernel-arg-free boot always works, so the card cannot
  be bricked by this project.

## CRITICAL box facts for recovery (probed 2026-12-12)
- **Wi-Fi only**: active iface `wlp7s0` (autoconnect yes); wired `enp6s0` NO CARRIER.
  → WoL via the wired MAC is effectively **dead**. NEVER `poweroff` during a trial —
  only `reboot` (which keeps power + Wi-Fi comes back with the OS). Physical button
  is the only power control.
- sudo **needs a password** unless the NOPASSWD line above was added.
- Secure Boot off, UEFI, no FDE (no crypttab), GRUB menu hidden (Esc/Shift shows it),
  6 kernels in /boot (fallback entries), iGPU UHD 750 present (console survives 3080 loss).
- Never enable S3 suspend on this box while unlocked (issue #311 cliff); it has never
  suspended (journal: 0 events).

## BIOS checklist (one look at next boot — mostly insurance, not blockers)
- `Restore on AC Power Loss` = **Power On** — box self-returns after any AC glitch.
- `Fast Boot` = **Disabled** — USB keyboard reliably reaches GRUB (Esc for the menu).
- `Primary display / Initial video` = **iGPU/IGD** if offered — POST stays visible even
  if the 3080 is unbound; console recovery independent of the NVIDIA card.
- `ErP/EuP` = **Disabled** (only matters if wired LAN + WoL are used later).
- Leave UEFI/CSM as-is (currently pure UEFI).

## Files
- `remote/trial.sh`  one-boot trial + arms guard   (sudo)
- `remote/on.sh`     promote trial to permanent    (sudo)
- `remote/off.sh`    instant full revert + reboot   (sudo)  ← the “fix it” command
- `remote/status.sh` read-only diagnosis            (no sudo)
- `remote/tempwatch.sh` live heat monitor -> `temp.log`     (no sudo)
- `remote/guard.sh` + `remote/gpu-unlock-guard.service`  auto-revert health guard
- `recover.sh`       driver on the 5090 box: `./recover.sh wait|status|off`
