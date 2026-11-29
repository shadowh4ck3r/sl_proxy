#!/usr/bin/env bash
# Points macOS at the SL_Proxy loopback listener (HTTP, HTTPS and SOCKS5 share one port).
#   scripts/mac-system-proxy.sh on [port]    default port 20080 (see Settings in the app)
#   scripts/mac-system-proxy.sh off
#   scripts/mac-system-proxy.sh status
# Turn it OFF before quitting SL_Proxy, or this Mac keeps pointing at a closed port.
set -euo pipefail

HOST="127.0.0.1"
cmd="${1:-status}"
port="${2:-20080}"

services() {
  # First line of the listing is a legend; a leading * marks a disabled service.
  networksetup -listallnetworkservices | tail -n +2 | grep -v '^\*'
}

case "$cmd" in
  on)
    services | while IFS= read -r s; do
      networksetup -setwebproxy "$s" "$HOST" "$port"
      networksetup -setsecurewebproxy "$s" "$HOST" "$port"
      networksetup -setsocksfirewallproxy "$s" "$HOST" "$port"
      echo "proxy on  -> $s ($HOST:$port)"
    done ;;
  off)
    services | while IFS= read -r s; do
      networksetup -setwebproxystate "$s" off
      networksetup -setsecurewebproxystate "$s" off
      networksetup -setsocksfirewallproxystate "$s" off
      echo "proxy off -> $s"
    done ;;
  status)
    services | while IFS= read -r s; do
      echo "== $s"
      networksetup -getwebproxy "$s" | sed 's/^/   web:    /'
      networksetup -getsocksfirewallproxy "$s" | sed 's/^/   socks:  /'
    done ;;
  *) echo "usage: $0 on [port] | off | status" >&2; exit 2 ;;
esac
