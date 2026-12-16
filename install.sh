#!/usr/bin/env bash
#
# One-shot installer for Beignet (OpenCL for Intel Gen7-Gen9.5 GPUs) on modern
# Ubuntu/Debian (tested on Ubuntu 26.04, GCC 15, CMake 4).
#
# Beignet's compiler backend needs an old LLVM/Clang: it relies on typed
# pointers (removed in LLVM 17) and, for OpenCL 2.0 device-side enqueue, on the
# pre-Clang-7 OpenCL block ABI. This script therefore builds a private, static
# LLVM/Clang 5.0.2 into $LLVM_PREFIX and links Beignet against it.
#
# Usage:  git clone --depth 1 https://github.com/mlehmannIntel/beignet.git && cd beignet && ./install.sh
#
# Environment overrides:
#   PREFIX        install prefix for Beignet          (default: /usr/local)
#   LLVM_PREFIX   install prefix for private LLVM     (default: /opt/beignet-llvm5)
#   WORK_DIR      scratch dir for downloads/builds    (default: ~/.cache/beignet-build)
#   JOBS          parallel build jobs                 (default: nproc)
#   BEIGNET_REPO  git URL used when not run from a checkout
#   BEIGNET_REF   git branch/tag to build             (default: master)
#   SKIP_DEPS=1   do not install apt packages
#   KEEP_BUILD=1  keep build directories afterwards
#   PACKAGE_DIR   instead of installing, write a binary package
#                 (beignet-*.zip for install-binary.sh) into this directory

main() {
  set -euo pipefail

  local prefix="${PREFIX:-/usr/local}"
  local llvm_prefix="${LLVM_PREFIX:-/opt/beignet-llvm5}"
  local work="${WORK_DIR:-${HOME}/.cache/beignet-build}"
  local jobs="${JOBS:-$(nproc)}"
  local repo="${BEIGNET_REPO:-https://github.com/mlehmannIntel/beignet.git}"
  local ref="${BEIGNET_REF:-master}"
  local llvm_ver=5.0.2
  local llvm_url="https://releases.llvm.org/${llvm_ver}"

  local sudo=""
  if [ "$(id -u)" -ne 0 ]; then
    command -v sudo >/dev/null || { echo "error: run as root or install sudo" >&2; exit 1; }
    sudo="sudo"
  fi

  log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

  if [ "${SKIP_DEPS:-0}" != 1 ]; then
    log "Installing build dependencies"
    $sudo env DEBIAN_FRONTEND=noninteractive apt-get update -q
    $sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
      build-essential cmake ninja-build git curl ca-certificates xz-utils pkg-config python3 \
      zlib1g-dev libdrm-dev libx11-dev libxext-dev libxfixes-dev libegl-dev libgl-dev \
      ocl-icd-opencl-dev ocl-icd-dev clinfo zip
  fi

  mkdir -p "$work"

  # Locate the Beignet sources: use the checkout this script lives in, if any.
  local src=""
  local self="${BASH_SOURCE[0]:-}"
  if [ -n "$self" ] && [ -f "$self" ]; then
    local here
    here="$(cd "$(dirname "$self")" && pwd)"
    [ -f "$here/backend/src/llvm/llvm_to_gen.cpp" ] && src="$here"
  fi
  if [ -z "$src" ]; then
    src="$work/beignet"
    log "Fetching Beignet sources ($ref)"
    if [ -d "$src/.git" ]; then
      git -C "$src" fetch -q origin "$ref" && git -C "$src" checkout -q FETCH_HEAD
    elif command -v gh >/dev/null && gh auth status >/dev/null 2>&1 && [[ "$repo" == https://github.com/* ]]; then
      gh repo clone "${repo#https://github.com/}" "$src" -- -q --depth 1 --branch "$ref"
    else
      git clone -q --depth 1 --branch "$ref" "$repo" "$src"
    fi
  fi

  if [ -x "$llvm_prefix/bin/llvm-config" ] && [ "$("$llvm_prefix/bin/llvm-config" --version)" = "$llvm_ver" ]; then
    log "Reusing LLVM/Clang $llvm_ver from $llvm_prefix"
  else
    log "Building private LLVM/Clang $llvm_ver (one-time, takes a while)"
    local lsrc="$work/llvm-${llvm_ver}.src"
    cd "$work"
    for p in llvm cfe; do
      [ -s "$p-${llvm_ver}.src.tar.xz" ] || curl -fL --retry 3 -o "$p-${llvm_ver}.src.tar.xz" "$llvm_url/$p-${llvm_ver}.src.tar.xz"
    done
    rm -rf "$lsrc" "cfe-${llvm_ver}.src"
    # Python fallback for environments where tar lacks needed syscalls (e.g. WSL1).
    tar xf "llvm-${llvm_ver}.src.tar.xz" 2>/dev/null && tar xf "cfe-${llvm_ver}.src.tar.xz" 2>/dev/null || {
      rm -rf "$lsrc" "cfe-${llvm_ver}.src"
      python3 -c 'import sys,tarfile; [tarfile.open(f).extractall(filter="fully_trusted") for f in sys.argv[1:]]' \
        "llvm-${llvm_ver}.src.tar.xz" "cfe-${llvm_ver}.src.tar.xz"
    }
    mv "cfe-${llvm_ver}.src" "$lsrc/tools/clang"
    # CMake >= 4 no longer accepts OLD for this policy.
    sed -i '/cmake_policy(SET CMP0051 OLD)/d' "$lsrc/CMakeLists.txt"

    rm -rf "$work/llvm-build"
    # LLVM 5 predates GCC 13+ header cleanups (missing <cstdint>/<limits>) and C23;
    # lli is not needed and its ORC remote client no longer compiles with GCC 15.
    cmake -S "$lsrc" -B "$work/llvm-build" -G Ninja -Wno-dev -Wno-deprecated \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX="$llvm_prefix" \
      -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
      -DCMAKE_C_FLAGS="-std=gnu17 -w" \
      -DCMAKE_CXX_FLAGS="-std=gnu++14 -include cstdint -include limits -w" \
      -DLLVM_TARGETS_TO_BUILD=X86 \
      -DLLVM_ENABLE_ASSERTIONS=OFF \
      -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_DOCS=OFF \
      -DCLANG_INCLUDE_TESTS=OFF -DCLANG_INCLUDE_DOCS=OFF \
      -DLLVM_ENABLE_TERMINFO=OFF -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_LIBEDIT=OFF \
      -DLLVM_ENABLE_OCAMLDOC=OFF -DLLVM_ENABLE_BINDINGS=OFF -DLLVM_TOOL_LLI_BUILD=OFF
    ninja -C "$work/llvm-build" -j "$jobs"
    $sudo ninja -C "$work/llvm-build" install >/dev/null
    [ "${KEEP_BUILD:-0}" = 1 ] || rm -rf "$work/llvm-build" "$lsrc"
  fi

  log "Building Beignet"
  rm -rf "$work/beignet-build"
  cmake -S "$src" -B "$work/beignet-build" -G Ninja -Wno-dev -Wno-deprecated \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_FLAGS="-w" -DCMAKE_CXX_FLAGS="-w" \
    -DCMAKE_INSTALL_PREFIX="$prefix" \
    -DLLVM_INSTALL_DIR="$llvm_prefix/bin/"
  ninja -C "$work/beignet-build" -j "$jobs"

  if [ -n "${PACKAGE_DIR:-}" ]; then
    package "$src" "$work" "$prefix"
    [ "${KEEP_BUILD:-0}" = 1 ] || rm -rf "$work/beignet-build" "$work/stage"
    return
  fi

  log "Installing Beignet to $prefix"
  $sudo ninja -C "$work/beignet-build" install >/dev/null
  $sudo ldconfig
  cp "$work/beignet-build/install_manifest.txt" "$work/install_manifest.txt"
  [ "${KEEP_BUILD:-0}" = 1 ] || rm -rf "$work/beignet-build"

  log "Done"
  echo "Uninstall: xargs -a '$work/install_manifest.txt' $sudo rm -f; $sudo rm -rf '$llvm_prefix'"
  echo "ICD: $(ls /etc/OpenCL/vendors/intel-beignet*.icd 2>/dev/null | tr '\n' ' ')"
  if command -v clinfo >/dev/null; then
    clinfo -l 2>/dev/null || true
  fi
  echo "Beignet supports Intel Gen7 (Ivy Bridge) through Gen9.5 (Kaby/Coffee Lake) GPUs."
  echo "Run OpenCL apps as a user with access to /dev/dri/renderD* (group 'render')."
}

# Stage the runtime files and zip them with paths relative to /, so that
# install-binary.sh can unpack and copy them into place. LLVM is linked
# statically, so the package does not depend on $LLVM_PREFIX.
package() {
  local src="$1" work="$2" prefix="$3"
  local stage="$work/stage"
  log "Packaging Beignet"
  rm -rf "$stage"
  DESTDIR="$stage" ninja -C "$work/beignet-build" install/strip >/dev/null
  # Runtime only (like compute-runtime): OpenCL headers come from opencl-headers.
  rm -rf "$stage$prefix/include"

  local id version_id
  id="$(. /etc/os-release && echo "$ID")"
  version_id="$(. /etc/os-release && echo "$VERSION_ID")"
  local name="beignet-1.4-${id}${version_id}-$(uname -m)"
  local libdir="$stage$prefix/lib/beignet"
  {
    echo "package=$name"
    echo "commit=$(git -C "$src" rev-parse HEAD 2>/dev/null || echo unknown)"
    echo "date=$(date -u +%Y-%m-%d)"
    echo "glibc=$(getconf GNU_LIBC_VERSION | cut -d' ' -f2)"
  } > "$libdir/BUILDINFO"
  touch "$libdir/MANIFEST"
  (cd "$stage" && find . \( -type f -o -type l \) | sed 's|^\.||' | sort) > "$libdir/MANIFEST"

  mkdir -p "$PACKAGE_DIR"
  local zip
  zip="$(cd "$PACKAGE_DIR" && pwd)/$name.zip"
  rm -f "$zip"
  # -D: no directory entries, so unzipping into / never touches existing dirs.
  (cd "$stage" && zip -qryD "$zip" .)
  log "Done"
  echo "Package: $zip"
  echo "Install it with: ./install-binary.sh $(basename "$zip")"
}

main "$@"
