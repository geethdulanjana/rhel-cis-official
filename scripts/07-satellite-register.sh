#!/bin/bash
# scripts/07-satellite-register.sh - register the BUILD CVM with Red Hat Satellite.
#
# The Red Hat base image is not licensed, so dnf has no repositories and the CIS
# role cannot install what it needs (aide, systemd-journal-remote, ...). Packer
# runs this on the temporary build CVM BEFORE the CIS role: it registers with an
# activation key, which attaches the build content view, and dnf then installs
# from Satellite.
#
# No-op unless SAT_URL, SAT_ORG and SAT_ACTIVATION_KEY are all set, so builds on
# a licensed base image are unchanged.
#
# Inputs (environment, set by the Packer template):
#   SAT_URL               Satellite or Capsule host, e.g. satellite.example.internal
#   SAT_ORG               Satellite organization label
#   SAT_ACTIVATION_KEY    activation key (secret: never echoed here)
#   SAT_CLIENT_PACKAGES   optional, space separated, installed after registering
#                         (for example the OpenSCAP and remote-execution agents)
#   SAT_REQUIRED          1 (default) = fail the build if registration fails
#
# Satellite versions differ in how a host trusts the server. This uses the
# bootstrap RPM (katello-ca-consumer), which installs the CA and points
# subscription-manager at the server. Confirm it against the real Satellite.
set -u

log() { echo "[satellite] $*"; }

SAT_URL="${SAT_URL:-}"
SAT_ORG="${SAT_ORG:-}"
SAT_ACTIVATION_KEY="${SAT_ACTIVATION_KEY:-}"

if [ -z "$SAT_URL" ] || [ -z "$SAT_ORG" ] || [ -z "$SAT_ACTIVATION_KEY" ]; then
  log "not configured (SAT_URL, SAT_ORG or SAT_ACTIVATION_KEY is empty): skipping"
  exit 0
fi

# Accept https://host, host, or host:port.
HOST="${SAT_URL#https://}"
HOST="${HOST#http://}"
HOST="${HOST%%/*}"

fail() {
  log "ERROR: $*"
  if [ "${SAT_REQUIRED:-1}" = "1" ]; then
    exit 1
  fi
  log "SAT_REQUIRED is not 1: continuing WITHOUT Satellite"
  exit 0
}

command -v subscription-manager >/dev/null 2>&1 || fail "subscription-manager is not installed on the base image"
command -v curl >/dev/null 2>&1 || fail "curl is not installed on the base image"

# 1) Reachability, with a reason for each failure.
getent hosts "${HOST%%:*}" >/dev/null 2>&1 || fail "cannot resolve ${HOST%%:*} (DNS, or no route over CCN?)"
code="$(curl -sS -k -m 20 -o /dev/null -w '%{http_code}' "https://$HOST/rhsm/status" 2>/dev/null)" || true
case "$code" in
  200|401|403) log "Satellite answers on https://$HOST (HTTP $code)" ;;
  *) fail "https://$HOST/rhsm/status returned '$code' (security group, route or wrong host?)" ;;
esac

# 2) Trust the Satellite CA and point subscription-manager at it.
if ! rpm -qa 'katello-ca-consumer*' | grep -q .; then
  rpm_url="https://$HOST/pub/katello-ca-consumer-latest.noarch.rpm"
  log "installing the Satellite CA / consumer package from $rpm_url"
  curl -ksSf -m 60 -o /root/katello-ca-consumer.rpm "$rpm_url" || fail "could not download $rpm_url"
  rpm -Uvh --force /root/katello-ca-consumer.rpm || fail "could not install the Satellite consumer package"
  rm -f /root/katello-ca-consumer.rpm
fi

# 3) Register. --force replaces a stale identity if the base image carried one.
log "registering with organization '$SAT_ORG'"
subscription-manager register --org="$SAT_ORG" --activationkey="$SAT_ACTIVATION_KEY" --force \
  || fail "registration failed (organization, activation key, or its content view)"
echo registered > /root/.cis-satellite-registered
subscription-manager refresh >/dev/null 2>&1 || true

# 4) The activation key's content view must actually expose repositories.
dnf clean all >/dev/null 2>&1 || true
log "repositories now available to dnf:"
dnf -q repolist 2>&1 | sed 's/^/[satellite]   /'
repos="$(dnf -q repolist 2>/dev/null | tail -n +2 | grep -c .)" || repos=0
[ "$repos" -gt 0 ] || fail "registered, but the activation key's content view exposes no repositories"

# 5) Optional agents (OpenSCAP scan client, remote execution) baked into the image.
if [ -n "${SAT_CLIENT_PACKAGES:-}" ]; then
  log "installing client packages: $SAT_CLIENT_PACKAGES"
  # shellcheck disable=SC2086   # intentional word splitting of the package list
  dnf install -y $SAT_CLIENT_PACKAGES || fail "could not install: $SAT_CLIENT_PACKAGES"
fi

log "registered; dnf can now install from Satellite"
exit 0
