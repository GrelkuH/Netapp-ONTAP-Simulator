# Host Access to Simulator Addresses — macvlan-host helper

## Why

By Linux kernel design, the host cannot communicate with `macvlan`/`macvtap` addresses assigned on the same physical NIC. Without this helper, the simulator management IPs (`192.168.1.201`/`.202`) and the cluster LIFs (`192.168.1.210`–`.212`) are reachable only from other machines on the LAN — not from the Docker host itself, and not from containers on regular Docker bridge networks.

## What It Does

The `macvlan-host` container (`network_mode: host`, `NET_ADMIN`) is a stateless helper: on start it creates a `macvlan` interface (`mode bridge`) named `macvlan-host` on your wired NIC, assigns it a spare LAN address (`192.168.1.250/32`) and adds a route to the simulator subnet (`192.168.1.192/27`). The host then has direct access to every address in that range (`.193`–`.222`), and Docker's MASQUERADE extends the same reachability to all bridge-network containers. The container keeps no state — stopping or restarting it never affects the running cluster.

## Files

### `Dockerfile`

Save as `/opt/qemu/netappsim/macvlan-host/Dockerfile`:

```
FROM alpine:3.25
RUN apk add --no-cache iproute2
COPY macvlan-host.sh /macvlan-host.sh
RUN chmod 755 /macvlan-host.sh
ENTRYPOINT ["/macvlan-host.sh"]


```

### `macvlan-host.sh`

Save as `/opt/qemu/netappsim/macvlan-host/macvlan-host.sh` (adjust MACVLAN_HOST_PARENT enp0s31f6 to match your host LAN interface)(`chmod +x`):

```
#!/bin/sh
set -eu

IFACE="${MACVLAN_HOST_PARENT:-enp0s31f6}"
MACVLAN_HOST_IP="${MACVLAN_HOST_IP:-192.168.1.250/32}"
NET="${MACVLAN_HOST_RANGE:-192.168.1.192/27}"

ip link show "$IFACE" >/dev/null 2>&1 || { echo "parent $IFACE not found"; exit 1; }

ip link show macvlan-host >/dev/null 2>&1 || ip link add macvlan-host link "$IFACE" type macvlan mode bridge
ip addr flush dev macvlan-host
ip addr add "$MACVLAN_HOST_IP" dev macvlan-host
ip link set macvlan-host up
ip route replace "$NET" dev macvlan-host

echo "macvlan-host up: $MACVLAN_HOST_IP, route $NET via $IFACE"
exec sleep infinity


```

### `docker-compose.macvlan-host.yml`

Save as `/opt/docker/docker-compose.macvlan-host.yml`(adjust MACVLAN_HOST_PARENT=enp0s31f6 to match your host LAN interface):

```
services:
  macvlan-host:
    build:
      context: /opt/qemu/netappsim/macvlan-host
    image: local/macvlan-host:1.0
    container_name: macvlan-host
    profiles: ["macvlan-host", "ontap"]
    restart: unless-stopped
    network_mode: host
    cap_add:
      - NET_ADMIN
    environment:
      - MACVLAN_HOST_PARENT=enp0s31f6
      - MACVLAN_HOST_IP=192.168.1.250/32
      - MACVLAN_HOST_RANGE=192.168.1.192/27


```

## Run & Verify

Adjust `MACVLAN_HOST_PARENT` (your wired NIC), `MACVLAN_HOST_IP` (a spare address outside the DHCP pool) and `MACVLAN_HOST_RANGE` if needed, then start it together with the cluster:

```
cd /opt/docker
sudo docker compose -f docker-compose.yml -f docker-compose.macvlan-host.yml --profile ontap up -d --build


```

The file is also a valid standalone compose document, so the helper can run on its own:

```
sudo docker compose -f docker-compose.macvlan-host.yml --profile macvlan-host up -d --build


```

Verify from the host:

```
ip route show dev macvlan-host    # 192.168.1.192/27 dev macvlan-host
ping -c 2 192.168.1.210      # cluster LIF
ssh admin@192.168.1.210      # ONTAP CLI via the cluster management LIF


```

## Caveats

- `MACVLAN_HOST_PARENT` must be a **wired** interface — `macvlan` does not work over Wi-Fi.
- `MACVLAN_HOST_IP` must be free on the LAN and outside the DHCP pool.
- `MACVLAN_HOST_RANGE` must cover every address you want to reach (`192.168.1.192/27` covers hosts `.193`–`.222`, including `.201`/`.202` and LIFs `.210`–`.212`).
- The container shares the host network namespace, so the `macvlan-host` interface and route survive `docker stop macvlan-host`. To remove them completely: `sudo ip link del macvlan-host`.
