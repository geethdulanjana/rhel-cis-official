#!/bin/bash
# scripts/satellite-preflight.sh - can THIS machine use Satellite? Read-only: it
# changes nothing and registers nothing.
#
# Run it on the builder CVM first, then on a temporary CVM in the same subnet
# and security group Packer uses (that is where registration really happens):
#
#     SAT_URL=satellite.example.internal bash satellite-preflight.sh
#
# Optional: SAT_ORG and SAT_ACTIVATION_KEY are only checked for being set.
# Exit code 0 = every check passed, 1 = at least one failed.
set -u

HOST="${SAT_URL:-${1:-}}"
HOST="${HOST#https://}"
HOST="${HOST#http://}"
HOST="${HOST%%/*}"
if [ -z "$HOST" ]; then
  echo "usage: SAT_URL=<satellite-or-capsule-host> $0   (or: $0 <host>)"
  exit 2
fi
NAME="${HOST%%:*}"
PORT="443"
case "$HOST" in *:*) PORT="${HOST##*:}" ;; esac

fails=0
pass() { printf '  PASS  %s\n' "$*"; }
bad()  { printf '  FAIL  %s\n' "$*"; fails=$((fails + 1)); }

echo "Satellite preflight for $NAME:$PORT"

# 1) DNS, and whether the answer is a private address (CCN) or public.
ips="$(getent ahostsv4 "$NAME" 2>/dev/null | awk '{print $1}' | sort -u | tr '\n' ' ')"
if [ -z "$ips" ]; then
  bad "DNS: $NAME does not resolve (private DNS zone, or no CCN route to the resolver?)"
else
  pass "DNS: $NAME -> $ips"
  for ip in $ips; do
    if echo "$ip" | awk -F. '{exit !($1==10 || ($1==172 && $2>=16 && $2<=31) || ($1==192 && $2==168) || ($1==100 && $2>=64 && $2<=127))}'; then
      pass "address $ip is private (stays on CCN)"
    else
      bad "address $ip is PUBLIC: registration would cross the internet"
    fi
  done
fi

# 2) TCP.
if (exec 3<>"/dev/tcp/$NAME/$PORT") 2>/dev/null; then
  pass "TCP: $NAME:$PORT accepts connections"
else
  bad "TCP: cannot connect to $NAME:$PORT (security group, network ACL or CCN route)"
fi

# 3) HTTPS endpoints Satellite publishes without authentication.
if command -v curl >/dev/null 2>&1; then
  code="$(curl -sS -k -m 20 -o /dev/null -w '%{http_code}' "https://$HOST/rhsm/status" 2>/dev/null)" || true
  case "$code" in
    200|401|403) pass "HTTPS: /rhsm/status answers (HTTP $code)" ;;
    *) bad "HTTPS: /rhsm/status returned '$code'" ;;
  esac
  code="$(curl -sS -k -m 20 -o /dev/null -w '%{http_code}' "https://$HOST/pub/katello-server-ca.crt" 2>/dev/null)" || true
  if [ "$code" = "200" ]; then pass "CA certificate is published at /pub/katello-server-ca.crt"; else bad "CA certificate: /pub/katello-server-ca.crt returned '$code'"; fi
  code="$(curl -sS -k -m 20 -o /dev/null -w '%{http_code}' -I "https://$HOST/pub/katello-ca-consumer-latest.noarch.rpm" 2>/dev/null)" || true
  if [ "$code" = "200" ]; then pass "bootstrap RPM is published (katello-ca-consumer-latest)"; else bad "bootstrap RPM: returned '$code' (registration script step 2 needs it)"; fi
else
  bad "curl is not installed here"
fi

# 4) Tools the register script needs.
for t in subscription-manager dnf rpm; do
  if command -v "$t" >/dev/null 2>&1; then pass "tool present: $t"; else bad "tool missing: $t"; fi
done

# 5) Credentials are configured (values are never printed).
[ -n "${SAT_ORG:-}" ] && pass "SAT_ORG is set" || echo "  note  SAT_ORG is not set (needed for the build)"
[ -n "${SAT_ACTIVATION_KEY:-}" ] && pass "SAT_ACTIVATION_KEY is set" || echo "  note  SAT_ACTIVATION_KEY is not set (needed for the build)"

echo
if [ "$fails" -eq 0 ]; then echo "RESULT: all checks passed"; exit 0; fi
echo "RESULT: $fails check(s) failed"
exit 1
