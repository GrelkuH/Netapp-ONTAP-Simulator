<!-- {% raw %} -->

# NetApp ONTAP 9.16.1 Simulator on Docker (KVM/QEMU)

> This repository contains infrastructure-as-code scripts and Docker configurations for running the **NetApp ONTAP Simulator** inside Docker containers using KVM/QEMU.


> **GitHub Repository:** [View Source Code & Scripts on GitHub (GrelkuH/Netapp-ONTAP-Simulator)](https://github.com/GrelkuH/Netapp-ONTAP-Simulator)
>

> **Disclaimer & Legal Notice**
>
> **NetApp ONTAP** and **NetApp ONTAP Simulate** are proprietary software and trademarks of NetApp, Inc. **This repository does not include any NetApp software, `.ova` archives, license files, or `.vmdk` disk images.** You must have a valid NetApp Support account to download the official ONTAP Simulator files directly from the [NetApp Support Site](https://mysupport.netapp.com/). This project is intended strictly for educational, lab, and testing purposes.

## Table of Contents

* [Overview](#overview)

* [Architecture & Environment](#architecture--environment)

  * [Network Topology](#network-topology)

  * [IP Addressing, Ports & MAC Mapping](#ip-addressing-ports--mac-mapping)

  * [Directory Structure & Volume Mapping](#directory-structure--volume-mapping)

* [Prerequisites](#prerequisites)

* [Project Files & Configuration](#project-files--configuration)

  * [`Dockerfile`](#dockerfile)

  * [`entrypoint.sh`](#entrypointsh)

  * [`docker-compose.yml`](#docker-composeyml)

  * [`stop-ontap.sh`](#stop-ontapsh)

* [Deployment & Initialization Instructions](#deployment--initialization-instructions)

  * [1. Prepare Directories, Extract `.ova` & Convert Virtual Disks](#1-prepare-directories-extract-ova--convert-virtual-disks)

  * [2. Build the Docker Image](#2-build-the-docker-image)

  * [3. Start & Initialize Node 1](#3-start--initialize-node-1)

  * [4. Start & Join Node 2](#4-start--join-node-2)

  * [5. Fast Disk Reset / Rebuild Procedure](#5-fast-disk-reset--rebuild-procedure)

* [Day-2 Operations: Graceful Shutdown & Startup](#day-2-operations-graceful-shutdown--startup)

* [Verification & Troubleshooting](#verification--troubleshooting)

* [Optional: Host Access to Simulator Addresses (macvlan-host)](#optional-host-access-to-simulator-addresses-macvlan-host)

## Overview

This solution deploys a two-node **NetApp ONTAP 9.16.1** cluster inside lightweight Ubuntu 24.04 Docker containers running hardware-accelerated **QEMU/KVM**. Instead of relying on user-space QEMU network sockets, it uses **native Linux kernel networking primitives** (`macvlan`/`macvtap` for external management/data traffic and a Linux kernel `bridge` + `tap` interfaces for the internal cluster interconnect) to guarantee deterministic Layer-2 behavior, full-mesh cluster discovery, and zero external dependencies.

## Architecture & Environment

### Network Topology

Each ONTAP Simulator VM exposes four Intel `e1000` virtual NICs mapped directly to Linux kernel network devices inside its container:

1. **Cluster Interconnect (`e0a`, `e0b`) — Full-Mesh L2 Kernel Bridge:**

   * Connected to an isolated Docker bridge network (`ontap-cluster`, `172.30.0.0/24`, `internal: true`).

   * At container startup, `entrypoint.sh` creates a native Linux bridge (`br-clus`), enslaves the container's `ontap-cluster` interface (usually `eth1`), and attaches two kernel `tap` interfaces (`tap_e0a`, `tap_e0b`).

   * This provides a single, true Layer-2 broadcast domain across all four cluster ports (`node1:e0a`, `node1:e0b`, `node2:e0a`, `node2:e0b`), replicating a shared cluster switch without allowing traffic outside the internal Docker network.

2. **Management & Data Networks (`e0c`, `e0d`) — Direct L2 `macvtap` Bridge:**

   * Connected to a Docker `macvlan` network (`ontap-ext`, `192.168.1.0/24`) bound to the host's physical interface (`enp0s31f6` in this example — **replace with yours**).

   * Inside each container, `entrypoint.sh` creates two `macvtap` devices (`macvtap0` -> `/dev/tap0` for `e0c`, and `macvtap1` -> `/dev/tap1` for `e0d`) in `bridge` mode.

   * ONTAP LIFs (Cluster Management, Node Management, Data LIFs) obtain dedicated IP addresses directly on your physical LAN.

> **Note on `macvlan` Host Isolation:** By Linux kernel design, the Docker host cannot communicate directly with IP addresses assigned to `macvlan`/`macvtap` interfaces on the same physical NIC (`192.168.1.201–212`). Access ONTAP management IPs from another machine on the LAN or via `docker exec` from the host.

### IP Addressing, Ports & MAC Mapping

| Component / Interface | Node 1 (`ontap-node1`) | Node 2 (`ontap-node2`) | Description |
| ----- | ----- | ----- | ----- |
| **Container External IP (`ontap-ext`)** | `192.168.1.201` | `192.168.1.202` | Exposes noVNC and Serial Telnet on LAN |
| **Container Cluster IP (`ontap-cluster`)** | `172.30.0.11` | `172.30.0.12` | Internal bridge IP (`br-clus`) |
| **noVNC Web Console** | `http://192.168.1.201:8006` | `http://192.168.1.202:8006` | Browser-based VGA console |
| **Serial Console (Telnet)** | `192.168.1.201:2323` | `192.168.1.202:2323` | Raw serial port (used by `stop-ontap.sh`) |
| **Port `e0a` MAC (`tap_e0a`)** | `52:54:00:10:01:01` | `52:54:00:10:02:01` | Cluster Interconnect 1 (`169.254.x.x`) |
| **Port `e0b` MAC (`tap_e0b`)** | `52:54:00:10:01:02` | `52:54:00:10:02:02` | Cluster Interconnect 2 (`169.254.x.x`) |
| **Port `e0c` MAC (`macvtap0`)** | `52:54:00:10:01:03` | `52:54:00:10:02:03` | Node Management LIFs (`192.168.1.211` / `192.168.1.212`) |
| **Port `e0d` MAC (`macvtap1`)** | `52:54:00:10:01:04` | `52:54:00:10:02:04` | Cluster Management LIF (`192.168.1.210`) |
| **Cluster Interconnect LIFs (`e0a`/`e0b`)** | `169.254.1.1`, `169.254.1.2` | `169.254.2.1`, `169.254.2.2` | Link-local LIFs, assigned automatically; `cluster join` uses `169.254.1.1` |
| **Node Management LIF (`e0c`)** | `192.168.1.211` | `192.168.1.212` | Node management address on the physical LAN |
| **Cluster Management LIF (`e0d`)** | `192.168.1.210` (home `e0d`) | failover target | SSH `admin@192.168.1.210`; can migrate between nodes |
| **System Serial Number (`VLOADER>`)** | `4082368-50-7` | `4034389-06-2` | Unique serial required for 2nd node |
| **NVRAM System ID (`VLOADER>`)** | `4082368507` | `4034389062` | Unique `sysid` required for 2nd node |

### Directory Structure & Volume Mapping

```
/opt/
├── docker/
│   ├── docker-compose.yml                    # Docker Compose service & network definitions
│   └── docker-compose.macvlan-host.yml       # Optional: macvlan-host override — host access to macvlan/LIF addresses
├── iso/                                      # Official NetApp .ova, licenses & extracted .vmdk files
│   ├── CMode_licenses_9.16.1.txt             # Official simulator license keys
│   ├── vsim-netapp-DOT9.16.1-cm_nodar.ova
│   ├── vsim-NetAppDOT-simulate-disk1.vmdk
│   ├── vsim-NetAppDOT-simulate-disk2.vmdk
│   ├── vsim-NetAppDOT-simulate-disk3.vmdk
│   └── vsim-NetAppDOT-simulate-disk4.vmdk
└── qemu/
    └── netappsim/
        ├── Dockerfile                        # Container image definition
        ├── entrypoint.sh                     # Kernel networking & QEMU launch script
        ├── stop-ontap.sh                     # Graceful shutdown automation script
        ├── node1/                            # Persistent storage mapped to /storage in ontap-node1
        │   ├── vsim-NetAppDOT-simulate-disk1.qcow2
        │   ├── vsim-NetAppDOT-simulate-disk2.qcow2
        │   ├── vsim-NetAppDOT-simulate-disk3.qcow2
        │   └── vsim-NetAppDOT-simulate-disk4.qcow2
        ├── node2/                            # Persistent storage mapped to /storage in ontap-node2
        │   ├── vsim-NetAppDOT-simulate-disk1.qcow2
        │   ├── vsim-NetAppDOT-simulate-disk2.qcow2
        │   ├── vsim-NetAppDOT-simulate-disk3.qcow2
        │   └── vsim-NetAppDOT-simulate-disk4.qcow2
        └── macvlan-host/                     # Optional: macvlan-host helper container (see MACVLAN_HOST.md)
            ├── Dockerfile                    # Alpine + iproute2 image definition
            └── macvlan-host.sh               # Creates the macvlan interface & route on the host NIC


```

## Prerequisites

* **Host Operating System:** Ubuntu 24.04.5 LTS (Kernel `6.8.0-155-generic` or newer) with hardware virtualization (`VT-x` / `AMD-V`) enabled and `/dev/kvm` available.

* **Docker Engine & Compose:** Docker `29.10.1+` and Docker Compose `v5.8.1+`.

* **Host Utilities:** `qemu-utils` (`qemu-img`) installed on the host for converting `.vmdk` images to `.qcow2`.

* **Hardware Resources (for 2 nodes):**

  * **CPU:** Minimum 4 physical cores allocated (2 vCPUs per node, `CPU_MODEL=host`).

  * **RAM:** Minimum 12 GB free RAM (6144 MB per node).

  * **Disk Space:** \~25 GB free space for source `.vmdk` files and converted `.qcow2` disks.

* **NetApp Source Files:** Official NetApp ONTAP 9.16.1 Simulator `.ova` archive and `CMode_licenses_9.16.1.txt` license file downloaded from NetApp Support (placed in `/opt/iso/`).

## Project Files & Configuration

### `Dockerfile`

Save as `/opt/qemu/netappsim/Dockerfile`:

```
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    qemu-system-x86 \
    iproute2 \
    novnc \
    websockify \
    procps \
    python3 \
    && rm -rf /var/lib/apt/lists/*

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]


```

### `entrypoint.sh`

Save as `/opt/qemu/netappsim/entrypoint.sh` (**`chmod +x`**):

```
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


```

> Disks are opened with `cache=none` (O_DIRECT): guest writes go straight to the host filesystem instead of being double-cached in memory — safer for the large `.qcow2` images at a small performance cost.

### `docker-compose.yml`

Save as `/opt/docker/docker-compose.yml` (**adjust parent interface `enp0s31f6` and subnet `192.168.1.0/24` to match your host LAN**):

```
services:
  ontap-node1:
    image: ontap-sim-qemu:latest
    container_name: ontap-node1
    profiles: ["ontap", "ontap-node1"]
    restart: no
    stop_grace_period: 5m
    devices:
      - /dev/kvm
      - /dev/net/tun
    device_cgroup_rules:
      - 'c *:* rwm'
    cap_add:
      - NET_ADMIN
      - NET_RAW
      - MKNOD
    volumes:
      - /opt/qemu/netappsim/node1:/storage
    environment:
      - RAM_SIZE=6144
      - CPU_CORES=2
      - CPU_MODEL=host
      - MAC_PREFIX=52:54:00:10:01
    networks:
      ontap-ext:
        ipv4_address: 192.168.1.201
      ontap-cluster:
        ipv4_address: 172.30.0.11

  ontap-node2:
    image: ontap-sim-qemu:latest
    container_name: ontap-node2
    profiles: ["ontap", "ontap-node2"]
    restart: no
    stop_grace_period: 5m
    devices:
      - /dev/kvm
      - /dev/net/tun
    device_cgroup_rules:
      - 'c *:* rwm'
    cap_add:
      - NET_ADMIN
      - NET_RAW
      - MKNOD
    volumes:
      - /opt/qemu/netappsim/node2:/storage
    environment:
      - RAM_SIZE=6144
      - CPU_CORES=2
      - CPU_MODEL=host
      - MAC_PREFIX=52:54:00:10:02
    networks:
      ontap-ext:
        ipv4_address: 192.168.1.202
      ontap-cluster:
        ipv4_address: 172.30.0.12

networks:
  ontap-ext:
    name: ontap-ext
    driver: macvlan
    driver_opts:
      parent: enp0s31f6
    ipam:
      config:
        - subnet: 192.168.1.0/24
          gateway: 192.168.1.1

  ontap-cluster:
    name: ontap-cluster
    driver: bridge
    internal: true
    ipam:
      config:
        - subnet: 172.30.0.0/24


```

> **Design notes:**
>
> * **Profiles** — each node can be started individually (`ontap-node1` / `ontap-node2`) or the whole cluster at once (`ontap`); all deployment steps below use this.
> * **`restart: no`** — deliberate: a simulator node must never power itself back on after a host or Docker daemon restart. A graceful halt stays a graceful halt; the cluster comes up only on an explicit `docker compose --profile ontap up -d`.
> * **Static `172.30.0.11` / `172.30.0.12`** — these are not ONTAP traffic addresses. They give `entrypoint.sh` a deterministic way to identify the container's cluster interconnect interface, which it then moves onto the `br-clus` bridge (the real cluster traffic runs over `e0a`/`e0b` with `169.254.x.x` LIFs).
> * **`stop_grace_period: 5m`** — how long Docker waits for QEMU to exit on its own before forcing the container down.
> * **`environment`** — carries only the variables `entrypoint.sh` actually reads: `RAM_SIZE`, `CPU_CORES`, `CPU_MODEL`, `MAC_PREFIX`.

### `stop-ontap.sh`

Save as `/opt/qemu/netappsim/stop-ontap.sh` (`chmod +x`):

```
#!/bin/bash
set -e

TARGET=$1
COMPOSE_DIR="/opt/docker"

if [[ "$TARGET" != "node1" && "$TARGET" != "node2" && "$TARGET" != "all" ]]; then
    echo "Usage: sudo $0 <node1|node2|all>"
    exit 1
fi

read -s -p "Enter ONTAP admin password: " ONTAP_PASS
echo ""

if [ -z "$ONTAP_PASS" ]; then
    echo "[ERROR] Password cannot be empty."
    exit 1
fi

halt_via_serial() {
    local CONT=$1
    local HALT_SCOPE=$2

    if ! docker ps --format '{{.Names}}' | grep -qx "$CONT"; then
        echo "[SKIP] Container $CONT is not running."
        return 0
    fi

    echo "=== Graceful halt ($HALT_SCOPE) in container $CONT ==="
    ONTAP_PASS="$ONTAP_PASS" HALT_SCOPE="$HALT_SCOPE" docker exec -i -e ONTAP_PASS -e HALT_SCOPE "$CONT" python3 - << 'PYEOF'
import os, socket, sys, time

password = os.environ["ONTAP_PASS"].encode()
scope = os.environ["HALT_SCOPE"].encode()

try:
    s = socket.create_connection(("127.0.0.1", 2323), timeout=5)
except Exception as e:
    print(f"[ERROR] Failed to connect to serial port 2323: {e}")
    sys.exit(1)

s.settimeout(1.0)

def drain(wait=0.5):
    time.sleep(wait)
    out = b""
    while True:
        try:
            chunk = s.recv(4096)
            if not chunk:
                break
            out += chunk
        except socket.timeout:
            break
    return out

s.sendall(b"\r\n")
buf = drain(1.0)

if b"login:" in buf or (b"Password:" not in buf and b"::>" not in buf):
    s.sendall(b"admin\r\n")
    buf = drain(1.5)

if b"Password:" in buf:
    s.sendall(password + b"\r\n")
    buf = drain(2.0)

if b"Login incorrect" in buf:
    print("[ERROR] Incorrect ONTAP admin password.")
    s.close()
    sys.exit(1)

cmd = b"system node halt -node " + scope + b" -inhibit-takeover true -skip-lif-migration-before-shutdown true -ignore-quorum-warnings true\r\n"
s.sendall(cmd)
buf = drain(2.0)

if b"{y|n}:" in buf or b"Are you sure" in buf:
    s.sendall(b"y\r\n")

print("Waiting for ONTAP shutdown and NVRAM flush (up to 90s)...")
full_log = b""
deadline = time.time() + 90
halted = False

while time.time() < deadline:
    try:
        chunk = s.recv(4096)
        if chunk:
            full_log += chunk
            sys.stdout.write(chunk.decode(errors="ignore"))
            sys.stdout.flush()
            if b"The operating system has halted" in full_log:
                halted = True
                break
    except socket.timeout:
        pass

s.close()

if not halted:
    print("\n[ERROR] Timeout waiting for ONTAP halt. Container NOT stopped to prevent disk corruption.")
    sys.exit(1)

print("\n[OK] ONTAP OS halted cleanly.")
PYEOF

    cd "$COMPOSE_DIR" && docker compose --profile ontap stop "$CONT"
    echo "[OK] Container $CONT stopped."
}

if [ "$TARGET" == "node1" ]; then
    halt_via_serial "ontap-node1" "local"
elif [ "$TARGET" == "node2" ]; then
    halt_via_serial "ontap-node2" "local"
elif [ "$TARGET" == "all" ]; then
    halt_via_serial "ontap-node1" "local"
    halt_via_serial "ontap-node2" "local"
    cd "$COMPOSE_DIR" && docker compose --profile ontap stop
fi


```

## Deployment & Initialization Instructions

### 1. Prepare Directories, Extract `.ova` & Convert Virtual Disks

Create the working directories, place the downloaded NetApp ONTAP Simulator `.ova` archive and `CMode_licenses_9.16.1.txt` in `/opt/iso/`, extract the archive, and convert the four source `.vmdk` files into `qcow2` format for both nodes:

```
# 1. Create required directories
sudo mkdir -p /opt/qemu/netappsim/node1 /opt/qemu/netappsim/node2 /opt/docker /opt/iso

# 2. Extract the .ova archive placed in /opt/iso/ (replace with your actual filename if different)
sudo tar -xvf /opt/iso/vsim-netapp-DOT9.16.1-cm_nodar.ova -C /opt/iso/

# 3. Convert the extracted .vmdk disks to .qcow2 for both nodes
for i in 1 2 3 4; do
  sudo qemu-img convert -f vmdk -O qcow2 \
    /opt/iso/vsim-NetAppDOT-simulate-disk${i}.vmdk \
    /opt/qemu/netappsim/node1/vsim-NetAppDOT-simulate-disk${i}.qcow2
done

sudo cp /opt/qemu/netappsim/node1/vsim-NetAppDOT-simulate-disk*.qcow2 /opt/qemu/netappsim/node2/


```

### 2. Build the Docker Image

Build the custom runtime image `ontap-sim-qemu:latest` from `/opt/qemu/netappsim/`:

```
sudo docker build -t ontap-sim-qemu:latest /opt/qemu/netappsim/


```

The image is based on **`ubuntu:24.04`** and packages only the minimal components required to run the ONTAP Simulator VM inside a container:

| Component | Purpose |
| ----- | ----- |
| **`qemu-system-x86`** | Provides the `qemu-system-x86_64` hypervisor with KVM acceleration (`/dev/kvm`) to run the ONTAP virtual machine, emulate Intel `e1000` NICs, IDE disks, VNC, and serial console. |
| **`iproute2`** | Supplies the `ip` utility used by `entrypoint.sh` to create `macvtap` devices (`e0c`, `e0d`), the Linux kernel bridge (`br-clus`), and `tap` interfaces (`tap_e0a`, `tap_e0b`). |
| **`novnc`** | Serves the HTML5 web-based VNC client so you can access each node's VGA console directly from a browser. |
| **`websockify`** | Bridges WebSocket traffic from noVNC on port `8006` to QEMU's local VNC server on `127.0.0.1:5900`. |
| **`procps`** | Standard process management utilities (`ps`, `pgrep`, etc.) for runtime inspection and container diagnostics. |
| **`python3`** | Python 3 interpreter used by `stop-ontap.sh` to drive the serial console (`system node halt`) for graceful, NVRAM-safe shutdowns from inside the container. |
| **`/entrypoint.sh`** | Custom startup script baked into the image that dynamically configures the container's Layer-2 networking and launches QEMU with the mounted `.qcow2` disks. |

> **Why build a custom image instead of using a generic QEMU image (e.g. `qemux/qemu`)?**
> This solution needs more than a QEMU binary: `iproute2` for the `macvtap`/bridge/tap networking setup, `python3` for the serial-console helper that `stop-ontap.sh` runs inside each node, and `novnc` + `websockify` for the browser console. Baking exactly these into a pinned `ubuntu:24.04` base keeps the image small, the build reproducible, and the container contract explicit — `entrypoint.sh` finds everything it needs, with no runtime package installs and no dependence on a third-party image's entrypoint behaviour.

### 3. Start & Initialize Node 1

Power on the nodes one by one so you have enough time to enter the boot loader menu on each node.

```
cd /opt/docker && sudo docker compose --profile ontap-node1 up -d


```

1. Open `http://192.168.1.201:8006` in your browser (or connect via Telnet to `192.168.1.201 2323`).

2. When `Hit [Enter] to boot immediately, or any other key for command prompt` appears, press **Space** to enter `VLOADER>`.

3. Enable dual console output (required so `stop-ontap.sh` can communicate via Serial Telnet `2323` alongside noVNC) and boot:

   ```
   setenv console "comconsole,vidconsole"
   boot


   ```

4. Once ONTAP boots to the `login:` prompt, log in as `admin` (blank password) and run the cluster setup wizard:

   ```
   cluster setup


   ```

   * Answer `no` when asked if you want to create a single-node cluster.

   * Assign your cluster name, admin password, Cluster Management IP (e.g., `192.168.1.210`), and Node 1 Management IP (e.g., `192.168.1.211` on port `e0c`).

   * *(Optional)* Once setup finishes, apply the simulator licenses from `/opt/iso/CMode_licenses_9.16.1.txt` using `system license add -license-code <key>` or via System Manager (`https://192.168.1.210`).

### 4. Start & Join Node 2

Once Node 1 cluster setup is complete, start Node 2:

```
cd /opt/docker && sudo docker compose --profile ontap-node2 up -d


```

1. Open `http://192.168.1.202:8006` (or connect via Telnet to `192.168.1.202 2323`) and press **Space** to enter `VLOADER>`.

2. **Mandatory:** Set a unique serial number and system ID for Node 2 (per the official NetApp Simulator guide) along with `comconsole,vidconsole`:

   ```
   setenv SYS_SERIAL_NUM 4034389-06-2
   setenv bootarg.nvram.sysid 4034389062
   setenv console "comconsole,vidconsole"
   boot


   ```

3. Once Node 2 boots to `login:`, log in as `admin` (blank password) and join the existing cluster using Node 1's cluster interconnect IP (`169.254.1.1`):

   ```
   cluster join -clusteripaddr 169.254.1.1 -cluster-admin-user admin


   ```

   *(Alternatively, run `cluster setup` and select `join`).*

### 5. Fast Disk Reset / Rebuild Procedure

If you ever need to wipe a node back to a clean factory state (or recover from a corrupted disk image), stop the container(s) and reconvert the clean `.qcow2` disks from `/opt/iso/*.vmdk`:

```
cd /opt/docker && sudo docker compose --profile ontap down && \
for i in 1 2 3 4; do
  sudo qemu-img convert -f vmdk -O qcow2 \
    /opt/iso/vsim-NetAppDOT-simulate-disk${i}.vmdk \
    /opt/qemu/netappsim/node1/vsim-NetAppDOT-simulate-disk${i}.qcow2
done && \
sudo cp /opt/qemu/netappsim/node1/vsim-NetAppDOT-simulate-disk*.qcow2 /opt/qemu/netappsim/node2/


```

*(To reset only `node2` without affecting `node1`, stop `ontap-node2` and run the `qemu-img convert` loop targeting `/opt/qemu/netappsim/node2/` only).*

## Day-2 Operations: Graceful Shutdown & Startup

> **Critical Warning — Emulated NVRAM:** In the NetApp ONTAP Simulator, NVRAM is emulated in volatile memory and flushed to virtual disks **only** during a clean ONTAP halt. Running `docker compose stop` or `docker compose down` directly on a running node acts like pulling the power cord and will corrupt the Replicated Database (RDB).

### Graceful Shutdown (With `stop-ontap.sh`)

Ensure no external Telnet client (e.g., PuTTY) is connected to port `2323` (QEMU allows only one active connection per serial socket), then run:

* **Stop a single node (`node1` or `node2`):**

  ```
  sudo /opt/qemu/netappsim/stop-ontap.sh node1
  sudo /opt/qemu/netappsim/stop-ontap.sh node2


  ```

* **Stop the entire 2-node cluster:**

  ```
  sudo /opt/qemu/netappsim/stop-ontap.sh all


  ```

The script securely prompts for the ONTAP `admin` password, logs in over the node's serial port `2323`, and executes `system node halt`. When stopping the entire cluster (`all`), the nodes are halted **one after another**: each node gets up to 90 seconds to flush VNVRAM and print `The operating system has halted` before its container is stopped and the next node is processed. If a halt does not complete within the timeout, the script aborts immediately — the remaining node and the containers are left untouched, preventing unclean shutdowns.

### Manual Shutdown (Without `stop-ontap.sh`)

`stop-ontap.sh` is only automation around two steps; you can perform them by hand.

1. **Halt ONTAP and wait for the NVRAM flush.** Connect to the node's console — serial `telnet 192.168.1.201 2323` (node1) or `telnet 192.168.1.202 2323` (node2), or noVNC at `http://192.168.1.201:8006` / `http://192.168.1.202:8006` — log in as `admin` (the password set during cluster setup), and run:

   ```text
   system node halt -node local -inhibit-takeover true -skip-lif-migration-before-shutdown true -ignore-quorum-warnings true
   ```

   Confirm the `{y|n}` prompt with `y` and wait until the console prints:

   ```text
   The operating system has halted.
   ```

   At this point ONTAP has flushed NVRAM to the virtual disks. Use the same command for a single node or for the whole cluster.

2. **Stop the container only after that message.**

   ```bash
   cd /opt/docker
   sudo docker compose --profile ontap stop ontap-node1   # or ontap-node2
   ```

   For the whole cluster, repeat the two steps for `node1` and then `node2`, or halt both nodes first and then run:

   ```bash
   cd /opt/docker
   sudo docker compose --profile ontap stop
   ```

> **Never stop the container before the halt message.** `docker compose stop` or `down` on a running node is a power cut: NVRAM is still in RAM and the RDB can be corrupted. The services use `restart: no`, so a halted node stays halted until you explicitly run `docker compose --profile ontap up -d`.

> **Serial vs. SSH.** You can also use `ssh admin@192.168.1.210` (cluster management) or `ssh admin@192.168.1.211` / `.212` (node management). If the LIF you are connected through is owned by the node you halt, the SSH session dies with it; for a full cluster shutdown, use the per-node serial/noVNC console. QEMU exposes only one Telnet client on port `2323`, so close PuTTY/telnet before running `stop-ontap.sh`. The noVNC console uses VNC, not the serial socket.


### Startup

The nodes can be started in any order:

* **Start the entire 2-node cluster:**

  ```
  cd /opt/docker && sudo docker compose --profile ontap up -d


  ```

* **Start a single node (`node1` or `node2`):**

  ```
  cd /opt/docker && sudo docker compose --profile ontap-node1 up -d
  cd /opt/docker && sudo docker compose --profile ontap-node2 up -d


  ```

## Verification & Troubleshooting

* **Verify Cluster Health, HA, Failover, Ports & Interfaces:**
  Log into the Cluster Management LIF (`192.168.1.210`) via SSH or console and verify both nodes report `Health: true` and `Eligibility: true`, as well as the status of cluster HA, storage failover, network ports, and LIFs:

  ```
  cluster show
  system node show
  network port show
  network interface show


  ```

* **Verify Full-Mesh Cluster Interconnect:**
  Confirm that every cluster LIF can ping all cluster LIFs across both nodes (replace `<cluster-name>` with your actual cluster name; on Node 1 the cluster LIF IPs are in the `169.254.1.x` subnet, and on Node 2 they are in the `169.254.2.x` or auto-assigned — adjust to match `network interface show -role cluster`):

  ```
  # From Node 1 (or using Node 1's cluster LIFs) to Node 2:
  network ping -lif <node-name>_clus1 -lif-owner <cluster-name> -destination 169.254.2.1
  network ping -lif <node-name>_clus1 -lif-owner <cluster-name> -destination 169.254.2.2
  network ping -lif <node-name>_clus2 -lif-owner <cluster-name> -destination 169.254.2.1
  network ping -lif <node-name>_clus2 -lif-owner <cluster-name> -destination 169.254.2.2


  ```

* **`stop-ontap.sh` Times Out Connecting to Port `2323`:**

  * Close any open Telnet sessions to `192.168.1.201:2323` or `192.168.1.202:2323`.

  * Verify `console="comconsole,vidconsole"` is persisted in `VLOADER>` (`setenv console "comconsole,vidconsole"`).

* **Node 2 Panics or Fails `cluster join` with Duplicate System ID:**

  * Node 2 was booted without changing `SYS_SERIAL_NUM` and `bootarg.nvram.sysid` in `VLOADER>`. Stop `ontap-node2`, rebuild its `.qcow2` disks using the [Fast Disk Reset Procedure](#5-fast-disk-reset--rebuild-procedure), and set the unique IDs in `VLOADER>` before booting.

* **Disk / RDB Corruption After an Unplanned Shutdown:**

  * If a container is stopped abruptly (e.g., host power loss or accidental `docker compose stop/down`) and the disk structure or RDB becomes corrupted, rebuild the `.qcow2` disks from the source `.vmdk` files using the [Fast Disk Reset Procedure](#5-fast-disk-reset--rebuild-procedure) rather than wiping and reinitializing via the `Ctrl+C` Boot Menu — reconverting the `.vmdk` images is significantly faster and guarantees a clean factory state.

## Optional: Host Access to Simulator Addresses (macvlan-host)

By Linux kernel design, the Docker host cannot reach `macvlan`/`macvtap` addresses (`192.168.1.201`/`.202` and the cluster LIFs `192.168.1.210`–`.212`) on the same physical NIC — they are visible only from other machines on the LAN. The optional **macvlan-host** container fixes this: a stateless `network_mode: host` helper with `NET_ADMIN` that creates a `macvlan` interface on your wired NIC, gives it a spare LAN address and a route to the simulator subnet — so the host (and, via Docker's MASQUERADE, every bridge-network container) gets direct access to `.193`–`.222`. Starting or stopping it never affects the running cluster.

Full guide — files, setup, verification and caveats: [MACVLAN_HOST.md](MACVLAN_HOST.md).

<!-- {% endraw %} -->
