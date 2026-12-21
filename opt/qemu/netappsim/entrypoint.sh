#!/bin/bash
set -e

LAN_IF=$(ip -o -4 addr show | awk '$4 ~ /^192\.168\.1\./ {print $2; exit}')
CLUS_IF=$(ip -o -4 addr show | awk '$4 ~ /^172\.30\.0\./ {print $2; exit}')
CLUS_CIDR=$(ip -o -4 addr show | awk '$4 ~ /^172\.30\.0\./ {print $4; exit}')

if [ -z "$LAN_IF" ] || [ -z "$CLUS_IF" ] || [ -z "$CLUS_CIDR" ]; then
    echo "Error: network parameters not found LAN_IF=$LAN_IF, CLUS_IF=$CLUS_IF, CLUS_CIDR=$CLUS_CIDR"
    exit 1
fi

# 1. External management and data ports (e0c, e0d) via macvtap
create_macvtap() {
    local name=$1
    local mac=$2
    local devnode=$3

    ip link add link "$LAN_IF" name "$name" address "$mac" type macvtap mode bridge
    ip link set dev "$name" up

    local dev_num
    dev_num=$(cat /sys/class/net/"$name"/tap*/dev)
    local major=${dev_num%:*}
    local minor=${dev_num#*:}

    rm -f "$devnode"
    mknod "$devnode" c "$major" "$minor"
}

create_macvtap macvtap0 "${MAC_PREFIX}:03" /dev/tap0
create_macvtap macvtap1 "${MAC_PREFIX}:04" /dev/tap1

# 2. Cluster interconnect ports (e0a, e0b) via native Linux kernel bridge (br-clus) and tap
ip link add name br-clus type bridge
ip link set br-clus up

ip addr del "$CLUS_CIDR" dev "$CLUS_IF"
ip link set "$CLUS_IF" master br-clus
ip addr add "$CLUS_CIDR" dev br-clus

for tap in tap_e0a tap_e0b; do
    ip tuntap add dev "$tap" mode tap
    ip link set "$tap" up
    ip link set "$tap" master br-clus
done

websockify --web=/usr/share/novnc/ 8006 localhost:5900 &

exec 3<>/dev/tap0
exec 4<>/dev/tap1

exec qemu-system-x86_64 \
    -enable-kvm \
    -machine pc \
    -cpu "${CPU_MODEL:-host}" \
    -smp "${CPU_CORES:-2}",cores="${CPU_CORES:-2}" \
    -m "${RAM_SIZE:-6144}" \
    -drive file=/storage/vsim-NetAppDOT-simulate-disk1.qcow2,format=qcow2,if=ide,index=0,media=disk,cache=none \
    -drive file=/storage/vsim-NetAppDOT-simulate-disk2.qcow2,format=qcow2,if=ide,index=1,media=disk,cache=none \
    -drive file=/storage/vsim-NetAppDOT-simulate-disk3.qcow2,format=qcow2,if=ide,index=2,media=disk,cache=none \
    -drive file=/storage/vsim-NetAppDOT-simulate-disk4.qcow2,format=qcow2,if=ide,index=3,media=disk,cache=none \
    -netdev tap,id=e0a,ifname=tap_e0a,script=no,downscript=no \
    -device e1000,netdev=e0a,mac="${MAC_PREFIX}:01" \
    -netdev tap,id=e0b,ifname=tap_e0b,script=no,downscript=no \
    -device e1000,netdev=e0b,mac="${MAC_PREFIX}:02" \
    -netdev tap,id=e0c,fd=3 \
    -device e1000,netdev=e0c,mac="${MAC_PREFIX}:03" \
    -netdev tap,id=e0d,fd=4 \
    -device e1000,netdev=e0d,mac="${MAC_PREFIX}:04" \
    -serial telnet:0.0.0.0:2323,server,nowait \
    -vnc 127.0.0.1:0 \
    -display none

