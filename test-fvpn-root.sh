#!/bin/bash
# Tests for the root helper embedded in fvpn-setup.sh (up/down process handling).
#
# The helper is extracted from fvpn-setup.sh, repointed at a fake openfortivpn and a
# fake `ifconfig ppp0`, and exercised as the normal user: no root, no gateway, no
# FortiToken. What is tested is the logic deciding "already connected", "previous tunnel
# still shutting down", "another up is in flight", and how long `down` waits before it
# may claim success.
#
#   bash test-fvpn-root.sh              # everything (~3 min: two 60s teardown cases)
#   SKIP_SLOW=1 bash test-fvpn-root.sh  # skip the two 60s cases (~1 min)
set -u
SRC=$(cd "$(dirname "$0")" && pwd)/fvpn-setup.sh
E2E=$(mktemp -d /tmp/fvpn-root-test.XXXXXX)
fail=0
ok()  { echo "   PASS $*"; }
bad() { echo "   FAIL $*"; fail=1; }
alive() { /bin/kill -0 "$1" 2>/dev/null; }
scrub() { pkill -9 -f "$E2E/openfortivpn" 2>/dev/null; sleep 0.3; }
trap 'scrub; rm -rf "$E2E"' EXIT

echo "== building the sandbox in $E2E =="
mkdir -p "$E2E/conf"

cat > "$E2E/ifconfig" <<EOF
#!/bin/bash
# fake ppp0: present only while the marker file exists
case "\$1" in -l) echo "lo0 en0 ppp0"; exit 0 ;; esac
[ "\$1" = ppp0 ] && [ -f $E2E/ppp0_up ] || exit 1
printf 'ppp0: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1354\n\tinet 10.20.72.99 --> 169.254.2.1 netmask 0xff000000\n'
EOF

cat > "$E2E/openfortivpn" <<EOF
#!/bin/bash
# fake openfortivpn; argv carries "-c <conf>" like the real one:
#   SLOW_EXIT=0      terminate is ignored forever
#   SLOW_EXIT=N      N seconds of teardown after SIGTERM, then it exits
#   FAKE_LIFETIME=N  it exits by itself after N seconds (a tunnel already tearing down)
cleanup() { [ -n "\${bg:-}" ] && kill "\$bg" 2>/dev/null; rm -f $E2E/ppp0_up; exit 0; }
on_term() { [ "\${SLOW_EXIT:--1}" = 0 ] && return 0; sleep "\${SLOW_EXIT:--1}"; cleanup; }
trap on_term TERM INT
[ "\${CREATE_PPP0:-0}" = 1 ] && : > $E2E/ppp0_up
deadline=0
[ -n "\${FAKE_LIFETIME:-}" ] && deadline=\$(( \$(/bin/date +%s) + FAKE_LIFETIME ))
# redirect: an unconditional sleep would otherwise hold the caller's stdout pipe open
sleep 600 >/dev/null 2>&1 &
bg=\$!
while :; do
  sleep 0.2
  [ "\$deadline" != 0 ] && [ "\$(/bin/date +%s)" -ge "\$deadline" ] && cleanup
done
EOF
: > "$E2E/pinentry"
# fake resolver + TCP probe for the gateway preflight: the sandbox gateway answers unless a
# marker file says otherwise, so both "unreachable uplink" and "no DNS" are testable offline
cat > "$E2E/dscacheutil" <<EOF
#!/bin/bash
# fake dscacheutil -q host -a name <name>: nothing resolves while \$E2E/no_dns exists
[ -f $E2E/no_dns ] && { echo "No host found for \\"\$4\\""; exit 1; }
printf 'name: %s\\nip_address: 203.0.113.7\\n' "\$4"
EOF
cat > "$E2E/nc" <<EOF
#!/bin/bash
# fake nc -z: the gateway accepts while \$E2E/gw_closed does not exist
[ -f $E2E/gw_closed ] && exit 1
exit 0
EOF
cat > "$E2E/route" <<EOF
#!/bin/bash
# fake route(8): table in \$E2E/routes, one "kind dst iface" line per entry.
# Supports: [-n] add -net CIDR -interface IF | [-n] add -host IP -interface IF
#           [-n] delete -net CIDR | [-n] delete -host IP | [-n] get DEST
T=$E2E/routes
[ -f "\$T" ] || : > "\$T"
[ "\${1:-}" = -n ] && shift
argv="\$*"
case "\$1" in
  add)
    [ -f $E2E/route_fail ] && exit 1
    kind=\${2#-}; dst=\$3; iface=\$5
    /usr/bin/grep -v "^\$kind \$dst " "\$T" > "\$T.tmp" 2>/dev/null || true
    /bin/mv "\$T.tmp" "\$T"
    printf '%s %s %s\n' "\$kind" "\$dst" "\$iface" >> "\$T"
    ;;
  delete)
    kind=\${2#-}; dst=\$3
    /usr/bin/grep -v "^\$kind \$dst " "\$T" > "\$T.tmp" 2>/dev/null || true
    /bin/mv "\$T.tmp" "\$T"
    ;;
  get)
    q=\$2; hit=""
    while read -r kind dst iface; do
      [ -n "\$kind" ] || continue
      if [ "\$kind" = host ] && [ "\$dst" = "\$q" ]; then hit=\$iface; break; fi
      if [ "\$kind" = net ]; then
        base=\${dst%/*}; bits=\${dst#*/}
        case "\$bits" in
          32) [ "\$q" = "\$base" ] && hit=\$iface ;;
          24) [ "\${q%.*}" = "\${base%.*}" ] && hit=\$iface ;;
          16) [ "\$(echo "\$q" | /usr/bin/cut -d. -f1-2)" = "\$(echo "\$base" | /usr/bin/cut -d. -f1-2)" ] && hit=\$iface ;;
          8)  [ "\${q%%.*}" = "\${base%%.*}" ] && hit=\$iface ;;
        esac
        [ -n "\$hit" ] && break
      fi
    done < "\$T"
    echo "   interface: \${hit:-en0}"
    ;;
  *) echo "fake route: unsupported: \$argv" >&2; exit 1 ;;
esac
exit 0
EOF
cat > "$E2E/dig" <<EOF
#!/bin/bash
# fake dig: argv recorded in \$E2E/dig_args, answers printed from \$E2E/dig_answers
printf '%s\n' "\$*" >> $E2E/dig_args
[ -f $E2E/dig_answers ] && /bin/cat $E2E/dig_answers
exit 0
EOF
cat > "$E2E/killall" <<EOF
#!/bin/bash
exit 0
EOF
chmod +x "$E2E/ifconfig" "$E2E/openfortivpn" "$E2E/pinentry" "$E2E/dscacheutil" "$E2E/nc" \
  "$E2E/route" "$E2E/dig" "$E2E/killall"
printf '104.18.41.175\n172.64.146.81\n' > "$E2E/dig_answers"
printf 'host = vpn-test.internetbrands.com\nuser = test\n' > "$E2E/conf/test.conf"

# the helper is embedded in a quoted heredoc: extract it exactly as setup does
awk '/^cat > "\$TMP\/fvpn-root" <<.EOS./{f=1;next} f&&/^EOS$/{exit} f' "$SRC" > "$E2E/root.raw"
FVPN_GW_PREFIX=vpn- FVPN_GW_DOMAIN=internetbrands.com \
FVPN_SPLIT_ROUTES='10.10.10.0/24 10.20.72.0/24' \
FVPN_SPLIT_DOMAINS='internetbrands.com webmdhealth.net webmd.com webmdhelios.com' \
FVPN_SPLIT_DNS='10.10.10.20 10.10.10.21' \
FVPN_SPLIT_HOSTS='platform-mcp.webmdhelios.com' \
  /usr/bin/perl -pe 's/__PREFIX__/$ENV{FVPN_GW_PREFIX}/g; s/__DOMAIN__/$ENV{FVPN_GW_DOMAIN}/g;
                     s/__SPLIT_ROUTES__/$ENV{FVPN_SPLIT_ROUTES}/g; s/__SPLIT_DOMAINS__/$ENV{FVPN_SPLIT_DOMAINS}/g;
                     s/__SPLIT_DNS__/$ENV{FVPN_SPLIT_DNS}/g; s/__SPLIT_HOSTS__/$ENV{FVPN_SPLIT_HOSTS}/g' \
  "$E2E/root.raw" > "$E2E/root"
# repoint it at the sandbox: no root-owned paths, no real ppp0, no real intent file
sed -i '' \
  -e "s#^CONFDIR=/usr/local/etc/openfortivpn#CONFDIR=$E2E/conf#" \
  -e "s#^OFP=/usr/local/libexec/fvpn/openfortivpn#OFP=$E2E/openfortivpn#" \
  -e "s#^PINENTRY=/usr/local/libexec/fvpn-pinentry#PINENTRY=$E2E/pinentry#" \
  -e "s#^OFP_DIR=/usr/local/libexec/fvpn#OFP_DIR=$E2E#" \
  -e "s#^INTENT=/var/log/fvpn-intent#INTENT=$E2E/intent#" \
  -e "s#^RESOLVER_DIR=/etc/resolver#RESOLVER_DIR=$E2E/resolver#" \
  -e "s#^SPLIT_STATE=/var/log/fvpn-split.*#SPLIT_STATE=$E2E/split#" \
  -e "s#^ROUTE=/sbin/route#ROUTE=$E2E/route#" \
  -e "s#^DIG=/usr/bin/dig#DIG=$E2E/dig#" \
  -e "s#/var/log/fvpn-#$E2E/fvpn-#g" \
  -e "s#/usr/bin/dscacheutil#$E2E/dscacheutil#g" \
  -e "s#/usr/bin/killall#$E2E/killall#g" \
  -e "s#/usr/bin/nc#$E2E/nc#g" \
  -e "s#verify_root_files || exit 1#true#" \
  -e "s#/sbin/ifconfig#$E2E/ifconfig#g" "$E2E/root"
chmod +x "$E2E/root"
bash -n "$E2E/root" || { echo "extracted helper has a syntax error"; exit 1; }
if /usr/bin/grep -q '__\(PREFIX\|DOMAIN\|SPLIT_[A-Z]*\)__' "$E2E/root"; then
  echo "extracted helper still has unreplaced placeholders"; exit 1
fi

start_fake() { env "$@" "$E2E/openfortivpn" -c "$E2E/conf/test.conf" --pinentry=x >/dev/null 2>&1 & echo $!; }
reset() {
  scrub
  rm -f "$E2E/ppp0_up" "$E2E/gw_closed" "$E2E/no_dns" "$E2E/route_fail"
  rm -rf "$E2E/routes" "$E2E/resolver" "$E2E/split" "$E2E/dig_args"
  echo "down - $(/bin/date +%s)" > "$E2E/intent"
}

echo "== up: a tunnel that is already tearing down is waited for, not reported as success =="
reset
pid=$(start_fake SLOW_EXIT=30 FAKE_LIFETIME=6); sleep 0.5
t0=$(/bin/date +%s)
out=$(CREATE_PPP0=1 "$E2E/root" up test 15 2>&1); rc=$?
el=$(( $(/bin/date +%s) - t0 ))
echo "   rc=$rc ${el}s: $(echo "$out" | tr '\n' '|')"
[ $rc = 0 ] && ok "exits 0 only after it really connected" || bad "rc=$rc when it did connect"
echo "$out" | grep -q 'still shutting down' && ok "announces the wait" || bad "no wait message"
echo "$out" | grep -q '^test: up' && ok "connects once the ghost is gone" || bad "never connected"
echo "$out" | grep -q 'already running' && bad "still prints the old 'already running' + exit 0" || ok "no silent no-op"
[ "$el" -ge 4 ] && ok "actually waited for the ghost (${el}s)" || bad "did not wait (${el}s)"

echo "== up: a live tunnel is reported as connected, without spawning a second one =="
before=$(pgrep -f "$E2E/openfortivpn" | wc -l | tr -d ' ')
out=$(CREATE_PPP0=1 "$E2E/root" up test 15 2>&1); rc=$?
after=$(pgrep -f "$E2E/openfortivpn" | wc -l | tr -d ' ')
[ $rc = 0 ] && echo "$out" | grep -q 'already connected' && ok "'already connected', rc=0" || bad "misbehaved on a live tunnel"
[ "$before" = "$after" ] && ok "no extra openfortivpn" || bad "started a second tunnel"

echo "== up: refuses to fight another up that is still awaiting approval =="
reset
pid=$(start_fake SLOW_EXIT=30); sleep 0.5
now=$(/bin/date +%s); printf 'up test %s %s\n' "$now" "$(( now + 45 ))" > "$E2E/intent"
out=$("$E2E/root" up test 15 2>&1); rc=$?
[ $rc = 1 ] && echo "$out" | grep -q 'still in progress' && ok "exit 1 with a clear message" || bad "did not refuse cleanly (rc=$rc)"
alive "$pid" && ok "the tunnel still authenticating was left alone" || bad "killed a tunnel awaiting approval"

echo "== up: a ppp0 that is not ours is still refused =="
reset; : > "$E2E/ppp0_up"
out=$("$E2E/root" up test 15 2>&1); rc=$?
[ $rc = 1 ] && echo "$out" | grep -q 'ERROR: ppp0 already exists' && ok "says ppp0 belongs to someone else" || bad "claimed 'already connected' on a foreign ppp0"

echo "== up: a gateway the network cannot reach is diagnosed, not waited on =="
reset; : > "$E2E/gw_closed"
t0=$(/bin/date +%s)
out=$("$E2E/root" up test 15 2>&1); rc=$?
el=$(( $(/bin/date +%s) - t0 ))
echo "   rc=$rc ${el}s: $(echo "$out" | tr '\n' '|')"
[ $rc = 1 ] && ok "exit 1" || bad "rc=$rc on an unreachable gateway"
echo "$out" | grep -q 'no TCP connection to vpn-test' && ok "names the gateway it cannot reach" || bad "no reachability diagnosis"
echo "$out" | grep -q 'did not push anything' && ok "says the push was never requested" || bad "still blames the push approval"
echo "$out" | grep -q 'waiting up to' && bad "still prints the approve-the-push wait" || ok "no pointless approve wait"
pgrep -f "$E2E/openfortivpn" >/dev/null && bad "spawned openfortivpn anyway" || ok "openfortivpn never started"
grep -qx 'down - .*' "$E2E/intent" && ok "intent left as 'down' (watcher stays quiet)" || bad "wrote an up intent"
[ "$el" -lt 15 ] && ok "fails fast (${el}s)" || bad "took ${el}s"

echo "== up: a gateway host that does not resolve is diagnosed too =="
reset; : > "$E2E/no_dns"
out=$("$E2E/root" up test 15 2>&1); rc=$?
[ $rc = 1 ] && echo "$out" | grep -q 'cannot resolve vpn-test' && ok "DNS failure reported" || bad "DNS failure not reported (rc=$rc)"
echo "$out" | grep -q 'waiting up to' && bad "still waited for a push" || ok "no wait on a dead resolver"

echo "== down: waits out a real teardown, and keeps it graceful =="
reset
pid=$(start_fake SLOW_EXIT=14); : > "$E2E/ppp0_up"; sleep 0.5
t0=$(/bin/date +%s)
out=$("$E2E/root" down test 2>&1); rc=$?
el=$(( $(/bin/date +%s) - t0 ))
echo "   rc=$rc ${el}s: $(echo "$out" | tr '\n' '|')"
! alive "$pid" && ok "waited for the real exit (${el}s) before saying 'down'" || bad "said 'down' while the tunnel was alive"
echo "$out" | grep -q 'sending SIGKILL' && bad "escalated a 14s teardown to SIGKILL" || ok "stayed graceful"
[ $rc = 0 ] && echo "$out" | grep -q 'test: down' && ok "rc=0 with 'test: down'" || bad "rc=$rc on a clean teardown"

if [ "${SKIP_SLOW:-0}" = 1 ]; then
  echo "== skipped: the two 60s teardown cases (SKIP_SLOW=1) =="
else
  echo "== up: gives up, and says so, when the ghost ignores SIGTERM =="
  reset
  pid=$(start_fake SLOW_EXIT=0); sleep 0.5
  out=$("$E2E/root" up test 15 2>&1); rc=$?
  [ $rc = 1 ] && echo "$out" | grep -q 'still there after 60s' && ok "fails with an actionable message" || bad "did not fail as intended (rc=$rc)"
  alive "$pid" && ok "no SIGKILL from up (route restore must not be cut short)" || bad "up killed a stubborn ghost"

  echo "== down: escalates to SIGKILL and stops pretending =="
  reset
  pid=$(start_fake SLOW_EXIT=0); : > "$E2E/ppp0_up"; sleep 0.5
  out=$("$E2E/root" down test 2>&1); rc=$?
  echo "$out" | grep -q 'sending SIGKILL' && ok "escalation announced" || bad "no escalation"
  ! alive "$pid" && ok "the stubborn tunnel was killed" || bad "survived SIGKILL"
  [ $rc = 1 ] && echo "$out" | grep -q 'WARNING: ppp0 still exists' && ok "warns instead of claiming success" || bad "pretended the teardown worked"
fi

echo "== down: idle host =="
reset
out=$("$E2E/root" down test 2>&1); rc=$?
[ $rc = 0 ] && echo "$out" | grep -q 'not running' && ok "'not running', rc=0" || bad "misbehaved on an idle host"

echo "== up: split tunnel installs routes, /32 host routes and per-domain resolvers =="
reset
out=$(CREATE_PPP0=1 "$E2E/root" up test 15 2>&1); rc=$?
echo "   rc=$rc: $(echo "$out" | tr '\n' '|')"
[ $rc = 0 ] && echo "$out" | grep -q '^test: up' && ok "up reports success" || bad "up failed (rc=$rc)"
grep -qx 'net 10.10.10.0/24 ppp0' "$E2E/routes" 2>/dev/null \
  && grep -qx 'net 10.20.72.0/24 ppp0' "$E2E/routes" \
  && ok "both SPLIT_ROUTES routed via ppp0" || bad "split net routes missing: $(tr '\n' '|' < "$E2E/routes" 2>/dev/null)"
grep -qx 'host 104.18.41.175 ppp0' "$E2E/routes" \
  && grep -qx 'host 172.64.146.81 ppp0' "$E2E/routes" \
  && ok "each address of the SPLIT_HOSTS name got a /32 via ppp0" || bad "host route missing"
for d in internetbrands.com webmdhealth.net webmd.com webmdhelios.com; do
  if [ -f "$E2E/resolver/$d" ] \
     && grep -qx 'nameserver 10.10.10.20' "$E2E/resolver/$d" \
     && grep -qx 'nameserver 10.10.10.21' "$E2E/resolver/$d"; then
    ok "resolver file for $d"
  else
    bad "resolver file for $d missing or wrong"
  fi
done
[ "$(/usr/bin/stat -f %Lp "$E2E/resolver/webmd.com" 2>/dev/null)" = 644 ] \
  && ok "resolver files are 644 (mDNSResponder can read them)" \
  || bad "resolver file mode $(/usr/bin/stat -f %Lp "$E2E/resolver/webmd.com" 2>/dev/null)"
grep -q '@10.10.10.20' "$E2E/dig_args" 2>/dev/null \
  && ok "SPLIT_HOSTS resolved through the first corp resolver" \
  || bad "dig did not use the corp resolver: $(cat "$E2E/dig_args" 2>/dev/null)"
grep -qx '104.18.41.175' "$E2E/split" 2>/dev/null \
  && ok "host routes recorded for cleanup" || bad "split state file missing the host addresses"
echo "$out" | grep -q 'routes -> ppp0: 10.10.10.0/24 10.20.72.0/24' \
  && ok "status lists the split routes" || bad "status line wrong: $(echo "$out" | tr '\n' '|')"
echo "$out" | grep -q 'default -> ppp0' && bad "claims the default route is via ppp0" || ok "default route left on the uplink"

echo "== up: stale split state from a crashed session is replaced, not trusted =="
reset
mkdir -p "$E2E/resolver"; echo 'nameserver 9.9.9.9' > "$E2E/resolver/webmd.com"
printf 'net 10.10.10.0/24 ppp0\nhost 1.2.3.4 ppp0\n' > "$E2E/routes"
printf '1.2.3.4\n' > "$E2E/split"
out=$(CREATE_PPP0=1 "$E2E/root" up test 15 2>&1); rc=$?
grep -q '9.9.9.9' "$E2E/resolver/webmd.com" && bad "stale resolver content survived" || ok "stale resolver file overwritten"
grep -qx 'host 1.2.3.4 ppp0' "$E2E/routes" && bad "stale host route survived" || ok "stale host route removed"
grep -qx 'host 104.18.41.175 ppp0' "$E2E/routes" && ok "fresh host route installed" || bad "no fresh host route"

echo "== down: removes the split routes, host routes, resolver files and state =="
out=$("$E2E/root" down test 2>&1); rc=$?
[ $rc = 0 ] && ok "down exits 0" || bad "down rc=$rc"
[ -d "$E2E/resolver" ] && [ -n "$(/bin/ls -A "$E2E/resolver" 2>/dev/null)" ] \
  && bad "resolver files left behind: $(/bin/ls "$E2E/resolver" | tr '\n' ' ')" \
  || ok "resolver files removed"
grep -q ' ppp0$' "$E2E/routes" 2>/dev/null \
  && bad "ppp0 routes left behind: $(tr '\n' '|' < "$E2E/routes")" \
  || ok "split routes removed from the table"
[ -e "$E2E/split" ] && bad "split state file left behind" || ok "split state file removed"

echo "== up: a split route that cannot be installed tears the tunnel down =="
reset; : > "$E2E/route_fail"
out=$(CREATE_PPP0=1 "$E2E/root" up test 15 2>&1); rc=$?
echo "   rc=$rc: $(echo "$out" | tr '\n' '|')"
[ $rc = 1 ] && echo "$out" | grep -q 'split routes/DNS could not be installed' \
  && ok "fails with a clear message" || bad "rc=$rc without the split error"
[ -e "$E2E/resolver/internetbrands.com" ] && bad "resolver files written despite failed routes" \
  || ok "no resolver files on failure"
pgrep -f "$E2E/openfortivpn" >/dev/null && bad "left the tunnel process running" || ok "tunnel torn down"

echo "== manual: applies the split state once ppp0 is up, cleans up when openfortivpn exits =="
reset
out=$(CREATE_PPP0=1 FAKE_LIFETIME=3 "$E2E/root" manual test 2>&1); rc=$?
echo "   rc=$rc: $(echo "$out" | tr '\n' '|')"
echo "$out" | grep -q '^test: up' && ok "announced the tunnel as up" || bad "manual never reported up"
grep -qx 'net 10.10.10.0/24 ppp0' "$E2E/routes" 2>/dev/null && bad "routes left after openfortivpn exited" || ok "routes cleaned up after exit"
[ -e "$E2E/resolver/internetbrands.com" ] && bad "resolver files left after openfortivpn exited" || ok "resolver files cleaned up after exit"
grep -q ' ok$' "$E2E/intent" && ok "intent marked ok for the watcher" || bad "intent not marked ok"

echo
if [ $fail = 0 ]; then echo "passed: all helper checks"; else echo "failed: see FAIL lines above"; fi
exit $fail
