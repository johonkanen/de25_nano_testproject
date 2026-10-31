# linux/ — Linux for the DE25-Nano

> **Current boot flow: [docs/linux_boot.md](../docs/linux_boot.md)** - Altera
> upstream ATF 2.14.1, U-Boot 2026.04 (also in QSPI, as a fallback) and
> Linux 6.18.20, `extlinux.conf` on the card
> (no manual `booti` / `saveenv`), the SD card written over TFTP with
> `tools/sd_recover.py`. The sections below are the bring-up history and
> still accurate on the hardware facts; their manual boot commands are no
> longer needed.

> ✅ **Booted to a live root shell on hardware** — real QSPI cold boot
> (SPL) → ATF BL31 → U-Boot → Linux 6.12.11 (Terasic's own kernel fork),
> toybox userspace, over the HPS UART1 console. See
> [Session status](#session-status) below.
>
> ✅ **A real, persistent rootfs is also hardware-confirmed**: Alpine
> Linux on a second SD card partition (ext4, mounted directly as root, no
> initramfs) — real dynamic linking (musl libc) and a working `apk`
> package manager, boots fully unattended (networking, hostname, and NTP
> time sync all self-configure). See
> [Real rootfs (Alpine Linux)](#real-rootfs-alpine-linux) below.

Unlike [`de25_std_testproject/linux/`](../../de25_std_testproject/linux/README.md)
(which had to detour through upstream `altera-fpga` forks before finding a
board-specific U-Boot fork was necessary), this goes straight to
**Terasic's own dedicated DE25-Nano branch on all three repos** — ATF,
U-Boot, and the kernel. That combination booted on real hardware essentially
first try, aside from one already-known ATF bug (patched automatically by
the build script).

## Files

| file | what |
|------|------|
| `build_de25_nano_linux.sh` | orchestrator — toolchain, ATF, U-Boot, kernel, toybox initramfs, `sdcard.img` |
| `make_jic.sh` | combines the SPL with `output_files/de25_nano_uart.sof` into a QSPI `.jic` |
| `tools/make_sdcard_image.sh`, `tools/alpine_rootfs_config.sh`, `tools/make_rootfs_base.sh` | the SD card image, without root: the A/B layout of [docs/plan_rauc.md](../docs/plan_rauc.md) (FAT, a rootfs per QSPI image, `/data`) and `build_output/rootfs.ext4` for image bundles — see [Real rootfs](#real-rootfs-alpine-linux) |
| `tools/sd_recover.py` | writes the card from U-Boot over TFTP |
| `tools/nano_link.sh` | the direct Ethernet cable to the board inside WSL: attach the USB adapter, 192.168.20.25 — see [Networking](#networking) |
| `tools/push_to_nano.py` | pushes/runs a file on the board over the network, driven from the serial console — see [Writing and running your own software](#writing-and-running-your-own-software) |
| `webapp/` | the board's web GUI (board drawing, LED blinker picker, fan) — see [webapp/README.md](webapp/README.md) |
| `board/de25web-supervisor.sh` | runs the web GUI on the board, reverts a GUI update that fails its test |
| `tools/install_webapp.py` | one-time web GUI install on a running board (serial console) |
| `build_rauc.sh` | RAUC 1.15.2, static, for the board and this PC (docker; `build_output/rauc/`) |
| `board/rauc/` | the board's RAUC: `system.conf` (A/B slot groups P1/P2, repositories `gui`, `core`), `post-install`, `bootloader` (boot backend on `rsu_client`), `image-hook` |
| `tools/rauc_keys.sh` | the development CA and signing key, once, in `~/.de25_rauc_keys` (never in the repo; shared with the DE25-Standard - `compatible` keeps the boards apart) |
| `tools/make_bundle.py`, `tools/deploy_bundle.py` | a signed bundle (`gui`, `core`, `image`) and its install over HTTP - every update over the network ([docs/network_updates.md](../docs/network_updates.md)) |
| `tools/supervisor_test.py`, `tools/rauc_handler_test.py`, `tools/rauc_backend_test.py` | host tests (busybox, `--sim`, stand-ins for `rsu_client` and `rauc install`) |
| `tools/gui_test.py` | drives the web GUI in headless Chromium (board or `fpga_web.py --sim`) |

## Prerequisites

Linux host, internet, ~15 GB free, and:
```
git wget xz-utils bc bison flex libssl-dev python3 mtools dosfstools
```
Quartus in `PATH` (for the `quartus_pfg` JIC step).

| env | for |
|-----|-----|
| `CROSS_TOOLCHAIN=<dir>` | use an existing toolchain (dir with `bin/aarch64-none-linux-gnu-gcc`) instead of downloading |
| `MTOOLS_BIN=<dir>` | where `mformat`/`mcopy` live if `mtools` isn't installed system-wide |
| `SOF=<path>` | override the `.sof` in `make_jic.sh` (default `output_files/de25_nano_uart.sof`) |

## Build

```bash
# 1. FPGA - build the fabric+HPS design with the QSPI fixes (see repo root
#    README and build_de25_nano_uart.tcl — QSPI_OWNERSHIP HPS and
#    HPS_INITIALIZATION "HPS FIRST" MUST be set, or SPL hangs forever on
#    its first QSPI register read)
quartus_sh -t build_de25_nano_uart.tcl
quartus_syn de25_nano_uart && quartus_fit de25_nano_uart && quartus_asm de25_nano_uart

# 2. Linux
./linux/build_de25_nano_linux.sh

# 3. QSPI image
./linux/make_jic.sh
```

Outputs in `linux/build_output/`:

| file | ~size | from |
|------|------:|------|
| `bl31.bin` | 60 KB | ARM Trusted Firmware, Altera `socfpga_v2.14.1` |
| `u-boot.itb` | ~1 MB | U-Boot proper (FIT, contains BL31) |
| `spl/u-boot-spl-dtb.hex` | ~700 KB | first-stage loader → goes in the `.jic` |
| `Image` | ~47 MB | Linux kernel 6.18.20 (Altera `socfpga-6.18.20-lts`) |
| `socfpga_agilex5_de25_nano.dtb` | 24 KB | Terasic's own device tree for this exact board |
| `initramfs.cpio` | ~7 MB | toybox `mkroot` rootfs (architecture-generic, reused as-is from `de25_std_testproject`) |
| `sdcard.img` | 96 MB | FAT32: `u-boot.itb` + `Image` + `.dtb` + `initramfs.cpio` |
| `de25_nano.jic` | 16 MB | SPL + bitstream, for QSPI |

## Boot media

Like the Standard board: **SPL + bitstream go in QSPI**, **kernel + rootfs
go on the SD card**.

1. Write `sdcard.img` to the SD card:
   ```bash
   sudo dd if=linux/build_output/sdcard.img of=/dev/sdX bs=1M status=progress conv=fsync && sync
   ```
   (On WSL2: forward a USB SD card reader with `usbipd attach --wsl
   --busid <id>` first, same pattern as the USB-Blaster — see the repo
   root README's WSL2 section.)
2. Program the `.jic` (board on JTAG):
   ```bash
   quartus_pgm -c 1 -m jtag -o "pvi;linux/build_output/de25_nano.jic"
   ```
3. Insert the SD card into the board, power-cycle (MSEL should already be
   set for QSPI/AS boot — same setting used for the working `de25_nano_uart.sof`
   JTAG-loadable image; see the repo root README's [HPS](../README.md#hps)
   section for the switch table if you need to change it).
4. Console on HPS UART1 @ 115200. Since commit `247409b` it is routed
   through the fabric onto the board's main USB serial port: interface 3 of
   the DE25-Nano's USB device,
   `/dev/serial/by-id/usb-TERASIC_DE25-Nano_*-if03-port0` (the `ttyUSB`
   number moves with whatever else is plugged in). The serial tools here
   default to it.

Boot flow: SDM → SPL (QSPI, DDR init) → ATF BL31 + U-Boot proper (loaded
from the SD card's FAT partition) → U-Boot prompt → manual `booti` (below)
→ Linux → toybox shell.

### Boot commands

Terasic's default `distro_bootcmd` doesn't know where our images are (it
tries QSPI/NAND script sources first, which fail harmlessly) and lands at
an interactive prompt. From there:

```
fatload mmc 0:1 0x82000000 Image
fatload mmc 0:1 0x86000000 socfpga_agilex5_de25_nano.dtb
fatload mmc 0:1 0x90000000 initramfs.cpio
booti 0x82000000 0x90000000:${filesize} 0x86000000
```

**Use `${filesize}` literally** (U-Boot sets it after each `fatload` to the
exact byte count read) — don't hardcode the initramfs size by hand, it's
easy to mistype a hex value.

You'll see `Initramfs unpacking failed: invalid magic at start of
compressed archive` during every boot regardless — this `initramfs.cpio`
is a plain, uncompressed cpio archive (toybox's `mkroot` doesn't gzip it),
so the kernel's compression-format auto-detection fails to match any
codec's magic bytes before falling back to unpacking it directly as raw
cpio, which succeeds. Harmless, not a sign anything's wrong.

Default `bootargs` (`console=ttyS0,115200 initrd=0x90000000 root=/dev/ram0
rw init=/sbin/init ramdisk_size=10000000 earlycon panic=-1 nosmp
kvm-arm.mode=nvhe`) already matches this initramfs-based boot — no need to
change it.

**Never `saveenv` / `env save` a `bootcmd`.** This U-Boot keeps its
environment in `uboot.env` on the FAT partition (`CONFIG_ENV_IS_IN_FAT`),
and a saved one replaces the built-in boot command - the one that boots
each QSPI image's own rootfs (`rsu running_slot` -> `mmc 0:2/3/5`,
docs/plan_rauc.md). A saved `bootcmd` would pin every image to one rootfs
and break the A/B updates without any error. The card from
`make_sdcard_image.sh` has no `uboot.env`; if one turns up, delete it
(`fatrm mmc 0:1 uboot.env` from U-Boot, or `env default -a` and reset
without saving). The manual commands above are for a toybox bring-up only.

## Real rootfs (Alpine Linux)

Swaps the in-RAM toybox rootfs for a real, persistent one: Alpine Linux
(aarch64) on a second SD card partition (ext4), mounted directly as root
- no initramfs at all. Unlike toybox, Alpine has **real dynamic linking**
(musl libc) and `apk`, a working package manager - `apk add <anything>`
just works once networking is up.

### The card

`linux/tools/make_sdcard_image.sh` builds the whole card as one image
(`build_output/sdcard_alpine.img.gz`), without root; write it with
`linux/tools/sd_recover.py` (from U-Boot over TFTP) or `dd`. The layout is
the A/B one of [docs/plan_rauc.md](../docs/plan_rauc.md):

| partition | what |
|---|---|
| p1 FAT | each QSPI image's `u-boot_<slot>.itb` and `de25_nano_<slot>.core.rbf`, a fallback kernel + `extlinux.conf` |
| p2 | the factory image's rootfs |
| p3 | P1's rootfs (RAUC `rootfs.0`) |
| p5 (in p4) | P2's rootfs (RAUC `rootfs.1`) |
| p6 (in p4) | `/data`: the web GUI, token, MAC, address, each image's core, RAUC's state |

All three rootfs slots get the same image (`build_output/rootfs.ext4`,
Alpine + python3 + e2fsprogs, built in docker by `make_rootfs_base.sh`).
U-Boot boots the rootfs of the image the SDM started: its `/boot/Image`
and DT, `root=/dev/mmcblk0pN` (`build_de25_nano_linux.sh`'s boot command).
No `saveenv` needed. The minimal hand-written `/etc/inittab` (no `openrc`)
mounts `/proc`/`/sys`/`/data`, runs `rc.local`, then spawns a login-free
shell on `ttyS0`. `BOARD_IP`, `BOARD_GW` override the address.

### There's no RTC

`date` starts at the Unix epoch every boot (no battery-backed clock on
this board) - `rc.local` runs `ntpd -q -n -p pool.ntp.org` in the
background once the gateway answers, so only after networking is up.
RAUC checks bundle certificates at the bundle's signing time
(`use-bundle-signing-time=true` in `board/rauc/system.conf`), so an
install does not depend on the clock.

## Writing and running your own software

**On the toybox rootfs** there's **no dynamic linker or shared libraries
at all** (`/lib` doesn't exist — `/bin/sh` is a symlink straight to the
static `toybox` binary). Anything you build **must be statically
linked**, or it fails to run with a confusing "no such file or directory":

```bash
export PATH=/home/jari/dev/de25-nano.sdmmc/gcc-arm-11.2-2022.02-x86_64-aarch64-none-linux-gnu/bin:$PATH
aarch64-none-linux-gnu-gcc -static -o myprogram myprogram.c
```
(any `aarch64-none-linux-gnu-*` cross toolchain works — this is just the
one already downloaded by `build_de25_nano_linux.sh`.)

**On the [Alpine rootfs](#real-rootfs-alpine-linux)**, normal dynamic
linking works, so cross-compiling isn't even necessary if you'd rather
not: `apk add gcc musl-dev` on the board itself and compile natively. The
push workflow below works unchanged either way — `nc` is present in both
rootfs's.

### Networking

**The board is cabled straight to the PC** (2026-10-31): no switch, no
router, no internet. The PC's side is a USB Ethernet adapter (ASIX AX88179,
USB 0b95:1790), **passed to WSL** with usbipd, at 192.168.20.25/24; the
board is **192.168.20.222/24, no gateway**
(`make_sdcard_image.sh` defaults; `BOARD_IP`, `BOARD_GW`, `BOARD_PROBE`
override them, kept in `/etc/de25/net` on the board). Consequences:
- `eth-watchdog` probes the PC (`BOARD_PROBE`) with ARP: Windows' firewall
  drops pings on its "Public" networks, which a direct cable is, but always
  answers ARP. A gateway probe that never answered bounced eth0 every ~104 s.
- No NTP: the clock stays at 1970 (there is no RTC either). RAUC checks
  bundle certificates at their signing time, so updates do not mind.
- **`linux/tools/nano_link.sh`** after every WSL restart or replug:
  attaches the adapter (`usbipd bind --busid <id>` once before, as Windows
  administrator), gives it 192.168.20.25/24, and lets `sd_recover.py`'s
  TFTP server use port 69 until the next WSL restart. It asks for sudo.
- With the adapter in WSL, traffic goes both ways with no Windows firewall
  in between, and `sd_recover.py` serves TFTP from WSL itself. With the
  adapter left to Windows ("Ethernet 3", same address), WSL still reaches
  the board through Windows' NAT, the board cannot reach WSL, and
  `sd_recover.py` falls back to Windows Python for TFTP.

The old toybox notes below (192.168.1.x, from when the board was on the
LAN):

There's no DHCP client in this toybox build, and WSL2's own virtual
network can't be reached *from* the LAN — so the board uses a static IP,
and files get pushed *from* the host, not the other way around.

**This is now baked into `/init`** (`build_de25_nano_linux.sh` patches
mkroot's stock QEMU-oriented network setup automatically), so it comes up
with a working IP on every boot with no manual steps:
```
ifconfig eth0 192.168.20.222 netmask 255.255.255.0 up
```
If your LAN's subnet differs, edit the two `sed` replacement lines in
`build_de25_nano_linux.sh`'s toybox section (search for `192.168.1`) before
building, or just re-run the same `ifconfig`/`route` commands by hand at
the shell with your own values - confirm reachability from the host with
`ping <IP>` either way.

`toybox`'s rootfs has `nc`/`wget`/`ftpget`/`httpd` but no `scp`/`ssh`. The
working transfer direction is host → board (the board can't reach WSL2's
private NAT'd address): the board listens (`nc -l -p PORT > file`), the
host connects and pushes (`nc <board-ip> PORT < file`).

[`tools/push_to_nano.py`](tools/push_to_nano.py) automates this over the
serial console (there's no other way to start the listener remotely) —
verified end to end with a real cross-compiled binary:
```bash
python3 linux/tools/push_to_nano.py ./myprogram /tmp/myprogram --run
```
Drops the file at `/tmp/myprogram` on the board and (with `--run`) chmods
it executable and runs it, streaming its output back over the same serial
connection. Needs `pip install pyserial`. `--serial`, `--nano-ip`, and
`--port` override the defaults if yours differ.

## Session status

Real QSPI cold boot (SPL, confirmed via `Reset state: Cold`) through the
whole chain using Terasic's own de25-nano forks, after applying the
`config_ddr_size` ATF bug fix (hardcoded to 2GB — same bug independently
found and fixed in `de25_std_testproject` and in the `freertos-socfpga`
QSPI work; this board's LPDDR4 is 1GB) — a `sed` in
`build_de25_nano_linux.sh` itself.

Two more fixes (`arm-trusted-firmware.patch` and `u-boot-socfpga.patch`,
in git history up to commit `b2351c3`, `linux/patches/`) were found while
chasing a permanent LWH2F-bridge freeze, but **neither was needed** — both were proven unnecessary
(hardware-confirmed on 2026-09-10: reverted both, rebuilt BL31 + U-Boot
SPL from pristine upstream sources, still booted cleanly with LWH2F
fully working across two independent power cycles) once the real root
cause was fixed on the FPGA side instead. `linux/patches/README.md` in
that commit says what they did; see also
[docs/de25_nano_lwh2f_bringup.md](../docs/de25_nano_lwh2f_bringup.md)
for the full investigation.

This also depends on `QSPI_OWNERSHIP SDM` + `HPS_INITIALIZATION
"AFTER INIT_DONE"` in `build_de25_nano_uart.tcl` (the FPGA project, not
this directory) — **not** `QSPI_OWNERSHIP HPS` + `HPS_INITIALIZATION
"HPS FIRST"`, which was tried first and fixed the original QSPI-cold-boot
hang but broke LWH2F and the ethernet PHY as a side effect. See
[docs/de25_nano_lwh2f_bringup.md](../docs/de25_nano_lwh2f_bringup.md) for
the full story.

Full boot trace (SPL → BL31 → U-Boot → kernel → shell):
- SPL: `LPDDR4: 1024 MiB`, `DDR: size check success`, `DDR: init success`
- SPL loads `u-boot.itb` from `mmc0` (SD), all FIT hashes (`board-0`,
  `atf`, `uboot`, `fdt-0`) verify OK
- BL31: `v2.12.0(release):de25_nano_revA_v1.0-dirty`
- U-Boot: `Model: SoCFPGA Agilex5 Terasic DE25-Nano`, `DRAM: 1 GiB`, `MMC:
  mmc0@10808000: 0`, EMAC (`eth0`, KSZ9031 PHY) probed
- Linux 6.12.11: `Machine model: SoCFPGA Agilex5 Terasic DE25-Nano`, SD
  card (`mmcblk0`, 29.1 GiB, partition table read), KSZ9031 Gigabit PHY
  driver bound, live toybox shell reachable and responsive over the
  serial console

Since then: the [Alpine rootfs](#real-rootfs-alpine-linux) boots
unattended, and Linux userspace reaches the fabric register file over
LWH2F (`mmap` of `/dev/mem` at `0x2000_0000`, no device-tree node needed) -
the [web GUI](webapp/README.md) is built on that.

## From here

- **FPGA loading from Linux**: the LED blinkers as partial bitstreams -
  [docs/partial_reconfiguration_plan.md](../docs/partial_reconfiguration_plan.md).
- **DT hardening**: nothing beyond what Terasic ships; a `uio` node for the
  LWH2F window would let the web GUI drop `/dev/mem`.
