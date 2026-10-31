# Plan: RAUC for the network updates

Move the DE25-Nano's network updates (GUI release, FPGA core, whole QSPI
image) onto signed [RAUC](https://rauc.io) bundles, and add the update the
board could not do: kernel, device tree and root filesystem over the
network. This ports the DE25-Standard's design, which is done and tested on
its board: `~/dev/de25_std_testproject/docs/plan_rauc.md` (the reasons, the
RAUC source findings, its board results) and
`~/dev/de25_std_testproject/docs/agilex5_network_update.md` (the how-to).
The DE25-Standard's RSU part was ported from here in the first place
(docs/remote_system_update_plan.md R0-R7), so the code is close.

Started 2026-10-31. The recipes: [network_updates.md](network_updates.md).

## Target layout (as the DE25-Standard)

| layer | RAUC object | installed by | reboot | rollback |
|---|---|---|---|---|
| GUI release | artifact repository `gui` (type `trees`) | post-install handler -> localhost `POST /api/update` -> the supervisor's test/confirm | no | the supervisor reverts to `previous` |
| FPGA core | artifact repository `core` (type `trees`) | post-install handler -> `fpga_access.py install_core` | no, ~2 s pause | `.prev` loaded back |
| whole image (QSPI image + its U-Boot + its core) and its rootfs | slot groups `P1` (`rootfs.0` + `qspi.0`) and `P2` (`rootfs.1` + `qspi.1`): A/B | `rauc install` into the group not running; `qspi.N` by the bundle's install hook (`fpga_access.py install_rsu`); `bootloader=custom` backend on `rsu_client` | yes | the SDM + watchdog fall back to the other application image, and below both to the factory image |
| factory image + its rootfs | `recovery.0`, read-only | JTAG / SD card, on purpose | | |

QSPI (16 MB MT25QU128, same as the Standard): the R1-R3b layout plus
`P2` 0x700000, `SSBL.P2` 0x800000, `CORE.P2` 0xE20000-0xF2FFFF, empty in
the `.jic`; nothing else moves (`make_jic.sh`, `AB=1`).

SD card (MBR): `p1` FAT 256 MB, `p2` factory rootfs, `p3` `rootfs.0` (P1),
`p4` extended: `p5` `rootfs.1` (P2), `p6` data (`/data`: GUI, token, MAC,
address, each image's core, RAUC's state and repositories). Slots 768 MB,
one 512 MB `rootfs.ext4` for all of them (RAUC grows it, `resize=true`).
U-Boot boots the running image's rootfs: `rsu running_slot` ->
`mmc 0:2/3/5`, `/boot/Image` + DT from there, `root=/dev/mmcblk0pN`; the
FAT's `extlinux.conf` is the fallback.

## What differs from the DE25-Standard

| | DE25-Standard | DE25-Nano |
|---|---|---|
| `compatible`, `BOARD`, manifests' `board` | `de25-std` | `de25-nano` |
| clock at boot | RTC (PCF85263A) | **no RTC**: 1970 until NTP. RAUC checks the certificates at the bundle's signing time (`use-bundle-signing-time=true` in `system.conf`), else every bundle would be "not yet valid" until NTP answers |
| board variant register 18 | `"STD\0"`, checked with the board id | none; `id_ok` is the board id alone |
| build outputs | `build/` (`build.sh`) | `linux/build_output/` (each script on its own) |
| address, token, MAC files | .223, `~/.de25web_token_std`, `~/.de25_std_mac` | .222, `~/.de25web_token`, `~/.de25_nano_mac` (new: the Nano's MAC was random per boot until now) |
| RAUC keys | `~/.de25_rauc_keys` | the same CA and signing key: `compatible` keeps the boards apart |
| QSPI reference clock | 400 MHz | 500 MHz (already in the DT) |

Retired with the port (as on the Standard): `POST /api/fpga`,
`POST /api/rsu`, `POST /api/update` from the network (it answers on
localhost only, for the handler), `deploy_web.py`, `deploy_fpga.py`,
`deploy_rsu.py` (their packing code is in `payloads.py`, the early-answer
request in `board_http.py`, `deploy_rsu.py --status` is
`deploy_bundle.py --status`), and `setup_alpine_rootfs.sh` (the card-in-a-
reader path of the old two-partition card; the card image is
`make_sdcard_image.sh`'s now). The page's three upload forms are one Update
card for `.raucb` files. GUI 1.7.0.

## Steps

1. **Code** (ported from the DE25-Standard, tested on the host):
   `linux/build_rauc.sh`, `linux/board/rauc/` (system.conf, post-install,
   bootloader, image-hook), `rauc_keys.sh`, `make_bundle.py`,
   `deploy_bundle.py`, `payloads.py`, `board_http.py`,
   `make_rootfs_base.sh`, the A/B `make_sdcard_image.sh` and
   `alpine_rootfs_config.sh`, the kernel options (`BLK_DEV_DM`,
   `DM_VERITY`, `CRYPTO_SHA256`) and U-Boot's per-image rootfs boot in
   `build_de25_nano_linux.sh`, `make_jic.sh` P2 + `board` in the core
   manifest, `make_rsu_bundle.py` `board`, `fpga_web.py` (`/api/bundle`,
   fsync'd releases, `BOARD`), `fpga_access.py` (`install_rsu` per slot,
   `images` in `rsu`, board checks), `rsu-confirm` (`rauc status
   mark-good`), the supervisor (empty-files revert), the page, the tests
   (`supervisor_test.py`, `rauc_handler_test.py`, `rauc_backend_test.py`).
2. **Builds** (each asked for first - the PC runs out of memory):
   `build_de25_nano_linux.sh` (kernel + U-Boot), `build_rauc.sh`,
   `make_jic.sh` (the A/B `.jic`; the
   current `.sof` is fine - no FPGA change is needed),
   `make_sdcard_image.sh` (docker for the rootfs base).
3. **On the board** (needs someone at the power switch): the `.jic` over
   JTAG, power cycle, the card with `sd_recover.py`, power cycle; then the
   DE25-Standard's tests:
   - cold boot: `u-boot_P1.itb`, `core de25_nano_P1.core.rbf from SD`,
     `rootfs mmc 0:3`, `root=/dev/mmcblk0p3`, rsu-confirm confirmed;
     `rauc status`: booted `rootfs.0`, P2 bad (empty);
   - GUI and core bundles; another CA, a flipped payload byte, a
     `compatible=de25-std` bundle, an unconfirmed GUI release: refused or
     rolled back, nothing changes;
   - an image bundle into P2, then into P1: reboot, confirmed;
   - `kill -KILL` rsu-confirm on a new P2: watchdog, the SDM loads P1;
   - a power cut during the rootfs write of an image install: the other
     image boots, the interrupted one is disabled;
   - an install right after a cold boot, before NTP (the no-RTC case).

## Status

| step | state |
|---|---|
| 1 code | done 2026-10-31, on the host: `rauc_backend_test.py` all pass, `supervisor_test.py` 9/9 (`wrong_board` sends a `de25-std` release), `rauc_handler_test.py` 7/7 (GUI confirmed and repeated, GUI unconfirmed -> reverted, refusals 403/400/409/501 and the old uploads, core refused/loaded/repeated, `deploy_bundle.py` end to end + a foreign CA refused, image marker, unknown repository), rerun with this repo's own RAUC build: all pass. `gui_test.py` against `--sim`: all but "core card: running build" (the sim's register 19 is 0; the last commit fails it the same way); `gui_test.py --bundle` ported (board only: the sim has no rauc). The `saveenv` advice in linux/README.md replaced by a warning, and `make_sdcard_image.sh` stops if a `uboot.env` is on the FAT (U-Boot's environment is in the FAT, and a saved `bootcmd` would override the per-image rootfs boot) |
| 2 builds | `build_rauc.sh` done 2026-10-31: RAUC 1.15.2 static, the board binary byte-identical to the DE25-Standard's (8.7 MB, runs under qemu); `build_de25_nano_linux.sh` done (dm-verity options and the per-image boot command checked in `.config`); FPGA moved to Quartus 26.3 (build 1793440672, HPS IP upgraded, same pinout, timing met) and the A/B `.jic` made from it with 26.3's `quartus_pfg` (P2/SSBL.P2/CORE.P2 in the map; the periphery hash now names both Quartus versions - 26.1.1 and 26.3 `quartus_pfg` gave different cores from one `.sof`); card done: `make_sdcard_image.sh` 3075 MB (149 MB gz), p1 FAT 256 MB + p2/p3/p5 768 MB + p6 512 MB, the three slots byte-identical to `rootfs.ext4`, `/data/de25/net` 192.168.20.222 / no gateway / probe 192.168.20.25, new kept MAC 02:de:25:e1:a4:a6, token kept, no `uboot.env`; `make_bundle.py gui`, `core`, `image` (46 MB) signed and checked with `rauc info` |
| 3 board | 2026-10-31 installed: card written with `sd_recover.py --no-boot` over TFTP from WSL (crc32 3285c61f, 3224371200 bytes, p1-p6 as planned), then the A/B `.jic` over JTAG from U-Boot (Quartus 26.3 `quartus_pgm`, verified), power cycle. Cold boot: `core de25_nano_P1.core.rbf from SD`, `rootfs mmc 0:3`, `root=/dev/mmcblk0p3`, `/data` = p6, eth0 192.168.20.222 without a default route, eth-watchdog arpings 192.168.20.25, `rsu-confirm` confirmed 0x00400000 after 12 s; `rauc status`: booted `rootfs.0` (P1) good, `rootfs.1` (P2) bad, `recovery.0` good, artifact repos empty; `rsu_client --log`: current 0x400000, no failure; `deploy_bundle.py --status`: GUI 1.7.0+397da7d-initial, core 1793440672 running = installed, P2 disabled. Tests without the power switch, 2026-10-31, `deploy_bundle.py`, board clock at 1970 throughout (no gateway, no NTP: the no-RTC case, `use-bundle-signing-time`): GUI bundle installed and confirmed (16 s); the same bundle again and the core bundle of the running build: "nothing to do" (3 s each); another CA: refused (`unable to get local issuer certificate`); `compatible=de25-std` GUI and core bundles from the DE25-Standard: refused (`Compatible mismatch`); a flipped payload byte in a release the board does not hold: refused (`cp: read error: I/O error` from dm-verity), GUI unchanged; a GUI release never confirmed (`--no-confirm`): reverted by the supervisor after 120 s, `rauc install` failed; `gui_test.py --reload-core --bundle` (GUI + core): all pass - it showed the Update card's install log widening the page, fixed in GUI 1.7.1 (caa91ca), installed by bundle, rerun clean. Power-switch tests, 2026-10-31: image bundle (46 MB) into P2: rootfs 42 s + resize, QSPI P2 7 s, reboot, P2 (`core de25_nano_P2.core.rbf from SD`, `rootfs mmc 0:5`, `root=/dev/mmcblk0p5`) confirmed at 11 s, 94 s from upload; back into P1: confirmed, 98 s; `pkill -KILL rsu-confirm` on a new P2 2 s into its boot: "watchdog did not stop!", the SDM loaded P1 (confirmed at 12 s), `rsu_client` FAIL IMAGE 0x700000, `rauc status` P2 bad, primary P1, `deploy_bundle.py` reported the fallback; power cut during the rootfs write of an install into P2: P1 booted and confirmed (root ext4 journal replayed, `/data` clean), P2 `[disabled]` and RAUC `bad`; the next install into P2: confirmed at 12 s, 104 s from upload, the failure record cleared. Core bundle with a new build (1793455138, Quartus 26.3, same periphery hash `b1fe4d34...`): loaded on the running board in 7 s, register 19 confirmed; an intact core whose manifest names another build id: loaded, the check failed (`build id 1793440672 after the load, the manifest says 1793440999`), the previous core loaded back, the install failed. All board tests done |

`linux/build_output/de25_nano.core.json` got the `board` field by hand for
the host tests (what `make_jic.sh` writes now); the core and its hashes are
unchanged.

Board findings (as on the DE25-Standard):
- A corrupt copy of a bundle whose artifact the board already holds
  "succeeds": RAUC skips that artifact without reading it, so dm-verity
  never sees the bad block. The flipped-byte test needs new content.
- After a revert, the GUI's `previous` points at the reverted release.
- `GET /api/bundle` shows the last install's log until the next install
  has run a while: a wait for a log line (the power-cut timing) must also
  check `"running": true`, else it matches the previous install's.
- `deploy_bundle.py --status` shows `build None` for an image the `.jic`
  wrote (only image bundles record their build).
