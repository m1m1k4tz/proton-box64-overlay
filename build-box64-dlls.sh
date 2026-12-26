#!/usr/bin/env bash
set -euo pipefail

# Out-of-tree builder for Box64's Wine ARM64EC (box64ec.dll) and WoW64 (wowbox64.dll)
# translation DLLs. Does not modify Proton or Wine repositories.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BOX64_REPO="https://github.com/ptitSeb/box64.git"
BOX64_REF="main"
BOX64_SRC="${SCRIPT_DIR}/src/box64"
BUILD_DIR="${SCRIPT_DIR}/build-box64-wine"
OUT_DIR="${SCRIPT_DIR}/dist"
LLVM_MINGW_DIR=""
LLVM_MINGW_VER="20260616"
DOWNLOAD_LLVM_MINGW=0
BUILD_TYPE="Release"
BUILD_ARM64EC=1
BUILD_WOW64=1
M1_OPT=0
JOBS="$(nproc 2>/dev/null || echo 4)"

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

Build box64ec.dll (x86-64 ARM64EC) and wowbox64.dll (32-bit x86 WoW64) from
ptitSeb/box64 for use as drop-in translators in ARM64 Proton.

Options:
  --box64-src <dir>         Existing box64 checkout (default: ${BOX64_SRC})
  --box64-ref <ref>         Git branch/tag/commit if cloning (default: ${BOX64_REF})
  --build-dir <dir>         CMake build directory (default: ${BUILD_DIR})
  --out-dir <dir>           Output directory for built DLLs (default: ${OUT_DIR})
  --llvm-mingw <dir>        Path to llvm-mingw root (containing bin/)
  --download-llvm-mingw     Download mstorsjo/llvm-mingw (${LLVM_MINGW_VER}) into toolchains/
  --build-type <type>       CMake build type: Release|RelWithDebInfo (default: ${BUILD_TYPE})
  --arm64ec-only            Build only box64ec.dll
  --wow64-only              Build only wowbox64.dll
  --m1                      Pass -DM1=1 (Apple Silicon tuning)
  -j, --jobs <N>            Parallel build jobs (default: ${JOBS})
  -h, --help                Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --box64-src) BOX64_SRC="$2"; shift 2 ;;
    --box64-ref) BOX64_REF="$2"; shift 2 ;;
    --build-dir) BUILD_DIR="$2"; shift 2 ;;
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --llvm-mingw) LLVM_MINGW_DIR="$2"; shift 2 ;;
    --download-llvm-mingw) DOWNLOAD_LLVM_MINGW=1; shift ;;
    --build-type) BUILD_TYPE="$2"; shift 2 ;;
    --arm64ec-only) BUILD_ARM64EC=1; BUILD_WOW64=0; shift ;;
    --wow64-only) BUILD_ARM64EC=0; BUILD_WOW64=1; shift ;;
    --m1) M1_OPT=1; shift ;;
    -j|--jobs) JOBS="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
  esac
done

ensure_llvm_mingw() {
  if [[ -n "$LLVM_MINGW_DIR" ]]; then
    export PATH="${LLVM_MINGW_DIR}/bin:${PATH}"
  fi

  local need_arm64ec=0
  local need_aarch64=0
  [[ "$BUILD_ARM64EC" -eq 1 ]] && ! command -v arm64ec-w64-mingw32-clang >/dev/null 2>&1 && need_arm64ec=1
  [[ "$BUILD_WOW64" -eq 1 ]] && ! command -v aarch64-w64-mingw32-clang >/dev/null 2>&1 && need_aarch64=1

  if [[ "$need_arm64ec" -eq 0 && "$need_aarch64" -eq 0 ]]; then
    return 0
  fi

  if [[ "$DOWNLOAD_LLVM_MINGW" -ne 1 ]]; then
    echo "ERROR: llvm-mingw cross-compilers not found on PATH." >&2
    echo "  Missing: $([[ $need_arm64ec -eq 1 ]] && echo 'arm64ec-w64-mingw32-clang ') $([[ $need_aarch64 -eq 1 ]] && echo 'aarch64-w64-mingw32-clang')" >&2
    echo "  Pass --llvm-mingw <dir> or --download-llvm-mingw." >&2
    exit 1
  fi

  local arch
  arch="$(uname -m)"
  local tarball="llvm-mingw-${LLVM_MINGW_VER}-ucrt-ubuntu-22.04-${arch}.tar.xz"
  local url="https://github.com/mstorsjo/llvm-mingw/releases/download/${LLVM_MINGW_VER}/${tarball}"
  local tc_root="${SCRIPT_DIR}/toolchains"
  local tc_dir="${tc_root}/llvm-mingw-${LLVM_MINGW_VER}-ucrt-ubuntu-22.04-${arch}"

  if [[ ! -x "${tc_dir}/bin/arm64ec-w64-mingw32-clang" ]]; then
    mkdir -p "$tc_root"
    echo ":: Downloading ${url}"
    curl -fL --retry 3 -o "${tc_root}/${tarball}" "$url"
    echo ":: Extracting ${tarball}"
    tar -xf "${tc_root}/${tarball}" -C "$tc_root"
    rm -f "${tc_root}/${tarball}"
  fi

  export PATH="${tc_dir}/bin:${PATH}"
}

ensure_box64_src() {
  if [[ -d "${BOX64_SRC}/.git" ]]; then
    echo ":: Using existing box64 checkout at ${BOX64_SRC} ($(git -C "$BOX64_SRC" rev-parse --short HEAD))"
    return 0
  fi
  mkdir -p "$(dirname "$BOX64_SRC")"
  echo ":: Cloning ${BOX64_REPO} (${BOX64_REF}) into ${BOX64_SRC}"
  git clone --depth 1 --branch "$BOX64_REF" "$BOX64_REPO" "$BOX64_SRC"
}

for cmd in cmake git python3; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "ERROR: required tool '$cmd' not found." >&2; exit 1; }
done

ensure_llvm_mingw
ensure_box64_src

CMAKE_ARGS=(
  -S "$BOX64_SRC"
  -B "$BUILD_DIR"
  -DCMAKE_BUILD_TYPE="$BUILD_TYPE"
  -DNOBOX64=ON
  -DARM_DYNAREC=ON
  -DBOX32=OFF
  -DHAVE_TRACE=OFF
  -DSTATICBUILD=OFF
  -DARM64EC="$([[ $BUILD_ARM64EC -eq 1 ]] && echo ON || echo OFF)"
  -DWOW64="$([[ $BUILD_WOW64 -eq 1 ]] && echo ON || echo OFF)"
)

if [[ "$M1_OPT" -eq 1 ]]; then
  CMAKE_ARGS+=(-DM1=ON)
fi

echo ":: Configuring Box64 Wine DLL build in ${BUILD_DIR}"
cmake "${CMAKE_ARGS[@]}"

TARGETS=()
[[ "$BUILD_ARM64EC" -eq 1 ]] && TARGETS+=(box64ec)
[[ "$BUILD_WOW64" -eq 1 ]] && TARGETS+=(wowbox64)

echo ":: Building targets: ${TARGETS[*]} (-j${JOBS})"
cmake --build "$BUILD_DIR" --target "${TARGETS[@]}" -j "$JOBS"

mkdir -p "$OUT_DIR"

collect_dll() {
  local name="$1"
  local found
  found="$(find "$BUILD_DIR" -type f -name "$name" | head -n 1)"
  if [[ -z "$found" ]]; then
    echo "ERROR: Expected built DLL '${name}' not found under ${BUILD_DIR}" >&2
    exit 1
  fi
  cp -f "$found" "${OUT_DIR}/${name}"
  echo ":: Installed ${OUT_DIR}/${name}"
  sha256sum "${OUT_DIR}/${name}"
}

[[ "$BUILD_ARM64EC" -eq 1 ]] && collect_dll "box64ec.dll"
[[ "$BUILD_WOW64" -eq 1 ]] && collect_dll "wowbox64.dll"

echo ":: Done. Built DLLs are in ${OUT_DIR}"
