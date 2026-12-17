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

    cd "$COMPOSE_DIR" && docker compose stop "$CONT"
    echo "[OK] Container $CONT stopped."
}

if [ "$TARGET" == "node1" ]; then
    halt_via_serial "ontap-node1" "local"
elif [ "$TARGET" == "node2" ]; then
    halt_via_serial "ontap-node2" "local"
elif [ "$TARGET" == "all" ]; then
    if docker ps --format '{{.Names}}' | grep -qx "ontap-node1"; then
        halt_via_serial "ontap-node1" "*"
        cd "$COMPOSE_DIR" && docker compose --profile ontap stop
    elif docker ps --format '{{.Names}}' | grep -qx "ontap-node2"; then
        halt_via_serial "ontap-node2" "*"
        cd "$COMPOSE_DIR" && docker compose --profile ontap stop
    else
        echo "[SKIP] No ONTAP containers are running."
    fi
fi

