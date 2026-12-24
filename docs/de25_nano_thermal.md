# DE25-Nano thermal tests without the fan

Does the Agilex 5 die get past 80 °C when the fan is off? **No, not with
anything the HPS can do on its own.** With the fan detached and only the
heatsink, all four cores (2× A55, 2× A76) at 100 % plus continuous DDR traffic draw
1.25 W more than idle at the 5 V input, and the hottest die sensor levels
off at **55.75 °C**. That leaves about 24 °C to 80 °C.

The part is extended grade (Tj max 100 °C). 80 °C is our own limit.

![Die temperatures and input power, fan detached](images/de25_nano_thermal.png)

## Results

### 2026-12-20: fan detached, power read on a lab PSU

Board supplied from a lab PSU at 5 V, its current read on the PSU's own meter.
The fan unplugged from its header and the heatsink left on. Room
temperature not measured. The board had been powered up about 2 minutes
before the test, so the idle reading had not settled.

| Phase | 5 V input | Power | Over idle | Hottest die sensor |
|---|---|---|---|---|
| Idle | 500 mA | 2.50 W | — | 42.8 °C (not settled) |
| 4 cores, `sha256sum` ×4 | 590 mA | 2.95 W | +0.45 W | 48.9 °C after 8 min, still rising (stopped early by choice) |
| 4 cores + DDR traffic | 750 mA | 3.75 W | +1.25 W | **55.75 °C, levelled off** after ~20 min (56.1 °C single peak) |

The DDR traffic adds about 0.8 W on its own. Part of it goes to the LPDDR4
chips and their regulators, not into the FPGA die.

Sensors at the end of the memory run: corner bottom right 55.75 °C (the
hottest in every run), main die SDM 54.9 °C, corner bottom left 51.9 °C,
corner top right 51.5 °C.

### 2026-12-06: fan stopped by software, no power reading

Fan duty 0 (the fan stalled: the tach read a constant 91 rpm, which is
6 000 000 / 65 535, the reading of a stopped fan), the fan still on the
heatsink. 30 min of `sha256sum` ×4, started from a die the fan loop had held
near 41 °C.

| Sensor | Start | Peak | End |
|---|---|---|---|
| Corner bottom right | 41.3 °C | 52.1 °C | 51.9 °C |
| Main die SDM | 40.8 °C | 51.2 °C | 51.2 °C |
| Corner bottom left | 37.8 °C | 48.5 °C | 48.1 °C |
| Corner top right | 37.5 °C | 47.9 °C | 47.5 °C |

The CPU-only load levelled off at about 52 °C after 20 minutes.

## What it means for FPGA designs

Without the fan, the die heats by at most about **10 °C per watt** of extra
5 V input power: (55.75 − 42.8) / 1.25 W. The real figure is lower, for two
reasons:

- The idle reading had not settled.
- The 1.25 W includes the DDR chips and the regulator losses, which do not
  all heat the die.

From 55.75 °C, the 24 °C left to 80 °C is roughly **2.4 W more at the 5 V
input**, on top of full CPU + DDR load. A design using up to about 1–2 W in
the FPGA fabric has a comfortable margin without a fan. The margin shrinks
one degree for every degree the room or enclosure is warmer. Fast
transceivers or very busy logic can use up 2.4 W, so measure a heavy design
before relying on this.

The four cores run at a fixed clock: Linux has no CPU frequency scaling
here, so nothing throttles as the die heats.

With the fan connected, the AMC6821's own thermal fail-safe forces it to
100 % past its THERM limit ([de25_nano_fan.md](de25_nano_fan.md)). No run
came near that limit.

## How the tests were run

There is no `stress` tool on the board (busybox), and no ssh. The scripts
were sent and started over the serial console (DE25-Nano USB interface 3,
`/dev/serial/by-id/usb-TERASIC_DE25-Nano_*-if03-port0`):

| Script | Load | Log |
|---|---|---|
| [`linux/tools/thermal/stress_cpu.sh`](../linux/tools/thermal/stress_cpu.sh) | 60 s idle, then `sha256sum /dev/zero` on each core: integer work from cache, little memory traffic | `/tmp/stress.log` |
| [`linux/tools/thermal/stress_mem.sh`](../linux/tools/thermal/stress_mem.sh) | a 256 MB random file on a tmpfs, 4 workers looping `dd if=<file> of=/dev/null bs=8M`: the 8 MB buffer is bigger than the caches, so DDR is read and written continuously and the cores stay at 100 % (mostly kernel time) | `/tmp/stress2.log` |

Both scripts:

- Switch the fan loop off (`temp_control.py --client set mode=off`) and
  write fan duty 0 (register 9).
- Read the four `soc64hwmon` die sensors (`/sys/class/hwmon/hwmon0/temp1..4_input`) every 2 s.
- Stop at 80 °C on any sensor, after the set duration, or when
  `/tmp/stress.stop` exists (`touch /tmp/stress.stop` ends a run early).
- Put the fan loop back in `auto` at the end.

The memory script also mounts and unmounts its own tmpfs at `/tmp/ram`
(`/tmp` is on the SD card, and there is no `/dev/shm`).

```sh
# on the board, after copying the script over (the console, or push_to_nano.py)
nohup /tmp/stress_cpu.sh 1800 >/dev/null 2>&1 &     # 30 min of load
nohup /tmp/stress_mem.sh 1200 >/dev/null 2>&1 &     # 20 min
tail -f /tmp/stress.log                             # t_s sdm bl br tr max phase (m°C)
```

Columns: seconds, then the sensors in m°C: main die SDM, corner bottom left,
corner bottom right, corner top right, the hottest of the four, and the
phase.
