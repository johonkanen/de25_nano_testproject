#!/usr/bin/env bash
# nano_link.sh - the direct Ethernet cable to the DE25-Nano, inside WSL2.
#
# The board hangs off a USB Ethernet adapter (ASIX AX88179, USB 0b95:1790),
# cabled straight to it: no switch, router or internet. usbipd passes the
# adapter to WSL, which then owns the PC's side of the link, 192.168.20.25/24
# (the board: 192.168.20.222, its eth-watchdog probes this address -
# linux/README.md "Networking"). Run after every WSL restart or replug:
#
#   linux/tools/nano_link.sh            # attach, address, TFTP port; asks for sudo
#
# Once, beforehand, in an administrator PowerShell: usbipd bind --busid <id>
# (`usbipd list` shows the id; this finds it by VID:PID each time).
# The TFTP step lets sd_recover.py serve port 69 from WSL until the next WSL
# restart (net.ipv4.ip_unprivileged_port_start=69).
#
# Env: VIDPID (0b95:1790), ADDR (192.168.20.25/24), BOARD (192.168.20.222).
set -euo pipefail

VIDPID="${VIDPID:-0b95:1790}"
ADDR="${ADDR:-192.168.20.25/24}"
BOARD="${BOARD:-192.168.20.222}"
command -v usbipd.exe > /dev/null || { echo "no usbipd.exe - run this under WSL2 with usbipd-win"; exit 1; }

line="$(usbipd.exe list 2>/dev/null | tr -d '\r' | awk -v id="${VIDPID}" '$2 == id {print; exit}')"
[[ -n "${line}" ]] || { echo "no USB device ${VIDPID} connected (the USB Ethernet adapter)"; exit 1; }
busid="$(awk '{print $1}' <<< "${line}")"
case "${line}" in
    *"Not shared"*) echo "the adapter (${busid}) is not shared: once, as Windows administrator,"
                    echo "  usbipd bind --busid ${busid}"; exit 1 ;;
    *Attached*)     echo ">> adapter ${busid} already attached to WSL" ;;
    *)              echo ">> attaching adapter ${busid} to WSL"
                    usbipd.exe attach --wsl --busid "${busid}" ;;
esac

# the interface: the network device on a USB device with that VID:PID
dev=""
for i in $(seq 1 20); do
    for n in /sys/class/net/*; do
        d="$(readlink -f "${n}/device" 2>/dev/null)" || continue
        u="$(dirname "${d}")"
        if [[ -f "${u}/idVendor" && "$(cat "${u}/idVendor"):$(cat "${u}/idProduct")" == "${VIDPID}" ]]; then
            dev="$(basename "${n}")"
        fi
    done
    [[ -n "${dev}" ]] && break
    sleep 0.5
done
[[ -n "${dev}" ]] || { echo "the adapter is attached, but no network interface appeared (driver?)"; exit 1; }
echo ">> interface ${dev} ($(basename "$(readlink "/sys/class/net/${dev}/device/driver")"))"

if ip -4 -o addr show dev "${dev}" | grep -q " ${ADDR%/*}/"; then
    echo ">> ${dev} has ${ADDR} already"
else
    sudo ip addr add "${ADDR}" dev "${dev}"
fi
sudo ip link set "${dev}" up
if (( $(sysctl -n net.ipv4.ip_unprivileged_port_start) > 69 )); then
    sudo sysctl -q -w net.ipv4.ip_unprivileged_port_start=69
    echo ">> TFTP port 69 open to users until the next WSL restart (sd_recover.py)"
fi

for i in $(seq 1 10); do
    [[ "$(cat "/sys/class/net/${dev}/carrier" 2>/dev/null)" == 1 ]] && break
    sleep 0.5
done
echo ">> link: $(cat "/sys/class/net/${dev}/carrier" 2>/dev/null | sed 's/1/up/;s/0/down/') $(cat "/sys/class/net/${dev}/speed" 2>/dev/null) Mb/s"
if ping -c 1 -W 2 "${BOARD}" > /dev/null 2>&1; then
    echo ">> the board answers at ${BOARD}"
else
    echo ">> no answer from ${BOARD} (not booted, or a card from before 192.168.20.x)"
fi
