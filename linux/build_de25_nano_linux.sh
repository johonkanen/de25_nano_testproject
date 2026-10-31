#!/usr/bin/env bash
# ============================================================================
# DE25-Nano Linux build: SPL (QSPI) -> ATF BL31 + U-Boot proper (SD) ->
# Linux kernel + initramfs (SD).
#
# Unlike de25_std_testproject/linux/ (which had to detour through upstream
# altera-fpga forks before finding Terasic's own board-specific u-boot fork
# necessary for working SD access), this goes straight to Terasic's own
# complete stack - they publish a dedicated branch on all three repos for
# this exact board:
#   altera-fpga/arm-trusted-firmware @ socfpga_v2.14.1  (SOCFPGA_UART_CONFIG=1)
#   altera-fpga/u-boot-socfpga    @ socfpga_v2026.04    (defconfig socfpga_agilex5_de25_nano_defconfig)
#   altera-fpga/linux-socfpga     @ socfpga-6.18.20-lts (in-tree DTS: socfpga_agilex5_de25_nano.dts)
# This combination booted to a live root shell on real hardware first try
# (aside from one already-known ATF bug, patched below).
#
# REQUIREMENTS: Linux host, internet, ~15 GB free, and:
#   git wget xz-utils bc bison flex libssl-dev python3 mtools dosfstools
# ============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${HERE}/build_output"
JOBS="$(nproc)"

# ATF, U-Boot and the kernel all from Altera upstream (2026-10-16). Each
# Terasic de25-nano branch was Altera's spring-2025 release + one board
# commit; upstream now carries the DE25-Nano itself.
ATF_REPO="https://github.com/altera-fpga/arm-trusted-firmware"
ATF_BRANCH="socfpga_v2.14.1"
ATF_DIR="atf-altera"
# U-Boot from Altera upstream: socfpga_v2026.04 carries the DE25-Nano
# itself (board support added 2026-04-23), with the QSPI controller enabled
# and U-Boot proper in QSPI at 10 MB - Terasic's de25-nano-v2025.01 had QSPI
# disabled, and with it patched on, its SPL corrupted its own boot list
# while probing the flash (2026-10-16).
UBOOT_REPO="https://github.com/altera-fpga/u-boot-socfpga"
UBOOT_BRANCH="socfpga_v2026.04"
UBOOT_DIR="u-boot-altera"
UBOOT_DEFCONFIG="socfpga_agilex5_de25_nano_defconfig"
LINUX_REPO="https://github.com/altera-fpga/linux-socfpga"
LINUX_BRANCH="socfpga-6.18.20-lts"
LINUX_DIR="linux-altera"
LINUX_DTB="socfpga_agilex5_de25_nano.dtb"
TOYBOX_REPO="https://github.com/landley/toybox.git"
# RSU userspace (docs/remote_system_update_plan.md, R4): librsu + rsu_client,
# static - the toolchain is glibc, the rootfs Alpine (musl)
RSU_REPO="https://github.com/altera-fpga/intel-rsu"
RSU_COMMIT="f6e0f1e15e8e77c0c1150e2df34a13d9a5bd9771"
RSU_DIR="intel-rsu"
ZLIB_VERSION="1.3.1"
ZLIB_URL="https://github.com/madler/zlib/releases/download/v${ZLIB_VERSION}/zlib-${ZLIB_VERSION}.tar.gz"
ZLIB_SHA256="9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23"
# where U-Boot proper sits in the 16 MB QSPI flash - upstream's
# CONFIG_SYS_SPI_U_BOOT_OFFS for this board, checked below; make_jic.sh
# uses the same default
QSPI_UBOOT_OFFS="${QSPI_UBOOT_OFFS:-0x00A00000}"
# where an HPS-first image's FPGA core sits in QSPI (U-Boot's preboot
# loads it from there when the SD card has none) - make_jic.sh uses the
# same default
QSPI_CORE_OFFS="${QSPI_CORE_OFFS:-0x00C00000}"

# ARM GNU aarch64-linux toolchain (has the LTO plugin ATF's release build
# needs). Point CROSS_TOOLCHAIN at an existing install (dir with
# bin/aarch64-none-linux-gnu-gcc) to skip the download.
TOOLCHAIN_URL="https://developer.arm.com/-/media/Files/downloads/gnu/11.2-2022.02/binrel/gcc-arm-11.2-2022.02-x86_64-aarch64-none-linux-gnu.tar.xz"
TOOLCHAIN_DIR="gcc-arm-11.2-2022.02-x86_64-aarch64-none-linux-gnu"
CROSS_PREFIX="aarch64-none-linux-gnu-"

[[ -n "${MTOOLS_BIN:-}" ]] && export PATH="${MTOOLS_BIN}:${PATH}"
command -v mformat >/dev/null || { echo "ERROR: mtools (mformat/mcopy) not found; apt install mtools, or set MTOOLS_BIN"; exit 1; }

mkdir -p "${OUT}"
cd "${OUT}"
export ARCH=arm64

# ---- toolchain -----------------------------------------------------------
if [[ -n "${CROSS_TOOLCHAIN:-}" && -x "${CROSS_TOOLCHAIN}/bin/${CROSS_PREFIX}gcc" ]]; then
    TC_BIN="${CROSS_TOOLCHAIN}/bin"
else
    if [[ ! -x "${TOOLCHAIN_DIR}/bin/${CROSS_PREFIX}gcc" ]]; then
        echo ">> fetching toolchain"
        wget -q --show-progress -O tc.tar.xz "${TOOLCHAIN_URL}"
        tar -xf tc.tar.xz && rm tc.tar.xz
    fi
    TC_BIN="${OUT}/${TOOLCHAIN_DIR}/bin"
fi
export PATH="${TC_BIN}:${PATH}"
export CROSS_COMPILE="${CROSS_PREFIX}"
echo ">> toolchain: $(command -v ${CROSS_PREFIX}gcc)  ($(${CROSS_PREFIX}gcc -dumpversion))"

# toybox's build (both its own Makefile's implicit CC=cc default, and
# mkroot.sh's own hardcoded `command -v "$CROSS_COMPILE"cc` check) expects
# a "...-cc" binary; this toolchain only ships "...-gcc". Symlink it in
# (once; -x check makes this idempotent across re-runs) rather than fight
# CC= overrides per invocation - found running this script end to end,
# 2026-09-10 (toybox failed with "No aarch64-none-linux-gnu-cc found"
# despite CROSS_COMPILE/PATH both being set correctly).
[[ -x "${TC_BIN}/${CROSS_PREFIX}cc" ]] || ln -sf "${CROSS_PREFIX}gcc" "${TC_BIN}/${CROSS_PREFIX}cc"

# ---- ARM Trusted Firmware (Altera upstream) ------------------------------
if [[ ! -d "${ATF_DIR}" ]]; then
    git clone --depth 1 -b "${ATF_BRANCH}" "${ATF_REPO}" "${ATF_DIR}"
fi
pushd "${ATF_DIR}" >/dev/null
    git checkout -- . 2>/dev/null || true
    # Known upstream bug (also hit in de25_std_testproject and in the
    # freertos-socfpga QSPI work): config_ddr_size is hardcoded to 0x80000000
    # (2GB), which hangs BL2/SPL's DDR-size sanity check on any board whose
    # real DDR is smaller than that (this board's LPDDR4 is 1GB). Use the
    # IOSSM-detected size directly instead.
    sed -i 's/config_ddr_size = 0x80000000;/config_ddr_size = hw_ddr_size;/' \
        plat/intel/soc/agilex5/soc/agilex5_ddr.c
    grep -q 'config_ddr_size = hw_ddr_size;' plat/intel/soc/agilex5/soc/agilex5_ddr.c || {
        echo "ERROR: DDR-size patch didn't apply - upstream file changed, check by hand"; exit 1; }
    # SOCFPGA_UART_CONFIG=1: console on UART1, this board's (Terasic's
    # fork hard-patched platform_def.h for the same thing)
    make PLAT=agilex5 clean >/dev/null
    make -j"${JOBS}" CROSS_COMPILE="${CROSS_PREFIX}" PLAT=agilex5 ENABLE_LTO=0 SOCFPGA_UART_CONFIG=1 bl31
    cp build/agilex5/release/bl31.bin "${OUT}/bl31.bin"
popd >/dev/null

# ---- U-Boot (Altera upstream, board defconfig) ---------------------------
if [[ ! -d "${UBOOT_DIR}" ]]; then
    git clone --depth 1 -b "${UBOOT_BRANCH}" "${UBOOT_REPO}" "${UBOOT_DIR}"
fi
pushd "${UBOOT_DIR}" >/dev/null
    git checkout -- . 2>/dev/null || true
    # Terasic's one DDR change for this board (their de25-nano-v2025.01
    # commit d0f8813, the U-Boot that has booted this board): single-port
    # EMIF, not the dual-port bit from the hand-off data.
    sed -i 's|^\(\s*\)plat->dualport = FIELD_GET(IO96B0_DUAL_PORT_MASK, handoff_table\[PORT_EMIF_CONFIG_OFFSET\]);|\1plat->dualport = 0;  /* DE25-Nano: single port (Terasic) */|' \
        drivers/ddr/altera/sdram_agilex5.c
    grep -q 'plat->dualport = 0;  /\* DE25-Nano' drivers/ddr/altera/sdram_agilex5.c || {
        echo "ERROR: the dual-port DDR patch didn't apply - sdram_agilex5.c changed, check by hand"; exit 1; }
    # `rsu running_slot`: the name of the image the SDM booted and the
    # offset of its CORE.<name> partition, for the preboot below (R3b,
    # docs/remote_system_update_plan.md)
    git apply "${HERE}/patches/u-boot-rsu-running-slot.patch" || {
        echo "ERROR: patches/u-boot-rsu-running-slot.patch didn't apply - check by hand"; exit 1; }
    ln -sf "${OUT}/bl31.bin" bl31.bin
    make mrproper
    make "${UBOOT_DEFCONFIG}"
    # Release the HPS<->FPGA bridges before booting Linux: upstream U-Boot
    # leaves them all in reset (rstmgr brgmodrst = 0xf), and the first
    # LWH2F access from Linux then dies with SIGBUS (the web GUI's register
    # reads). Terasic's U-Boot released them; upstream needs `bridge enable`.
    # Each image boots its own rootfs (docs/plan_rauc.md, A/B):
    # `rsu running_slot` FACTORY_IMAGE -> mmc 0:2, P1 -> 0:3, P2 -> 0:5
    # (no RSU layout: 0:2). The kernel and DT come from that rootfs's /boot,
    # root= says which partition it is (RAUC finds the booted slot from it).
    # A rootfs without /boot/Image (cards from before the A/B layout) falls
    # back to distro boot: the FAT's extlinux.conf. No double quotes inside
    # (the string goes into .config as it is) and no "&" (scripts/config
    # puts it through sed, where & is the matched text - the DE25-Standard's
    # lesson) - checked below.
    BOOTARGS_COMMON="console=ttyS0,115200 rw rootwait earlycon panic=-1 kvm-arm.mode=nvhe watchdog.open_timeout=120"
    scripts/config --set-str CONFIG_BOOTCOMMAND "bridge enable; setenv rootpart 2; if rsu running_slot rsu_slot; then if test \${rsu_slot} = P1; then setenv rootpart 3; elif test \${rsu_slot} = P2; then setenv rootpart 5; fi; fi; echo rootfs mmc 0:\${rootpart}; if load mmc 0:\${rootpart} \${kernel_addr_r} /boot/Image; then if load mmc 0:\${rootpart} \${fdt_addr_r} /boot/${LINUX_DTB}; then setenv bootargs ${BOOTARGS_COMMON} root=/dev/mmcblk0p\${rootpart}; booti \${kernel_addr_r} - \${fdt_addr_r}; fi; fi; echo no /boot/Image on mmc 0:\${rootpart} - distro boot; run distro_bootcmd"
    make olddefconfig
    grep -q '^CONFIG_BOOTCOMMAND="bridge enable; setenv rootpart 2; .*run distro_bootcmd"$' .config &&
        [[ "$(grep -c 'CONFIG_BOOTCOMMAND' .config)" == 1 ]] || {
        echo "ERROR: CONFIG_BOOTCOMMAND not set"; exit 1; }
    # HPS-first images (build_de25_nano_uart.tcl, HPS_FIRST=1): the SDM
    # leaves the FPGA core unconfigured, so load it before anything else -
    # preboot runs before the autoboot prompt. Only when the fabric isn't
    # configured already (FPGA-first images, a JTAG .sof load): sysmgr
    # FPGA_CONFIG (0x10d120dc) reads 3 once configured and in user mode.
    # Each RSU image has its own core (R3b): `rsu running_slot` names the
    # image (P1, FACTORY_IMAGE) and gives its CORE.<name> partition, so the
    # core is de25_nano_<name>.core.rbf from the SD card's FAT partition,
    # else that QSPI partition: a 4 KB text header "core_size=0x..." for
    # `env import`, the core right after it (make_jic.sh). Without an RSU
    # layout: de25_nano.core.rbf, else the QSPI copy at QSPI_CORE_OFFS. The
    # console is silent until the core is in (HPS UART1 runs through the
    # fabric). A card core that reads but does not load (damaged, e.g. by a
    # power cut while a core update wrote it) falls back to
    # the QSPI copy too.
    scripts/config --enable CONFIG_USE_PREBOOT
    scripts/config --set-str CONFIG_PREBOOT "if itest.l *0x10d120dc != 3; then if rsu running_slot rsu_slot && env exists rsu_slot_core; then setenv core_file de25_nano_\${rsu_slot}.core.rbf; setenv core_offs \${rsu_slot_core}; else setenv core_file de25_nano.core.rbf; setenv core_offs $(printf '%#x' "${QSPI_CORE_OFFS}"); fi; if load mmc 0:1 \${loadaddr} \${core_file} && fpga load 0 \${loadaddr} \${filesize}; then echo core \${core_file} from SD; else sf probe && sf read \${loadaddr} \${core_offs} 0x1000 && env import -t \${loadaddr} && setexpr core_data \${core_offs} + 0x1000 && sf read \${loadaddr} \${core_data} \${core_size} && fpga load 0 \${loadaddr} \${core_size} && echo core from QSPI \${core_offs}; fi; fi"
    make olddefconfig
    grep -q '^CONFIG_PREBOOT="if itest.l \*0x10d120dc != 3; then' .config || {
        echo "ERROR: CONFIG_PREBOOT not set"; exit 1; }
    # U-Boot proper from QSPI as well as from the SD card, so a blank or
    # broken card still reaches a U-Boot prompt (linux/tools/sd_recover.py).
    # make_jic.sh puts u-boot.itb at QSPI_UBOOT_OFFS in the .jic.
    got="$(sed -n 's/^CONFIG_SYS_SPI_U_BOOT_OFFS=//p' .config)"
    [[ -n "${got}" ]] && (( got == QSPI_UBOOT_OFFS )) || {
        echo "ERROR: CONFIG_SYS_SPI_U_BOOT_OFFS is '${got}', make_jic.sh expects ${QSPI_UBOOT_OFFS}"; exit 1; }
    # Remote system update (docs/remote_system_update_plan.md, R2): the SPL
    # loads the U-Boot of the image the SDM booted - from the card
    # u-boot_<slot>.itb (u-boot_P1.itb, u-boot_FACTORY_IMAGE.itb), else from
    # QSPI partition SSBL.<slot> (SSBL.P1, SSBL.FACTORY_IM). A flash without
    # an RSU layout falls back to CONFIG_SYS_SPI_U_BOOT_OFFS.
    scripts/config --enable CONFIG_SOCFPGA_RSU_MULTIBOOT
    make olddefconfig
    grep -q '^CONFIG_SOCFPGA_RSU_MULTIBOOT=y$' .config || { echo "ERROR: CONFIG_SOCFPGA_RSU_MULTIBOOT not set"; exit 1; }
    make -j"${JOBS}"
    mkdir -p "${OUT}/spl"
    cp u-boot.itb              "${OUT}/u-boot.itb"
    cp spl/u-boot-spl-dtb.hex  "${OUT}/spl/u-boot-spl-dtb.hex"
popd >/dev/null

# ---- Linux kernel (Altera upstream, in-tree DE25-Nano DTS) ---------------
if [[ ! -d "${LINUX_DIR}" ]]; then
    git clone --depth 1 -b "${LINUX_BRANCH}" "${LINUX_REPO}" "${LINUX_DIR}"
fi
pushd "${LINUX_DIR}" >/dev/null
    git checkout -- . 2>/dev/null || true
    # The QSPI controller's reference clock is 500 MHz on this board - what
    # the SDM tells U-Boot (sysmgr boot scratch 0 reads 500000 kHz), not the
    # dtsi's fixed 200 MHz. With 200 MHz Linux divides for 100 MHz and runs
    # the flash at ~250 MHz: the JEDEC id comes back shifted by a bit
    # ("90 5d 8c", is "20 bb 18") and bulk reads differ every time. At 500
    # MHz (SCLK 83 MHz, as U-Boot) reads are clean with cdns,read-delay 0..3;
    # the DTS's 2 stays (tested 2026-10-17, 1 MB read back three times each).
    # The partitions follow the RSU layout (docs/remote_system_update_plan.md):
    # /dev/mtd0 "u-boot" 0x0-0x31FFFF read-only (boot info, factory image),
    # /dev/mtd1 "root" from SPT0 (0x320000) - librsu's root (librsu.rc).
    cat >> "arch/arm64/boot/dts/intel/${LINUX_DTB%.dtb}.dts" << 'DTSEOF'

/* de25_nano_testproject: the SDM's QSPI reference clock (build script) */
&qspi_clk {
	clock-frequency = <500000000>;
};

/* de25_nano_testproject: the RSU layout (make_jic.sh) - "u-boot" is boot
 * info + the factory image, read-only; "root" starts at SPT0, as librsu
 * wants (it never sees the flash below SPT0) */
&qspi_boot {
	reg = <0x0 0x00320000>;
	read-only;
};

&qspi {
	flash@0 {
		partitions {
			qspi_rsu: partition@320000 {
				label = "root";
				reg = <0x00320000 0x00ce0000>;
			};
		};
	};
};
DTSEOF
    make defconfig
    # The SoC's temperature/voltage sensors (SDM mailbox, the dtsi's
    # intel,soc64-hwmon node) for the web GUI: defconfig has the driver as a
    # module, and the rootfs carries no modules - build it in.
    scripts/config --enable CONFIG_SENSORS_SOC64
    make olddefconfig
    grep -q '^CONFIG_SENSORS_SOC64=y$' .config || { echo "ERROR: CONFIG_SENSORS_SOC64 not built in"; exit 1; }
    # FPGA reload from a running Linux (HPS-first images): the FPGA manager
    # (SDM mailbox), bridges and the fpga-region driver, built in for the
    # same reason; an overlay on /fpga-region with firmware-name then loads
    # a .core.rbf from /lib/firmware (docs/hps_first_boot_research.md)
    # Remote system update (docs/remote_system_update_plan.md): the SDM's
    # RSU service, for librsu / rsu_client
    # RAUC bundles (docs/plan_rauc.md): a squashfs checked by dm-verity -
    # BLK_DEV_DM, DM_VERITY, CRYPTO_SHA256 (SQUASHFS and BLK_DEV_LOOP are in
    # the defconfig, checked with them)
    for c in FPGA_MGR_STRATIX10_SOC FPGA_BRIDGE FPGA_REGION OF_FPGA_REGION INTEL_STRATIX10_RSU \
             BLK_DEV_DM DM_VERITY CRYPTO_SHA256; do
        scripts/config --enable "CONFIG_${c}"
    done
    make olddefconfig
    for c in FPGA_MGR_STRATIX10_SOC FPGA_BRIDGE FPGA_REGION OF_FPGA_REGION OF_OVERLAY OF_CONFIGFS \
             INTEL_STRATIX10_RSU BLK_DEV_DM DM_VERITY CRYPTO_SHA256 SQUASHFS SQUASHFS_ZLIB BLK_DEV_LOOP; do
        grep -q "^CONFIG_${c}=y$" .config || { echo "ERROR: CONFIG_${c} not built in"; exit 1; }
    done
    make -j"${JOBS}" Image "intel/${LINUX_DTB}"
    cp arch/arm64/boot/Image                       "${OUT}/Image"
    cp "arch/arm64/boot/dts/intel/${LINUX_DTB}"     "${OUT}/${LINUX_DTB}"
popd >/dev/null

# ---- RSU userspace: librsu + rsu_client (altera-fpga/intel-rsu), static ---
# rsu_client talks to the kernel's stratix10-rsu driver (sysfs) and writes
# the QSPI through /dev/mtd0 (librsu.rc). librsu needs zlib (crc32): built
# static with the same toolchain. Everything links into one static binary,
# so it runs on the musl rootfs.
if [[ ! -f "zlib-${ZLIB_VERSION}.tar.gz" ]]; then
    wget -q -O "zlib-${ZLIB_VERSION}.tar.gz" "${ZLIB_URL}"
fi
echo "${ZLIB_SHA256}  zlib-${ZLIB_VERSION}.tar.gz" | sha256sum -c --quiet - || {
    echo "ERROR: zlib-${ZLIB_VERSION}.tar.gz checksum mismatch"; exit 1; }
rm -rf "zlib-${ZLIB_VERSION}" && tar xzf "zlib-${ZLIB_VERSION}.tar.gz"
pushd "zlib-${ZLIB_VERSION}" >/dev/null
    CHOST=aarch64 CC="${CROSS_PREFIX}gcc" AR="${CROSS_PREFIX}ar" RANLIB="${CROSS_PREFIX}ranlib" \
        ./configure --static --prefix="${OUT}/zlib-aarch64" > /dev/null
    make -j"${JOBS}" libz.a > /dev/null
    make install > /dev/null
popd >/dev/null
if [[ ! -d "${RSU_DIR}" ]]; then
    git clone -q "${RSU_REPO}" "${RSU_DIR}"
fi
pushd "${RSU_DIR}" >/dev/null
    git fetch -q --depth 1 origin "${RSU_COMMIT}" 2>/dev/null || true
    git checkout -q "${RSU_COMMIT}"
    mkdir -p "${OUT}/rsu"
    "${CROSS_PREFIX}gcc" -O2 -Wall -static -Iinclude -Ilib -I"${OUT}/zlib-aarch64/include" \
        -DLIBRSU_VER=0 lib/*.c example/rsu_client.c \
        -L"${OUT}/zlib-aarch64/lib" -lz -o "${OUT}/rsu/rsu_client"
    "${CROSS_PREFIX}strip" "${OUT}/rsu/rsu_client"
    # librsu's root is the "root" MTD partition starting at SPT0 (/dev/mtd1,
    # the DT partitions above); etc/qspi.rc says /dev/mtd0
    cat > "${OUT}/rsu/librsu.rc" << 'RCEOF'
# /etc/librsu.rc - librsu / rsu_client (built by build_de25_nano_linux.sh)
log med stderr
root qspi /dev/mtd1
rsu-dev /sys/devices/platform/stratix10-rsu.0
RCEOF
popd >/dev/null
file "${OUT}/rsu/rsu_client" | grep -q "statically linked" || {
    echo "ERROR: rsu_client is not static"; exit 1; }

# ---- toybox initramfs (architecture-generic - no board-specific content) -
if [[ ! -d toybox ]]; then git clone --depth 1 "${TOYBOX_REPO}" toybox; fi
pushd toybox >/dev/null
    make clean || true
    make defconfig
    mkroot/mkroot.sh
    gzip -dc root/aarch64/initramfs.cpio.gz > "${OUT}/initramfs.cpio"
popd >/dev/null

# mkroot's stock /init sets up networking for QEMU (ifconfig eth0 10.0.2.15,
# gw 10.0.2.2) - useless on real hardware, and there's no DHCP client to
# fall back on. Patch in a static IP on the real LAN instead (see
# linux/README.md's "Networking" section for why this has to be static and
# how to pick the address). Doesn't touch anything else in the archive.
rm -rf "${OUT}/initramfs_patch"
mkdir -p "${OUT}/initramfs_patch"
pushd "${OUT}/initramfs_patch" >/dev/null
    cpio -idm --no-absolute-filenames < "${OUT}/initramfs.cpio" >/dev/null 2>&1
    sed -i \
        -e 's/# Setup networking for QEMU (needs \/proc)/# Networking for the real DE25-Nano LAN (see linux\/README.md)/' \
        -e 's/ifconfig eth0 10\.0\.2\.15/ifconfig eth0 192.168.20.222 netmask 255.255.255.0 up/' \
        -e '/route add default gw 10\.0\.2\.2/c\  true  # no gateway: cabled straight to the PC (192.168.20.25)' \
        -e '/timeout 2 sntp -sq 10\.0\.2\.2/d' \
        init
    grep -q '192.168.20.222' init || { echo "ERROR: /init network patch didn't apply - mkroot's init changed, check by hand"; exit 1; }
    find . | cpio -o -H newc -R 0:0 > "${OUT}/initramfs.cpio"
popd >/dev/null
rm -rf "${OUT}/initramfs_patch"

# ---- SD card image (FAT32: u-boot.itb + Image + dtb + initramfs) --------
cd "${OUT}"
rm -f sdcard.img
dd if=/dev/zero of=sdcard.img bs=1M count=96 status=none
mformat -i sdcard.img -F ::
mcopy -i sdcard.img u-boot.itb Image "${LINUX_DTB}" initramfs.cpio ::

echo
echo "==================================================================="
echo "  build_output/ ready: Image  ${LINUX_DTB}  u-boot.itb  bl31.bin"
echo "                       spl/u-boot-spl-dtb.hex  rsu/rsu_client"
echo "                       (sdcard.img, initramfs.cpio: the old toybox card)"
echo
echo "  next: ./linux/make_jic.sh                 # A/B QSPI image -> de25_nano.jic"
echo "        ./linux/tools/make_sdcard_image.sh  # A/B card -> sdcard_alpine.img.gz"
echo "        docs/network_updates.md: program, write the card, power-cycle"
echo "==================================================================="
