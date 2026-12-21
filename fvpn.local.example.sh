# Copy to fvpn.local.sh (same directory) and fill in. The real file is gitignored.
#
# Tenancy / identity -----------------------------------------------------------
# Account used to log in to the SSL VPN (as shown in FortiClient).
VPN_USER='CORP\your.username'

# Corporate DNS domain the gateways live under, and their hostname prefix:
# <prefix><gateway>.<domain>  ->  vpn-asia1.example.com
GATEWAY_DOMAIN='example.com'
GATEWAY_PREFIX='vpn-'

# Optional: fixed gateway list. Leave empty to discover the profiles from
# FortiClient's vpn.plist on every setup run.
FVPN_GATEWAYS=''

# Optional overrides -----------------------------------------------------------
# Address(es) pinged by the watcher to tell "connected" from "connected but dead".
# Space-separated: the tunnel counts as healthy when *any* of them answers.
# Leave empty to skip the check.
DNS_PROBE=''

# Login keychain item holding the VPN password.
KEYCHAIN_ITEM='fvpn-vpn-password'

# Split tunnel (always on) ------------------------------------------------------
# Only these networks are routed through the VPN; the default route and every
# other destination keep using the physical uplink. Space-separated CIDRs.
# 10/8 + 172.16/12 cover every internal subnet (servers, DNS, VPN pool); make sure
# no network you use (home Wi-Fi, hotspot) sits in those ranges.
SPLIT_ROUTES='10.0.0.0/8 172.16.0.0/12'

# Domains resolved by the corporate DNS servers (per-domain /etc/resolver files,
# not a system-wide resolver). Subdomains are covered: webmd.com also matches
# portal.webmd.com.
SPLIT_DOMAINS='internetbrands.com webmdhealth.net webmd.com webmdhelios.com'

# Corporate DNS servers written into those resolver files. They are only
# reachable through the tunnel, so a SPLIT_ROUTES entry must cover them.
SPLIT_DNS='10.10.10.20 10.10.10.21'

# Hosts whose name resolves through the corporate DNS but whose address is public
# (so not covered by SPLIT_ROUTES): resolved after the tunnel is up and reached via
# a /32 route through the VPN.
SPLIT_HOSTS='platform-mcp.webmdhelios.com'

# Watcher tuning (fvpn-watch.sh) -----------------------------------------------
# Fallback window used when the intent file has no deadline field (older helper):
# seconds after `fvpn up` during which a down tunnel counts as "still authenticating".
UP_GRACE=180

# 1 = also banner an `fvpn up` that never produced a tunnel. Default 0: silent,
# because `fvpn up` already printed the error and nothing was lost.
UP_FAIL_NOTIFY=0

# How many consecutive 60s checks with no reply from any DNS_PROBE address before
# the tunnel is declared dead: banner, then `fvpn down` to release the default route.
DNS_FAIL_MAX=3

# 1 = tear the dead tunnel down automatically; 0 = banner only, leave it up.
DNS_AUTODOWN=1
