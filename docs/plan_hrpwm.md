# Plan: high-resolution PWM on a carry delay line, kept across builds by a design partition

Status 2026-12-24: **phases 1 and 2 done, in the timing model only** (section
8); nothing has been on the board. Tags: [V] checked in this project's
compiled design, the tools or a data sheet; [E] expected, to be tested.

Two questions, in this order of importance:

1. Does a design partition keep the line's delays the same when the rest of
   the design changes, so that one calibration serves many builds?
2. How fine and how accurate are the edges on this chip?

The starting point is the Titanium line (skill `hrpwm-carry-line`,
`~/dev/hrpwm`): 21 ps steps, about 13 ps rms after calibration. There the
same line moved by 5..9 ps rms from build to build and needed a new
calibration after each one. That is what the partition should remove.

## 1. What is different on Agilex 5

| | Fact | Consequence |
|---|---|---|
| Carry delay | 48/54 ps for an ALM (2 bits) in the slow 0 °C model, 34..42 ps at slow 100 °C, 19..21 ps in the fast model [V] | about 25, 19 and 10 ps a bit; the fast corner needs 2.5 times as many bits as the slow one |
| Carry chain structure | the timing model has one arc over 10 bits (half a LAB), and the step into the middle of the LAB costs 120 ps, not 50 [V] | probably carry look-ahead: tap delays will be uneven and maybe **not in order**. The table must pick the nearest *measured* tap and not assume that tap n+1 is later than tap n |
| Clock network | 850 MHz at most at speed grade 4 [V: data sheet table 51] | 600 MHz fast clock and 100 MHz PWM clock: 6 : 1, so the Titanium block's structure stays |
| Header pins | HVIO banks 6C..6F, 3.3 V | the line's end drives the pad through ordinary routing |
| 50 MHz inputs | `CLOCK0/1/2_50` come from one clock generator [V: manual] | no free-running clock for the meter; see section 2 |
| New pins | they change `periphery_sha256` [V: docs/hps_first.md] | one image bundle first; after that the experiment's builds load as core bundles over the network |

## 2. Design

```
 registers (LWH2F) -> test pattern -> fine_edge_output, 100 MHz part: trims, table, tap select
                                                 |
     +---------------- partition "line_a", core logic only ----------------+
     | tap select registers -> 600 MHz launch register for each carry bit  |
     | -> carry chain -> end of line --+--> partition output ----> pin     |
     |                                 +--> meter's sampling registers     |
     +---------------------------------------------------------------------+
```

- **Taken from Titanium:** `fine_edge_pkg`, `fine_edge_output`,
  `fine_edge_meter` and their testbenches. The edge enters at a chosen bit
  and leaves at the fixed end.
- **Rewritten:** the chain as `tennm_lcell_comb` cells in arithmetic mode in
  place of `EFX_ADD`; `syn_keep` as Quartus `preserve` / `dont_touch`.
- **Length:** 420 bits (21 LABs). The rule: longer than 1667 ps in the fast
  model. 160 bits gave 755 ps there, 360 bits 1470..1540 ps, 420 bits
  1835..1944 ps.
- **Inside the partition:** everything whose delay matters for each tap, and
  the meter's first registers, so that the meter sees the same thing in
  every build.
- **Outside:** the PLLs, the pin and the **route from the partition to the
  pin**. That route may change with each build. It moves all taps alike, so
  it is one offset an edge, taken out by the trims.
- **Meter clock:** a second PLL whose frequency is not a simple ratio of the
  PWM clock, so its samples step evenly through the pattern [E].
- **Two identical lines in every image:** `line_a` preserved, `line_b` not.
  B is the control: without it, "A did not move" would not show that the
  partition is the reason.

| Header JP1 | Signal | FPGA pin | Use | Scope |
|---|---|---|---|---|
| 8 | GPIO0_D[7] | F2 | reference: 600 MHz register, no line | CH1 |
| 7 | GPIO0_D[6] | L1 | line A, preserved | CH2 |
| 6 | GPIO0_D[5] | U2 | line B, control | CH3 |
| 5 | GPIO0_D[4] | Y2 | second reference, for skew and noise | CH4 |
| 12 | GND | | ground | |

All four are in bank 6D. **Pin 11 is 5 V**, next to the ground pin.

## 3. Preserving the line

Reference build, line placed by a region close to bank 6D:

```tcl
set_instance_assignment -name PARTITION line_a -to u_hrpwm|u_line_a
set_instance_assignment -name PLACE_REGION "<x0 y0 x1 y1>" -to u_hrpwm|u_line_a
set_instance_assignment -name RESERVE_PLACE_REGION ON -to u_hrpwm|u_line_a
set_instance_assignment -name CORE_ONLY_PLACE_REGION ON -to u_hrpwm|u_line_a
```

Export it once, and use the file in every later build:

```sh
quartus_cdb <project> -c <revision> --export_partition line_a --snapshot final --file hrpwm/line_a.qdb
```
```tcl
set_instance_assignment -name QDB_FILE_PARTITION hrpwm/line_a.qdb -to u_hrpwm|u_line_a
```

An exported file and not just `PRESERVE final`: that one lives in the
project's `qdb/` directory, which is not in git and goes with a clean build.

- The file belongs to one device and one Quartus version. **Use 26.3.0 for
  all builds**; 26.3.1 is installed too.
- With the file in use, changes to the line's VHDL have no effect. The build
  check has to report which `.qdb` was used (its SHA-256).

## 4. Measurements

**a. Timing model, each build.** A `quartus_sta` script writes every tap's
delay from launch register to partition output, and the route to the pin, to
a JSON file. It runs in seconds on the finished build.

**b. Meter inside the FPGA, each build.** Delay of every tap, rise and fall.
About 3 ps rms on Titanium; the noise here comes from repeated runs.

**c. ADP3450.** Its 100 MS/s is enough because thousands of periods are folded
together. On Titanium that gave about 9 ps rms an edge.

1. Both probes on one pin: skew between channels.
2. Move an edge by one 600 MHz clock: must read 1667 ps.
3. Sweep all taps, then calibrated positions in small steps, against CH1.
4. The PWM period is not a whole number of samples (about 5.008 us), and edges on
   different channels are hundreds of ns apart.

The scope shows mean edge positions. It **cannot show the jitter of single
edges**, and the PLL's may be larger than a tap: the data sheet allows 600 ps
peak to peak on an ordinary I/O pin.

## 5. The preservation experiment

| Build | Rest of the design | Line A | Line B |
|---|---|---|---|
| R | reference | compiled, exported | compiled |
| 1 | same, other seed | from `.qdb` | compiled |
| 2 | blinkers and registers changed | from `.qdb` | compiled |
| 3 | much added logic, also beside the line | from `.qdb` | compiled |
| R again | reload of R | noise floor of the method | |

| Check | Line A passes when |
|---|---|
| Timing model | every tap the same as in R, to the ps |
| Meter | change of taps from R no larger than R against its own reload |
| **R's table used in builds 1..3** | **error on the scope the same as in R, within the noise, after one offset an edge** |
| Offset to the pin | reported, not judged: this is the part outside the partition |

Line B's numbers go beside each. Build 3 matters most: the partition fixes
the wires, but not the supply noise and heat from the logic around it.

## 6. Phases

| Phase | Work | Needs from the user | Go on when |
|---|---|---|---|
| 1 trial | the two lines and a small test top, no HPS: synthesis, fit, tap delays from the model | OK for a build | 600 MHz met, line longer than 1667 ps at the fast corner, no gap over about 60 ps in the sorted taps |
| 2 partition | export, import with another seed, compare in the model | OK for builds | line A identical |
| 3 design | HDL, testbenches, registers from address 64 up, the new pins | - | simulation passes |
| 4 board | image bundle, meter, first sweep | OK for builds; header free; scope connected | the 1667 ps check reads right |
| 5 experiment | builds R, 1, 2, 3 and their measurements | OK for each build | section 5's table filled in |
| 6 report | `docs/de25_nano_hrpwm.md`, plots | - | |

Phases 1 and 2 answer most of question 1 without touching the board.

## 7. Risks

| Risk | What then |
|---|---|
| look-ahead makes gaps in the taps | sort by measured delay; else two chains, one offset by half a gap; else a chain that uses only part of each LAB |
| 600 MHz not met with 160 launch registers | 500 MHz and a longer line |
| the partition's clock arrival differs between builds | shows in the meter against the marker; fix the clock with a region or back-annotation |
| the offset to the pin changes too much | keep it as a trim measured per build, or preserve the root partition as well |
| PLL settings do not take effect in an HPS-first core load | found in phase 4; load the whole image instead |
| the PWM outputs switch at 10 MHz while calibrating | nothing but probes on JP1 |

Not covered: temperature and supply drift (the slow model differs by about
25 % between 0 and 100 °C, so a real product has to recalibrate or
compensate), other chips, and a real power stage.

## 8. Results of phases 1 and 2 (2026-12-24, timing model, Quartus 26.3.0)

Sources in `hrpwm/`: `carry_line.vhd`, `read_taps.tcl` (all taps out of a
finished build, 5 s), `analyse_taps.py`, `table_transfer.py`; the trial in
`hrpwm/trial/` (`preservation.sh <build dir>`: four builds, about 6 min). The
trial has two lines and shift registers, no HPS and no PLL.

**The line** (420 bits, 600 MHz, registers met at every corner):

| Corner | Length | Mean step, taps sorted | Largest gap | Nearest tap, rms |
|---|---|---|---|---|
| Slow 0 C | 4.3..4.5 ns | 10 ps | 47..64 ps | 6.4..8.6 ps |
| Slow 100 C | 4.1..4.2 ns | 9.5 ps | 45..67 ps | 6.2..8.3 ps |
| Fast 0 C | 1.8..1.9 ns | 4.4 ps | 35..51 ps | 3.5..4.4 ps |

- The carry does look ahead: 203 ps for a LAB of 20 bits against about 500 ps bit
  by bit. The taps of neighbouring LABs overlap and are not in order; sorted
  they are finer than a bit's delay.
- The limit of 60 ps for the largest gap is missed by up to 8 ps in places.
- A chain does not go above row 48 beside bank 6D: a region up to Y53 with a
  420 bit chain was refused by the fitter.
- Minimum pulse width fails (-0.55 ns): the pad and its path delay falling edges
  1.03 ns more than rising ones, as the trial takes 600 MHz from a pin. To
  be checked again with the PLL.

**The partition.** Line A from the reference's `.qdb` (428 kB), line B compiled
again; V1 another seed, V2 500 and V3 15000 bits of other logic (20 % of the
device). Slow 0 C, rises:

| Against the reference | A: V1 | V2 | V3 | B: V1 | V2 | V3 |
|---|---|---|---|---|---|---|
| Launch registers moved, of 420 | 0 | 0 | 0 | 418 | 418 | 418 |
| Taps after a common offset, rms | 4.8 ps | 3.9 ps | 4.3 ps | 150 ps | 133 ps | 133 ps |
| Common offset inside the line | -14 ps | -14 ps | -14 ps | -34 ps | -31 ps | -45 ps |
| Offset of the route to the pin | 0 | 0 | +55 ps | +4 ps | -5 ps | +120 ps |
| **Error with the reference's table, rms** (reference: A 7.3, B 6.9) | **8.9 ps** | **8.6 ps** | **8.0 ps** | 166 ps | 144 ps | 128 ps |

Over all corners and both edges the reference's table gives line A 4.2..9.8 ps
rms (at most 47 ps) in the other builds, and line B 69..166 ps.

- **The partition keeps the line, but not to the picosecond**, which the plan
  asked for. The carry chain is identical in all 420 taps. The launch nets use the same
  kinds of wires in the same order, but the model gives some of them (mostly
  V4) another delay, by up to about 30 ps. Most likely this is coupling from
  wires routed beside them [E].
- Its size is that of the Titanium line's change from build to build (5..9 ps rms,
  measured), so the board has to show what is real of it.
- Possible remedies, if it matters: leave the taps with such wires out of the
  table, or keep more room free around the line.
