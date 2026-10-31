# RAUC network updates on the DE25-Nano - what was done

2026-10-31. The DE25-Nano now takes every update over the network as a
signed [RAUC](https://rauc.io) bundle: a GUI release, an FPGA core, or a
whole new image (QSPI application image + U-Boot + core + kernel, device
tree and root filesystem) into the A/B slot that is not running, with
automatic fallback. The design is the DE25-Standard's
(`~/dev/de25_std_testproject`), ported; this repository builds everything
itself, RAUC included.

This page is the record of the effort. How to use it:
[network_updates.md](network_updates.md). The plan, the step-by-step
status and the details: [plan_rauc.md](plan_rauc.md).

## What it gives

| update | bundle | reboot | if it goes wrong |
|---|---|---|---|
| web GUI | `make_bundle.py gui` | no | the supervisor reverts to the previous release |
| FPGA fabric logic (same pins, HPS, DDR, Quartus) | `make_bundle.py core` | no (~2 s pause) | the previous core is loaded back |
| anything else (HPS IP, Quartus version, SPL, U-Boot, kernel, DT, rootfs) | `make_bundle.py image` | yes, into the other image (P1 <-> P2) | the watchdog falls back to the image that ran before |

All three go in with `python3 linux/tools/deploy_bundle.py` or the GUI's
Update card. The board refuses a bundle that is not signed by its CA,
whose content does not match its dm-verity hash tree, or that is for
another board (`compatible=de25-nano`).

## The work, in order

| commit | what |
|---|---|
| `37cf510` | **The port** (code, host-tested): `linux/build_rauc.sh` (RAUC 1.15.2, static, docker), `linux/board/rauc/` (system.conf, post-install handler, `bootloader=custom` backend on `rsu_client`, image install hook), `make_bundle.py`, `deploy_bundle.py`, `payloads.py`, `board_http.py`, `rauc_keys.sh`, `make_rootfs_base.sh`; the A/B SD card (`make_sdcard_image.sh`); kernel dm-verity options and U-Boot's per-image rootfs boot (`build_de25_nano_linux.sh`); `make_jic.sh` `AB=1` (P2, SSBL.P2, CORE.P2); `fpga_web.py` `/api/bundle`, `fpga_access.py install_rsu` per slot; GUI 1.7.0 with one Update card. Retired: `deploy_web.py`, `deploy_fpga.py`, `deploy_rsu.py`, `setup_alpine_rootfs.sh`, `POST /api/fpga`, `POST /api/rsu` |
| `d5d7cbe`, `1f590a3` | build banner; `make_jic.sh` on Quartus 26.3 by default, and **both Quartus versions in the core's periphery hash** - 26.1.1 and 26.3 `quartus_pfg` make different cores from the same `.sof` |
| `b7de5fe` | **FPGA moved to Quartus 26.3** (HPS IP 14.0.0 -> 14.1.0, every parameter unchanged; same pinout, timing met; build 1793440672). The 26.1.1 outputs are kept in `linux/build_output/quartus_26.1.1_backup/` |
| `397da7d` | **Network for a board cabled straight to the PC**: 192.168.20.222/24, no gateway; the eth-watchdog probes the PC (192.168.20.25) with `arping`, because Windows' firewall drops ping but answers ARP |
| `ee93aff` | Phase 1 builds: Linux/U-Boot, RAUC, the A/B `.jic`, the card image (3.1 GB), GUI/core/image bundles |
| `4825c47` | **The PC's USB Ethernet adapter inside WSL** (`linux/tools/nano_link.sh`, usbipd); `sd_recover.py` serves TFTP from WSL |
| `b200fab` | **On the board**: card written from U-Boot over TFTP, the `.jic` over JTAG, first cold boot of the A/B layout |
| `caa91ca` | GUI 1.7.1: the Update card's install log wraps (`gui_test.py` caught it widening the page) - installed on the board by bundle |
| `0f2cbce`, `4602fef` | **Board tests**, all passed (below) |

## Board results

All on the real board, 2026-10-31, with the board clock at 1970 throughout
(no gateway, so no NTP, and the Nano has no RTC: RAUC checks certificates
at the bundle's signing time, `use-bundle-signing-time=true`).

| test | result |
|---|---|
| cold boot | `core de25_nano_P1.core.rbf from SD`, `rootfs mmc 0:3`, `root=/dev/mmcblk0p3`, `rsu-confirm` confirmed at 12 s; `rauc status`: booted `rootfs.0`, P2 bad (empty) |
| GUI bundle | installed and confirmed, 16 s |
| the same GUI bundle again; core bundle of the running build | "nothing to do", 3 s |
| bundle signed by another CA | refused (`unable to get local issuer certificate`) |
| DE25-Standard GUI and core bundles | refused (`Compatible mismatch`) |
| flipped payload byte (a release the board does not hold) | refused by dm-verity (`cp: read error: I/O error`) |
| GUI release never confirmed | reverted by the supervisor after 120 s, the install fails |
| `gui_test.py --reload-core --bundle` | all pass |
| image bundle into P2, then into P1 | each confirmed, ~95-100 s from upload (rootfs ~42 s, QSPI 7-16 s, reboot, confirmation at 11-12 s) |
| `pkill -KILL rsu-confirm` on a new P2 | "watchdog did not stop!", the SDM loads P1, P2 recorded failed, RAUC P2 `bad`, `deploy_bundle.py` reports the fallback |
| power cut during the rootfs write | P1 boots and confirms, `/data` clean, P2 disabled / `bad`; the next install into P2 is confirmed and clears the failure record |
| core bundle with a new build (1793455138, same periphery hash) | loaded on the running board in 7 s, register 19 shows the new build |
| an intact core whose manifest names another build id | loaded, the build-id check failed, the previous core loaded back, the install fails |

Every planned test passed.

## Findings

- **A flipped byte in a bundle the board already holds "succeeds"**: RAUC
  skips an artifact it has without reading it, so dm-verity never sees the
  bad block. The test needs new content (the DE25-Standard saw the same).
- **`quartus_pfg` versions matter**: 26.1.1 and 26.3 produce different
  core RBFs from one `.sof` (383864 of 1036288 bytes differ). A core made
  by one with a first stage made by the other could hang the SDM, so the
  periphery hash names both versions and the board refuses the mismatch.
  The DE25-Standard's hash does not have this yet.
- **No gateway** means no NTP and no default route: `rc.local` skips both,
  the eth-watchdog probes the PC by ARP.
- `GET /api/bundle` shows the last install's log until the next one has run
  a while; a wait for a log line must also check `"running": true`.
- After a revert, the GUI's `previous` names the reverted release.
- `deploy_bundle.py --status` shows `build None` for an image the `.jic`
  wrote; image bundles record their build.
- U-Boot's environment lives in `uboot.env` on the FAT: a `saveenv` with a
  changed `bootcmd` would override the per-image rootfs boot, so
  `make_sdcard_image.sh` refuses a card with one.

## Where things are

- PC side: board at 192.168.20.222, PC adapter 192.168.20.25 in WSL. After
  a WSL restart: `linux/tools/nano_link.sh` (sudo; also opens TFTP port 69
  for `sd_recover.py`).
- Outside the repository, never committed: RAUC keys `~/.de25_rauc_keys`
  (shared with the DE25-Standard), GUI token `~/.de25web_token`, the kept
  MAC `~/.de25_nano_mac`.
- Outputs: `linux/build_output/` (`de25_nano.jic`, `sdcard_alpine.img.gz`,
  `rootfs.ext4`, `*.raucb`, `rauc/rauc-{aarch64,host}`).
- Fallbacks: program the `.jic` over JTAG (check "Successfully performed
  operation(s)") and write the card with `sd_recover.py`.
