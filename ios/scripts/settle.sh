#!/bin/bash
# A simulator that has just started runs its own services for minutes. Until they are done an app gets so little of
# the processor that it stands still for half a minute at a time, which no phone does.
for i in $(seq 60); do
  load=$(sysctl -n vm.loadavg | awk '{print int($2)}')
  [ "$load" -lt 25 ] && break
  sleep 10
done
echo "load $load after $((i * 10 - 10)) s"
