#!/bin/sh
# stress_mem.sh - runs on the board: fan loop off and fan duty 0, a 256 MB file on a
# tmpfs (/tmp is on the SD card), 4 workers copying it with dd bs=8M (DDR read +
# write, cores at 100 %); logs to /tmp/stress2.log every 2 s; stops at 80 C,
# after DUR s, or when /tmp/stress.stop exists.
# Usage: stress_mem.sh [DUR=1200]   (docs/de25_nano_thermal.md)
DUR=${1:-1200}; LIM=80000; LOG=/tmp/stress2.log; F=/tmp/ram/big
H=/sys/class/hwmon/hwmon0
C=/opt/de25web/current
python3 $C/temp_control.py --client set mode=off >/dev/null
python3 $C/fpga_access.py --client write 9 0 >/dev/null
mkdir -p /tmp/ram; mount -t tmpfs -o size=300m tmpfs /tmp/ram
dd if=/dev/urandom of=$F bs=1M count=256 2>/dev/null
echo "t_s sdm bl br tr max phase" > $LOG
P=""; for i in 1 2 3 4; do (while :; do dd if=$F of=/dev/null bs=8M 2>/dev/null; done) & P="$P $!"; done
echo "LOAD START" >> $LOG
T0=$(cut -d. -f1 /proc/uptime)
while :; do
  T=$(( $(cut -d. -f1 /proc/uptime) - T0 ))
  a=$(cat $H/temp1_input); b=$(cat $H/temp2_input); c=$(cat $H/temp3_input); d=$(cat $H/temp4_input)
  m=$a; for v in $b $c $d; do [ $v -gt $m ] && m=$v; done
  echo "$T $a $b $c $d $m mem" >> $LOG
  [ $m -ge $LIM ] && { echo "ABORT limit $m" >> $LOG; break; }
  [ $T -ge $DUR ] && { echo "DONE" >> $LOG; break; }
  [ -f /tmp/stress.stop ] && { echo "STOPPED" >> $LOG; break; }
  sleep 2
done
kill $P 2>/dev/null; killall dd 2>/dev/null; sleep 1; killall dd 2>/dev/null
rm -f $F; umount /tmp/ram
echo "LOAD STOPPED" >> $LOG
python3 $C/temp_control.py --client set mode=auto >/dev/null
echo "fan loop back to auto" >> $LOG
