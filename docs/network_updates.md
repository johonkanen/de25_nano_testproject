# Updating the DE25-Nano over the network - recipes

Every update is a signed [RAUC](https://rauc.io) bundle (`.raucb`), made
with `linux/tools/make_bundle.py` and installed with
`linux/tools/deploy_bundle.py` (or the web GUI's **Update** card). How it
is built and why: [plan_rauc.md](plan_rauc.md) - the DE25-Standard's design
(`~/dev/de25_std_testproject/docs/agilex5_network_update.md`), ported.

| what changed | bundle | reboot | if it goes wrong |
|---|---|---|---|
| web GUI (`linux/webapp/`) | `make_bundle.py gui` | no (the GUI restarts) | the supervisor reverts to the previous release |
| FPGA fabric logic (VHDL, registers) - same pins, HPS, DDR, Quartus | `make_bundle.py core` | no (~2 s pause) | the previous core is loaded back |
| anything else: HPS IP, pinout, DDR, Quartus version, SPL, U-Boot, kernel, device tree, root filesystem | `make_bundle.py image` | yes, into the other application image (P1 <-> P2) | the watchdog falls back to the image that ran before |

The board refuses a bundle whose signature does not chain to its CA, whose
content does not match its dm-verity hash tree, or that is for another
board (`compatible=de25-nano`; the DE25-Standard's say `de25-std`).

Not over the network: the factory image and its rootfs (JTAG and the SD
card only, on purpose - it is what always works).

## Once: a board that can take updates

The board needs the A/B QSPI layout (factory, P1, P2), the matching SD card
(a rootfs per image, `/data`), RAUC and its CA, and the update token. From
a fresh checkout (the builds take a while - Quartus needs a lot of memory,
close other big programs):

```bash
# 1. FPGA (HPS-first, RSU watchdog setting are the defaults)
quartus_sh -t build_de25_nano_uart.tcl
quartus_ipgenerate de25_nano_uart -c de25_nano_uart --run_default_mode_op
./write_build_id.sh
quartus_syn de25_nano_uart && quartus_fit de25_nano_uart && quartus_sta de25_nano_uart && quartus_asm de25_nano_uart

# 2. boot software, kernel (dm-verity for RAUC), rsu_client
CROSS_TOOLCHAIN=<dir with bin/aarch64-none-linux-gnu-gcc> ./linux/build_de25_nano_linux.sh

# 3. RAUC for the board and this PC (docker), the keys (once; shared with the DE25-Standard)
./linux/build_rauc.sh
./linux/tools/rauc_keys.sh

# 4. QSPI image (A/B RSU layout), core + manifest, application image
./linux/make_jic.sh

# 5. SD card image (docker for the rootfs base), keeping ~/.de25web_token and ~/.de25_nano_mac
./linux/tools/make_sdcard_image.sh
```

Install:

1. program QSPI: `quartus_pgm -c "DE25-Nano [1-1-iface0]" -m jtag -o "pvi;linux/build_output/de25_nano.jic"`
   (cable name from `jtagconfig`). **Check it says "Successfully performed
   operation(s)"** - a failed erase leaves the flash unbootable; program
   again. JTAG programming stops the HPS: anything written on the board in
   the seconds before is lost unless it was synced;
2. power-cycle; write the card: `python3 linux/tools/sd_recover.py` (from
   U-Boot over TFTP), or with a card reader;
3. power-cycle. The console stays silent until U-Boot has loaded the FPGA
   core (the UART runs through the fabric), then `rootfs mmc 0:3` and
   `root=/dev/mmcblk0p3` (P1's rootfs).

The token: `~/.de25web_token` on the PC = `/opt/de25web/token` on the board
(`make_sdcard_image.sh` puts it there; without the file it makes a new one
and says where). The tools read it from that file, or `--token` /
`DE25WEB_TOKEN`. The MAC: `~/.de25_nano_mac`, kept across re-imaged cards.

Check: `python3 linux/tools/deploy_bundle.py --status` -> `image P1,
'confirmed 0x00400000 ..'`, P1 priority 1 and running, P2 `[disabled]`
(empty until the first image bundle). On the board `rauc status`: booted
`rootfs.0`.

All tools default to `--host 192.168.20.222`: the board is cabled straight
to the PC's USB Ethernet adapter (192.168.20.25), no gateway - see
[../linux/README.md](../linux/README.md#networking).

## Recipe A - a new GUI release

```bash
# edit linux/webapp/ (bump linux/webapp/VERSION)
python3 linux/tools/make_bundle.py gui && python3 linux/tools/deploy_bundle.py
```

The board installs the release on test and restarts the GUI;
`deploy_bundle.py` checks the board id through it and confirms it, and the
install succeeds. Not confirmed within 120 s (or crashing): the board
reverts to the previous release by itself and `rauc install` fails. Back by
hand: the GUI's "Roll back" button, or `POST /api/update/rollback` with the
token.

## Recipe B - new FPGA logic, Linux keeps running

For changes inside the fabric - anything that keeps the pins, the HPS and
DDR configuration and the Quartus version.

```bash
./write_build_id.sh                         # new build id (register 19)
quartus_syn de25_nano_uart && quartus_fit de25_nano_uart && quartus_sta de25_nano_uart && quartus_asm de25_nano_uart
./linux/make_jic.sh                         # writes the core + its manifest (de25_nano.core.{rbf,json})
python3 linux/tools/make_bundle.py core && python3 linux/tools/deploy_bundle.py
```

The register traffic pauses for ~2 s (the console too); the LED, fan and
blinker registers are written back after the load. The core is copied to
the card as `de25_nano_<image>.core.rbf`, so the next power-on keeps it.
GUI and core can go in one bundle: `make_bundle.py gui core` (the GUI is
activated first).

Refused (`rauc install` fails, nothing changed) when:

| message | meaning / what to do |
|---|---|
| `does not fit the first stage in QSPI: periphery ...` | pins, HPS or DDR changed - use recipe C |
| `the installed core has no manifest` | the board's core came from an old card or the `.jic` alone - write a card from `make_sdcard_image.sh` |
| `a core for 'de25-std'` | a DE25-Standard core |
| `already running` (exit 0) | that build runs already |

If the new core loads but fails its checks (board id, build id), the
previous one is loaded back and the install fails.

Note: this updates the running image's core on the card and in
`/lib/firmware/rsu/<image>`; the QSPI copy (`CORE.<image>`, used when the
card has none) stays as the last `.jic` or image bundle wrote it.

## Recipe C - a whole new image, with automatic fallback

Everything in one bundle: the QSPI application image (first stage + SPL),
its U-Boot, its FPGA core, and the root filesystem with its kernel and DT.

```bash
# changed U-Boot/SPL/kernel/DT? first: ./linux/build_de25_nano_linux.sh
# changed the HPS IP? regenerate it explicitly first:
#   quartus_ipgenerate --generate_ip_file --ip_file=hps/ip/hps_subsys/agilex_hps.ip \
#     --synthesis=verilog --clear_ip_generation_dirs de25_nano_uart -c de25_nano_uart
./write_build_id.sh
quartus_syn de25_nano_uart && quartus_fit de25_nano_uart && quartus_sta de25_nano_uart && quartus_asm de25_nano_uart
./linux/make_jic.sh                         # also the application image de25_nano_app.rpd
./linux/tools/make_sdcard_image.sh          # also build_output/rootfs.ext4
python3 linux/tools/make_bundle.py image && python3 linux/tools/deploy_bundle.py
```

What happens: RAUC picks the slot group that is not running (P2 while P1
runs, and the other way round), marks it bad - the SDM disables that image,
so a power cut from here on boots the running one - writes its rootfs, then
its QSPI image through the bundle's install hook (`fpga_access.py
install_rsu`: slot erased, U-Boot and core, the card files, the image last,
verified), and makes it the top priority. The board reboots into it;
`rsu-confirm` waits until the GUI answers with the board id read over
LWH2F, then confirms the image (and `rauc status mark-good`).
`deploy_bundle.py` follows the reboot until then. If that does not happen
within 300 s of boot - or the image hangs - the watchdog makes the SDM load
the other application image instead, and `deploy_bundle.py` reports the
fallback.

Then the board runs the image from before. Fix the design, build a new
bundle and install it again: it goes into the failed slot, and the failure
record is cleared when it is made primary.

## Checking the state

```bash
python3 linux/tools/deploy_bundle.py --status   # GUI, core, image, P1/P2, the last install
curl -s http://192.168.20.222/api/bundle          # the last rauc install: rc, log
curl -s http://192.168.20.222/api/rsu             # images, confirmation, failures
```

On the board (console, `/dev/serial/by-id/usb-TERASIC_DE25-Nano_*-if03-port0`, 115200):

```sh
rauc status                             # booted slot, P1/P2 good/bad, the artifacts
rsu_client --log                        # current / failed image, state, retries
cat /run/rsu-confirm                    # confirmed / waiting / failed / factory
/usr/lib/rauc/bootloader get-primary
dmesg | grep 'rsu-confirm\|FPGA core\|eth-watchdog'
```

## Recovery

| situation | do |
|---|---|
| fell back to the other image | it runs and answers; install a fixed image bundle (it goes into the failed slot) |
| another image by hand | `echo <offset> > /sys/devices/platform/stratix10-rsu.0/reboot_image; reboot` (P1 0x400000, P2 0x700000, factory 0x220000) |
| an image install was cut short (power, network) | that slot is disabled, the other image boots; install again |
| a core update failed | the previous core is back (or, after a hang/power cut, put back at the next start of `fpga_access.py`) |
| no network after a reboot | `eth-watchdog` bounces eth0 within ~15 s of boot, ~90 s later on; or on the console `ip link set eth0 down; ip link set eth0 up` |
| the board hangs, JTAG times out | power-cycle (a damaged core can hang the SDM - the checks exist for that) |
| nothing boots | program the `.jic` over JTAG (check the result), write the card with `sd_recover.py` |

## Rules of thumb

- Check every programming/upload result before power-cycling.
- Never load a core or image with a manifest made to match a damaged file -
  a damaged core hung the SDM.
- `reboot` after a JTAG `.sof` load does not come back (the SPL came over
  JTAG); power-cycle instead. After a power-on boot `reboot` works.
- Test reboot loops only with the current inittab (processes stopped before
  the root filesystem goes read-only) - an unclean shutdown loop broke the
  ext4 journal once.
