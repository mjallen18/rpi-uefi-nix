#!/usr/bin/env bash
# Read the RTC over and over while bursts of CPU load make schedutil change
# the ARM clock, and count the reads that fail. On the Pi 5's ACPI boot both
# go through the VideoCore mailbox, so this is the test for the two sharing
# it safely. Runs unprivileged, on the Pi:
#
#   ssh matt@10.0.1.2 bash -s -- 2000 < dev/rtc-race.sh
#
# Prints reads=, failures=, transitions= (cpufreq rate changes during the
# run) and rtc0= (the driver behind rtc0); exits 1 if any read failed.
set -uo pipefail

reads=${1:-2000}
rtc=/sys/class/rtc/rtc0
policy=/sys/devices/system/cpu/cpufreq/policy0

transitions() {
  cat "$policy/stats/total_trans" 2>/dev/null || echo 0
}

# About 50 ms busy, 50 ms idle, on every core.
burn() {
  while :; do
    timeout 0.05 bash -c 'while :; do :; done'
    sleep 0.05
  done
}

workers=()
for _ in $(seq "$(nproc)"); do
  burn &
  workers+=($!)
done
trap 'kill "${workers[@]}" 2>/dev/null; wait 2>/dev/null' EXIT

before=$(transitions)
failures=0
for _ in $(seq "$reads"); do
  read -r _ <"$rtc/time" 2>/dev/null || failures=$((failures + 1))
done
after=$(transitions)

echo "reads=$reads failures=$failures transitions=$((after - before)) rtc0=$(cat "$rtc/name" 2>/dev/null)"
[ "$failures" = 0 ]
