#!/usr/bin/env bash
#
# Binary installer for Beignet (OpenCL for Intel Gen7-Gen9.5 GPUs).
# Unpacks a prebuilt beignet-*.zip (built with PACKAGE_DIR=... ./install.sh)
# and copies its files into place, like the compute-runtime release packages.
#
# Usage (Ubuntu 26.04+), downloads the package from the GitHub release:
#   curl -fsSL https://github.com/mlehmannIntel/beignet/releases/latest/download/install-binary.sh | sudo bash
#   curl -fsSL https://github.com/mlehmannIntel/beignet/releases/latest/download/install-binary.sh | sudo bash -s -- --uninstall
# Or with a local package:
#   sudo ./install-binary.sh [path/to/beignet-*.zip]   # default: beignet-*.zip next to the script
#   sudo ./install-binary.sh --uninstall
#
# Environment overrides:
#   SKIP_DEPS=1   do not install runtime apt packages
#   PACKAGE_URL   package to download when no zip is found

set -euo pipefail

repo="mlehmannIntel/beignet"
tag="v1.4-ubuntu26.04"
package="beignet-1.4-ubuntu26.04-x86_64.zip"
url="${PACKAGE_URL:-https://github.com/$repo/releases/download/$tag/$package}"
manifest="/usr/local/lib/beignet/MANIFEST"
log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
die() { echo "error: $*" >&2; exit 1; }

if [ "$(id -u)" -ne 0 ]; then
  [ -f "$0" ] || die "run as root, e.g. 'curl ... | sudo bash'"
  exec sudo -E bash "$0" "$@"
fi

uninstall() {
  [ -f "$manifest" ] || die "Beignet binary install not found ($manifest missing)"
  log "Removing Beignet"
  xargs -d '\n' -a "$manifest" rm -f
  rmdir /usr/local/lib/beignet/include /usr/local/lib/beignet 2>/dev/null || true
  ldconfig
  echo "Beignet removed."
}

if [ "${1:-}" = "--uninstall" ]; then uninstall; exit 0; fi

if [ "${SKIP_DEPS:-0}" != 1 ] && command -v apt-get >/dev/null; then
  log "Installing runtime dependencies"
  env DEBIAN_FRONTEND=noninteractive apt-get update -q
  env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
    ocl-icd-libopencl1 libdrm-intel1 libdrm2 libx11-6 libxext6 libxfixes3 zlib1g \
    unzip curl ca-certificates clinfo
fi

zip="${1:-}"
if [ -z "$zip" ] && [ -f "$0" ]; then
  here="$(cd "$(dirname "$0")" && pwd)"
  zip="$(ls -1 "$here"/beignet-*.zip 2>/dev/null | sort -V | tail -n1 || true)"
fi
if [ -z "$zip" ]; then
  log "Downloading $url"
  tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
  zip="$tmp/$(basename "$url")"
  curl -fL --progress-bar -o "$zip" "$url" || die "download failed: $url"
fi
[ -f "$zip" ] || die "package not found: $zip"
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
echo "Uninstall: curl -fsSL https://github.com/$repo/releases/latest/download/install-binary.sh | sudo bash -s -- --uninstall"
echo "Beignet supports Intel Gen7 (Ivy Bridge) through Gen9.5 (Kaby/Coffee Lake) GPUs."
echo "Run OpenCL apps as a user with access to /dev/dri/renderD* (group 'render')."