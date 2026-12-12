#!/bin/bash
# GPU heat monitor: tempwatch.sh [interval_sec]  -> also logs to ~/gpu-unlock-recovery/temp.log
# usage: bash ~/gpu-unlock-recovery/tempwatch.sh 60   (Ctrl-C to stop)
INTERVAL=${1:-60}
nvidia-smi --query-gpu=timestamp,temperature.gpu,power.draw,clocks.sm,fan.speed,utilization.gpu,clocks_event_reasons.active --format=csv -l "$INTERVAL" | tee -a ~/gpu-unlock-recovery/temp.log
