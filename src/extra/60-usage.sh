# ==== src/60-usage.sh: data usage log
# ------------------------------------------------------------- data usage
# How much data the household uses: per day and per month in total (from the
# internet connection's own counters, so every device counts), and per device per
# month from the router's connection tracking (conntrack, with byte accounting on):
# every connection between a device at home and an address outside it, IPv4 and
# IPv6, whichever network or radio the device is on. Traffic between devices at home
# (a Mac mirroring to an Apple TV, a phone watching an IoT camera) is not internet
# use and is left out. (Until v46 Wi-Fi devices were counted at the radio, which
# took that local traffic in too.)
# Connection tracking only sees what passes through Linux. The whole-connection
# limit takes all traffic off the hardware fast path (BLOGSKIP), so while it is on
# the count is complete; with it off, accelerated connections may count short, and
# what is missed is left over in the totals as "not matched to a device". So is the
# router's own traffic (secure DNS, its updates).
# Each connection's counters grow while it lasts, so every run adds the growth since
# the last reading; a connection that has ended stays in the table a while (TCP's
# TIME_WAIT, UDP's timeout), long enough for its last bytes to be read.
# The log lives in $RUN/usage as lines "<key> <down bytes> <up bytes>":
#   T:2026-11-12        a day's total        (kept 62 days)
#   M:2026-11           a month's total      (kept 24 months)
#   D:2026-11:<mac>     a device in a month  (this month and the last)
# and is saved to flash every 4 hours (in MB, iot_usage_*; USAGE_SAVE_EVERY seconds),
# so a power cut loses at most the last 4 hours. (Each save rewrites the router's
# settings in flash, which wears with writes: 6 a day is plenty.) Counters restart on a reboot or reconnect; a reading lower than the
# last one is taken as a fresh count.
# The first reading after a start needs care, because the "last readings" file is in
# RAM. If it is missing and this is a new boot (iot_usage_boot in flash names another
# one), the counters began with the boot and all of it is new usage. If it is missing
# for any other reason (the feature's very first run on a router that has been up for
# days, or the file was lost), the counters hold history that was never ours or was
# counted already: that reading only sets the baseline.
WAN_DEV="${WAN_DEV:-}"
usage_wan() {
    [ -n "$WAN_DEV" ] && { echo "$WAN_DEV"; return; }
    ubus call network.interface.internet status 2>/dev/null | sed -n 's/.*"l3_device": "\([^"]*\)".*/\1/p'
}
UBUS="${UBUS:-ubus}"
CONNTRACK="${CONNTRACK:-/proc/net/nf_conntrack}"
# Internet connections and their counters: "c:<mac>|<connection> <down bytes> <up bytes>".
# A connection's device is the end found in the neighbour tables (ARP, `ip -6 neigh`;
# an address that has dropped out of them is remembered in $RUN/usage.addr while its
# connections last). The other end must be outside: not a private, link-local or
# multicast address, not another device, and for IPv6 not in the device's own /64.
# conntrack prints IPv6 addresses in full ("2406:0d00:..."), the neighbour table
# shortened ("2406:d00::1"), so both are written out in full before comparing.
usage_ct() {
    { awk '{ print "A", $1, $2 }' "$RUN/usage.addr" 2>/dev/null
      awk 'NR > 1 && $4 ~ /^[0-9a-fA-F:]+$/ && $4 != "00:00:00:00:00:00" { print "A", $1, tolower($4) }' "$ARP" 2>/dev/null
      $IP -6 neigh show 2>/dev/null | awk '{ for (i = 2; i < NF; i++) if ($i == "lladdr") print "A", $1, tolower($(i + 1)) }'
      cat "$CONNTRACK" 2>/dev/null
    } | awk -v addrf="$RUN/usage.addr.new" '
        function p4(g) { return substr("0000" g, length(g) + 1) }
        # (BusyBox awk reads "o (" as a call to a function o: no brackets after a name.)
        function x6(a,   n, l, r, nl, nr, i, o) {
            a = tolower(a); if (index(a, ":") == 0) return a
            n = index(a, "::")
            if (n) { l = substr(a, 1, n - 1); r = substr(a, n + 2) } else { l = a; r = "" }
            nl = l == "" ? 0 : split(l, L, ":"); nr = r == "" ? 0 : split(r, R, ":"); o = ""
            for (i = 1; i <= nl; i++) o = o ":" p4(L[i])
            for (i = 0; i < 8 - nl - nr; i++) o = o ":0000"
            for (i = 1; i <= nr; i++) o = o ":" p4(R[i])
            return substr(o, 2)
        }
        function outside(a, dev) {
            if (a in mac) return 0
            if (index(a, ":")) return a !~ /^(fe[89ab]|f[cdf])/ && a != "0000:0000:0000:0000:0000:0000:0000:0001" && substr(a, 1, 19) != substr(dev, 1, 19)
            return a !~ /^(0|10|127)\./ && a !~ /^(192\.168|169\.254)\./ && a !~ /^172\.(1[6-9]|2[0-9]|3[01])\./ && a !~ /^(22[4-9]|2[3-5][0-9])\./
        }
        $1 == "A" { if (length($3) == 17 && $3 ~ /^[0-9a-f:]+$/) mac[x6($2)] = $3; next }
        $1 == "ipv4" || $1 == "ipv6" {
            ns = nd = nb = 0; key = $3
            for (i = 4; i <= NF; i++) {
                f = $i
                if (f ~ /^src=/) s[++ns] = x6(substr(f, 5))
                else if (f ~ /^dst=/) d[++nd] = x6(substr(f, 5))
                else if (f ~ /^bytes=/) b[++nb] = substr(f, 7) + 0
                if (nb == 0 && f ~ /^(src|dst|sport|dport|type|code|id)=/) key = key "," f
            }
            if (ns < 2 || nd < 2 || nb < 2) next
            # sent by the device (outgoing), or to it (a port forward: the reply comes from it)
            if (s[1] in mac) { if (s[2] in mac) next; dev = s[1]; far = d[1]; dn = b[2]; up = b[1] }
            else if (s[2] in mac) { dev = s[2]; far = s[1]; dn = b[1]; up = b[2] }
            else next
            if (!outside(far, dev)) next
            used[dev] = 1
            printf "c:%s|%s %.0f %.0f\n", mac[dev], key, dn, up
        }
        END { for (a in used) print a, mac[a] > addrf }'
}
usage_load() {   # the log as saved in flash -> $RUN/usage (bytes)
    { for e in $(cfg usage_days ''); do echo "T:${e%%=*} ${e#*=}"; done
      for e in $(cfg usage_months ''); do echo "M:${e%%=*} ${e#*=}"; done
      for e in $(cfg usage_devs ''); do echo "D:${e%%=*} ${e#*=}"; done
    } | awk '{ split($2, v, "/"); if (v[1] ~ /^[0-9]+$/ && v[2] ~ /^[0-9]+$/) printf "%s %.0f %.0f\n", $1, v[1] * 1048576, v[2] * 1048576 }' > "$RUN/usage"
}
# usage_save and usage_on are in ax10.sh itself (src/95-extra.sh): `reboot` saves the log
# even when this file isn't loaded.
# TP-Link's own scheduled reboot (System Tools > Reboot Schedule: settings
# autoreboot.reboot, run by cron) doesn't go through us: is it due in the next 5
# minutes? (AUTOREBOOT_NOW="Mon 02:57" stands in for the clock in the tests.)
usage_reboot_due() {
    [ "$($UCI -q get autoreboot.reboot.enable)" = on ] || return 1
    at="$($UCI -q get autoreboot.reboot.time)"
    case "$at" in [0-2][0-9]:[0-5][0-9]) ;; *) return 1 ;; esac
    nw="${AUTOREBOOT_NOW:-$(date '+%a %H:%M')}"; dw="${nw% *}"; hm="${nw#* }"
    [ "$($UCI -q get autoreboot.reboot.cycle)" = week ] && [ "$dw" != "$($UCI -q get autoreboot.reboot.day)" ] && return 1
    m() { h="${1%:*}"; mi="${1#*:}"; echo $(( ${h#0} * 60 + ${mi#0} )); }
    d=$(( $(m "$at") - $(m "$hm") ))
    [ "$d" -ge 0 ] && [ "$d" -le 5 ]
}
usage_sync() {
    usage_on || return 0
    [ -n "$(epoch)" ] || return 0                 # no clock yet: nothing to file a reading under
    mkdir -p "$RUN"; [ -f "$RUN/usage" ] || usage_load
    day="${USAGE_DAY:-$(date +%Y-%m-%d)}"; wd="$(usage_wan)"
    { [ -n "$wd" ] && [ -r "$NET/$wd/statistics/rx_bytes" ] &&
          echo "C wan $(cat "$NET/$wd/statistics/rx_bytes") $(cat "$NET/$wd/statistics/tx_bytes")"
      # every device's internet connections
      : > "$RUN/usage.addr.new"; usage_ct | awk '{ print "C", $0 }'
    } > "$RUN/usage.cur"
    mv "$RUN/usage.addr.new" "$RUN/usage.addr" 2>/dev/null
    base=0; boot="${USAGE_BOOT:-$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)}"
    if [ ! -f "$RUN/usage.last" ]; then
        : > "$RUN/usage.last"
        was="$(cfg usage_boot '')"
        # a new boot only if an earlier one was recorded and it is not this one
        if [ -z "$was" ] || [ -z "$boot" ] || [ "$was" = "$boot" ]; then base=1; fi
        [ "$was" = "$boot" ] || { $UCI set "$SEC.iot_usage_boot=$boot" && commit_cfg >/dev/null; }
    fi
    # Counting is under way in this boot: make sure flash says so (written once per boot).
    [ "$base" = 0 ] && [ -n "$boot" ] && [ "$(cfg usage_boot '')" != "$boot" ] && { $UCI set "$SEC.iot_usage_boot=$boot" && commit_cfg >/dev/null; }
    awk -v day="$day" -v base="$base" -v lastf="$RUN/usage.last" -v curf="$RUN/usage.cur" '
        BEGIN {
            month = substr(day, 1, 7)
            while ((getline l < lastf) > 0) {
                split(l, a, " "); ld[a[1]] = a[2]; lu[a[1]] = a[3]; seen[a[1]] = 1; any = 1
                if (a[1] ~ /^c:/) hasc = 1
            }
            # Readings without connections (an update in the middle of a boot, from the
            # version that counted at the radio): the connections open now hold traffic
            # counted already, so this run only sets their baselines.
            cbase = base || (any && !hasc)
            while ((getline l < curf) > 0) {
                split(l, a, " "); id = a[2]; d = a[3] + 0; u = a[4] + 0
                c = (id ~ /^c:/)
                # known reading: the growth, or all of it if the counter restarted.
                # unknown: all of it (a new connection), unless this run only sets baselines.
                dd = seen[id] ? (d >= ld[id] ? d - ld[id] : d) : ((c ? cbase : base) ? 0 : d)
                du = seen[id] ? (u >= lu[id] ? u - lu[id] : u) : ((c ? cbase : base) ? 0 : u)
                ld[id] = d; lu[id] = u; now[id] = 1
                if (id == "wan") { add("T:" day, dd, du); add("M:" month, dd, du) }
                else if (c) add("D:" month ":" substr(id, 3, 17), dd, du)
            }
            # Only what is there now: ended connections would pile up otherwise.
            for (id in now) printf "%s %.0f %.0f\n", id, ld[id], lu[id] > (lastf ".new")
        }
        function add(k, d, u) { if (d > 0 || u > 0 || k !~ /^D:/) { nd[k] += d; nu[k] += u } }   # no rows for devices that used nothing
        { k = $1; if (!(k in out)) order[++n] = k; out[k] = 1; D[k] = $2 + nd[k]; U[k] = $3 + nu[k]; delete nd[k]; delete nu[k] }
        END {
            for (k in nd) { order[++n] = k; D[k] = nd[k]; U[k] = nu[k] }
            for (i = 1; i <= n; i++) printf "%s %.0f %.0f\n", order[i], D[order[i]], U[order[i]]
        }' "$RUN/usage" > "$RUN/usage.new" && mv "$RUN/usage.new" "$RUN/usage" && mv "$RUN/usage.last.new" "$RUN/usage.last"
    # Keep 62 days, 24 months, and devices for this month and the last.
    now="$(epoch)"
    dcut="$(date -d "@$((now - 62 * 86400))" +%Y-%m-%d 2>/dev/null)"; mcut="$(date -d "@$((now - 730 * 86400))" +%Y-%m 2>/dev/null)"
    uy="${day%%-*}"; um="${day#*-}"; um="${um%%-*}"; um=$((1$um - 100))      # "03" -> 3 (no octal surprises)
    if [ "$um" = 1 ]; then pm="$((uy - 1))-12"; else pm="$(printf '%04d-%02d' "$uy" "$((um - 1))")"; fi
    if [ -n "$dcut" ] && [ -n "$mcut" ] && [ -n "$pm" ]; then
        awk -v dcut="T:$dcut" -v mcut="M:$mcut" -v m1="D:${day%-*}:" -v m2="D:$pm:" '
            /^T:/ { if ($1 >= dcut) print; next } /^M:/ { if ($1 >= mcut) print; next }
            /^D:/ { if (index($1, m1) == 1 || index($1, m2) == 1) print; next }' "$RUN/usage" | sort > "$RUN/usage.new" && mv "$RUN/usage.new" "$RUN/usage"
    fi
    # To flash every few hours. Not at the first reading after a start: what the log
    # holds then is what flash holds, plus seconds.
    last="$(cat "$RUN/usage.saved" 2>/dev/null)"
    if [ -z "$last" ]; then echo "$now" > "$RUN/usage.saved"
    elif [ $((now - last)) -ge "${USAGE_SAVE_EVERY:-14400}" ]; then usage_save; echo "$now" > "$RUN/usage.saved"
    elif [ $((now - last)) -ge 600 ] && usage_reboot_due; then
        usage_save; echo "$now" > "$RUN/usage.saved"; log "usage log saved before TP-Link's scheduled reboot"
    fi
}
