#!/usr/bin/env bash
#
# Binary installer for Beignet (OpenCL for Intel Gen7-Gen9.5 GPUs).
# Unpacks a prebuilt beignet-*.zip (built with PACKAGE_DIR=... ./install.sh)
# and copies its files into place, like the compute-runtime release packages.
#
# Usage (Ubuntu 26.04+):
#   mkdir beignet && cd beignet
#   gh release download -R mlehmannIntel/beignet --pattern '*'
#   sudo ./install-binary.sh               # zip next to this script
#   sudo ./install-binary.sh path/to.zip   # explicit zip
#   sudo ./install-binary.sh --uninstall
#
# Environment overrides:
#   SKIP_DEPS=1   do not install runtime apt packages
#   RELEASE=tag   release to download when no zip is found (default: latest)

set -euo pipefail

repo="mlehmannIntel/beignet"
manifest="/usr/local/lib/beignet/MANIFEST"
log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
die() { echo "error: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || exec sudo -E bash "$0" "$@"

uninstall() {
  [ -f "$manifest" ] || die "Beignet binary install not found ($manifest missing)"
  log "Removing Beignet"
  xargs -d '\n' -a "$manifest" rm -f
  rmdir /usr/local/lib/beignet/include /usr/local/lib/beignet 2>/dev/null || true
  ldconfig
  echo "Beignet removed."
}

if [ "${1:-}" = "--uninstall" ]; then uninstall; exit 0; fi

zip="${1:-}"
if [ -z "$zip" ]; then
  here="$(cd "$(dirname "$0")" && pwd)"
  zip="$(ls -1 "$here"/beignet-*.zip 2>/dev/null | sort -V | tail -n1 || true)"
fi
if [ -z "$zip" ]; then
  command -v gh >/dev/null || die "no beignet-*.zip given/found and 'gh' not installed (repo $repo is private)"
  log "Downloading package from github.com/$repo"
  tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
  gh release download ${RELEASE:-} -R "$repo" --pattern 'beignet-*.zip' -D "$tmp"
  zip="$(ls -1 "$tmp"/beignet-*.zip | head -n1)"
fi
[ -f "$zip" ] || die "package not found: $zip"

if [ "${SKIP_DEPS:-0}" != 1 ] && command -v apt-get >/dev/null; then
  log "Installing runtime dependencies"
  env DEBIAN_FRONTEND=noninteractive apt-get update -q
  env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
    ocl-icd-libopencl1 libdrm-intel1 libdrm2 libx11-6 libxext6 libxfixes3 zlib1g unzip clinfo
fi

need="$(unzip -p "$zip" usr/local/lib/beignet/BUILDINFO 2>/dev/null | sed -n 's/^glibc=//p')"
have="$(getconf GNU_LIBC_VERSION | cut -d' ' -f2)"
if [ -n "$need" ] && [ "$(printf '%s\n%s\n' "$need" "$have" | sort -V | head -n1)" != "$need" ]; then
  die "package needs glibc >= $need, this system has $have (use ./install.sh to build from source)"
fi

[ -f "$manifest" ] && { log "Removing previous install"; uninstall >/dev/null; }

log "Installing $(basename "$zip")"
unzip -o -q "$zip" -d /
ldconfig

log "Done"
cat /usr/local/lib/beignet/BUILDINFO
echo "ICD: $(ls /etc/OpenCL/vendors/intel-beignet*.icd 2>/dev/null | tr '\n' ' ')"
command -v clinfo >/dev/null && { clinfo -l 2>/dev/null || true; }
echo "Uninstall: sudo $0 --uninstall"
echo "Beignet supports Intel Gen7 (Ivy Bridge) through Gen9.5 (Kaby/Coffee Lake) GPUs."
echo "Run OpenCL apps as a user with access to /dev/dri/renderD* (group 'render')."