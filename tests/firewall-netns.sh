#!/bin/bash
# The firewall (roninos-tuning's firewall.nft) against real packets: two network namespaces joined
# by a veth pair, made without root (unshare -rn). "This PC" (A) loads the rules; "another PC on the
# same WiFi" (B) tries to reach it. Prints one line per check; exit 1 on the first that fails.
#   tests/firewall-netns.sh <firewall.nft>
set -euo pipefail
rules=$(readlink -f "${1:?firewall.nft}")
# as root (CI's sudo) a new network namespace is enough: a new user namespace's root could not read
# the checkout, under a home only its owner may enter
if [ "$(id -u)" = 0 ]; then own=-n; else own=-rn; fi
[ "${INNER:-}" = 1 ] || exec unshare "$own" env INNER=1 "$0" "$rules"
W=$(mktemp -d)
# the rules as shipped, their folder of extra ports here: one port opened there
mkdir "$W/fw.d"; echo 'tcp dport 445 accept' > "$W/fw.d/test.nft"
sed "s|/etc/roninos/firewall.d/|$W/fw.d/|" "$rules" > "$W/rules.nft"
grep -q "$W/fw.d/" "$W/rules.nft"
nft -f "$W/rules.nft"
ip link set lo up
unshare -n sleep 60 & b=$!
sleep 0.3
ip link add fw0 type veth peer name fw1
ip link set fw1 netns "$b"
ip addr add 10.9.0.1/24 dev fw0; ip link set fw0 up
inb() { nsenter -n -t "$b" "$@"; }
inb ip addr add 10.9.0.2/24 dev fw1; inb ip link set fw1 up; inb ip link set lo up
# a container network's bridge (docker compose names them br-<id>)
ip link add br-test type veth peer name fw3
ip link set fw3 netns "$b"
ip addr add 10.9.1.1/24 dev br-test; ip link set br-test up
inb ip addr add 10.9.1.2/24 dev fw3; inb ip link set fw3 up
listen() {   # listen <tcp|udp> <port>: in A, writes what it receives to $W/<proto>-<port>
  python3 -I - "$1" "$2" "$W/$1-$2" <<'PY' &
import socket, sys
proto, port, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM if proto == "tcp" else socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("0.0.0.0", port)); s.settimeout(4)
try:
    if proto == "tcp":
        s.listen(1); c, _ = s.accept(); data = c.recv(100)
    else:
        data, _ = s.recvfrom(100)
    open(out, "wb").write(data)
except OSError:
    pass
PY
}
send() {     # send <tcp|udp> <port> [address]: from B to A
  inb python3 -I -c '
import socket, sys
proto, port = sys.argv[1], int(sys.argv[2])
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM if proto == "tcp" else socket.SOCK_DGRAM)
s.settimeout(2)
try:
    if proto == "tcp":
        s.connect((sys.argv[3], port)); s.send(b"hi")
    else:
        s.sendto(b"hi", (sys.argv[3], port))
except OSError:
    pass' "$1" "$2" "${3:-10.9.0.1}"
}
check() {    # check <tcp|udp> <port> <reached|blocked> <what> [address]
  rm -f "$W/$1-$2"
  listen "$1" "$2"; sleep 0.3; send "$1" "$2" "${5:-}"; wait $!
  got=blocked; [ -s "$W/$1-$2" ] && got=reached
  echo "$1/$2 ($4): $got"
  [ "$got" = "$3" ] || { echo "FAIL: expected $3"; exit 1; }
}
check tcp 631 blocked "printing (CUPS)"
check udp 631 blocked "cups-browsed"
check tcp 22 blocked "ssh"
check tcp 1024 blocked "the system's own ports (below 1025)"
check udp 137 blocked "the system's own ports (below 1025)"
# the ports above 1024 are open, as Fedora Workstation and Bazzite: games hosting on the local
# network (Minecraft's "Open to LAN" on a random port, Terraria, Factorio) and their discovery
check tcp 1025 reached "the first port above the system's"
check tcp 40123 reached "Minecraft's Open to LAN (a random port)"
check udp 34197 reached "Factorio"
check udp 65535 reached "the last port"
check udp 5353 reached "mDNS: printers and other devices found on the network"
check udp 27036 reached "Steam: games on the local network"
check tcp 27036 reached "Steam Remote Play"
check tcp 445 reached "a port opened in /etc/roninos/firewall.d"
check tcp 8080 reached "a container on a docker compose network" 10.9.1.1
# what this PC asked for comes back: an answer to its own connection
inb python3 -I -c '
import socket
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("0.0.0.0", 9000)); s.listen(1); s.settimeout(5)
c, _ = s.accept(); c.send(b"answer")' & sleep 0.3
ans=$(python3 -I -c '
import socket
s = socket.create_connection(("10.9.0.2", 9000), 3); print(s.recv(10).decode())')
wait $!
echo "outgoing connection's answer: $ans"
[ "$ans" = answer ] || { echo "FAIL: the answer did not come back"; exit 1; }
kill "$b" 2>/dev/null || true
echo "firewall: all checks passed"
