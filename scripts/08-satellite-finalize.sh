#!/bin/bash
# scripts/08-satellite-finalize.sh - last provisioning step before the snapshot.
#
#  1. Write /etc/rhsm/facts/cis-image.facts. Satellite reads custom facts from
#     that directory when a host registers, so every host launched from this
#     image shows which build it came from (build id, base image, preset, ...).
#     This is how Satellite tracks what the pipeline produced. Written on every
#     build, whether or not Satellite was used.
#  2. If this build registered with Satellite, remove that identity from the
#     image. The Satellite CA and rhsm configuration stay, so a node launched
#     from the image only needs:
#         subscription-manager register --org <org> --activationkey <key>
#     No credential and no host identity is stored in the image.
#
# Inputs (environment, set by the Packer template): CIS_BUILD_ID, CIS_BASE_IMAGE_ID,
# CIS_PRESET, CIS_VARIANT, CIS_DISTRO. FACTS_DIR overrides the target directory
# (used by tests).
set -u

log() { echo "[satellite-finalize] $*"; }

# Keep only characters that are safe inside a JSON string and a filename.
clean() { printf '%s' "${1:-}" | tr -c 'A-Za-z0-9._:-' '_' | cut -c1-80; }

FACTS_DIR="${FACTS_DIR:-/etc/rhsm/facts}"
mkdir -p "$FACTS_DIR"
cat > "$FACTS_DIR/cis-image.facts" <<EOF
{
  "cis_image.build_id": "$(clean "${CIS_BUILD_ID:-}")",
  "cis_image.base_image": "$(clean "${CIS_BASE_IMAGE_ID:-}")",
  "cis_image.preset": "$(clean "${CIS_PRESET:-}")",
  "cis_image.variant": "$(clean "${CIS_VARIANT:-}")",
  "cis_image.distro": "$(clean "${CIS_DISTRO:-}")",
  "cis_image.built_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
EOF
chmod 0644 "$FACTS_DIR/cis-image.facts"
log "wrote $FACTS_DIR/cis-image.facts"

# Remove the build CVM's Satellite identity (only if this build registered).
if [ -f /root/.cis-satellite-registered ]; then
  if command -v subscription-manager >/dev/null 2>&1; then
    subscription-manager unregister || log "WARNING: unregister failed; delete the host record in Satellite by hand"
    subscription-manager clean || true
  fi
  rm -f /root/.cis-satellite-registered
  rm -rf /etc/pki/consumer/* /var/lib/rhsm/cache/* /var/lib/rhsm/facts/* 2>/dev/null || true
  # redhat.repo is generated at registration and points at this build's entitlement.
  rm -f /etc/yum.repos.d/redhat.repo
  dnf clean all >/dev/null 2>&1 || true
  log "Satellite identity removed from the image"
else
  log "this build did not register with Satellite; nothing to remove"
fi
exit 0
