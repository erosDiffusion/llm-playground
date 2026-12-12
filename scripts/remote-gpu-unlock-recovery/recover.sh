#!/usr/bin/env bash
# gpu-unlock recovery driver for the remote 3080 box — run from the 5090 box.
# usage: ./recover.sh wait | status | off | log
set -u
HOST=192.168.1.34; USR=oem
SSH="ssh -o BatchMode=yes -o ConnectTimeout=5 $USR@$HOST"
wait_ssh() { local n=${1:-60}; for _ in $(seq "$n"); do $SSH true >/dev/null 2>&1 && return 0; sleep 5; done; return 1; }
case "${1:-wait}" in
  wait)   wait_ssh && echo "UP: $($SSH hostname)" ;;
  status) wait_ssh && $SSH 'bash ~/gpu-unlock-recovery/status.sh' ;;
  off)    wait_ssh && $SSH 'sudo -n bash ~/gpu-unlock-recovery/off.sh' ;;  # needs NOPASSWD sudoers line
  log)    wait_ssh && $SSH 'journalctl -b -q -p err | tail -30' ;;
  *) echo "usage: $0 wait|status|off|log"; exit 2 ;;
esac
