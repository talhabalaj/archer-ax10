#!/bin/sh
# Offline test for ax10.sh: stubs wl/brctl/ip/iptables/uci and a fake /sys/class/net.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/net/wl1.1/brport" "$T/net/wl1.4/brport" "$T/net/br-lan" "$T/run"
mkdir -p "$T/sys6/br-iot"; echo 0 > "$T/sys6/br-iot/disable_ipv6"
ln -s ../../br-lan "$T/net/wl1.4/brport/bridge"
ln -s ../../br-lan "$T/net/wl1.1/brport/bridge"
: > "$T/inittab"; : > "$T/calls"
: > "$T/arp"; : > "$T/leases"
# The parts of ax10.sh that come with the downloaded files (src/95-extra.sh), in place
# as on a router that has the release.
mkdir -p "$T/run/files"; cp "$ROOT/build/ax10-files/extra.sh" "$T/run/files/extra.sh"
# ax10.sh sees a grep with BusyBox 1.19's options only (the router's): -x, for one, is
# not there, and a script using it would quietly never match. (ax10.sh sets its own
# PATH; AX10_TEST_PATH goes in front of it.) Each call is counted, to show it is used.
REAL_GREP="$(command -v grep)"
mkdir -p "$T/bb"
cat > "$T/bb/grep" <<EOF
#!/bin/sh
echo x >> "$T/grep_calls"
for a in "\$@"; do
  case "\$a" in
    --) break ;;
    -?*) case "\${a#-}" in *[!HhnlLoqvsriwFEcmABCef0-9]*) echo "grep: invalid option in \$a (BusyBox 1.19)" >&2; exit 2 ;; esac
         case "\$a" in -*e|-*f|-*m|-*A|-*B|-*C) break ;; esac ;;
    *) break ;;
  esac
done
exec "$REAL_GREP" "\$@"
EOF
chmod +x "$T/bb/grep"

cat > "$T/bin/uci" <<EOF
#!/bin/sh
case "\$*" in
  *iot_ssid*) echo "wifi iot" ;;
  *iot_key*) echo "password123" ;;
  *iot_enabled*) echo "1" ;;
  *network.lan.ipaddr*) echo "192.168.0.1" ;;
  *iot_noinet*) echo "aa:bb:cc:dd:ee:02" ;;
  *iot_lan_open*) echo "aa:bb:cc:dd:ee:05" ;;
  *iot_static*) echo "aa:bb:cc:dd:ee:01,192.168.50.10" ;;
  *iot_via_router*) echo "udp:54321@192.168.0.5>192.168.50.20 any>192.168.50.21 tcp:80@192.168.0.6 tcp:80;x>192.168.50.22 icmp:1>192.168.50.23 tcp:81@1.2.3>192.168.50.24" ;;
  *iot_allow_lan*) echo "tcp:8899@192.168.50.10 udp:5353 udp:6001-6010@192.168.50.137 tcp:9-1 icmp:1 tcp:80@1.2.3 tcp:80;x tcp:70000 tcp:81@192.168.50.010 tcp:8123@192.168.50.137>192.168.0.20 any@192.168.50.11>192.168.0.21 any>192.168.0.22 tcp:82>1.2.3 any:83 tcp:84>192.168.0.5>192.168.0.6 tcp:85@192.168.50.137>192.168.0.020" ;;
  *) exit 1 ;;
esac
EOF
# wl: remembers ssid/bss per interface in files.
cat > "$T/bin/wl" <<EOF
#!/bin/sh
echo "wl \$*" >> "$T/calls"
i=\$2; shift 2
case "\$1" in
  ssid) if [ -n "\$2" ]; then echo "\$2" > "$T/run/ssid.\$i"; else echo "Current SSID: \"\$(cat "$T/run/ssid.\$i" 2>/dev/null)\""; fi ;;
  bss) if [ -n "\$2" ]; then echo "\$2" > "$T/run/bss.\$i"; else cat "$T/run/bss.\$i" 2>/dev/null || echo down; fi ;;
  dwds) if [ -n "\$2" ]; then echo "\$2" > "$T/dwds"; else cat "$T/dwds" 2>/dev/null || echo 0; fi ;;
  assoclist) if [ "\$i" = wl1.3 ]; then echo "assoclist AA:BB:CC:00:00:08"; echo "assoclist AA:BB:CC:00:00:09"; fi
             if [ "\$i" = wl1.1 ]; then echo "assoclist AA:BB:CC:00:00:20"; echo "assoclist AA:BB:CC:00:00:21"; fi ;;
  macmode) if [ -n "\$2" ]; then echo "\$2" > "$T/run/macmode.\$i"; else cat "$T/run/macmode.\$i" 2>/dev/null; fi ;;
  wsec) cat "$T/run/wsec.\$i" 2>/dev/null || echo 4 ;;
  sta_info) cat "$T/sta.\$2" 2>/dev/null ;;
  map) if [ -n "\$2" ]; then [ "\$2" = 0 ] && echo "0x0:" > "$T/map" || echo "0x\$2:" > "$T/map"; else cat "$T/map" 2>/dev/null || echo "0x0:"; fi ;;
esac
EOF
cat > "$T/bin/hostapd_cli" <<EOF
#!/bin/sh
echo "hostapd_cli \$*" >> "$T/calls"
# not running (yet) while \$T/hapd_down exists
case "\$*" in *ping*) [ -e "$T/hapd_down" ] && exit 1; echo PONG; exit 0 ;; esac
echo OK
EOF
cat > "$T/bin/brctl" <<EOF
#!/bin/sh
echo "brctl \$*" >> "$T/calls"
case "\$1" in
  addbr) mkdir -p "$T/net/\$2" ;;
  delif) rm -f "$T/net/\$3/brport/bridge" ;;
  addif) ln -sf "../../\$2" "$T/net/\$3/brport/bridge" ;;
esac
EOF
cat > "$T/bin/ip" <<EOF
#!/bin/sh
echo "ip \$*" >> "$T/calls"
case "\$*" in "-6 neigh"*) cat "$T/neigh6" 2>/dev/null ;; esac
EOF
# iptables: remembers appended/inserted rules so -C works after the first apply.
cat > "$T/bin/iptables" <<EOF
#!/bin/sh
PATH="\${PATH#$T/bb:}"   # (a stand-in itself runs on this machine: its grep, not the BusyBox one)
echo "iptables \$*" >> "$T/calls"
args="\$*"; tbl=filter
case "\$1" in -t) tbl=\$2; shift 2; args="\$*";; esac
op=\$1; shift
case "\$op" in
  -C) grep -qxF "\$tbl \$*" "$T/rules" 2>/dev/null ;;
  -A) echo "\$tbl \$*" >> "$T/rules" ;;
  -I) ch=\$1; shift; [ "\$1" -eq "\$1" ] 2>/dev/null && shift; echo "\$tbl \$ch \$*" >> "$T/rules" ;;
  -D) grep -qxF "\$tbl \$*" "$T/rules" 2>/dev/null || exit 1
      grep -vxF "\$tbl \$*" "$T/rules" > "$T/r2"; mv "$T/r2" "$T/rules" ;;
  -F) [ -f "$T/rules" ] && grep -v "^\$tbl \$1 " "$T/rules" > "$T/r2"; mv "$T/r2" "$T/rules" 2>/dev/null || true ;;
  -S) grep "^\$tbl \$1 " "$T/rules" 2>/dev/null || true ;;
esac
EOF
# dnsmasq init stub + a copy of the stock include file.
cat > "$T/bin/dnsmasq-init" <<EOF
#!/bin/sh
echo "dnsmasq \$*" >> "$T/calls"
EOF
printf 'cache-size=0\n' > "$T/dnsmasq.conf"
cat > "$T/bin/nvram" <<EOF
#!/bin/sh
echo "nvram \$*" >> "$T/calls"
EOF
mkdir -p "$T/brf"; echo " wl1.4 wl0.4 wds1.4 wds0.4" > "$T/brf/deny_all"
cat > "$T/bin/mount" <<EOF
#!/bin/sh
echo "mount \$*" >> "$T/calls"
EOF
cat > "$T/bin/umount" <<EOF
#!/bin/sh
echo "umount \$*" >> "$T/calls"
EOF
printf '%s\n' 'nvram set ${CONFIG_WIFI}_map="3" # BH BSS + FH BSS' 'nvram set ${RTORCFG_WIFI}_dwds="1"' > "$T/tplink_brcm.sh"
# tc: remembers root htb and ingress qdiscs per device so "qdisc show" works, and
# classes so "class show" does (a root qdisc's removal takes its classes with it).
# $T/tc_keep: "class del" fails, as the kernel's does while a filter points at the class.
cat > "$T/bin/tc" <<'EOF'
#!/bin/sh
PATH="${PATH#@T@/bb:}"   # (a stand-in itself runs on this machine: its grep, not the BusyBox one)
echo "tc $*" >> "@T@/calls"
case "$1 $2" in
  "qdisc add") case "$*" in *" root handle 1: htb"*) echo "$4 htb" >> "@T@/qdiscs" ;; *" ingress") echo "$4 ingress" >> "@T@/qdiscs" ;; esac ;;
  "qdisc del") k=htb; [ "$5" = ingress ] && k=ingress
               grep -vx "$4 $k" "@T@/qdiscs" > "@T@/q2" 2>/dev/null; mv "@T@/q2" "@T@/qdiscs" 2>/dev/null
               [ "$k" = htb ] && { grep -v "^$4 " "@T@/classes" > "@T@/c2" 2>/dev/null; mv "@T@/c2" "@T@/classes" 2>/dev/null; } ;;
  "qdisc show") grep "^$4 " "@T@/qdiscs" 2>/dev/null | sed "s/^$4 htb/qdisc htb 1: root/; s/^$4 ingress/qdisc ingress ffff:/" ;;
  "class add") echo "$4 $8" >> "@T@/classes" ;;
  "class del") [ -e "@T@/tc_keep" ] && exit 2
               grep -vx "$4 $6" "@T@/classes" > "@T@/c2" 2>/dev/null; mv "@T@/c2" "@T@/classes" 2>/dev/null ;;
  "class show") grep "^$4 " "@T@/classes" 2>/dev/null | while read d c; do echo "class htb $c parent 1:1 prio 1 rate 2000Kbit"; done ;;
esac
exit 0
EOF
sed "s#@T@#$T#g" "$T/bin/tc" > "$T/tc.new" && mv "$T/tc.new" "$T/bin/tc"
# ip6tables: same rule memory as iptables, in its own files.
cat > "$T/bin/ip6tables" <<EOF
#!/bin/sh
PATH="\${PATH#$T/bb:}"   # (a stand-in itself runs on this machine: its grep, not the BusyBox one)
echo "ip6tables \$*" >> "$T/calls"
args="\$*"; tbl=filter
case "\$1" in -t) tbl=\$2; shift 2; args="\$*";; esac
op=\$1; shift
case "\$op" in
  -C) grep -qxF "\$tbl \$*" "$T/rules6" 2>/dev/null ;;
  -A) echo "\$tbl \$*" >> "$T/rules6" ;;
  -I) ch=\$1; shift; [ "\$1" -eq "\$1" ] 2>/dev/null && shift; echo "\$tbl \$ch \$*" >> "$T/rules6" ;;
  -D) grep -qxF "\$tbl \$*" "$T/rules6" 2>/dev/null || exit 1
      grep -vxF "\$tbl \$*" "$T/rules6" > "$T/r6"; mv "$T/r6" "$T/rules6" ;;
  -F) [ -f "$T/rules6" ] && grep -v "^\$tbl \$1 " "$T/rules6" > "$T/r6"; mv "$T/r6" "$T/rules6" 2>/dev/null || true ;;
  -S) grep "^\$tbl \$1 " "$T/rules6" 2>/dev/null || true ;;
esac
EOF
# dnsmasq --test: refuses the config while $T/dnsmasq_reject exists.
cat > "$T/bin/dnsmasq-test" <<EOF
#!/bin/sh
[ ! -f "$T/dnsmasq_reject" ]
EOF
chmod +x "$T/bin/"*

# lockrun.py: what lockrun.lua does on the router (lockf, then exec in the same
# process, so the program holds the lock), for machines without nixio. Python opens
# files close-on-exec, which would let the lock go at exec: set_inheritable keeps it.
cat > "$T/lockrun.py" <<'EOF'
import fcntl, os, sys, time
f = open(sys.argv[1], "a")
deadline = time.time() + float(sys.argv[2])
while True:
    try:
        fcntl.lockf(f, fcntl.LOCK_EX | fcntl.LOCK_NB); break
    except OSError:
        if time.time() >= deadline:
            s = os.environ.get("AX10_BUSY_SLEEP")
            if s: time.sleep(float(s))
            sys.exit(75)
        time.sleep(0.1)
os.set_inheritable(f.fileno(), True)
os.execv(sys.argv[3], sys.argv[3:])
EOF
PY="$(command -v python3)"; [ -n "$PY" ] || { echo "FAIL: python3 is needed (the lock tests stand in for lockrun.lua with it)"; exit 1; }
# hold_lock: something else holds the run lock (a sleeper under lockrun.py); free_lock lets it go.
hold_lock() { mkdir -p "$T/run"; "$PY" "$T/lockrun.py" "$T/run/run.lock" 5 /bin/sleep 300 & HOLDER=$!; sleep 1; }
free_lock() { kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null || true; }
lock_free() { "$PY" "$T/lockrun.py" "$T/run/run.lock" 0 /bin/sh -c : 2>/dev/null; }

# iot <uci stub> <script> <args...>: run ax10.sh with every host touch-point stubbed.
iot() {
  u="$1"; s="$2"; shift 2
  env WAN_DEV="${WAN_DEV:-none}" UCI="$u" WL="$T/bin/wl" LUA="$T/bin/lua" DHCP6S_CONF="$T/dhcp6s.conf" DHCP6S_INIT="$T/bin/none" HOTPLUG_IFACE="$T/hotplug" DNSMASQ_HUP=true COMMIT_FLASH="$T/bin/none" DOH_WARMUP=0 DNSMASQ_BIN="$T/bin/dnsmasq-test" DNSMASQ_MAIN="$T/dnsmasq.conf" HAPD_CLI="$T/bin/hostapd_cli" BRCTL="$T/bin/brctl" IP="$T/bin/ip" \
      IPT="$T/bin/iptables" IPT6="$T/bin/ip6tables" TC="$T/bin/tc" \
      MOUNT="$T/bin/mount" UMOUNT="$T/bin/umount" PROC_MOUNTS="$T/mounts" NVRAM="$T/bin/nvram" BRF="$T/brf" \
      WIFI_SH="$T/tplink_brcm.sh" DNSMASQ_CONF="$T/dnsmasq.conf" DNSMASQ_INIT="$T/bin/dnsmasq-init" \
      NET="$T/net" RUN="$T/run" INITTAB="$T/inittab" SELF="$T/ax10.sh" LEGACY_SELF="$T/iot.sh" WWW="$T/www" LUCI_CTL="$T/ctl" \
      ARP="$T/arp" SYS6="$T/sys6" LEASES="$T/leases" INIT_HUP=true CLIENTS="$T/clients.json" MESH_LIST="$T/mesh.json" \
      LIFELINE_BIN="$T/bin/dropbear" LIFELINE_PID="$T/run/ssh.pid" UBUS="$T/bin/ubus" PATH="$T/bin:$PATH" \
      LOCKRUN="$PY $T/lockrun.py" WATCH_BUSY_SLEEP=0 AX10_TEST_PATH="$T/bb" PING="$T/bin/ping" BOOT_GRACE="${BOOT_GRACE:-0}" \
      sh "$s" "$@"
}
run() { iot "$T/bin/uci" "$ROOT/ax10.sh" "$@"; }

fail() { echo "FAIL: $1"; echo "--- calls"; cat "$T/calls"; exit 1; }
has() { grep -qF -- "$1" "$T/calls" || fail "expected call: $1"; }

run apply || true
has "brctl addbr br-iot"
# IPv6 is switched off on the IoT bridge and dropped as a second layer.
[ "$(cat "$T/sys6/br-iot/disable_ipv6")" = 1 ] || fail "IPv6 not disabled on br-iot"
has "ip6tables -A AX10_IOT6 -j DROP"
has "ip6tables -I INPUT 1 -i br-iot -j AX10_IOT6"
has "ip6tables -I FORWARD 1 -i br-iot -j AX10_IOT6"
has "ip6tables -I FORWARD 1 -o br-iot -j AX10_IOT6"
has "brctl delif br-lan wl1.4"
has "brctl addif br-iot wl1.4"
has "hostapd_cli -i wl1.4 set ssid wifi iot"
has "hostapd_cli -i wl1.4 set wpa_passphrase password123"
has "hostapd_cli -i wl1.4 set ignore_broadcast_ssid 0"
has "hostapd_cli -i wl1.4 reload_wpa_psk"
has "wl -i wl1.4 closed 0"
has "wl -i wl1.4 bss up"
has "ip addr add 192.168.50.1/24 dev br-iot"
has "iptables -A AX10_IOT_FWD -i br-lan -o br-iot -j ACCEPT"
has "iptables -A AX10_IOT_FWD -i br-iot -o br+ -m state --state ESTABLISHED,RELATED -j ACCEPT"
has "iptables -A AX10_IOT_FWD -i br-iot -o br+ -j DROP"
has "iptables -A AX10_IOT_FWD -i br-iot -m mac --mac-source aa:bb:cc:dd:ee:02 -j DROP"
has "iptables -A AX10_IOT_FWD -i br-iot -o br-lan -s 192.168.50.10 -p tcp --dport 8899 -j ACCEPT"
has "iptables -A AX10_IOT_FWD -i br-iot -o br-lan -p udp --dport 5353 -j ACCEPT"
has "iptables -A AX10_IOT_FWD -i br-iot -o br-lan -s 192.168.50.137 -p udp --dport 6001:6010 -j ACCEPT"
# With a home address (">ip") the rule reaches only that home device; "any" is every port.
has "iptables -A AX10_IOT_FWD -i br-iot -o br-lan -s 192.168.50.137 -d 192.168.0.20 -p tcp --dport 8123 -j ACCEPT"
has "iptables -A AX10_IOT_FWD -i br-iot -o br-lan -s 192.168.50.11 -d 192.168.0.21 -j ACCEPT"
has "iptables -A AX10_IOT_FWD -i br-iot -o br-lan -d 192.168.0.22 -j ACCEPT"
grep -E "AX10_IOT_FWD -i br-iot -o br-lan.*(dport 8[2345] |192\.168\.0\.0?20 .*dport 85|192\.168\.0\.[56] )" "$T/calls" && fail "a malformed IoT -> home rule with a home address reached iptables"
# An IoT device switched to "can reach home devices": every port, home bridge only,
# before the drop to the home side; still nothing to the router.
open_ln="$(grep -n 'AX10_IOT_FWD -i br-iot -o br-lan -m mac --mac-source aa:bb:cc:dd:ee:05 -j ACCEPT' "$T/rules" | cut -d: -f1)"
drop_ln="$(grep -n 'AX10_IOT_FWD -i br-iot -o br+ -j DROP' "$T/rules" | cut -d: -f1)"
[ -n "$open_ln" ] && [ -n "$drop_ln" ] && [ "$open_ln" -lt "$drop_ln" ] || fail "any-port rule for an IoT device missing or after the drop ($open_ln/$drop_ln)"
grep -q 'AX10_IOT_IN.*ee:05' "$T/rules" && fail "any-port IoT device was let into the router"
[ "$(grep -c "AX10_IOT_FWD -i br-iot -o br-lan.*ACCEPT" "$T/calls")" -ge 3 ] && ! grep -E "AX10_IOT_FWD -i br-iot -o br-lan.*(icmp|9:1|1\.2\.3 |70000|;x|\.010|dport 81 )" "$T/calls" >/dev/null || fail "a malformed IoT -> home rule reached iptables: $(grep 'br-iot -o br-lan' "$T/calls")"
has "iptables -A AX10_IOT_IN -j DROP"
has "dnsmasq restart"
has "iptables -t nat -A AX10_IOT_NAT -s 192.168.50.0/24 ! -o br+ -j MASQUERADE"
# Home -> IoT as the router (iot_via_router): only the named IoT device, source
# rewritten on the way into br-iot; a rule without an IoT address, or malformed, is skipped.
has "iptables -t nat -A AX10_IOT_NAT -o br-iot -s 192.168.0.5 -d 192.168.50.20 -p udp --dport 54321 -j MASQUERADE"
has "iptables -t nat -A AX10_IOT_NAT -o br-iot -d 192.168.50.21 -j MASQUERADE"
[ "$(grep -c 'AX10_IOT_NAT -o br-iot' "$T/calls")" = 2 ] || fail "a via-router rule without an IoT address, or malformed, reached iptables: $(grep 'AX10_IOT_NAT -o br-iot' "$T/calls")"
grep -qx "cache-size=0" "$T/dnsmasq.conf" || fail "stock dnsmasq lines kept"
[ "$(echo $(cat "$T/brf/deny_all"))" = "wl0.4 wds0.4" ] || fail "br-filter deny_all still lists wl1.4: $(cat "$T/brf/deny_all")"
grep -qx "dhcp-range=set:iot,192.168.50.100,192.168.50.200,255.255.255.0,12h" "$T/dnsmasq.conf" || fail "dhcp range"
grep -qx "dhcp-option=tag:iot,6,1.1.1.1,8.8.8.8" "$T/dnsmasq.conf" || fail "dns option"
grep -qx "dhcp-host=aa:bb:cc:dd:ee:01,192.168.50.10" "$T/dnsmasq.conf" || fail "static lease"
[ "$(cat "$T/run/orig_bridge")" = br-lan ] || fail "orig bridge recorded"

# Order inside the FORWARD chain: block-to-LAN and no-inet drops come before the final accept.
order="$(grep -n 'AX10_IOT_FWD -i br-iot' "$T/rules" | cut -d: -f1 | tr '\n' ' ')"
last="$(grep -n 'AX10_IOT_FWD -i br-iot -j ACCEPT' "$T/rules" | cut -d: -f1)"
for n in $order; do [ "$n" -le "$last" ] || fail "rule after final accept"; done
# "Internet off" must also cut connections that are already open: no rule may
# accept established traffic from IoT without limiting it to the home side, and
# the no-inet drop must come before anything that could accept Internet traffic.
grep -q 'AX10_IOT_FWD -i br-iot -m state' "$T/rules" && fail "established IoT traffic is accepted before the no-inet drop"
noinet_ln="$(grep -n 'AX10_IOT_FWD -i br-iot -m mac --mac-source aa:bb:cc:dd:ee:02 -j DROP' "$T/rules" | cut -d: -f1)"
[ -n "$noinet_ln" ] || fail "no-inet drop missing"
grep -n 'AX10_IOT_FWD -i br-iot' "$T/rules" | grep -v -- '-o br' | while IFS=: read n rule; do
  case "$rule" in *"-j ACCEPT"*) [ "$n" -gt "$noinet_ln" ] || { echo "FAIL: accept without -o before the no-inet drop: $rule"; exit 1; } ;; esac
done || exit 1

# Second pass is a no-op: nothing moved, firewall not rebuilt.
: > "$T/calls"
run apply || true
grep -v "hostapd_cli .* ping" "$T/calls" | grep -q "brctl\|-F AX10\|dnsmasq\|hostapd_cli" && fail "second apply was not idempotent"   # (the ping that asks whether hostapd runs the slot is only a question)

# Something re-enables IPv6 on the bridge: the next pass turns it off again.
echo 0 > "$T/sys6/br-iot/disable_ipv6"
run apply || true
[ "$(cat "$T/sys6/br-iot/disable_ipv6")" = 1 ] || fail "IPv6 on br-iot not switched off again"

# Same rules in the wrong order (final accept first) must be noticed and rebuilt.
{ echo "filter AX10_IOT_FWD -i br-iot -j ACCEPT"
  grep -vxF "filter AX10_IOT_FWD -i br-iot -j ACCEPT" "$T/rules"; } > "$T/r3"
mv "$T/r3" "$T/rules"
: > "$T/calls"; run apply || true
has "iptables -F AX10_IOT_FWD"
drop_ln="$(grep -nxF 'filter AX10_IOT_FWD -i br-iot -o br+ -j DROP' "$T/rules" | head -n1 | cut -d: -f1)"
acc_ln="$(grep -nxF 'filter AX10_IOT_FWD -i br-iot -j ACCEPT' "$T/rules" | head -n1 | cut -d: -f1)"
[ -n "$drop_ln" ] && [ -n "$acc_ln" ] && [ "$drop_ln" -lt "$acc_ln" ] || fail "rule order not repaired"
[ "$(grep -cxF 'filter AX10_IOT_FWD -i br-iot -j ACCEPT' "$T/rules")" -eq 1 ] || fail "final accept not exactly once"
: > "$T/calls"; run apply || true
grep -q -- "-F AX10" "$T/calls" && fail "apply not stable after order repair"

# TP-Link Wi-Fi restart puts its own SSID back: the next pass re-applies ours.
echo "e2b6520c958f5e14820332d7ee1a39" > "$T/run/ssid.wl1.4"; : > "$T/calls"
run apply || true
has "hostapd_cli -i wl1.4 set ssid wifi iot"

# Mesh flags back on the slot: patch the TP-Link script and rebuild the radio once.
echo 1 > "$T/dwds"; echo "0x3:  Fronthaul-BSS  Backhaul-BSS" > "$T/map"; : > "$T/calls"
run apply || true
has "mount --bind $T/run/overlay/tplink_brcm.sh $T/tplink_brcm.sh"
grep -q 'CONFIG_WIFI}_map="0"' "$T/run/overlay/tplink_brcm.sh" || fail "map not patched"
grep -q 'RTORCFG_WIFI}_dwds="0"' "$T/run/overlay/tplink_brcm.sh" || fail "dwds not patched"
has "nvram set wl1.4_dwds=0"
has "wl -i wl1 down"
has "wl -i wl1.4 dwds 0"
has "wl -i wl1.4 map 0"
has "wl -i wl1 up"
# ...and not again within 10 minutes, even if the flags come back.
echo 1 > "$T/dwds"; : > "$T/calls"
run apply || true
grep -q "wl -i wl1 down" "$T/calls" && fail "radio bounced twice within 10 minutes"
rm -f "$T/dwds"

# A per-client wds interface in br-lan is moved into br-iot.
mkdir -p "$T/net/wds1.4.1/brport"; ln -s ../../br-lan "$T/net/wds1.4.1/brport/bridge"; : > "$T/calls"
run apply || true
has "brctl addif br-iot wds1.4.1"

# stop removes the block and restores the original bridge.
: > "$T/calls"
run stop
grep -q "ax10-iot" "$T/dnsmasq.conf" && fail "dnsmasq block not removed"
has "brctl addif br-lan wl1.4"
has "wl -i wl1.4 bss down"
has "wl -i wl1.4 dwds 1"
has "wl -i wl1.4 map 3"
grep -qE "wl1\.1 (ssid|closed|dwds|map|bss down)|-i wl1\.1 set" "$T/calls" && fail "changed the main Wi-Fi"
has "brctl delbr br-iot"
has "ip6tables -X AX10_IOT6"
grep -q "AX10_IOT6" "$T/rules6" && fail "IPv6 drop rules left behind after stop"

# lan_mode=selected: only allowlisted home MACs may reach IoT; no blanket accept.
cat > "$T/bin/uci2" <<EOF
#!/bin/sh
case "\$*" in
  *iot_lan_mode*) echo "selected" ;;
  *iot_lan_allow*) echo "aa:bb:cc:00:00:01" ;;
  *) exec "$T/bin/uci" "\$@" ;;
esac
EOF
chmod +x "$T/bin/uci2"; : > "$T/calls"
iot "$T/bin/uci2" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
has "iptables -A AX10_IOT_FWD -i br-lan -o br-iot -m mac --mac-source aa:bb:cc:00:00:01 -j ACCEPT"
grep -q "AX10_IOT_FWD -i br-lan -o br-iot -j ACCEPT" "$T/calls" && fail "selected mode still has the blanket home->IoT accept"

# A dead SSH lifeline is restarted by the boot/watch path.
cat > "$T/bin/dropbear" <<EOF
#!/bin/sh
echo "dropbear \$*" >> "$T/calls"
EOF
chmod +x "$T/bin/dropbear"
# boot (as boot.sh runs it: a non-executable copy via sh) starts the network.
mkdir -p "$T/run/files/web"; : > "$T/run/files/web/ax10.lua"; : > "$T/inittab"; : > "$T/calls"
cp "$ROOT/ax10.sh" "$T/ax10.sh"; chmod 600 "$T/ax10.sh"
iot "$T/bin/uci" "$T/ax10.sh" boot >/dev/null 2>&1 || true
[ "$(readlink "$T/net/wl1.4/brport/bridge")" = "../../br-iot" ] || fail "boot did not put wl1.4 in br-iot"
grep -q "ax10-iot-watch" "$T/inittab" || fail "boot did not register the watcher"
# The lifeline starts in the background; give it up to 5 s.
i=0; while [ $i -lt 50 ] && ! grep -qF "dropbear -p" "$T/calls"; do sleep 0.1; i=$((i + 1)); done
has "dropbear -p"

# --- known devices: new IoT leases are pinned; the lock lets only pinned devices join.
cat > "$T/bin/uci4" <<EOF
#!/bin/sh
echo "uci \$*" >> "$T/calls"
case "\$*" in
  "set "*) exit 0 ;;
  *iot_lock*) cat "$T/lock_on" 2>/dev/null || echo 0 ;;
  *) exec "$T/bin/uci" "\$@" ;;
esac
EOF
chmod +x "$T/bin/uci4"
printf '%s\n' "1000 AA:BB:CC:DD:EE:05 192.168.50.150 cam *" "1000 aa:bb:cc:dd:ee:01 192.168.50.10 logger *" \
  "1000 aa:bb:cc:dd:ee:07 192.168.0.50 laptop *" > "$T/leases"
: > "$T/calls"
iot "$T/bin/uci4" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
has "uci set openvpn.archer_boot.iot_static=aa:bb:cc:dd:ee:01,192.168.50.10 aa:bb:cc:dd:ee:05,192.168.50.150"
grep -q "dhcp-host=aa:bb:cc:dd:ee:05,192.168.50.150" "$T/dnsmasq.conf" || fail "new fixed address not in dnsmasq.conf"
grep -q "aa:bb:cc:dd:ee:07" "$T/calls" && fail "home device pinned on the IoT network"
grep -q "macmode 2" "$T/calls" && fail "locked although the lock is off"
# Lock on: allow list of the known devices, allow-only mode.
echo 1 > "$T/lock_on"; : > "$T/calls"
iot "$T/bin/uci4" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
has "wl -i wl1.4 mac AA:BB:CC:DD:EE:01 AA:BB:CC:DD:EE:05"
has "wl -i wl1.4 macmode 2"
# The "allow new devices" window lifts it.
: > "$T/calls"
iot "$T/bin/uci4" "$ROOT/ax10.sh" open 600 >/dev/null 2>&1 || true
[ -s "$T/run/open_until" ] || fail "open did not record its window"
grep -q "macmode 2" "$T/calls" && fail "locked while open to new devices"
rm -f "$T/lock_on" "$T/run/open_until"; : > "$T/leases"
# TP-Link's allow list must not close the guest Wi-Fi.
cat > "$T/bin/uci5" <<EOF
#!/bin/sh
case "\$*" in
  *access_control.settings.enable*) echo on ;;
  *access_control.settings.access_mode*) cat "$T/ac_mode" ;;
  "show wireless") echo "wireless.guest2g.guest='on'" ;;
  *wireless.guest2g.ifname*) echo "wl1.3" ;;
  *) exec "$T/bin/uci" "\$@" ;;
esac
EOF
chmod +x "$T/bin/uci5"; mkdir -p "$T/net/wl1.3"
echo white > "$T/ac_mode"; : > "$T/calls"
iot "$T/bin/uci5" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
has "wl -i wl1.3 macmode 0"
# ...nor its firewall chain: connected guests are accepted by MAC, IPv4 and IPv6.
has "iptables -t raw -I access_control 1 -j ax10_guest_ac"
has "iptables -t raw -A ax10_guest_ac -m mac --mac-source aa:bb:cc:00:00:08 -j ACCEPT"
has "ip6tables -t raw -A ax10_guest_ac -m mac --mac-source aa:bb:cc:00:00:09 -j ACCEPT"
: > "$T/calls"
iot "$T/bin/uci5" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
grep -q "raw -F ax10_guest_ac" "$T/calls" && fail "guest accept rules rebuilt with no change"
echo black > "$T/ac_mode"; : > "$T/calls"
iot "$T/bin/uci5" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
grep -q "wl -i wl1.3 macmode 0" "$T/calls" && fail "guest Wi-Fi filter removed in block-list mode"
has "iptables -t raw -D access_control -j ax10_guest_ac"

# --- speed limits: guests, a per-device cap and a mesh guest, all matched by MAC.
mkdir -p "$T/net/wl1.3"
echo 1 > "$T/guest_on"; echo 0 > "$T/wan_on"
# TP-Link's client list: 06 is a guest behind the mesh satellite (capped), 05 an
# offline guest and 04 a home device (both left alone).
printf '%s' '{"AA-BB-CC-00-00-06":{"mac":"AA-BB-CC-00-00-06","connect_status":1,"guest":"GUEST"},"AA-BB-CC-00-00-05":{"mac":"AA-BB-CC-00-00-05","connect_status":0,"guest":"GUEST"},"AA-BB-CC-00-00-04":{"mac":"AA-BB-CC-00-00-04","connect_status":1,"guest":"NON_GUEST"}}' > "$T/clients.json"
cat > "$T/bin/uci3" <<EOF
#!/bin/sh
case "\$*" in
  "show wireless") echo "wireless.guest2g.guest='on'" ;;
  *wireless.guest2g.ifname*) echo "wl1.3" ;;
  *iot_guest_limit*) cat "$T/guest_on" ;;
  *iot_guest_down*) echo "5" ;;
  *iot_guest_up*) echo "2" ;;
  *iot_guest_fast*) echo "AA:BB:CC:00:00:09" ;;
  *iot_caps*) [ -f "$T/caps" ] && cat "$T/caps" || exit 1 ;;
  *iot_wan_shape*) cat "$T/wan_on" ;;
  *iot_wan_down*) echo "90" ;;
  *iot_wan_up*) echo "40" ;;
  *iot_prio*) [ -f "$T/prio_on" ] && echo 1 || echo 0 ;;
  *iot_wan_auto*) [ -f "$T/auto_on" ] && echo 1 || echo 0 ;;
  *iot_wan_max_down*) echo 200 ;;
  *iot_guest_low*) [ -f "$T/glow_on" ] && echo 1 || echo 0 ;;
  *) exec "$T/bin/uci" "\$@" ;;
esac
EOF
chmod +x "$T/bin/uci3"
echo "aa-bb-cc-00-00-07=10/0" > "$T/caps"     # download-only cap, given with dashes
: > "$T/calls"; : > "$T/qdiscs"
iot "$T/bin/uci3" "$ROOT/ax10.sh" shape >/dev/null 2>&1 || true
for c in iptables ip6tables; do
  for m in 08 06 07; do
    has "$c -t mangle -A AX10_SHAPE_IN -i br-lan -m mac --mac-source aa:bb:cc:00:00:$m -j CONNMARK --set-xmark 0x1000000/0x1000000"
  done
  has "$c -t mangle -A AX10_SHAPE -m connmark --mark 0x1000000/0x1000000 -j BLOGSKIP"
  has "$c -t mangle -I FORWARD 1 -j AX10_SHAPE"
done
grep -qi "aa:bb:cc:00:00:09" "$T/calls" && fail "full-speed guest was shaped"
grep -qi "aa:bb:cc:00:00:0[45]" "$T/calls" && fail "offline guest or home device was shaped"
has "tc filter add dev br-lan parent ffff: protocol all prio 10 u32 match u32 0 0 action mirred egress redirect dev ifb0"
for m in 06 07 08; do has "match ether dst aa:bb:cc:00:00:$m"; done
for m in 06 08; do has "match ether src aa:bb:cc:00:00:$m"; done
grep -q "match ether src aa:bb:cc:00:00:07" "$T/calls" && fail "upload capped although the cap is download-only"
has "htb rate 5mbit ceil 5mbit"
has "htb rate 2mbit ceil 2mbit"
has "htb rate 10mbit ceil 10mbit"
has "sfq perturb 10 limit 30"
[ -f "$T/run/shape.sig" ] || fail "shape.sig not written"
# Nothing changed: no rebuild.
: > "$T/calls"
iot "$T/bin/uci3" "$ROOT/ax10.sh" shape >/dev/null 2>&1 || true
grep -q "tc qdisc add" "$T/calls" && fail "second sync rebuilt tc"
grep -q -- "-A AX10_SHAPE" "$T/calls" && fail "second sync re-added rules"
# Queues gone (e.g. TP-Link reset them): rebuilt.
: > "$T/qdiscs"; : > "$T/calls"
iot "$T/bin/uci3" "$ROOT/ax10.sh" shape >/dev/null 2>&1 || true
has "tc qdisc add dev br-lan root handle 1: htb default 10"
# Whole connection capped: everything skips acceleration, no per-device marks.
echo 1 > "$T/wan_on"; : > "$T/calls"
iot "$T/bin/uci3" "$ROOT/ax10.sh" shape >/dev/null 2>&1 || true
has "iptables -t mangle -A AX10_SHAPE -j BLOGSKIP"
has "ip6tables -t mangle -A AX10_SHAPE -j BLOGSKIP"
# ...except traffic between home and IoT, which is never internet traffic: it keeps
# the fast path, so it stays out of the whole-connection cap (rules before BLOGSKIP).
for c in iptables ip6tables; do
  for r in "-i br-iot -o br-lan" "-i br-lan -o br-iot"; do
    has "$c -t mangle -A AX10_SHAPE $r -j RETURN"
    [ "$(grep -n -- "$c -t mangle -A AX10_SHAPE $r -j RETURN" "$T/calls" | head -1 | cut -d: -f1)" -lt "$(grep -n -- "$c -t mangle -A AX10_SHAPE -j BLOGSKIP" "$T/calls" | head -1 | cut -d: -f1)" ] ||
      fail "home <-> IoT traffic sent off the fast path ($c: RETURN must come before BLOGSKIP)"
  done
done
has "tc class add dev br-lan parent 1: classid 1:1 htb rate 90mbit ceil 90mbit"
has "tc class add dev ifb0 parent 1: classid 1:1 htb rate 40mbit ceil 40mbit"
grep -q -- "-A AX10_SHAPE_IN" "$T/calls" && fail "per-device marks added with the whole connection capped"
grep -q "classid 1:2 " "$T/calls" && fail "priority lane built while it is off"
# Priority lane: class 1:2 first in line, guaranteed 40%, with the call and game filters.
: > "$T/prio_on"; : > "$T/calls"
iot "$T/bin/uci3" "$ROOT/ax10.sh" shape >/dev/null 2>&1 || true
has "tc class add dev br-lan parent 1:1 classid 1:2 htb rate 36mbit ceil 90mbit"
has "tc class add dev ifb0 parent 1:1 classid 1:2 htb rate 16mbit ceil 40mbit"
has "tc class add dev br-lan parent 1:1 classid 1:10 htb rate 54mbit ceil 90mbit"
has "tc filter add dev br-lan parent 1: protocol ip prio 2 u32 match ip protocol 17 0xff match ip sport 8800 0xfff8 flowid 1:2"
has "tc filter add dev ifb0 parent 1: protocol ip prio 2 u32 match ip protocol 17 0xff match ip dport 8800 0xfff8 flowid 1:2"
has "tc filter add dev ifb0 parent 1: protocol ipv6 prio 3 u32 match ip6 protocol 17 0xff match u16 0x0000 0xfe00 at 4 flowid 1:2"
has "tc filter add dev br-lan parent 1: protocol ip prio 2 u32 match ip tos 0xb8 0xfc flowid 1:2"
rm -f "$T/prio_on"
# Guests last: a bottom lane at 10%, guest caps nested in it, uncapped directions caught by it.
: > "$T/glow_on"; : > "$T/prio_on"; : > "$T/calls"
iot "$T/bin/uci3" "$ROOT/ax10.sh" shape >/dev/null 2>&1 || true
has "tc class add dev br-lan parent 1:1 classid 1:3 htb rate 9mbit ceil 90mbit"
has "tc class add dev br-lan parent 1:1 classid 1:10 htb rate 45mbit ceil 90mbit"
has "tc class add dev br-lan parent 1:3 classid"
has "tc filter add dev br-lan parent 1: protocol all prio 1 u32 match ether dst aa:bb:cc:00:00:08 flowid 1:4"
has "tc filter add dev ifb0 parent 1: protocol all prio 1 u32 match ether src aa:bb:cc:00:00:06 flowid 1:4"
has "tc class add dev br-lan parent 1:3 classid 1:4 htb rate 9mbit ceil 90mbit"
grep -q "match ether dst aa:bb:cc:00:00:07 flowid 1:4" "$T/calls" && fail "home device put in the guest lane"
has "tc qdisc add dev br-lan parent 1:2 handle 2: sfq perturb 10 limit 127"
# A guest leaves: only the devices' part is redone. The lanes, their queues (a call's
# among them) and the automatic limit carry on.
cp "$T/clients.json" "$T/clients.keep"; sed 's/"AA-BB-CC-00-00-06","connect_status":1/"AA-BB-CC-00-00-06","connect_status":0/' "$T/clients.keep" > "$T/clients.json"
: > "$T/calls"
iot "$T/bin/uci3" "$ROOT/ax10.sh" shape >/dev/null 2>&1 || true
grep -q "qdisc del dev br-lan root\|qdisc add dev br-lan root\|classid 1:2 \|classid 1:10 " "$T/calls" && fail "a guest leaving rebuilt the lanes"
for d in br-lan ifb0; do has "tc filter del dev $d parent 1: prio 1"; done
for c in 11 12 13; do has "tc class del dev br-lan classid 1:$c"; done
for c in 11 13; do has "tc class del dev ifb0 classid 1:$c"; done   # 1:12's cap is download-only
grep -q "aa:bb:cc:00:00:06" "$T/calls" && fail "a guest that left is still capped"
has "match ether dst aa:bb:cc:00:00:08 flowid 1:4"
has "tc class add dev br-lan parent 1:1 classid 1:11 htb rate 10mbit"
[ "$(grep -c "^br-lan 1:1[1-9]" "$T/classes")" = 2 ] || fail "device classes not replaced one for one: $(grep "^br-lan" "$T/classes" | tr '\n' ' ')"
grep -q "aa:bb:cc:00:00:06" "$T/run/shape.sig" && fail "shape.sig still lists the guest that left"
grep -q "only the devices' own limits changed" "$T/run/iot.log" || fail "device-only change not logged"
# A device class that won't go away: the lanes are rebuilt instead.
cp "$T/clients.keep" "$T/clients.json"; : > "$T/tc_keep"; : > "$T/calls"
iot "$T/bin/uci3" "$ROOT/ax10.sh" shape >/dev/null 2>&1 || true
rm -f "$T/tc_keep"
has "tc qdisc add dev br-lan root handle 1: htb default 10"
has "match ether dst aa:bb:cc:00:00:06"
rm -f "$T/glow_on" "$T/prio_on" "$T/clients.keep"
# Everything off: cleared, including the old guest-only limit's leftovers.
echo 0 > "$T/wan_on"; echo 0 > "$T/guest_on"; rm -f "$T/caps"
echo "mangle PREROUTING -j AX10_GUEST" >> "$T/rules"; : > "$T/run/guest.sig"; : > "$T/calls"
iot "$T/bin/uci3" "$ROOT/ax10.sh" shape >/dev/null 2>&1 || true
has "tc qdisc del dev br-lan root"
has "tc qdisc del dev br-lan ingress"
has "tc qdisc del dev wl1.3 root"
grep -q "AX10_GUEST" "$T/rules" && fail "old guest-limit rule left behind"
grep -q "AX10_SHAPE" "$T/rules" "$T/rules6" 2>/dev/null && fail "shape rules left behind"
[ ! -f "$T/run/shape.sig" ] || fail "shape.sig left behind after limits off"
[ ! -f "$T/run/guest.sig" ] || fail "guest.sig left behind"

# --- web UI installer: the dashboard at /, its backend as ax10.lua, and nothing of
# TP-Link's own UI touched. An upgrade from a version that patched it (pages, menu,
# language files, login redirect, the old controller name) takes those down.
rm -rf "$T/run/files" "$T/run/ui" "$T/run/overlay" "$T/www" "$T/ctl"
mkdir -p "$T/run/files" "$T/www/config" "$T/www/locale/en_US" "$T/www/modules/advanced/wireless" "$T/ctl" \
         "$T/run/ui" "$T/run/overlay/wireless" "$T/run/overlay/config" "$T/run/overlay/locale-en_US"
cp -R "$ROOT/build/ax10-files/." "$T/run/files/"
printf '%s\n' 'stock root redirect' > "$T/index.html"
printf '%s\n' 'stock login' > "$T/www/login.html"
: > "$T/ctl/iot_net.lua"                                       # the controller's old name
printf 'none %s none 0 0\n' "$T/www/modules/advanced/wireless" "$T/www/config" "$T/www/locale/en_US" "$T/www/login.html" > "$T/mounts"
: > "$T/calls"; : > "$T/run/iot.log"
run ui >/dev/null 2>&1 || true
[ -f "$T/ctl/ax10.lua" ] || fail "the backend was not installed as ax10.lua"
[ ! -e "$T/ctl/iot_net.lua" ] || fail "the old controller (iot_net.lua) was left in place"
has "mount --bind $T/run/files/web/dashboard.html $T/index.html"
grep -q "mount --bind .*login.html" "$T/calls" && fail "TP-Link's login page was bound over"
for d in "$T/www/modules/advanced/wireless" "$T/www/config" "$T/www/locale/en_US" "$T/www/login.html"; do has "umount $d"; done
[ ! -e "$T/run/ui" ] && [ ! -e "$T/run/overlay/wireless" ] && [ ! -e "$T/run/overlay/config" ] && [ ! -e "$T/run/overlay/locale-en_US" ] || fail "the old UI's RAM copies were left behind"
grep -q "back to stock" "$T/run/iot.log" || fail "no note that TP-Link's UI is back to stock"
# Nothing of TP-Link's left to take down: a second run touches none of it.
: > "$T/mounts"; : > "$T/calls"
run ui >/dev/null 2>&1 || true
grep -q "umount $T/www" "$T/calls" && fail "a second install unmounted TP-Link's UI again"
has "mount --bind $T/run/files/web/dashboard.html $T/index.html"
grep -q "www/config\|www/locale\|modules/advanced" "$T/calls" && fail "the install touched TP-Link's own pages"

# Lock 1: held by another process -> the run waits, gives up and changes nothing.
hold_lock; : > "$T/calls"
set +e; ( LOCK_WAIT=1 run apply >/dev/null 2>&1 ); st=$?; set -e
[ "$st" = 75 ] || fail "apply did not give up (exit 75) while the lock was held (exit $st)"
[ ! -s "$T/calls" ] || fail "apply touched the router while the lock was held"
kill -0 "$HOLDER" 2>/dev/null || fail "the holder was disturbed"

# Lock 2: the holder killed outright -> the lock is free at once; nothing stale is left.
kill -9 "$HOLDER"; wait "$HOLDER" 2>/dev/null || true
rm -f "$T/run/fw.sig"; : > "$T/calls"
( LOCK_WAIT=1 run apply >/dev/null 2>&1 ) || true
[ -s "$T/calls" ] || fail "the lock of a killed holder was not free"

# Lock 3: let go after a normal run; `status` doesn't take it.
run apply >/dev/null 2>&1 || true
lock_free || fail "lock still held after a normal run"
hold_lock; run status >/dev/null 2>&1 || fail "status waited for the lock"; free_lock

# Lock 4: concurrent runs take turns, so the rules end up in order.
rm -f "$T/run/fw.sig"
run apply >/dev/null 2>&1 & run apply >/dev/null 2>&1 & run apply >/dev/null 2>&1 & wait
acc='filter AX10_IOT_FWD -i br-iot -j ACCEPT'
[ "$(grep -cxF "$acc" "$T/rules")" -eq 1 ] || fail "concurrent runs: final accept not exactly once"
drop_ln="$(grep -nxF 'filter AX10_IOT_FWD -i br-iot -o br+ -j DROP' "$T/rules" | head -n1 | cut -d: -f1)"
acc_ln="$(grep -nxF "$acc" "$T/rules" | head -n1 | cut -d: -f1)"
last_ln="$(grep -n '^filter AX10_IOT_FWD ' "$T/rules" | tail -n1 | cut -d: -f1)"
[ -n "$drop_ln" ] && [ "$drop_ln" -lt "$acc_ln" ] || fail "concurrent runs: drop not before accept"
[ "$acc_ln" -eq "$last_ln" ] || fail "concurrent runs: final accept is not last"

# Lock 5: a holder killed while five runs wait for it: still one run at a time.
for round in 1 2 3; do
  hold_lock; rm -f "$T/run/fw.sig"
  run apply >/dev/null 2>&1 & run apply >/dev/null 2>&1 & run apply >/dev/null 2>&1 & run apply >/dev/null 2>&1 & run apply >/dev/null 2>&1 &
  sleep 1; kill -9 "$HOLDER"; wait
  [ "$(grep -cxF "$acc" "$T/rules")" -eq 1 ] || fail "killed holder + 5 waiters: two runs built the firewall at once (round $round)"
done
lock_free || fail "lock left held after the waiters"

# --- home allow list: radios take listed MACs only, unlisted ones are kicked, and an
# unlisted home client behind the satellite (04 in the client list) is dropped by MAC;
# guests (06 behind the satellite, 08/09 on the guest radio) are left alone.
mkdir -p "$T/net/wl1.1"; rm -f "$T/run/home_drop"
cat > "$T/bin/uci6" <<EOF
#!/bin/sh
case "\$*" in
  *iot_home_lock*) [ -f "$T/home_on" ] && echo 1 || echo 0 ;;
  *iot_home_allow*) echo "aa:bb:cc:00:00:20" ;;
  *iot_home_keep*) echo "aa:bb:cc:00:00:30" ;;
  "show wireless") echo "wireless.guest2g.guest='on'" ;;
  *wireless.guest2g.ifname*) echo "wl1.3" ;;
  *) exec "$T/bin/uci" "\$@" ;;
esac
EOF
chmod +x "$T/bin/uci6"
: > "$T/home_on"; : > "$T/calls"
iot "$T/bin/uci6" "$ROOT/ax10.sh" home >/dev/null 2>&1 || true
has "wl -i wl1.1 mac AA:BB:CC:00:00:20 AA:BB:CC:00:00:30"
has "wl -i wl1.1 macmode 2"
has "wl -i wl1.1 deauthenticate AA:BB:CC:00:00:21"
grep -q "deauthenticate AA:BB:CC:00:00:20" "$T/calls" && fail "listed device kicked off the home Wi-Fi"
has "iptables -t raw -I PREROUTING 1 -i br-lan -j AX10_HOME"
has "iptables -t raw -A AX10_HOME -m mac --mac-source aa:bb:cc:00:00:04 -j DROP"
has "ip6tables -t raw -A AX10_HOME -m mac --mac-source aa:bb:cc:00:00:04 -j DROP"
grep -q "AX10_HOME -m mac --mac-source aa:bb:cc:00:00:0[689]" "$T/calls" && fail "guest dropped by the home allow list"
grep -q "AX10_HOME -m mac --mac-source aa:bb:cc:00:00:20" "$T/calls" && fail "listed device dropped"
# A device dropped earlier that moves to the guest Wi-Fi is let go.
echo "aa:bb:cc:00:00:04 aa:bb:cc:00:00:08" > "$T/run/home_drop"; : > "$T/calls"
iot "$T/bin/uci6" "$ROOT/ax10.sh" home >/dev/null 2>&1 || true
grep -q "aa:bb:cc:00:00:08" "$T/run/home_drop" && fail "device on the guest Wi-Fi still dropped"
grep -q "aa:bb:cc:00:00:04" "$T/run/home_drop" || fail "unlisted home device no longer dropped"
# Nothing changes on a second run.
: > "$T/calls"
iot "$T/bin/uci6" "$ROOT/ax10.sh" home >/dev/null 2>&1 || true
grep -q "raw -F AX10_HOME\|macmode 2" "$T/calls" && fail "home allow list rebuilt with no change"
# A satellite on a wired backhaul is a wired home client to TP-Link (40 here); unlisted,
# it is still never dropped. Its Wi-Fi client (41) is an ordinary home client.
cp "$T/clients.json" "$T/clients.keep"
sed 's/}}$/},"AA-BB-CC-00-00-40":{"mac":"AA-BB-CC-00-00-40","connect_status":1,"guest":"NON_GUEST"},"AA-BB-CC-00-00-41":{"mac":"AA-BB-CC-00-00-41","connect_status":1,"guest":"NON_GUEST"}}/' "$T/clients.keep" > "$T/clients.json"
# Spread over lines, and the client's chosen name is "product_name": only the
# "device" object's MACs count, so the client gets no exemption from its name.
cat > "$T/mesh.json" <<'X'
{ "easymesh_client_list": [ { "StationGrid": [
    { "mac": "AA-BB-CC-00-00-41", "name": "product_name", "connection_type": "5GHz" } ],
  "device": {
    "status": "CONNECTED", "connection_type": "wire", "product_name": "Archer C6",
    "ip_mac": "00-00-00-00-00-00", "mac_24g": "AA-BB-CC-00-00-42", "mac_5g": "AA-BB-CC-00-00-43",
    "mac": "AA-BB-CC-00-00-40" },
  "mac": "AA-BB-CC-00-00-40" } ] }
X
: > "$T/calls"; iot "$T/bin/uci6" "$ROOT/ax10.sh" home >/dev/null 2>&1 || true
grep -q "aa:bb:cc:00:00:40" "$T/run/home_drop" && fail "the mesh satellite was dropped by the home allow list"
grep -q "aa:bb:cc:00:00:41" "$T/run/home_drop" || fail "an unlisted client of the satellite was not dropped"
mv "$T/clients.keep" "$T/clients.json"; rm -f "$T/mesh.json"; echo "aa:bb:cc:00:00:04" > "$T/run/home_drop"
# Lock off: radios open, chain gone.
rm -f "$T/home_on"; : > "$T/calls"
iot "$T/bin/uci6" "$ROOT/ax10.sh" home >/dev/null 2>&1 || true
has "wl -i wl1.1 macmode 0"
has "iptables -t raw -D PREROUTING -i br-lan -j AX10_HOME"

# --- home allow list edits go through ax10.sh (stateful uci: settings are really saved).
mkdir -p "$T/u"; rm -f "$T/u/"* "$T/run/home_seen" "$T/run/home_drop"
cat > "$T/bin/uci7" <<EOF
#!/bin/sh
case "\$*" in
  "-q get openvpn.archer_boot.iot_home_"*|"-q get openvpn.archer_boot.iot_enabled") k="\${3#openvpn.archer_boot.}"; cat "$T/u/\$k" 2>/dev/null ;;
  "-q get openvpn.archer_boot.iot_usage_"*) k="\${3#openvpn.archer_boot.}"; cat "$T/u/\$k" 2>/dev/null ;;
  "-q get openvpn.archer_boot.iot_static"|"-q get openvpn.archer_boot.iot_forget"|"-q get openvpn.archer_boot.iot_caps"|"-q get openvpn.archer_boot.iot_noinet"|"-q get openvpn.archer_boot.iot_guest_fast"|"-q get openvpn.archer_boot.iot_lan_allow"|"-q get openvpn.archer_boot.iot_lan_open"|"-q get openvpn.archer_boot.iot_hidden"|"-q get openvpn.archer_boot.iot_hidden_devices") k="\${3#openvpn.archer_boot.}"; cat "$T/u/\$k" 2>/dev/null ;;
  "set openvpn.archer_boot.iot_"*) kv="\${2#openvpn.archer_boot.}"; echo "\${kv#*=}" > "$T/u/\${kv%%=*}" ;;
  "-q delete openvpn.archer_boot.iot_usage_"*) rm -f "$T/u/\${3#openvpn.archer_boot.}" ;;
  "add_list openvpn.archer_boot.iot_usage_"*) kv="\${2#openvpn.archer_boot.}"; f="$T/u/\${kv%%=*}"; v="\${kv#*=}"
      if [ -s "\$f" ]; then printf ' %s' "\$v" >> "\$f"; else printf '%s' "\$v" > "\$f"; fi ;;
  "commit openvpn") ;;
  "show wireless") echo "wireless.guest2g.guest='on'" ;;
  *wireless.guest2g.ifname*) echo "wl1.3" ;;
  *wireless.wl03.ssid*) echo "home net" ;;
  *wireless.wl03.psk_key*) echo 'pa<ss&"w0rd' ;;
  *) exec "$T/bin/uci" "\$@" ;;
esac
EOF
chmod +x "$T/bin/uci7"
cat > "$T/bin/lua" <<EOF
#!/bin/sh
echo "lua \$*" >> "$T/calls"
case "\$*" in *"doh.lua check"*) [ -f "$T/doh_healthy" ]; exit ;; esac
case "\$1" in *mqtt.lua)
    echo "mqtt user=\$MQTT_USER pass=\$MQTT_PASS" >> "$T/mqtt_env"
    if [ -f "$T/mqtt_ok" ]; then cat "\$5" >> "$T/mqtt_sent"; exit 0; else echo "no answer from \$2:\$3" >&2; exit 1; fi ;;
esac
exec sleep 30
EOF
chmod +x "$T/bin/lua"; mkdir -p "$T/www/js/libs"; : > "$T/www/js/libs/jquery.min.js"; : > "$T/www/js/libs/jquery.qrcode.min.js"
h() { iot "$T/bin/uci7" "$ROOT/ax10.sh" "$@" >/dev/null 2>&1; }
# The lock can't go on with an empty list.
h home-set lock 1 && fail "lock turned on with an empty allow list"
# An empty list with the window open enrolls the home clients on the radios (not guests).
echo 1 > "$T/u/iot_home_lock"; h home-open 600
grep -q "aa:bb:cc:00:00:20" "$T/u/iot_home_allow" || fail "open window did not enroll a home device into an empty list"
grep -q "aa:bb:cc:00:00:08" "$T/u/iot_home_allow" && fail "guest enrolled into the home allow list"
h home-close
# add / keep / unkeep / remove
h home-allow add AA-BB-CC-00-00-40 || fail "home-allow add failed"
grep -q "aa:bb:cc:00:00:40" "$T/u/iot_home_allow" || fail "add did not save"
h home-allow keep aa:bb:cc:00:00:40; grep -q "aa:bb:cc:00:00:40" "$T/u/iot_home_keep" || fail "keep did not save"
h home-allow unkeep aa:bb:cc:00:00:40
grep -q "aa:bb:cc:00:00:40" "$T/u/iot_home_keep" && fail "unkeep left it pinned"
grep -q "aa:bb:cc:00:00:40" "$T/u/iot_home_allow" || fail "unkeep took it off the list"
h home-allow remove aa:bb:cc:00:00:40; grep -q "aa:bb:cc:00:00:40" "$T/u/iot_home_allow" && fail "remove did not save"
h home-allow add "bad;rm" && fail "bad MAC accepted"
# Re-adding an expired device starts a fresh clock instead of expiring it again.
echo 1 > "$T/u/iot_home_expire"
echo "aa:bb:cc:00:00:50 1000000000" >> "$T/run/home_seen"
h home-allow add aa:bb:cc:00:00:50; h home
grep -q "aa:bb:cc:00:00:50" "$T/u/iot_home_allow" || fail "re-added device expired again at once"
# A settings edit waits for a run in progress (one lock for both), then lands.
hold_lock
iot "$T/bin/uci7" "$ROOT/ax10.sh" home-allow add aa:bb:cc:00:00:52 > "$T/ep.out" 2>&1 & ep=$!
sleep 2; grep -q "aa:bb:cc:00:00:52" "$T/u/iot_home_allow" && fail "a settings edit ran while another run held the lock"
free_lock; set +e; wait "$ep"; est=$?; set -e; [ "$est" = 0 ] || fail "the waiting settings edit failed (exit $est): $(cat "$T/ep.out")"
grep -q "aa:bb:cc:00:00:52" "$T/u/iot_home_allow" || fail "the waiting settings edit was lost"
h home-allow remove aa:bb:cc:00:00:52
# Expiry never empties the list.
echo "aa:bb:cc:00:00:60" > "$T/u/iot_home_allow"; : > "$T/u/iot_home_keep"
echo "aa:bb:cc:00:00:60 1000000000" > "$T/run/home_seen"; h home
[ -n "$(cat "$T/u/iot_home_allow")" ] || fail "expiry emptied the allow list"
# With the lock off, nothing is ever taken off the saved list.
echo 0 > "$T/u/iot_home_lock"; echo "aa:bb:cc:00:00:60 aa:bb:cc:00:00:61" > "$T/u/iot_home_allow"
printf '%s\n' "aa:bb:cc:00:00:60 1000000000" "aa:bb:cc:00:00:61 1000000000" > "$T/run/home_seen"; h home
[ "$(cat "$T/u/iot_home_allow")" = "aa:bb:cc:00:00:60 aa:bb:cc:00:00:61" ] || fail "entries expired off the allow list while the lock was off: $(cat "$T/u/iot_home_allow")"
echo 1 > "$T/u/iot_home_lock"; echo "aa:bb:cc:00:00:60" > "$T/u/iot_home_allow"
echo 0 > "$T/u/iot_home_expire"
# The last device can't be removed while the lock is on.
h home-allow remove aa:bb:cc:00:00:60 && fail "removed the last device with the lock on"
# Turning the IoT network off keeps the home lock and its watcher.
: > "$T/inittab"; : > "$T/calls"; h stop
grep -q "ax10-iot-watch" "$T/inittab" || fail "stop removed the watcher the home lock needs"
grep -q "raw -D PREROUTING -i br-lan -j AX10_HOME" "$T/calls" && fail "stop tore down the home lock"
echo 0 > "$T/u/iot_home_lock"; h home-set lock 0; h sync
grep -q "ax10-iot-watch" "$T/inittab" || fail "the watcher was dropped"
# The watcher always runs, even with every feature off: it is what applies saved
# changes if an "apply soon" request never got through.
echo 0 > "$T/u/iot_usage_on"; h sync
grep -q "ax10-iot-watch" "$T/inittab" || fail "the watcher was dropped with every feature off"
rm -f "$T/u/iot_usage_on"

# A re-added device's old last-seen time is gone from the saved copy too (reboot-safe).
echo "aa:bb:cc:00:00:70=1000000000 aa:bb:cc:00:00:20=1000000001" > "$T/u/iot_home_seen"; rm -f "$T/run/home_seen"
h home-allow add aa:bb:cc:00:00:70
grep -q "aa:bb:cc:00:00:70" "$T/u/iot_home_seen" && fail "old last-seen time kept in the saved copy"
grep -q "aa:bb:cc:00:00:20" "$T/u/iot_home_seen" || fail "other devices' last-seen times lost"
h home-allow remove aa:bb:cc:00:00:70
# A radio filter we didn't set (TP-Link deny mode 1) survives stop with both features off.
echo 0 > "$T/u/iot_home_lock"; rm -f "$T/run/home_owned"; echo 1 > "$T/run/macmode.wl1.1"; : > "$T/calls"; h stop
grep -q "wl -i wl1.1 macmode 0" "$T/calls" && fail "stop reset a radio filter it did not set"
rm -f "$T/run/macmode.wl1.1"
# forget: drops the pin and records it, under the lock.
echo "aa:bb:cc:dd:ee:01,192.168.50.10 aa:bb:cc:dd:ee:05,192.168.50.150" > "$T/u/iot_static"; : > "$T/u/iot_forget"
h forget AA:BB:CC:DD:EE:05 || fail "forget failed"
grep -q "ee:05" "$T/u/iot_static" && fail "forget kept the fixed address"
grep -q "aa:bb:cc:dd:ee:01" "$T/u/iot_static" || fail "forget dropped another device"
grep -q "aa:bb:cc:dd:ee:05" "$T/u/iot_forget" || fail "forget not recorded"
rm -f "$T/u/iot_static" "$T/u/iot_forget"

# forget-device: every setting for the MACs goes, others stay; hidden; one commit.
echo 0 > "$T/u/iot_home_lock"
echo "aa:bb:cc:00:00:20 AA-BB-CC-00-00-90 aa:bb:cc:00:00:91" > "$T/u/iot_home_allow"; echo "aa:bb:cc:00:00:91" > "$T/u/iot_home_keep"
echo "aa:bb:cc:00:00:90=5/2 aa:bb:cc:00:00:20=3/3" > "$T/u/iot_caps"; echo "AA:BB:CC:00:00:91" > "$T/u/iot_noinet"
echo "aa:bb:cc:00:00:90 aa:bb:cc:00:00:20" > "$T/u/iot_guest_fast"; echo "aa:bb:cc:00:00:90" > "$T/u/iot_lan_allow"; echo "aa:bb:cc:00:00:91 aa:bb:cc:00:00:20" > "$T/u/iot_lan_open"
echo "aa:bb:cc:00:00:91,192.168.50.20" > "$T/u/iot_static"; : > "$T/u/iot_forget"; : > "$T/u/iot_hidden_devices"; echo 1 > "$T/u/iot_hidden"
echo "aa:bb:cc:00:00:90=1700000001 aa:bb:cc:00:00:20=1700000002" > "$T/u/iot_home_seen"
h forget-device aa:bb:cc:00:00:91,AA-BB-CC-00-00-90 || fail "forget-device failed"
grep -qi "00[:-]00[:-]9[01]" "$T/u/iot_home_allow" "$T/u/iot_home_keep" "$T/u/iot_caps" "$T/u/iot_guest_fast" "$T/u/iot_lan_allow" && fail "forget-device left allow list, pin, cap or switch entries"
grep -qi "00:91" "$T/u/iot_noinet" "$T/u/iot_static" && fail "forget-device left settings or the IoT pin"
[ "$(cat "$T/u/iot_lan_open")" = "aa:bb:cc:00:00:20" ] || fail "forget-device: any-port list is '$(cat "$T/u/iot_lan_open")'"
grep -q "00:00:90" "$T/u/iot_home_seen" && fail "forget-device left the last-seen time"
grep -q "aa:bb:cc:00:00:20=3/3" "$T/u/iot_caps" || fail "forget-device dropped another device's cap"
grep -q "aa:bb:cc:00:00:20" "$T/u/iot_guest_fast" || fail "forget-device dropped another device's switch"
grep -q "aa:bb:cc:00:00:90" "$T/u/iot_hidden_devices" && grep -q "aa:bb:cc:00:00:91" "$T/u/iot_hidden_devices" || fail "forgotten devices not hidden"
[ "$(cat "$T/u/iot_hidden")" = 1 ] || fail "forget-device changed the hide-network-name setting"
grep -q "aa:bb:cc:00:00:91" "$T/u/iot_forget" || fail "forgotten IoT device could be re-pinned"
grep -q "aa:bb:cc:00:00:90" "$T/u/iot_forget" && fail "a device with no fixed address put on the no-re-pin list"
h forget-device "x;y" && fail "forget-device accepted a bad MAC"
# A batch that would empty the locked allow list is refused whole: nothing changes.
echo 1 > "$T/u/iot_home_lock"; echo "aa:bb:cc:00:00:20 aa:bb:cc:00:00:21" > "$T/u/iot_home_allow"; : > "$T/u/iot_home_keep"
before="$(cat "$T/u/iot_home_allow" "$T/u/iot_caps" "$T/u/iot_hidden_devices")"
h forget-device aa:bb:cc:00:00:20,aa:bb:cc:00:00:21 && fail "forgot every allowed device with the lock on"
[ "$(cat "$T/u/iot_home_allow" "$T/u/iot_caps" "$T/u/iot_hidden_devices")" = "$before" ] || fail "a refused forget changed settings"
h forget-device aa:bb:cc:00:00:20,bad && fail "batch with a bad MAC accepted"
[ "$(cat "$T/u/iot_home_allow" "$T/u/iot_caps" "$T/u/iot_hidden_devices")" = "$before" ] || fail "a batch with a bad MAC changed settings"
# A forgotten device that reconnects (20 is on the home radio) is un-hidden.
echo "aa:bb:cc:00:00:20 aa:bb:cc:00:00:99" > "$T/u/iot_hidden_devices"; h home
grep -q "aa:bb:cc:00:00:20" "$T/u/iot_hidden_devices" && fail "reconnected device still hidden"
grep -q "aa:bb:cc:00:00:99" "$T/u/iot_hidden_devices" || fail "offline forgotten device un-hidden"
# entry: one device's setting, others untouched; a new setting un-hides the device.
echo 0 > "$T/u/iot_home_lock"; echo "aa:bb:cc:00:00:20=3/3" > "$T/u/iot_caps"
h entry caps AA-BB-CC-00-00-99 5/2 || fail "entry caps failed"
[ "$(cat "$T/u/iot_caps")" = "aa:bb:cc:00:00:20=3/3 aa:bb:cc:00:00:99=5/2" ] || fail "entry caps wrote '$(cat "$T/u/iot_caps")'"
grep -q "aa:bb:cc:00:00:99" "$T/u/iot_hidden_devices" && fail "a device given a cap stayed hidden"
h entry caps aa:bb:cc:00:00:99 off; [ "$(cat "$T/u/iot_caps")" = "aa:bb:cc:00:00:20=3/3" ] || fail "entry caps off left the cap"
h entry noinet aa:bb:cc:00:00:99 on; grep -q "aa:bb:cc:00:00:99" "$T/u/iot_noinet" || fail "entry noinet on did not save"
h entry noinet aa:bb:cc:00:00:99 off; grep -q "aa:bb:cc:00:00:99" "$T/u/iot_noinet" && fail "entry noinet off left the entry"
h entry lan_open AA:BB:CC:00:00:99 on; grep -q "aa:bb:cc:00:00:99" "$T/u/iot_lan_open" || fail "entry lan_open on did not save"
h entry lan_open aa:bb:cc:00:00:99 off; grep -q "aa:bb:cc:00:00:99" "$T/u/iot_lan_open" && fail "entry lan_open off left the entry"
h entry caps aa:bb:cc:00:00:99 "5/2;reboot" && fail "entry accepted a bad cap"
h entry static aa:bb:cc:00:00:99 on && fail "entry accepted a list it does not own"
rm -f "$T/u/iot_caps" "$T/u/iot_noinet" "$T/u/iot_guest_fast" "$T/u/iot_lan_allow" "$T/u/iot_lan_open" "$T/u/iot_static" "$T/u/iot_forget" "$T/u/iot_hidden_devices" "$T/u/iot_hidden" "$T/u/iot_home_seen"

# --- local names: hosts file, dnsmasq lines, DHCP hands out the router, and back again.
cat > "$T/bin/uci9" <<EOF
#!/bin/sh
echo "uci \$*" >> "$T/calls"
case "\$*" in
  *iot_dns_on*) cat "$T/dns_on" ;;
  *iot_dns_doh_provider*) echo quad9 ;;
  *iot_dns_doh*) cat "$T/doh_on" 2>/dev/null || echo 0 ;;
  *iot_dns_domain*) if [ -f "$T/dns_nl" ]; then printf 'ho\nme\nserver=6.6.6.6\n'; else echo "Ho me!"; fi ;;
  *iot_dns_router*) echo "router Talha" ;;
  *iot_dns_hosts*) echo "nas=192.168.0.9 bad=999.x cam=192.168.50.187" ;;
  *iot_dns_upstream*) echo "1.1.1.1 evil;rm 9.9.9.9 999.1.1.1 1.2.3" ;;
  *"get openvpn.archer_boot.iot_dns_prev6"*) cat "$T/prev6" 2>/dev/null ;;
  "set openvpn.archer_boot.iot_dns_prev6="*) v="\$*"; echo "\${v#set openvpn.archer_boot.iot_dns_prev6=}" > "$T/prev6" ;;
  *"get openvpn.archer_boot.iot_names"*) printf '%s\n' "aa:bb:cc:dd:ee:07=Living Room TV" "aa:bb:cc:00:00:55=No Lease" ;;
  *iot_mdns_services*) cat "$T/mdns_svc" 2>/dev/null || exit 1 ;;
  *iot_mdns*) cat "$T/mdns" 2>/dev/null || exit 1 ;;
  "-q get dhcp.lan.dhcp_option") cat "$T/dhcp_opt" ;;
  "set dhcp.lan.dhcp_option="*) v="\$*"; echo "\${v#set dhcp.lan.dhcp_option=}" > "$T/dhcp_opt" ;;
  "commit dhcp") ;;
  "set "*) exit 0 ;;
  *) exec "$T/bin/uci" "\$@" ;;
esac
EOF
chmod +x "$T/bin/uci9"
printf '%s\n' "1000 aa:bb:cc:dd:ee:07 192.168.0.50 laptop *" > "$T/leases"
echo "3,192.168.0.1 6,1.1.1.1,1.0.0.1" > "$T/dhcp_opt"; echo 1 > "$T/dns_on"
mkdir -p "$T/hotplug"; printf 'option domain-name-servers 2001:db8::1;\n\noption x y;\n' > "$T/dhcp6s.conf"; : > "$T/calls"
iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
[ "$(cat "$T/dhcp_opt")" = "3,192.168.0.1 6,192.168.0.1" ] || fail "DHCP not handing out the router as DNS: $(cat "$T/dhcp_opt")"
for l in "192.168.0.1 router.ho-me" "192.168.0.1 talha.ho-me" "192.168.0.9 nas.ho-me" "192.168.50.187 cam.ho-me" "192.168.0.50 living-room-tv.ho-me"; do
  grep -qxF "$l" "$T/run/hosts" || fail "hosts file lacks '$l': $(cat "$T/run/hosts")"
done
grep -q "bad\|no-lease" "$T/run/hosts" && fail "hosts file has a bad record or a device without an address"
# A dashboard name goes to the newest lease: of the named device's leases, and of other
# devices that call themselves the same (a computer moved from Ethernet to Wi-Fi).
printf '%s\n' "1000 aa:bb:cc:dd:ee:07 192.168.0.50 laptop *" "3000 aa:bb:cc:dd:ee:07 192.168.0.51 laptop *" > "$T/leases"
iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
grep -qxF "192.168.0.51 living-room-tv.ho-me" "$T/run/hosts" || fail "name not on the device's newest lease: $(grep living "$T/run/hosts")"
printf '%s\n' "3000 aa:bb:cc:dd:ee:07 192.168.0.51 laptop *" "4000 aa:bb:cc:dd:ee:99 192.168.0.70 Living-Room-TV *" "5000 aa:bb:cc:dd:ee:98 192.168.0.71 * *" > "$T/leases"
iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
[ "$(grep -c living-room-tv "$T/run/hosts")" = 1 ] && grep -qxF "192.168.0.70 living-room-tv.ho-me" "$T/run/hosts" || fail "name not on the newer device of the same name: $(grep living "$T/run/hosts")"
grep -q "192.168.0.71" "$T/run/hosts" && fail "a device without a name got one"
printf '%s\n' "1000 aa:bb:cc:dd:ee:07 192.168.0.50 laptop *" > "$T/leases"
iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
for l in "domain=ho-me" "local=/ho-me/" "addn-hosts=$T/run/hosts" "no-resolv" "server=1.1.1.1" "server=9.9.9.9"; do
  grep -qxF "$l" "$T/dnsmasq.conf" || fail "dnsmasq.conf lacks '$l'"
done
grep "^server=" "$T/dnsmasq.conf" | grep -q "evil\|rm\|999\|=1\.2\.3$" && fail "a bad upstream server reached dnsmasq.conf"   # (server lines only: the temp path may contain "rm")
[ "$(cat "$T/prev6")" = "6,1.1.1.1,1.0.0.1" ] || fail "the previous DHCP DNS setting was not remembered"
# A suffix saved with line breaks in it stays one label, never extra dnsmasq lines.
: > "$T/dns_nl"; iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
grep -qxF "domain=homeserver6-6-6-6" "$T/dnsmasq.conf" || fail "suffix with line breaks: $(grep '^domain=' "$T/dnsmasq.conf")"
grep -qx "me\|server=6.6.6.6" "$T/dnsmasq.conf" && fail "a line break in the suffix became a dnsmasq line"
rm -f "$T/dns_nl"; iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
# Settings dnsmasq refuses are not left in place.
before="$(cat "$T/dnsmasq.conf")"; : > "$T/dnsmasq_reject"; echo 0 > "$T/dns_on"
iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
[ "$(cat "$T/dnsmasq.conf")" = "$before" ] || fail "a block dnsmasq refused was left in dnsmasq.conf"
rm -f "$T/dnsmasq_reject" "$T/run/dnsmasq.bad"; echo 1 > "$T/dns_on"
iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
has "iptables -t nat -I prerouting_rule_dns 1 -i br-lan -d 192.168.0.1 -p udp --dport 53 -j ACCEPT"
has "iptables -t nat -I prerouting_rule_dns 1 -i br-lan -d 192.168.0.1 -p tcp --dport 53 -j ACCEPT"
grep -q "domain-name-servers" "$T/dhcp6s.conf" && fail "IPv6 DNS servers still advertised"
grep -q "option x y" "$T/dhcp6s.conf" || fail "other DHCPv6 options lost"
# The hotplug hook after TP-Link's 03-lanv6: it starts `ax10.sh dns6` when IPv6 comes
# up with the DNS servers back, and does nothing otherwise.
hook="$T/hotplug/04-ax10-dns6"
[ -f "$hook" ] || fail "IPv6 DNS hotplug hook not written"
printf 'option domain-name-servers 2001:db8::1;\n\noption x y;\n' > "$T/dhcp6s.conf"
mkdir -p "$T/hk"; printf '#!/bin/sh\necho "$*" >> "%s/hk/ran"\n' "$T" > "$T/hk/sh"; chmod +x "$T/hk/sh"
sed "s#/bin/sh #$T/hk/sh #" "$hook" > "$T/hk/hook"
rm -f "$T/hk/ran"; ( ACTION=ifup INTERFACE=wan; . "$T/hk/hook" ); ( ACTION=ifdown INTERFACE=lanv6; . "$T/hk/hook" ); sleep 1
[ -e "$T/hk/ran" ] && fail "hook ran for another interface or event"
( ACTION=ifup INTERFACE=lanv6; . "$T/hk/hook" )
i=0; while [ $i -lt 30 ] && [ ! -e "$T/hk/ran" ]; do sleep 0.1; i=$((i + 1)); done
grep -q " dns6$" "$T/hk/ran" 2>/dev/null || fail "hook did not start ax10.sh dns6: ran: $(cat "$T/hk/ran" 2>/dev/null) conf: $(cat "$T/dhcp6s.conf") hook: $(cat "$T/hk/hook")"
iot "$T/bin/uci9" "$ROOT/ax10.sh" dns6 >/dev/null 2>&1 || true
grep -q "domain-name-servers" "$T/dhcp6s.conf" && fail "ax10.sh dns6 left the IPv6 DNS servers in"
grep -q "option x y" "$T/dhcp6s.conf" || fail "ax10.sh dns6 lost other DHCPv6 options"
rm -f "$T/hk/ran"; ( ACTION=ifup INTERFACE=lanv6; . "$T/hk/hook" ); sleep 1
[ -e "$T/hk/ran" ] && fail "hook ran although the DNS servers were already out"
# DNS over HTTPS: the forwarder runs against the chosen provider; dnsmasq uses only it
# while it answers, and the plain servers while it doesn't.
mkdir -p "$T/run/files/helpers"; : > "$T/run/files/helpers/doh.lua"; : > "$T/run/files/helpers/cacert.pem"; echo 1 > "$T/doh_on"; : > "$T/doh_healthy"; : > "$T/calls"
iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
i=0; while [ $i -lt 30 ] && ! grep -qF "doh.lua 5053" "$T/calls"; do sleep 0.1; i=$((i + 1)); done
has "doh.lua 5053 9.9.9.9 dns.quad9.net $T/run/files/helpers/cacert.pem"
grep -qxF "server=127.0.0.1#5053" "$T/dnsmasq.conf" || fail "dnsmasq not using the DNS-over-HTTPS forwarder"
grep -qxF "server=1.1.1.1" "$T/dnsmasq.conf" && fail "plain DNS server still in use next to DNS over HTTPS"
rm -f "$T/doh_healthy"
iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
grep -qxF "server=1.1.1.1" "$T/dnsmasq.conf" || fail "no fallback to plain DNS while the forwarder is not answering"
grep -q "127.0.0.1#5053" "$T/dnsmasq.conf" && fail "dnsmasq still pointed at a forwarder that is not answering"
echo 0 > "$T/doh_on"
iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
[ -e "$T/run/doh.pid" ] && fail "DNS-over-HTTPS forwarder left running after it was switched off"
# Speakers seen from home: the mDNS helper runs for the listed IoT addresses only
# (valid, on the IoT network), the router takes their mDNS, and both go when unset.
: > "$T/run/files/helpers/mdns.lua"; echo "192.168.50.137 10.0.0.5 bad;rm 192.168.50.999" > "$T/mdns"; : > "$T/calls"
iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
i=0; while [ $i -lt 30 ] && ! grep -qF "mdns.lua" "$T/calls"; do sleep 0.1; i=$((i + 1)); done
has "lua $T/run/files/helpers/mdns.lua 192.168.50.1 192.168.0.1 192.168.50.137 _airplay._tcp _raop._tcp _spotify-connect._tcp $T/run/mdns.stat"
has "iptables -A AX10_IOT_IN -s 192.168.50.137 -p udp --dport 5353 -j ACCEPT"
grep -E "AX10_IOT_IN.*(10\.0\.0\.5|999|rm)" "$T/calls" >/dev/null && fail "a bad address got the router's mDNS port"
[ "$(grep -n "AX10_IOT_IN -s 192.168.50.137" "$T/calls" | cut -d: -f1)" -lt "$(grep -n "AX10_IOT_IN -j DROP" "$T/calls" | tail -1 | cut -d: -f1)" ] || fail "mDNS accept comes after the IoT input drop"
: > "$T/calls"; iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
grep -qF "mdns.lua" "$T/calls" && fail "mDNS helper restarted although nothing changed"
printf '_airplay._tcp bad;x _x\n' > "$T/mdns_svc"; : > "$T/calls"
iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
i=0; while [ $i -lt 30 ] && ! grep -qF "mdns.lua" "$T/calls"; do sleep 0.1; i=$((i + 1)); done
has "mdns.lua 192.168.50.1 192.168.0.1 192.168.50.137 _airplay._tcp $T/run/mdns.stat"
# "all": every IoT device's speakers, and the router takes mDNS from any of them.
echo "192.168.50.137 all" > "$T/mdns"; rm -f "$T/mdns_svc"; : > "$T/calls"
iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
i=0; while [ $i -lt 30 ] && ! grep -qF "mdns.lua" "$T/calls"; do sleep 0.1; i=$((i + 1)); done
has "mdns.lua 192.168.50.1 192.168.0.1 all _airplay._tcp _raop._tcp _spotify-connect._tcp $T/run/mdns.stat"
has "iptables -A AX10_IOT_IN -p udp --dport 5353 -j ACCEPT"
grep -qF "AX10_IOT_IN -s 192.168.50.137 -p udp --dport 5353" "$T/calls" && fail "per-address mDNS rule next to the all-devices one"
# Without extra.sh (a boot from the copy in flash) the firewall comes out the same:
# built then, it must not keep the relay's port shut once extra.sh loads.
mv "$T/run/files/extra.sh" "$T/extra.keep"; rm -f "$T/run/fw.sig"; : > "$T/calls"
iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
mv "$T/extra.keep" "$T/run/files/extra.sh"
has "iptables -A AX10_IOT_IN -p udp --dport 5353 -j ACCEPT"
rm -f "$T/mdns" "$T/mdns_svc"; iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
[ -e "$T/run/mdns.pid" ] && fail "mDNS helper left running after the list was emptied"
# Off again: DHCP hands out the upstream servers, the dnsmasq lines go.
echo 0 > "$T/dns_on"
iot "$T/bin/uci9" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
[ "$(cat "$T/dhcp_opt")" = "3,192.168.0.1 6,1.1.1.1,1.0.0.1" ] || fail "DHCP DNS not put back as it was: $(cat "$T/dhcp_opt")"
grep -q "^domain=\|no-resolv" "$T/dnsmasq.conf" && fail "local-names lines left in dnsmasq.conf"
has "iptables -t nat -D prerouting_rule_dns -i br-lan -d 192.168.0.1 -p udp --dport 53 -j ACCEPT"
[ -e "$T/hotplug/04-ax10-dns6" ] && fail "IPv6 DNS hotplug hook left in place with local names off"
: > "$T/leases"; rm -f "$T/dhcp6s.conf"

# --- speed limits don't need the IoT network (uci7 has it switched off).
echo 0 > "$T/u/iot_home_lock"; echo "aa:bb:cc:00:00:20=5/2" > "$T/u/iot_caps"; rm -f "$T/run/shape.sig"; : > "$T/inittab"; : > "$T/calls"
h sync
has "tc class add dev br-lan parent 1:1 classid 1:11 htb rate 5mbit ceil 5mbit"
grep -q "ax10-iot-watch" "$T/inittab" || fail "no watcher kept for speed limits with the IoT network off"
# ...and the dashboard's own "apply speed limits" call (`shape`) registers the watcher
# too: with a guest limit set and no guest connected yet, nothing else would.
echo 0 > "$T/u/iot_usage_on"; : > "$T/inittab"; h shape
grep -q "ax10-iot-watch" "$T/inittab" || fail "\`shape\` did not register the watcher speed limits need"
h entry caps aa:bb:cc:00:00:20 off; : > "$T/calls"; h sync
has "tc qdisc del dev br-lan root"
rm -f "$T/u/iot_caps" "$T/u/iot_usage_on"

# --- join-home page: a listed device on the guest Wi-Fi (08) gets the page, not internet.
echo 1 > "$T/u/iot_home_lock"; echo "aa:bb:cc:00:00:20 aa:bb:cc:00:00:08" > "$T/u/iot_home_allow"; : > "$T/calls"
h home
has "iptables -t nat -A AX10_PORTAL_NAT -m mac --mac-source aa:bb:cc:00:00:08 -p tcp --dport 80 -j DNAT --to-destination 192.168.0.1:8081"
has "iptables -A AX10_PORTAL -m mac --mac-source aa:bb:cc:00:00:08 -j REJECT"
has "ip6tables -A AX10_PORTAL -m mac --mac-source aa:bb:cc:00:00:08 -j REJECT"
has "iptables -A AX10_PORTAL_IN -p tcp --dport 8081 -j DROP"
i=0; while [ $i -lt 30 ] && ! grep -qF "server.lua" "$T/calls"; do sleep 0.1; i=$((i + 1)); done
has "server.lua $T/run/portal 192.168.0.1 8081 5354"
has "iptables -t nat -A AX10_PORTAL_NAT -m mac --mac-source aa:bb:cc:00:00:08 -p udp --dport 53 -j DNAT --to-destination 192.168.0.1:5354"
has "ip6tables -A AX10_PORTAL_IN6 -m mac --mac-source aa:bb:cc:00:00:08 -p udp --dport 53 -j REJECT"
has "iptables -A AX10_PORTAL_IN -m mac --mac-source aa:bb:cc:00:00:08 -p tcp --dport 443 -j REJECT --reject-with tcp-reset"
grep -q "mac-source aa:bb:cc:00:00:20 .*REJECT\|mac-source aa:bb:cc:00:00:09 .*REJECT" "$T/calls" && fail "join page for a device not on the guest Wi-Fi or not listed"
grep -q 'pa&lt;ss&amp;&quot;w0rd' "$T/run/portal/index.html" || fail "join page lacks the escaped home password"
has "wl -i wl1.3 deauthenticate AA:BB:CC:00:00:08"
grep -q "home net" "$T/run/portal/index.html" || fail "join page lacks the home SSID"
grep -q "<string>pa&lt;ss&amp;&quot;w0rd</string>" "$T/run/portal/home.mobileconfig" || fail "Wi-Fi profile lacks the escaped password"
grep -q "<key>SSID_STR</key><string>home net</string>" "$T/run/portal/home.mobileconfig" || fail "Wi-Fi profile lacks the SSID"
# Unchanged on the next run; gone once it is off the list.
: > "$T/calls"; h home
grep -q "server.lua" "$T/calls" && fail "join page server restarted with no change"
grep -q "deauthenticate AA:BB:CC:00:00:08" "$T/calls" && fail "device on the join page disconnected again"
echo "aa:bb:cc:00:00:20" > "$T/u/iot_home_allow"; : > "$T/calls"; h home
has "iptables -t nat -D PREROUTING -i br-lan -j AX10_PORTAL_NAT"
[ -e "$T/run/portal.pid" ] && fail "join page server left running"
echo 0 > "$T/u/iot_home_lock"; h home

# --- automatic whole-connection limit: the lanes' rates change in place, and the
# controller runs with the usual speeds and the range.
mkdir -p "$T/run/files/helpers"; : > "$T/run/files/helpers/autorate.lua"; echo 1 > "$T/wan_on"; : > "$T/prio_on"; : > "$T/glow_on"; : > "$T/auto_on"; rm -f "$T/run/shape.sig"; : > "$T/calls"
iot "$T/bin/uci3" "$ROOT/ax10.sh" shape >/dev/null 2>&1 || true
i=0; while [ $i -lt 30 ] && ! grep -qF "autorate.lua" "$T/calls"; do sleep 0.1; i=$((i + 1)); done
has "autorate.lua $T/run/rate.sh $T/run/autorate.stat br-lan ifb0 90 40 45 200 20 120"
[ -f "$T/run/rate.sh" ] || fail "no rate script written"
: > "$T/calls"; sh "$T/run/rate.sh" 60000 20000 || fail "rate script failed"
has "tc class change dev br-lan parent 1: classid 1:1 htb rate 60000kbit ceil 60000kbit burst 150000 cburst 150000"
has "tc class change dev br-lan parent 1:1 classid 1:2 htb rate 24000kbit ceil 60000kbit burst 150000 cburst 150000 prio 0"
has "tc class change dev br-lan parent 1:1 classid 1:10 htb rate 30000kbit ceil 60000kbit burst 150000 cburst 150000 prio 1"
has "tc class change dev br-lan parent 1:3 classid 1:4 htb rate 6000kbit ceil 60000kbit burst 150000 cburst 150000 prio 2"
has "tc class change dev ifb0 parent 1: classid 1:1 htb rate 20000kbit ceil 20000kbit burst 50000 cburst 50000"
sh "$T/run/rate.sh" "1;reboot" 20000 2>/dev/null && fail "rate script accepted a bad rate"
# A guest coming or going leaves the controller running (it carries on from where the line is).
cp "$T/clients.json" "$T/clients.keep"; sed 's/"AA-BB-CC-00-00-06","connect_status":1/"AA-BB-CC-00-00-06","connect_status":0/' "$T/clients.keep" > "$T/clients.json"
: > "$T/calls"; iot "$T/bin/uci3" "$ROOT/ax10.sh" shape >/dev/null 2>&1 || true
grep -q "autorate.lua" "$T/calls" && fail "controller restarted when a guest left"
grep -q "qdisc add dev br-lan root" "$T/calls" && fail "lanes rebuilt when a guest left"
mv "$T/clients.keep" "$T/clients.json"; : > "$T/calls"; iot "$T/bin/uci3" "$ROOT/ax10.sh" shape >/dev/null 2>&1 || true
grep -q "autorate.lua" "$T/calls" && fail "controller restarted when a guest came back"
# Unchanged on the next run; stopped when automatic is switched off.
: > "$T/calls"; iot "$T/bin/uci3" "$ROOT/ax10.sh" shape >/dev/null 2>&1 || true
grep -q "autorate.lua" "$T/calls" && fail "controller restarted with no change"
rm -f "$T/auto_on"; : > "$T/calls"; iot "$T/bin/uci3" "$ROOT/ax10.sh" shape >/dev/null 2>&1 || true
[ -e "$T/run/autorate.pid" ] && fail "controller left running after automatic was switched off"
has "tc class change dev br-lan parent 1: classid 1:1 htb rate 90000kbit ceil 90000kbit"
has "tc class change dev ifb0 parent 1: classid 1:1 htb rate 40000kbit ceil 40000kbit"
rm -f "$T/prio_on" "$T/glow_on"; echo 0 > "$T/wan_on"; iot "$T/bin/uci3" "$ROOT/ax10.sh" shape >/dev/null 2>&1 || true

# --- data usage: counted from the internet connection's counters, across counter
# restarts, and brought back from flash after a reboot.
M=1048576; day="$(date +%Y-%m-%d)"; mon="${day%-*}"
mkdir -p "$T/net/wan0/statistics"; rm -f "$T/run/usage" "$T/run/usage.last" "$T/run/usage.saved" "$T/u/iot_usage_"*
wanc() { echo $(($1 * M)) > "$T/net/wan0/statistics/rx_bytes"; echo $(($2 * M)) > "$T/net/wan0/statistics/tx_bytes"; }
usage() { WAN_DEV=wan0 USAGE_BOOT="$BOOTID" iot "$T/bin/uci7" "$ROOT/ax10.sh" usage >/dev/null 2>&1; awk -v k="$1" '$1 == k { printf "%.0f/%.0f", $2 / 1048576, $3 / 1048576 }' "$T/run/usage"; }
# The very first run on a router that has been up a while: what the counter already
# holds is history from before counting began, so it only sets the baseline.
BOOTID=boot1
wanc 100 50; [ "$(usage "T:$day")" = "0/0" ] || fail "usage: history from before counting began was counted ($(usage "T:$day"))"
wanc 400 90; [ "$(usage "T:$day")" = "300/40" ] || fail "usage: growth not added ($(usage "T:$day"))"
[ "$(usage "M:$mon")" = "300/40" ] || fail "usage: month total wrong ($(usage "M:$mon"))"
wanc 10 5;   [ "$(usage "T:$day")" = "310/45" ] || fail "usage: a restarted counter not counted as new ($(usage "T:$day"))"
[ "$(usage "T:$day")" = "310/45" ] || fail "usage: an unchanged counter was counted again"
[ ! -s "$T/u/iot_usage_days" ] || fail "usage: saved to flash at the first reading after a start, or within 4 hours ($(cat "$T/u/iot_usage_days"))"
echo 1 > "$T/run/usage.saved"; usage "T:$day" >/dev/null                   # the 4 hours are up
grep -q "$day=310/45" "$T/u/iot_usage_days" || fail "usage: not saved to flash ($(cat "$T/u/iot_usage_days" 2>/dev/null))"
grep -q "^$mon=310/45$" "$T/u/iot_usage_months" || fail "usage: month not saved as one list entry ($(cat "$T/u/iot_usage_months" 2>/dev/null))"
[ "$(cat "$T/u/iot_usage_boot")" = boot1 ] || fail "usage: the boot it is counting in was not recorded"
# The baseline file lost while the router keeps running: nothing is counted twice.
rm -f "$T/run/usage.last"; [ "$(usage "T:$day")" = "310/45" ] || fail "usage: lost baseline made it count the same traffic again ($(usage "T:$day"))"
wanc 12 6; [ "$(usage "T:$day")" = "312/46" ] || fail "usage: counting did not carry on after a lost baseline ($(usage "T:$day"))"
# A reboot: RAM gone, a new boot, the counter starts again from zero: all of it is new.
rm -f "$T/run/usage" "$T/run/usage.last" "$T/run/usage.saved"; BOOTID=boot2; wanc 7 3
# (From the last save, 310/45: what came after it went with the RAM.)
[ "$(usage "T:$day")" = "317/48" ] || fail "usage: log not carried over a reboot, or the new boot's traffic not counted ($(usage "T:$day"))"
# TP-Link's own scheduled reboot (cron): the log is saved in the 5 minutes before it.
cat > "$T/bin/uci11" <<EOF
#!/bin/sh
case "\$*" in
  "-q get autoreboot.reboot.enable") echo on ;;
  "-q get autoreboot.reboot.time") echo 03:00 ;;
  "-q get autoreboot.reboot.cycle") echo week ;;
  "-q get autoreboot.reboot.day") echo Mon ;;
  *) exec "$T/bin/uci7" "\$@" ;;
esac
EOF
chmod +x "$T/bin/uci11"
ar() { AUTOREBOOT_NOW="$1" WAN_DEV=wan0 USAGE_BOOT="$BOOTID" iot "$T/bin/uci11" "$ROOT/ax10.sh" usage >/dev/null 2>&1; }
echo $(( $(date +%s) - 1200 )) > "$T/run/usage.saved"; wanc 15 7
ar "Mon 02:40"; grep -q "$day=325/52" "$T/u/iot_usage_days" && fail "usage: saved long before TP-Link's scheduled reboot"
ar "Tue 02:57"; grep -q "$day=325/52" "$T/u/iot_usage_days" && fail "usage: saved for a weekly reboot on the wrong day"
ar "Mon 02:57"; grep -q "$day=325/52" "$T/u/iot_usage_days" || fail "usage: not saved before TP-Link's scheduled reboot ($(cat "$T/u/iot_usage_days" 2>/dev/null))"
# `ax10.sh reboot` saves the log first, so a planned reboot loses nothing.
wanc 20 9; REBOOT=true WAN_DEV=wan0 USAGE_BOOT="$BOOTID" iot "$T/bin/uci7" "$ROOT/ax10.sh" reboot >/dev/null 2>&1 || true
grep -q "$day=330/54" "$T/u/iot_usage_days" || fail "usage: reboot did not save the log first ($(cat "$T/u/iot_usage_days" 2>/dev/null))"
# Without extra.sh, `reboot` still saves the log in RAM; with no log in RAM (a boot from
# the copy in flash), what is in flash is kept, never replaced by an empty save.
mv "$T/run/files/extra.sh" "$T/extra.keep"; cp "$T/run/usage" "$T/usage.keep"
echo "T:$day 2097152000 1048576" > "$T/run/usage"
REBOOT=true iot "$T/bin/uci7" "$ROOT/ax10.sh" reboot >/dev/null 2>&1 || true
grep -q "$day=2000/1" "$T/u/iot_usage_days" || fail "usage: reboot without extra.sh did not save the log ($(cat "$T/u/iot_usage_days" 2>/dev/null))"
rm -f "$T/run/usage"; REBOOT=true iot "$T/bin/uci7" "$ROOT/ax10.sh" reboot >/dev/null 2>&1 || true
grep -q "$day=2000/1" "$T/u/iot_usage_days" || fail "usage: a reboot with no log in RAM emptied the saved one"
mv "$T/extra.keep" "$T/run/files/extra.sh"; mv "$T/usage.keep" "$T/run/usage"
# Device history: the previous calendar month is kept on the 1st of March, May and July too.
if date -d @0 +%Y >/dev/null 2>&1; then
  for d in 2026-03-01 2026-05-01 2026-07-01 2026-01-01; do
    y="${d%%-*}"; m="${d#*-}"; m="${m%%-*}"; m=$((1$m - 100)); if [ $m = 1 ]; then pv="$((y - 1))-12"; else pv="$(printf '%04d-%02d' $y $((m - 1)))"; fi
    printf '%s\n' "D:$pv:aa:bb:cc:00:00:20 1048576 1048576" "D:2025-01:aa:bb:cc:00:00:20 1048576 1048576" > "$T/run/usage"
    WAN_DEV=wan0 USAGE_BOOT=boot2 USAGE_DAY="$d" iot "$T/bin/uci7" "$ROOT/ax10.sh" usage >/dev/null 2>&1
    grep -q "^D:$pv:" "$T/run/usage" || fail "usage: last month's device figures ($pv) dropped on $d"
    grep -q "^D:2025-01:" "$T/run/usage" && fail "usage: old device figures kept on $d"
  done
fi
# Per device: internet connections only, from connection tracking, whatever network
# the device is on; traffic between devices at home is not internet use.
printf '%s\n' "IP address HW type Flags HW address Mask Device" \
  "192.168.0.20 0x1 0x2 AA:BB:CC:00:00:20 * br-lan" "192.168.0.30 0x1 0x2 aa:bb:cc:00:00:30 * br-lan" \
  "192.168.50.40 0x1 0x2 aa:bb:cc:00:00:40 * br-iot" "192.168.0.50 0x1 0x0 00:00:00:00:00:00 * br-lan" > "$T/arp"
printf '%s\n' "2406:d00:1:2::20 dev br-lan lladdr aa:bb:cc:00:00:20 REACHABLE" "2406:d00:1:2::99 dev br-lan  FAILED" > "$T/neigh6"
# c4/c6 <proto> <src> <dst> <sport> <dport> <MB sent> <reply src> <reply dst> <MB back>
c4() { printf 'ipv4     2 %s      6 1799 ESTABLISHED src=%s dst=%s sport=%s dport=%s packets=9 bytes=%s src=%s dst=%s sport=%s dport=%s packets=9 bytes=%s [ASSURED] mark=0 iqprio=0 swaccel=0 hwaccel=0 use=2\n' "$1" "$2" "$3" "$4" "$5" $(($6 * M)) "$7" "$8" "$5" "$4" $(($9 * M)); }
c6() { printf 'ipv6     10 %s      17 29 src=%s dst=%s sport=%s dport=%s packets=9 bytes=%s src=%s dst=%s sport=%s dport=%s packets=9 bytes=%s mark=0 use=2\n' "$1" "$2" "$3" "$4" "$5" $(($6 * M)) "$7" "$8" "$5" "$4" $(($9 * M)); }
D6=2406:0d00:0001:0002:0000:0000:0000:0020; G6=2a00:1450:4018:0802:0000:0000:0000:200e
ct() {   # <MB down on the main connection> <MB up on it>, then extra lines
  { c4 tcp 192.168.0.20 93.184.216.34 50000 443 "$2" 93.184.216.34 100.82.1.2 "$1"
    c4 tcp 192.168.0.20 192.168.50.40 50001 554 1 192.168.50.40 192.168.0.20 50      # watching the IoT camera: at home
    c4 tcp 8.8.4.4 100.82.1.2 40000 8123 1 192.168.0.30 8.8.4.4 4                     # a port forward to .30
    c4 tcp 100.82.1.2 1.1.1.1 40001 443 7 1.1.1.1 100.82.1.2 7                        # the router itself
    c4 tcp 192.168.0.20 100.82.1.2 50002 8123 9 192.168.0.30 192.168.0.20 9           # through the WAN address to .30: at home
    c6 udp 2406:0d00:0001:0002:0000:0000:0000:0020 2406:0d00:0001:0002:0000:0000:0000:0099 5353 5353 8 2406:0d00:0001:0002:0000:0000:0000:0099 $D6 8
    shift 2; for l in "$@"; do echo "$l"; done
  } > "$T/ct"; }
cu() { CONNTRACK="$T/ct" usage "T:$day" >/dev/null; }
dev() { awk -v k="D:$mon:$1" '$1 == k { printf "%.0f/%.0f", $2 / 1048576, $3 / 1048576 }' "$T/run/usage"; }
rm -f "$T/run/usage" "$T/run/usage.last" "$T/run/usage.saved" "$T/run/usage.addr"; BOOTID=boot3; wanc 1 1
ct 10 1 "$(c4 udp 192.168.0.30 1.1.1.1 5000 53 1 1.1.1.1 100.82.1.2 3)" "$(c6 udp $D6 $G6 6000 443 2 $G6 $D6 20)"
cu                                                                                   # a new boot: all of it counts
[ "$(dev aa:bb:cc:00:00:20)" = "30/3" ] || fail "usage: a device's internet connections (IPv4 and IPv6) counted wrong ($(dev aa:bb:cc:00:00:20); want 30/3, nothing from home)"
[ "$(dev aa:bb:cc:00:00:30)" = "4/5" ] || fail "usage: a device's own and port-forwarded connections counted wrong ($(dev aa:bb:cc:00:00:30); want 4/5)"
grep -q "^D:$mon:aa:bb:cc:00:00:40 " "$T/run/usage" && fail "usage: traffic between devices at home counted as internet use"
grep -q "00:00:00:00:00:00" "$T/run/usage" && fail "usage: an incomplete neighbour entry counted as a device"
ct 15 2 "$(c4 udp 192.168.0.30 1.1.1.1 5000 53 1 1.1.1.1 100.82.1.2 3)" "$(c4 tcp 192.168.0.30 1.0.0.1 5001 443 0 1.0.0.1 100.82.1.2 2)"
cu                                                                                   # growth, a new one, an ended one
[ "$(dev aa:bb:cc:00:00:20)" = "35/4" ] || fail "usage: a connection's growth not added ($(dev aa:bb:cc:00:00:20); want 35/4)"
[ "$(dev aa:bb:cc:00:00:30)" = "6/5" ] || fail "usage: a new connection not counted ($(dev aa:bb:cc:00:00:30); want 6/5)"
grep -q "$G6" "$T/run/usage.last" && fail "usage: an ended connection kept in the readings"
ct 1 1 "$(c4 tcp 192.168.0.30 1.0.0.1 5001 443 0 1.0.0.1 100.82.1.2 2)"; cu        # same ports, a new connection
[ "$(dev aa:bb:cc:00:00:20)" = "36/5" ] || fail "usage: a restarted connection counter not counted as new ($(dev aa:bb:cc:00:00:20); want 36/5)"
grep -v "^192.168.0.30 " "$T/arp" > "$T/arp.x"; mv "$T/arp.x" "$T/arp"               # .30 dropped out of ARP
ct 1 1 "$(c4 tcp 192.168.0.30 1.0.0.1 5001 443 0 1.0.0.1 100.82.1.2 3)"; cu
[ "$(dev aa:bb:cc:00:00:30)" = "7/5" ] || fail "usage: a device that left the neighbour table lost its open connection ($(dev aa:bb:cc:00:00:30); want 7/5)"
# Updated in the middle of a boot from the version that counted at the radio: the
# connections open now were counted already, so they only set the baseline.
printf '%s\n' "wan 1 1" "aa:bb:cc:00:00:20 5 5" "t:aa:bb:cc:00:00:30 5 5" > "$T/run/usage.last"
ct 50 1; cu; [ "$(dev aa:bb:cc:00:00:20)" = "36/5" ] || fail "usage: connections open at an update mid-boot counted again ($(dev aa:bb:cc:00:00:20))"
ct 52 1; cu; [ "$(dev aa:bb:cc:00:00:20)" = "38/5" ] || fail "usage: connections not counted after the baseline ($(dev aa:bb:cc:00:00:20))"
: > "$T/arp"; rm -f "$T/ct" "$T/neigh6"
rm -rf "$T/net/wan0" "$T/run/usage"* "$T/u/iot_usage_"*

# --- router load: busy share and throughput per pass; a note after a minute nearly full.
mkdir -p "$T/proc" "$T/net/wan0/statistics"; rm -f "$T/run/load."*
pst() { echo "cpu  $1 0 $2 $3 0 0 $4 0 0 0" > "$T/proc/stat"; echo "$5.37 1.00" > "$T/proc/uptime"; echo "2.50 2.00 1.00 1/100 200" > "$T/proc/loadavg"; }
ld() { PROC="$T/proc" WAN_DEV=wan0 iot "$T/bin/uci7" "$ROOT/ax10.sh" load >/dev/null 2>&1; }
LG="$T/run/iot.log"; : > "$LG"
wanc 0 0; pst 100 100 800 0 1000; ld
[ -s "$T/run/load.log" ] && fail "load: a reading made without an earlier one to compare with"
wanc 30 3; pst 400 300 1100 200 1015; ld
[ "$(tail -n 1 "$T/run/load.log")" = "1015 70 20 2.50 16777 1677" ] || fail "load: reading wrong ($(tail -n 1 "$T/run/load.log"))"
lu_=1015; lc_=1100; li_=1100
full() { k=0; while [ $k -lt "$1" ]; do lu_=$((lu_ + 15)); lc_=$((lc_ + 950)); li_=$((li_ + $2)); pst "$lc_" 300 "$li_" 200 "$lu_"; ld; k=$((k + 1)); done; }
full 3 50; [ "$(grep -c "router processor" "$LG")" = 0 ] || fail "load: noted before a minute was up"
full 1 50; grep -q "router processor 95% busy for about a minute" "$LG" || fail "load: a minute nearly full not noted ($(tail -n 2 "$LG"))"
full 3 50; [ "$(grep -c "router processor" "$LG")" = 1 ] || fail "load: noted more than once for one busy spell"
full 1 900; full 4 50; [ "$(grep -c "router processor" "$LG")" = 2 ] || fail "load: a new busy spell after it eased off not noted"
grep "router processor" "$LG" | grep -qi "pppd\|password" && fail "load: a command line got into the log"
rm -rf "$T/proc" "$T/run/load."* "$T/net/wan0"

# --- The IoT slot waits for TP-Link's hostapd (at boot the copy in flash starts first):
# until hostapd answers, the slot is left alone; everything else still goes ahead.
: > "$T/hapd_down"; rm -f "$T/run/wifi.wait" "$T/run/fw.sig" "$T/run/vif.open"; : > "$T/calls"; : > "$T/run/iot.log"
run apply >/dev/null 2>&1 || true
grep -q "brctl addif br-iot wl1.4\|hostapd_cli -i wl1.4 set ssid\|wl -i wl1 down" "$T/calls" && fail "the IoT slot was touched before hostapd was running"
grep -q "waiting for TP-Link's Wi-Fi" "$T/run/iot.log" || fail "no note that the IoT slot waits for hostapd"
grep -q "AX10_IOT_FWD" "$T/rules" || fail "the firewall waited for hostapd too"
# A slot on the air without encryption while hostapd isn't running it: off the air on the second look.
echo up > "$T/run/bss.wl1.4"; echo 0 > "$T/run/wsec.wl1.4"; : > "$T/calls"
run apply >/dev/null 2>&1 || true
grep -q "wl -i wl1.4 bss down" "$T/calls" && fail "an open slot was taken down on the first look (hostapd may be starting)"
run apply >/dev/null 2>&1 || true
grep -q "wl -i wl1.4 bss down" "$T/calls" || fail "an open IoT slot without hostapd was left on the air"
# hostapd up: the slot is set up as usual.
rm -f "$T/hapd_down" "$T/run/wsec.wl1.4"; : > "$T/calls"
run apply >/dev/null 2>&1 || true
grep -q "hostapd_cli -i wl1.4 set ssid" "$T/calls" || fail "the IoT slot was not set up once hostapd answered"
grep -q "TP-Link's Wi-Fi is up" "$T/run/iot.log" || fail "no note that the wait for hostapd ended"

# --- IPv6 client guard: restarted only after two misses, and only if its config is there.
cat > "$T/bin/dhcp6c" <<EOF
#!/bin/sh
echo "dhcp6c \$*" >> "$T/calls"
EOF
chmod +x "$T/bin/dhcp6c"; mkdir -p "$T/d6" "$T/net/ppp9"; printf 'interface ppp9 {\n\tsend ia-pd 1;\n};\n' > "$T/d6/dhcp6c.conf"
cat > "$T/bin/uci10" <<EOF
#!/bin/sh
case "\$*" in *network.wan.ifname*) echo eth9 ;; *network.wan.type*) echo normal ;; *) exec "$T/bin/uci" "\$@" ;; esac
EOF
chmod +x "$T/bin/uci10"
# pidof stub: "running" (and which pids) is whatever $T/pidof_out holds.
cat > "$T/bin/pidof" <<EOF
#!/bin/sh
[ -s "$T/pidof_out" ] && cat "$T/pidof_out"
EOF
chmod +x "$T/bin/pidof"
guard() { DHCP6C_DIR="$1" DHCP6C_BIN="$T/bin/dhcp6c" PIDOF="$T/bin/pidof" DHCP6C_SETTLE=0 iot "$T/bin/uci10" "$ROOT/ax10.sh" guard >/dev/null 2>&1 || true; }
# (Up to 5 s: dhcp6c is started in the background, and a busy machine is slow to get to it.)
started() { i=0; while [ $i -lt 50 ] && ! grep -q "^dhcp6c " "$T/calls"; do sleep 0.1; i=$((i + 1)); done; grep -q "^dhcp6c " "$T/calls"; }
rm -f "$T/run/dhcp6c.miss" "$T/run/dhcp6c.tries" "$T/pidof_out"; : > "$T/calls"
guard "$T/nowhere"; guard "$T/nowhere"
started && fail "IPv6 client started although it has no config"
guard "$T/d6"; started && fail "IPv6 client restarted on the first miss"
# The config rewritten between the two checks (a connect in progress): start over.
printf 'interface ppp9 {\n\tsend ia-pd 2;\n};\n' > "$T/d6/dhcp6c.conf"; guard "$T/d6"
started && fail "IPv6 client restarted although its config had just been rewritten"
# Running after all: nothing to do.
echo 123 > "$T/pidof_out"; guard "$T/d6"; guard "$T/d6"; started && fail "IPv6 client started next to a running one"
rm -f "$T/pidof_out"; guard "$T/d6"; guard "$T/d6"
started || fail "IPv6 client not restarted after two misses"
has "dhcp6c -f -p $T/d6/dhcp6c.pid -c $T/d6/dhcp6c.conf -I eth9 -t internet ppp9"
# It did not hold: the next try waits (back-off), however often the check runs.
: > "$T/calls"; guard "$T/d6"; guard "$T/d6"; guard "$T/d6"
started && fail "IPv6 client restarted again at once after a restart that did not hold"
# The router's own client appears while ours is starting: ours is the one that goes.
rm -f "$T/run/dhcp6c.tries" "$T/run/dhcp6c.miss"; : > "$T/calls"
printf '#!/bin/sh\necho "dhcp6c $*" >> "%s/calls"\necho "111 222" > "%s/pidof_out"\nsleep 5\n' "$T" "$T" > "$T/bin/dhcp6c"
guard "$T/d6"; guard "$T/d6"
grep -q "left it to that one" "$T/run/iot.log" || fail "a second IPv6 client was left running next to the router's own"
# Garbage in the retry file must not stop the watcher (it would be respawned into the same crash).
for junk in "1 2x" "x 5" "9999999999999999999999 1" "3" ""; do
  printf '%s\n' "$junk" > "$T/run/dhcp6c.tries"; rm -f "$T/pidof_out" "$T/run/dhcp6c.miss"
  DHCP6C_DIR="$T/d6" DHCP6C_BIN="$T/bin/dhcp6c" PIDOF="$T/bin/pidof" DHCP6C_SETTLE=0 iot "$T/bin/uci10" "$ROOT/ax10.sh" guard >/dev/null 2>&1 || fail "IPv6 guard died on a retry file holding '$junk'"
  DHCP6C_DIR="$T/d6" DHCP6C_BIN="$T/bin/dhcp6c" PIDOF="$T/bin/pidof" DHCP6C_SETTLE=0 iot "$T/bin/uci10" "$ROOT/ax10.sh" guard >/dev/null 2>&1 || fail "IPv6 guard died on its second check with '$junk'"
done
rm -f "$T/pidof_out" "$T/run/dhcp6c.tries" "$T/run/dhcp6c.miss"

# --- a pid file from before start times were recorded (an upgrade without a reboot):
# the old helper is recognised by its command line and stopped. Needs /proc.
if [ -r "/proc/$$/cmdline" ]; then
  mkdir -p "$T/old/portal"; printf '#!/bin/sh\nsleep 60\n' > "$T/old/portal/server.lua"
  sh "$T/old/portal/server.lua" & op=$!; sleep 0.3
  echo "$op" > "$T/run/portal.pid"; echo "aa:bb:cc:00:00:08" > "$T/run/portal_macs"
  echo 0 > "$T/u/iot_home_lock"; h home
  sleep 0.3; kill -0 "$op" 2>/dev/null && { kill "$op"; fail "a helper from the previous version was left running"; }
  # ...but a pid that is somebody else's process is left alone.
  sleep 60 & op=$!; echo "$op" > "$T/run/portal.pid"; echo "aa:bb:cc:00:00:08" > "$T/run/portal_macs"; h home
  kill -0 "$op" 2>/dev/null || fail "an unrelated process was killed through a stale pid file"
  kill "$op" 2>/dev/null; wait "$op" 2>/dev/null || true
fi

# --- Forget: a forgotten IoT device is not pinned again from its old lease.
cat > "$T/bin/uci8" <<EOF
#!/bin/sh
echo "uci \$*" >> "$T/calls"
case "\$*" in
  "set "*) exit 0 ;;
  *iot_forget*) echo "aa:bb:cc:dd:ee:05" ;;
  *iot_lock*) echo 0 ;;
  *) exec "$T/bin/uci" "\$@" ;;
esac
EOF
chmod +x "$T/bin/uci8"
printf '%s\n' "1000 AA:BB:CC:DD:EE:05 192.168.50.150 cam *" > "$T/leases"; rm -f "$T/run/open_until"; : > "$T/calls"
iot "$T/bin/uci8" "$ROOT/ax10.sh" apply >/dev/null 2>&1 || true
grep -q "iot_static=.*aa:bb:cc:dd:ee:05" "$T/calls" && fail "forgotten device pinned again from its lease"
: > "$T/leases"

# --- a burst of "apply now" requests becomes one or two passes, and none is lost.
rm -f "$T/run/sync.want" "$T/kicks"; hold_lock
kp=""; for k in 1 2 3 4 5 6 7 8; do KICK_COUNT="$T/kicks" LOCK_WAIT=20 iot "$T/bin/uci7" "$ROOT/ax10.sh" kick >/dev/null 2>&1 & kp="$kp $!"; done
sleep 1; [ -e "$T/run/sync.want" ] || fail "kick left no note while the lock was held"
free_lock
for p in $kp; do set +e; wait "$p"; kst=$?; set -e; [ "$kst" = 0 ] || fail "a request in the burst failed (exit $kst)"; done
n="$(wc -l < "$T/kicks" 2>/dev/null | tr -d ' ')"
[ "${n:-0}" -ge 1 ] && [ "$n" -le 2 ] || fail "8 requests in a row made ${n:-0} passes (want 1 or 2)"
[ ! -e "$T/run/sync.want" ] || fail "a note was left after the burst"
# A request that gives up waiting keeps its note, and the watcher's next pass applies it.
hold_lock; set +e; ( LOCK_WAIT=1 h kick ); set -e
[ -e "$T/run/sync.want" ] || fail "a request that could not be applied was dropped"
free_lock; h pass
[ ! -e "$T/run/sync.want" ] || fail "the watcher's pass did not take the kept request"
# One watcher at a time: a second one exits (after a pause, so init doesn't spin).
rm -f "$T/run/watch.lock"
INTERVAL=300 iot "$T/bin/uci7" "$ROOT/ax10.sh" watch >/dev/null 2>&1 & w1=$!
sleep 1; set +e; INTERVAL=300 iot "$T/bin/uci7" "$ROOT/ax10.sh" watch >/dev/null 2>&1; st=$?; set -e
[ "$st" = 75 ] || fail "a second watcher did not stand down (exit $st)"
kill -0 "$w1" 2>/dev/null || fail "the first watcher died"
# $w1 is the test's subshell; the watcher runs below it. Let its first pass finish,
# then stop the watcher itself, so it doesn't run passes in the middle of later tests.
i=0; while [ $i -lt 50 ] && pgrep -f "$ROOT/ax10.sh pass" >/dev/null 2>&1; do sleep 0.2; i=$((i + 1)); done
pkill -f "$ROOT/ax10.sh watch" 2>/dev/null || true; kill "$w1" 2>/dev/null; wait "$w1" 2>/dev/null || true
sleep 1; pgrep -f "$ROOT/ax10.sh watch" >/dev/null 2>&1 && fail "the test watcher is still running"
# The dashboard's open and close record the window at once and leave the applying
# to the worker ("later"), so the last click is what counts.
: > "$T/calls"; h open 600 later; [ -s "$T/run/open_until" ] || fail "open ... later did not record the window"
h close later; [ ! -e "$T/run/open_until" ] || fail "close later left the window open"
h home-open 600 later; [ -s "$T/run/home_open_until" ] || fail "home-open ... later did not record the window"
h home-close later; [ ! -e "$T/run/home_open_until" ] || fail "home-close later left the window open"
grep -q "^tc \|^iptables \|^wl " "$T/calls" && fail "a \"later\" command applied things itself"
# Switching the IoT network on and off in the settings needs nothing but a sync.
echo 1 > "$T/u/iot_enabled"; : > "$T/calls"; h kick up
has "brctl addif br-iot wl1.4"
echo 0 > "$T/u/iot_enabled"; : > "$T/calls"; h kick
has "brctl delif br-iot wl1.4"
[ "$(grep -c "^dnsmasq " "$T/calls")" -le 1 ] || fail "dnsmasq restarted $(grep -c "^dnsmasq " "$T/calls") times for one switch-off"
: > "$T/calls"; h kick; grep -q "brctl delif" "$T/calls" && fail "the IoT network was taken down again on every sync"
# Up, but our own note of it lost (a run killed mid-move): switching off still takes it down.
echo 1 > "$T/u/iot_enabled"; h kick up; rm -f "$T/run/orig_bridge"
echo 0 > "$T/u/iot_enabled"; : > "$T/calls"; h kick
has "brctl delif br-iot wl1.4"
# ...and a normal run writes the note again when it finds the slot moved without one.
echo 1 > "$T/u/iot_enabled"; h kick up; rm -f "$T/run/orig_bridge"; h kick
[ -s "$T/run/orig_bridge" ] || fail "the missing bridge note was not written again"
echo 0 > "$T/u/iot_enabled"; h kick
rm -f "$T/u/iot_enabled"

# --- `stop` by hand keeps the IoT network down while the watcher runs on for the rest.
run start >/dev/null 2>&1 || true
run stop >/dev/null 2>&1 || true
: > "$T/calls"; run sync >/dev/null 2>&1 || true; run kick >/dev/null 2>&1 || true
grep -q "brctl addbr br-iot\|brctl addif br-iot" "$T/calls" && fail "the watcher brought the IoT network back after stop"
grep -q "dhcp-range=set:iot" "$T/dnsmasq.conf" && fail "IoT addresses handed out again after stop"
: > "$T/calls"; run start >/dev/null 2>&1 || true
has "brctl addif br-iot wl1.4"

# --- extra.sh: without it (a boot from the copy in flash), or from another build, the
# rest of ax10.sh runs and its stand-ins do nothing.
mv "$T/run/files/extra.sh" "$T/extra.keep"
# Offline: the pass below tries to fetch the files again (extra_retry). With the real
# curl it downloaded the latest release, whose extra.sh matches whenever src/ hasn't
# changed since, and loaded it.
printf '#!/bin/sh\nexit 6\n' > "$T/bb/curl"; chmod +x "$T/bb/curl"
st="$(iot "$T/bin/uci" "$ROOT/ax10.sh" status 2>/dev/null)" || true
echo "$st" | grep -q "^extras:    not loaded: waiting for the downloaded files" || fail "missing extra.sh not reported: $(echo "$st" | grep extras)"
: > "$T/calls"; iot "$T/bin/uci" "$ROOT/ax10.sh" pass >/dev/null 2>&1 || fail "a pass failed without extra.sh"
iot "$T/bin/uci" "$ROOT/ax10.sh" usage 2>&1 | grep -q "data usage comes with the downloaded files" || fail "ax10.sh usage without extra.sh didn't say why"
sed '2s/.*/# ax10-build: 0-0/' "$T/extra.keep" > "$T/run/files/extra.sh"
st="$(iot "$T/bin/uci" "$ROOT/ax10.sh" status 2>/dev/null)" || true
echo "$st" | grep -q "^extras:    not loaded: extra.sh is from another release" || fail "extra.sh from another build loaded"
mv "$T/extra.keep" "$T/run/files/extra.sh"
st="$(iot "$T/bin/uci" "$ROOT/ax10.sh" status 2>/dev/null)" || true
echo "$st" | grep -q "^extras:    loaded" || fail "matching extra.sh not loaded"

# --- fetching the files: a bundle of another build is not swapped in (the files there
# stay, and say so); one of this build is. While the files there are from another
# build, the watcher fetches again, every 10 minutes at most.
mkdir -p "$T/srv/x"; cp -R "$ROOT/build/ax10-files/." "$T/srv/x/"; cp "$T/run/files/extra.sh" "$T/extra.keep"
sed '2s/.*/# ax10-build: 9-9/' "$T/extra.keep" > "$T/srv/x/extra.sh"
(cd "$T/srv/x" && tar -czf "$T/srv/ax10-files.tar.gz" .)
cat > "$T/bb/curl" <<EOF
#!/bin/sh
echo "curl \$*" >> "$T/calls"
o=""; u=""; while [ \$# -gt 0 ]; do case "\$1" in -o) o="\$2"; shift ;; http*) u="\$1" ;; esac; shift; done
[ -f "$T/srv/\${u##*/}" ] && cp "$T/srv/\${u##*/}" "\$o"
EOF
chmod +x "$T/bb/curl"
sed '2s/.*/# ax10-build: 1-1/' "$T/extra.keep" > "$T/run/files/extra.sh"; : > "$T/run/iot.log"
SIGN_PUB="$T/nokey" iot "$T/bin/uci" "$ROOT/ax10.sh" ui >/dev/null 2>&1 || true
grep -q "^# ax10-build: 1-1" "$T/run/files/extra.sh" || fail "a bundle of another build replaced the files"
grep -q "from another build" "$T/run/iot.log" || fail "a bundle of another build not logged"
cp "$T/extra.keep" "$T/srv/x/extra.sh"; (cd "$T/srv/x" && tar -czf "$T/srv/ax10-files.tar.gz" .)
: > "$T/calls"; rm -f "$T/run/extra.retry"
SIGN_PUB="$T/nokey" iot "$T/bin/uci" "$ROOT/ax10.sh" pass >/dev/null 2>&1 || true
grep -q "^curl .*ax10-files.tar.gz" "$T/calls" || fail "files of another build not fetched again by the watcher"
cmp -s "$T/run/files/extra.sh" "$T/extra.keep" || fail "this build's files not swapped in"
st="$(iot "$T/bin/uci" "$ROOT/ax10.sh" status 2>/dev/null)" || true
echo "$st" | grep -q "^extras:    loaded" || fail "extras not loaded after the fetch"
sed '2s/.*/# ax10-build: 1-1/' "$T/extra.keep" > "$T/run/files/extra.sh"; { if [ -r /proc/uptime ]; then cut -d. -f1 /proc/uptime; else date +%s; fi; } > "$T/run/extra.retry"; : > "$T/calls"   # (now_s's clock)
SIGN_PUB="$T/nokey" iot "$T/bin/uci" "$ROOT/ax10.sh" pass >/dev/null 2>&1 || true
grep -q "^curl " "$T/calls" && fail "files fetched again within 10 minutes"
cp "$T/extra.keep" "$T/run/files/extra.sh"; rm -f "$T/bb/curl" "$T/run/extra.retry"

# --- alerts over MQTT: learned quietly first, then each change once; queued while the
# broker is down; the password only in the helper's environment.
cat > "$T/bin/uci12" <<EOF
#!/bin/sh
case "\$*" in
  *iot_mqtt_host*) echo "192.168.0.5" ;;
  *iot_mqtt_port*) echo "1884" ;;
  *iot_mqtt_user*) echo "ax10" ;;
  *iot_mqtt_pass*) echo "s3cret" ;;
  *) exec "$T/bin/uci6" "\$@" ;;
esac
EOF
cat > "$T/bin/ubus" <<EOF
#!/bin/sh
case "\$*" in *network.interface.internet*) [ -f "$T/wan_up" ] && echo '	"up": true,' || echo '	"up": false,' ;; *) exit 1 ;; esac
EOF
cat > "$T/bin/ping" <<EOF
#!/bin/sh
echo "ping \$*" >> "$T/calls"; [ -f "$T/ping_ok" ]
EOF
chmod +x "$T/bin/uci12" "$T/bin/ubus" "$T/bin/ping"
al() { iot "$T/bin/uci12" "$ROOT/ax10.sh" alerts >/dev/null 2>&1 || true; }
sent() { grep -c "$1" "$T/mqtt_sent" 2>/dev/null || true; }
ev() { grep -c "\"event_type\":\"$1\"" "$T/mqtt_sent" 2>/dev/null || true; }   # events sent of that type
mesh() { printf '{ "easymesh_client_list": [ { "StationGrid": [], "device": { "status": "%s", "product_name": "Archer C6", "mac": "AA-BB-CC-00-00-40" } } ] }' "$1" > "$T/mesh.json"; }
rm -f "$T/run/alerts."* "$T/mqtt_ok" "$T/mqtt_sent" "$T/mqtt_env" "$T/home_on" "$T/run/home_drop"
: > "$T/wan_up"; : > "$T/ping_ok"; mesh CONNECTED; : > "$T/calls"
al
grep -q "^homeassistant/event/ax10/alert/config	" "$T/run/alerts.ret" || fail "discovery not kept for sending"
grep -q '"event_types":\[.*"new_device"' "$T/run/alerts.ret" || fail "event types missing from discovery"
grep -q "^ax10/internet	ON$" "$T/run/alerts.ret" || fail "internet state not kept for sending"
grep -q "^ax10/satellite	ON$" "$T/run/alerts.ret" || fail "satellite state not kept for sending"
[ -f "$T/run/alerts.ret.dirty" ] || fail "retained messages not marked unsent"
grep -q '"event_type"' "$T/run/alerts.q" 2>/dev/null && fail "events on the first pass (it only learns then)"
[ -f "$T/run/alerts.fail" ] || fail "broker down not noted"
grep -q "s3cret" "$T/calls" && fail "MQTT password on a command line"
# The broker answers again: everything goes, with the login from the environment.
: > "$T/mqtt_ok"; rm -f "$T/run/alerts.fail"; al
[ "$(sent 'ax10/internet	ON')" = 1 ] || fail "queued state not sent once"
[ -s "$T/run/alerts.q" ] && fail "queue not emptied after sending"
grep -q "user=ax10 pass=s3cret" "$T/mqtt_env" || fail "login not passed to the helper"
al; [ "$(sent 'homeassistant/event/ax10/alert/config')" = 1 ] || fail "discovery sent again without a change"
# Internet: one lost ping is nothing; two in a row is an outage; then back, with how long.
rm -f "$T/ping_ok"; al; [ "$(ev internet_down)" = 0 ] || fail "one lost ping reported as an outage"
al; [ "$(ev internet_down)" = 1 ] || fail "outage not reported"
grep -q "ax10/internet	OFF" "$T/mqtt_sent" || fail "internet sensor not off"
rm -f "$T/wan_up"; al; [ "$(ev internet_down)" = 1 ] || fail "outage reported twice"
: > "$T/wan_up"; : > "$T/ping_ok"; al
grep -q '"event_type":"internet_up","message":"Internet connection back after [0-9]' "$T/mqtt_sent" || fail "return not reported"
# One line per retained topic, holding the latest value (BusyBox 1.19 awk ignored -F '\t',
# so OFF was added next to ON, the return to ON was skipped, and resends ended on OFF).
[ "$(grep -c '^ax10/internet	' "$T/run/alerts.ret")" = 1 ] || fail "internet state kept twice: $(grep '^ax10/internet' "$T/run/alerts.ret" | tr '\n' ' ')"
grep -q '^ax10/internet	ON$' "$T/run/alerts.ret" || fail "internet state not back to ON in the retained messages"
# A file left with both lines by the old code is cleaned up at the next resend.
printf 'ax10/internet\tON\nax10/internet\tOFF\n' >> "$T/run/alerts.ret"; rm -f "$T/run/alerts.disc"; al
[ "$(grep -c '^ax10/internet	' "$T/run/alerts.ret")" = 1 ] && grep -q '^ax10/internet	ON$' "$T/run/alerts.ret" || fail "stale internet state not cleaned up at the resend: $(grep '^ax10/internet' "$T/run/alerts.ret" | tr '\n' ' ')"
# New devices: a home client never seen (its name cleaned for JSON) and an IoT lease; the
# devices known from the start are not new.
cp "$T/clients.json" "$T/clients.keep"; cp "$T/leases" "$T/leases.keep"
sed 's/}}$/},"AA-BB-CC-00-00-50":{"mac":"AA-BB-CC-00-00-50","ip":"192.168.0.50","connect_status":1,"guest":"NON_GUEST","name":"Pho\\\\ne"}}/' "$T/clients.keep" > "$T/clients.json"
echo "1700000000 aa:bb:cc:00:00:51 192.168.50.51 plug *" >> "$T/leases"
al
grep -q '"event_type":"new_device","message":"New device on the home network: Phone (192.168.0.50, aa:bb:cc:00:00:50)","mac":"aa:bb:cc:00:00:50","network":"home","ip":"192.168.0.50","name":"Phone"' "$T/mqtt_sent" || fail "new home device not reported: $(grep new_device "$T/mqtt_sent")"
grep -q '"event_type":"new_device".*"mac":"aa:bb:cc:00:00:51","network":"iot"' "$T/mqtt_sent" || fail "new IoT device not reported"
grep -q '"event_type":"new_device".*aa:bb:cc:00:00:0[456]' "$T/mqtt_sent" && fail "a known device reported as new"
al; [ "$(ev new_device)" = 2 ] || fail "new devices reported more than once"
mv "$T/clients.keep" "$T/clients.json"; mv "$T/leases.keep" "$T/leases"
# The satellite goes offline and comes back.
mesh DISCONNECTED; al; [ "$(ev satellite_offline)" = 0 ] || fail "one look without the satellite reported as offline"
al
grep -q '"event_type":"satellite_offline","message":"Mesh satellite offline: Archer_C6 (aa:bb:cc:00:00:40)"' "$T/mqtt_sent" || fail "satellite offline not reported"
grep -q "ax10/satellite	OFF" "$T/mqtt_sent" || fail "satellite sensor not off"
mesh CONNECTED; al; [ "$(ev satellite_online)" = 1 ] || fail "satellite return not reported"
grep -q '"message":"Mesh satellite back: Archer_C6' "$T/mqtt_sent" || fail "satellite return message"
# One read with no list at all (TP-Link rewriting it) is nothing; two are.
rm -f "$T/mesh.json"; al; [ "$(ev satellite_offline)" = 1 ] || fail "one missing read reported as offline"
mesh CONNECTED; al; al; [ "$(ev satellite_offline)" = 1 ] && [ "$(ev satellite_online)" = 1 ] || fail "a blip produced alerts"
rm -f "$T/mesh.json"; al; al; [ "$(ev satellite_offline)" = 2 ] || fail "satellite gone from the list not reported as offline"
# A long broker outage: events beyond MQ_MAX push out the oldest events, never the
# retained discovery and sensor states, which all go once the broker is back.
rm -f "$T/mqtt_ok"; : > "$T/mqtt_sent"
i=0; while [ $i -lt 150 ]; do printf '0\tax10/event\t{"event_type":"test","n":%s}\n' $i; i=$((i + 1)); done > "$T/run/alerts.q"
rm -f "$T/run/alerts.fail"; : > "$T/run/alerts.ret.dirty"; al
: > "$T/mqtt_ok"; rm -f "$T/run/alerts.fail"; al
grep -q "homeassistant/binary_sensor/ax10/internet/config" "$T/mqtt_sent" && grep -q "ax10/internet	ON" "$T/mqtt_sent" &&
    grep -q "ax10/satellite	" "$T/mqtt_sent" || fail "retained states lost in a long outage"
[ "$(grep -c '"event_type":"test"' "$T/mqtt_sent")" -le 100 ] || fail "queue grew past its limit"
grep -q '"n":149}' "$T/mqtt_sent" || fail "the newest events were dropped instead of the oldest"
: > "$T/mqtt_sent"
# The home allow list drops an unlisted client (04) and kicks one off its Wi-Fi (21): once each.
: > "$T/home_on"; rm -f "$T/run/home_drop"
iot "$T/bin/uci12" "$ROOT/ax10.sh" home >/dev/null 2>&1 || true
iot "$T/bin/uci12" "$ROOT/ax10.sh" home >/dev/null 2>&1 || true
[ "$(grep -c '"event_type":"blocked_device".*"mac":"aa:bb:cc:00:00:04"' "$T/run/alerts.q")" = 1 ] || fail "dropped device not reported once"
grep -q '"event_type":"blocked_device","message":"Unlisted device removed from the home Wi-Fi: unnamed (aa:bb:cc:00:00:21)"' "$T/run/alerts.q" || fail "kicked device not reported"
rm -f "$T/home_on"
# "Router started" only shortly after a boot.
rm -f "$T/run/alerts.boot"; (BOOT_GRACE=99999999999; al); [ "$(ev router_started)" = 1 ] || fail "router start not reported"
rm -f "$T/run/alerts.boot"; al; [ "$(ev router_started)" = 1 ] || fail "router start reported outside the boot grace time"
# A test alert, sent at once (on its own: nothing retained changed, so nothing
# retained goes with it); with the broker down it says so and stays queued.
: > "$T/mqtt_sent"
iot "$T/bin/uci12" "$ROOT/ax10.sh" alert-test >/dev/null 2>&1 || fail "alert-test failed"
grep -q "^1	" "$T/mqtt_sent" && fail "unchanged retained messages sent again with an event"
grep -q '"event_type":"test"' "$T/mqtt_sent" || fail "test alert not sent"
rm -f "$T/mqtt_ok"
iot "$T/bin/uci12" "$ROOT/ax10.sh" alert-test >/dev/null 2>&1 && fail "alert-test said sent with the broker down"
grep -q '"event_type":"test"' "$T/run/alerts.q" || fail "unsent test alert not queued"
# Switched off: nothing sent, the state forgotten.
iot "$T/bin/uci6" "$ROOT/ax10.sh" alerts >/dev/null 2>&1 || true
{ [ -e "$T/run/alerts.q" ] || [ -e "$T/run/alerts.known" ]; } && fail "alerts state kept after switching off"
# The BusyBox grep stand-in was really used by ax10.sh.
[ -s "$T/grep_calls" ] || fail "ax10.sh never ran the BusyBox grep stand-in"

echo "ax10.sh tests passed"
