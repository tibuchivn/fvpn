# fvpn — FortiGate SSL VPN from the macOS command line

FortiClient on macOS ships **no** CLI to connect a tunnel (`epctrl` only does EMS
registration, `fcconfig` only imports/exports profiles). This directory makes the same
SSL VPN usable from a shell — and therefore from scripts, Hammerspoon, or an assistant —
with `openfortivpn` underneath.

What you get:

| command | what it does |
| --- | --- |
| `fvpn up <gateway> [seconds]` | connect (waits for the FortiToken approval, default 30s) |
| `fvpn down [gateway]` | disconnect (gateway is optional — there is only one tunnel) |
| `fvpn manual <gateway>` | interactive fallback: type password + OTP in a terminal |
| `fvpn status` | `connected ip=…` / `routes -> ppp0: …` / `default -> en0` / `split dns: 4/4 …`, or `disconnected` |
| `fvpn list` | gateways installed here, marking the connected one |
| `fvpn logs <gateway> [lines]` | tail `/var/log/fvpn-<gateway>.log` |

Security properties, threat model and accepted risks: see [SECURITY.md](SECURITY.md).

Two optional extras:

* `fvpn-watch.sh` + `ai.fvpn.watch.plist` — a launchd agent that posts a macOS
  notification when the tunnel drops or never comes up.
* the VPN line in the Hammerspoon `opt+T` alert (see `../.hammerspoon/private/config.lua`).

## Requirements

* macOS 13+ (Apple Silicon or Intel), Homebrew.
* `brew install openfortivpn`.
* The password for the VPN account, and FortiToken Mobile (push approval) or an OTP.
* Optional: FortiClient installed with your VPN profiles, which the setup script reads to
  discover the gateways.

## Install

```bash
brew install openfortivpn

git clone git@github.com:tibuchivn/fvpn.git ~/tung/fvpn
cd ~/tung/fvpn
cp fvpn.local.example.sh fvpn.local.sh      # then edit: VPN_USER, GATEWAY_DOMAIN, ...
$EDITOR fvpn.local.sh                       # gitignored, never committed

bash fvpn-setup.sh
```

`fvpn-setup.sh` asks for your macOS password once, then:

1. stores the VPN password in the **login keychain** (item named by `KEYCHAIN_ITEM`);
2. discovers the gateways from FortiClient's `vpn.plist` (SSL profiles whose server is
   `<GATEWAY_PREFIX><name>.<GATEWAY_DOMAIN>`), or uses `FVPN_GATEWAYS` from
   `fvpn.local.sh`;
3. verifies each gateway certificate (platform trust + exact hostname) and pins its
   SHA-256;
4. installs a **root-owned copy** of `openfortivpn` plus its dylibs under
   `/usr/local/libexec/fvpn/`, and the pinentry stub `/usr/local/libexec/fvpn-pinentry`;
5. writes `/usr/local/etc/openfortivpn/<gateway>.conf` (mode 600, **no password**);
6. installs `/usr/local/sbin/fvpn-root` (the root helper) and `/usr/local/bin/fvpn`
   (the user wrapper), plus one `NOPASSWD` sudoers rule for that helper;
7. self-tests: the pinned binary runs as root and the stub answers the pinentry
   dialogue from the keychain.

Re-run it any time: it keeps the existing keychain item (use `--reset-cred` to replace
the stored password) and refreshes configs, pins and the pinned binary.

### Optional: drop notifications

```bash
mkdir -p ~/bin
ln -sf ~/tung/fvpn/fvpn-watch.sh ~/bin/fvpn-watch.sh
cp ai.fvpn.watch.plist ~/Library/LaunchAgents/
# adjust the ProgramArguments path inside the plist if your home differs
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/ai.fvpn.watch.plist
launchctl print gui/$(id -u)/ai.fvpn.watch | grep -E 'state|runs|run interval'
```

Notifications appear as **Script Editor**; allow them in System Settings → Notifications.
One banner per request, and only when a tunnel that had already come up disappears:
- silent while the FortiToken push is still ringing — the request carries a deadline
  (`up <gw> <epoch> <deadline>`, typically the `fvpn up` timeout plus 15s);
- silent for an `fvpn up` that never got a tunnel: `fvpn up` already printed the error and
  nothing was lost. Set `UP_FAIL_NOTIFY=1` in `fvpn.local.sh` to banner that case too;
- silent after `fvpn down`, and on a fresh login with no VPN requested.

Nothing has to be acknowledged: once a request is over the watcher goes quiet by itself, so
you never need to run `fvpn down` just to stop a notification.

A tunnel that is up but passes no traffic is handled separately: when `ppp0` exists and no
`DNS_PROBE` address answers for `DNS_FAIL_MAX` consecutive checks (default 3, i.e. about
three minutes), the watcher posts **VPN dead** and then runs `fvpn down` itself, so the dead
tunnel's split routes and `/etc/resolver` files are removed. `DNS_PROBE`
may list several addresses — the tunnel is only considered dead when none of them answer, so
one filtered host cannot kill a working tunnel. Set `DNS_AUTODOWN=0` in `fvpn.local.sh` to
keep the banner but leave the tunnel alone.

## Split tunnel

Only the corporate networks go through the VPN; everything else (default route, public
DNS, your normal internet) stays on the physical uplink. The values live in
`fvpn.local.sh` and are baked into the root helper at install time:

| variable | meaning |
| --- | --- |
| `SPLIT_ROUTES` | CIDRs routed via `ppp0` (e.g. `10.0.0.0/8 172.16.0.0/12` for the whole internal 10/8 + 172.16/12 space) |
| `SPLIT_DOMAINS` | domains resolved by the corporate DNS via `/etc/resolver/<domain>`; subdomains are covered (`webmd.com` also matches `portal.webmd.com`) |
| `SPLIT_DNS` | corporate DNS servers written into those resolver files |
| `SPLIT_HOSTS` | names that resolve through the corporate DNS to public addresses: resolved after the tunnel is up and reached through a `/32` route via `ppp0` |

How it is wired: the generated configs set `set-routes = 0`, `set-dns = 0` and
`pppd-use-peerdns = 0` so `openfortivpn` only brings `ppp0` up (1.24 has no `add-route`
option and the gateway pushes no split routes). `fvpn-root` owns the rest:

* `up` adds `SPLIT_ROUTES` via `route add -net <cidr> -interface ppp0`, writes the resolver
  files (mode 644, atomically), resolves each `SPLIT_HOSTS` name with `dig @<first
  SPLIT_DNS>` and adds a `-host` route per address (recorded in `/var/log/fvpn-split`),
  then flushes the DNS cache. Stale state from a crashed session is cleared first.
* `down` (and a failed `up`) deletes those routes, the recorded host routes and the
  resolver files, and flushes the cache again.
* `manual` installs/removes the same state from a background subshell around the
  interactive `openfortivpn`, because the password/OTP prompts need the terminal.
* The default route is never touched, so "default -> ppp0" is no longer expected — that is
  why `status` shows `routes -> ppp0: …` and `default -> en0`.

Check it after `fvpn up <gateway>`:

```bash
fvpn status                            # routes -> ppp0: 10.0.0.0/8 172.16.0.0/12
netstat -rn -f inet | grep ppp0        # only the split routes
scutil --dns | grep -A3 webmd.com      # per-domain resolver 10.10.10.20/21
curl -s https://ifconfig.me            # the uplink's public IP, not the gateway's
```

## Usage

```bash
fvpn list                  # asia1  <- connected / east2 / eu1 / west1
fvpn up asia1              # approve the FortiToken push when it arrives
fvpn up asia1 90           # allow 90s for the approval (15..900)
fvpn status
fvpn down                  # no gateway name needed
fvpn manual asia1          # push never shows up: type password then OTP
fvpn logs asia1 40
```

## How it works, and why it is built this way

* **Password never on disk.** It lives in the login keychain; `openfortivpn` asks for it
  through `--pinentry=/usr/local/libexec/fvpn-pinentry`, an Assuan stub that answers the
  `<user>_<realm>_<host>_password` request from the keychain and refuses anything else (a
  token request must never be answered with the account password).
* **Root runs only root-owned code.** `/opt/homebrew` is owned by the admin user, so
  running the Homebrew binary as root through a `NOPASSWD` rule would be a privilege
  escalation. The setup copies `openfortivpn` + `libssl`/`libcrypto` into
  `/usr/local/libexec/fvpn`, rewrites the load commands to `@executable_path`/`@loader_path`,
  re-signs ad-hoc, and the helper refuses to run anything that is not root-owned or is
  group/world writable — including the parent directories and the config.
* **Config is checked, not trusted.** The helper also refuses a config whose `host` is not
  `<GATEWAY_PREFIX><name>.<GATEWAY_DOMAIN>`, because a tampered `host` would send the
  keychain password to another server.
* **Certificates are verified, then pinned.** The setup proves platform trust (chain +
  hostname) and re-checks the exact certificate it is about to pin with
  `security verify-cert`, then stores the SHA-256 as `trusted-cert`.
* **No persistent reconnect.** `--persistent` re-runs the login every few seconds whatever
  the reason, so a changed password would hammer the gateway into an account lockout. One
  attempt per `fvpn up`.

## Troubleshooting

| symptom | cause / fix |
| --- | --- |
| `ERROR: Could not authenticate` | password changed (`bash fvpn-setup.sh --reset-cred`), or the gateway wants a token you did not approve |
| `ERROR: no TCP connection to <host> (<ip>:443)` | this uplink cannot reach the gateway — mobile hotspots and guest Wi-Fi often drop VPN gateways. The login was never sent, so **no push exists to approve**: switch uplink and retry. `up` used to wait out the full budget and then blame the push for this |
| `ERROR: cannot resolve <host>` | DNS or the uplink is broken; the login was never sent either |
| tunnel does not come up, no push | the gateway answered but the login did not finish: push not approved within the wait budget, or the gateway fell back to OTP → `fvpn manual <gateway>`. When openfortivpn logged nothing at all, `up` now says so instead of printing an old session's log |
| `refuse: … not root-owned` / `group/world writable` | something replaced the pinned binary or the config — re-run `fvpn-setup.sh` |
| `missing config … (re-run setup)` | gateway not installed: add the profile in FortiClient and re-run the setup |
| tunnel stops working on a fixed date each year | the gateway certificate was renewed and the pinned digest no longer matches — re-run the setup |
| `ERROR: ppp0 already exists` | FortiClient (or another tunnel) is up: `fvpn down` first |
| `previous tunnel … is still shutting down` | an earlier `fvpn up` exited and openfortivpn is still tearing down (it can take ~1 minute); `up` waits instead of connecting over it |
| `ERROR: pid … is still there after 60s` | that teardown never finished: `fvpn down` (it escalates to SIGKILL), then `fvpn up` again |
| `fvpn up` is silent or seems to do nothing | it never is: `up` probes TCP to the gateway first and exits non-zero with the reason when this network cannot reach it; otherwise check `fvpn status` and `fvpn logs <gateway> 40` |
| an internal host (e.g. RDP to a `10.x` server) times out while its name resolves | its subnet is not in `SPLIT_ROUTES`: `route -n get <ip>` shows `en0` instead of `ppp0`. Add the CIDR to `SPLIT_ROUTES` in `fvpn.local.sh` and re-run `fvpn-setup.sh` |
| internal hostnames do not resolve, public sites are fine | resolver files missing: `fvpn status` shows `split dns: 0/4 …`; check `/etc/resolver/<domain>` exists and `scutil --dns` lists it. `fvpn down` then `fvpn up <gateway>` rewrites them |
| internal hostnames hang while disconnected | stale `/etc/resolver` files from a killed session: `fvpn down` (even when idle) removes them; `fvpn status` prints a note when it sees them |
| a public website is slow or unreachable after `up` | this build never changes the default route or the system DNS; check another client (FortiClient, a second VPN) that may own the default route: `netstat -rn -f inet \| awk '$1=="default"'` |
| `ERROR: ppp0 came up but the split routes/DNS could not be installed` | `route` or `/etc/resolver` write failed — the helper already tore the tunnel down; check `fvpn logs <gateway> 40` and that `/etc` is writable by root |
| notifications never appear | allow notifications for *Script Editor*, and check `~/Library/Logs/fvpn-watch.log` |

Logs: `/var/log/fvpn-<gateway>.log` (openfortivpn), `/var/log/fvpn-pinentry.log`
(which credential prompt arrived), `~/Library/Logs/fvpn-watch.log` (watcher).

## Maintenance

### Add a gateway

1. Add the SSL VPN profile in FortiClient, with the server set to
   `<GATEWAY_PREFIX><name>.<GATEWAY_DOMAIN>` (e.g. `vpn-asia2.example.com`).
2. Re-run `bash fvpn-setup.sh` (your macOS password, no VPN password — the
   keychain item already exists and is kept). Setup discovers the profiles from
   FortiClient's own `vpn.plist`, verifies the new gateway's certificate and
   writes `/usr/local/etc/openfortivpn/<name>.conf`.
3. Check `fvpn list`, then `fvpn up <name>`.

Only SSL VPN profiles (`VpnType 0`) whose server matches that pattern are picked
up — IPsec profiles and any other hostname are skipped silently. `FVPN_GATEWAYS`
in `fvpn.local.sh` is only used when discovery finds nothing at all, so it is not
the way to add one extra gateway.

### Remove a gateway

Setup only writes configs, it never prunes them, so delete the file yourself —
otherwise `fvpn list` keeps offering a gateway that no longer exists:

```bash
fvpn down
sudo rm /usr/local/etc/openfortivpn/<name>.conf
```

### Change the VPN password

The password lives only in the login keychain item `fvpn-vpn-password` (no config
file contains it), so this is one command and no reinstall:

```bash
bash fvpn-setup.sh --reset-cred
```

It asks for your macOS password, then for the new VPN password twice (not
echoed), and rewrites just that item. Configs, the pinned binary and the sudoers
rule are left alone; a tunnel that is already up keeps working until it drops,
the new password is used the next time you run `fvpn up`. If you skip this,
`fvpn up` fails with *Could not authenticate to gateway* — `fvpn logs <name> 40`
shows the reason, and with the default watcher settings you get no banner for it.

### The gateway certificate was renewed

Each config pins the gateway's SHA-256 fingerprint, so after a renewal the tunnel
refuses to come up. Re-run `bash fvpn-setup.sh`: it re-verifies every gateway
(platform trust + exact hostname) and re-pins. Setup warns when a certificate
expires within 21 days, which is the moment to plan that run.

## Uninstall

```bash
launchctl bootout gui/$(id -u)/ai.fvpn.watch 2>/dev/null
rm -f ~/Library/LaunchAgents/ai.fvpn.watch.plist
sudo rm -f /etc/sudoers.d/fvpn /usr/local/bin/fvpn /usr/local/sbin/fvpn-root \
           /usr/local/libexec/fvpn-pinentry /var/log/fvpn-intent /var/log/fvpn-split
sudo rm -rf /usr/local/libexec/fvpn /usr/local/etc/openfortivpn
sudo rm -f /etc/resolver/internetbrands.com /etc/resolver/webmdhealth.net \
           /etc/resolver/webmd.com /etc/resolver/webmdhelios.com   # your SPLIT_DOMAINS
security delete-generic-password -s "${KEYCHAIN_ITEM:-fvpn-vpn-password}"
```

## License

MIT — see [LICENSE](LICENSE).
