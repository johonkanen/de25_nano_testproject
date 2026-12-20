#!/bin/sh
# stress_cpu.sh - runs on the board: fan loop off and fan duty 0, 60 s idle, then
# sha256sum on all 4 cores; logs the 4 die sensors every 2 s to /tmp/stress.log;
# stops at 80 C, after DUR s of load, or when /tmp/stress.stop exists.
# Usage: stress_cpu.sh [DUR=1800]   (docs/de25_nano_thermal.md)
DUR=${1:-1800}; LIM=80000; LOG=/tmp/stress.log
H=/sys/class/hwmon/hwmon0
C=/opt/de25web/current
python3 $C/temp_control.py --client set mode=off >/dev/null
python3 $C/fpga_access.py --client write 9 0 >/dev/null
echo "t_s sdm bl br tr max phase" > $LOG
T0=$(cut -d. -f1 /proc/uptime); PH=idle
while :; do
  T=$(( $(cut -d. -f1 /proc/uptime) - T0 ))
  if [ $PH = idle ] && [ $T -ge 60 ]; then
    PH=load; for i in 1 2 3 4; do sha256sum /dev/zero >/dev/null & done; echo "LOAD START at $T" >> $LOG
  fi
  a=$(cat $H/temp1_input); b=$(cat $H/temp2_input); c=$(cat $H/temp3_input); d=$(cat $H/temp4_input)
  m=$a; for v in $b $c $d; do [ $v -gt $m ] && m=$v; done
  echo "$T $a $b $c $d $m $PH" >> $LOG
  [ $m -ge $LIM ] && { echo "ABORT limit $m" >> $LOG; break; }
  [ $T -ge $((DUR+60)) ] && { echo "DONE" >> $LOG; break; }
  [ -f /tmp/stress.stop ] && { echo "STOPPED" >> $LOG; break; }
  sleep 2
done
killall sha256sum 2>/dev/null
echo "LOAD STOPPED" >> $LOG
python3 $C/temp_control.py --client set mode=auto >/dev/null
echo "fan loop back to auto" >> $LOG
