#!/usr/bin/env bash
set -euo pipefail

# Out-of-tree Proton ARM64 translator overlay & per-prefix A/B switcher.
# Switches a Proton compatdata prefix between FEX (libarm64ecfex.dll /
# libwow64fex.dll) and Box64 (box64ec.dll / wowbox64.dll) without modifying
# Proton or Wine source code.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat <<EOF
Usage:
  $(basename "$0") install --proton-dir <dir> --dll-dir <dir>
  $(basename "$0") switch  --prefix <pfx_dir> --mode <mode> [--proton-dir <dir>] [--dll-dir <dir>]
  $(basename "$0") status  --prefix <pfx_dir> [--proton-dir <dir>]

Modes for 'switch':
  box64          64-bit: box64ec.dll       | 32-bit: wowbox64.dll
  fex            64-bit: libarm64ecfex.dll | 32-bit: libwow64fex.dll
  box64ec-only   64-bit: box64ec.dll       | 32-bit: libwow64fex.dll
  wowbox64-only  64-bit: libarm64ecfex.dll | 32-bit: wowbox64.dll

Notes:
  - <pfx_dir> is the Wine prefix directory (e.g. ~/.local/share/Steam/steamapps/compatdata/<APPID>/pfx).
  - Registry updates are written directly to <pfx_dir>/system.reg (offline-safe,
    no wineserver or muvm needed). A one-time backup is saved to system.reg.orig.
  - 'install' copies box64ec.dll and/or wowbox64.dll into
    <proton-dir>/files/lib/wine/aarch64-windows/ alongside FEX's DLLs.
EOF
}

if [[ $# -lt 1 ]]; then
  usage >&2
  exit 1
fi

SUBCMD="$1"
shift

PROTON_DIR=""
DLL_DIR="${SCRIPT_DIR}/dist"
PREFIX_DIR=""
MODE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --proton-dir) PROTON_DIR="$2"; shift 2 ;;
    --dll-dir) DLL_DIR="$2"; shift 2 ;;
    --prefix) PREFIX_DIR="$2"; shift 2 ;;
    --mode) MODE="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
  esac
done

install_dlls_to_proton() {
  [[ -n "$PROTON_DIR" ]] || { echo "ERROR: --proton-dir is required." >&2; exit 1; }
  local dst="${PROTON_DIR}/files/lib/wine/aarch64-windows"
  [[ -d "$dst" ]] || { echo "ERROR: Not an ARM64 Proton install (missing ${dst})." >&2; exit 1; }

  local installed=0
  for dll in box64ec.dll wowbox64.dll; do
    if [[ -f "${DLL_DIR}/${dll}" ]]; then
      if [[ -e "${dst}/${dll}" ]]; then
        chmod u+w "${dst}/${dll}" 2>/dev/null || true
      fi
      cp -f "${DLL_DIR}/${dll}" "${dst}/${dll}"
      chmod a-w "${dst}/${dll}" 2>/dev/null || true
      echo ":: Installed ${dst}/${dll}"
      installed=$((installed + 1))
    fi
  done

  if [[ "$installed" -eq 0 ]]; then
    echo "ERROR: Neither box64ec.dll nor wowbox64.dll found in ${DLL_DIR}." >&2
    exit 1
  fi
}

stage_prefix_dll() {
  local pfx="$1"
  local dll="$2"
  local sys32="${pfx}/drive_c/windows/system32"
  mkdir -p "$sys32"

  if [[ -n "$PROTON_DIR" && -f "${PROTON_DIR}/files/lib/wine/aarch64-windows/${dll}" ]]; then
    ln -sfn "${PROTON_DIR}/files/lib/wine/aarch64-windows/${dll}" "${sys32}/${dll}"
    echo ":: Linked ${sys32}/${dll} -> ${PROTON_DIR}/files/lib/wine/aarch64-windows/${dll}"
  elif [[ -f "${DLL_DIR}/${dll}" ]]; then
    cp -f "${DLL_DIR}/${dll}" "${sys32}/${dll}"
    echo ":: Copied ${DLL_DIR}/${dll} -> ${sys32}/${dll}"
  elif [[ -e "${sys32}/${dll}" ]]; then
    echo ":: Using existing ${sys32}/${dll}"
  else
    echo "WARNING: ${dll} not found in --proton-dir, --dll-dir, or ${sys32}." >&2
  fi
}

update_system_reg() {
  local regfile="$1"
  local amd64_dll="$2"
  local x86_dll="$3"

  [[ -f "$regfile" ]] || { echo "ERROR: Missing ${regfile}. Run the game once first to initialize the prefix." >&2; exit 1; }

  if [[ ! -f "${regfile}.orig" ]]; then
    cp -a "$regfile" "${regfile}.orig"
  fi

  python3 - "$regfile" "$amd64_dll" "$x86_dll" <<'PY'
import re
import sys
import time

regfile, amd64_dll, x86_dll = sys.argv[1], sys.argv[2], sys.argv[3]
targets = {
    r"Software\\Microsoft\\Wow64\\amd64": amd64_dll,
    r"Software\\Microsoft\\Wow64\\x86": x86_dll,
}

with open(regfile, "r", encoding="utf-8", errors="surrogateescape") as f:
    lines = f.readlines()

section_re = re.compile(r"^\[(.+)\](?:\s+\d+)?\s*$")
seen = set()
out = []
cur_target = None
cur_wrote_default = False

def flush_missing_default():
    global cur_wrote_default
    if cur_target is not None and not cur_wrote_default:
        out.append(f'@="{targets[cur_target]}"\n')
        cur_wrote_default = True

for line in lines:
    m = section_re.match(line)
    if m:
        flush_missing_default()
        sec = m.group(1)
        matched = None
        for k in targets:
            if sec.lower() == k.lower():
                matched = k
                break
        cur_target = matched
        cur_wrote_default = False
        if cur_target is not None:
            seen.add(cur_target)
        out.append(line)
        continue

    if cur_target is not None and line.startswith("@="):
        out.append(f'@="{targets[cur_target]}"\n')
        cur_wrote_default = True
        continue

    out.append(line)

flush_missing_default()

ts = int(time.time())
for k, val in targets.items():
    if k not in seen:
        if out and not out[-1].endswith("\n"):
            out[-1] += "\n"
        out.append(f"\n[{k}] {ts}\n")
        out.append(f'@="{val}"\n')

with open(regfile + ".tmp", "w", encoding="utf-8", errors="surrogateescape") as f:
    f.writelines(out)

import os
os.replace(regfile + ".tmp", regfile)
PY
}

show_status() {
  [[ -n "$PREFIX_DIR" ]] || { echo "ERROR: --prefix is required." >&2; exit 1; }
  local regfile="${PREFIX_DIR}/system.reg"
  local sys32="${PREFIX_DIR}/drive_c/windows/system32"

  echo "=== Prefix: ${PREFIX_DIR} ==="
  if [[ -f "$regfile" ]]; then
    python3 - "$regfile" <<'PY'
import re, sys
regfile = sys.argv[1]
targets = {
    r"software\\microsoft\\wow64\\amd64": "HKLM\\Software\\Microsoft\\Wow64\\amd64 (64-bit)",
    r"software\\microsoft\\wow64\\x86": "HKLM\\Software\\Microsoft\\Wow64\\x86   (32-bit)",
}
found = {}
cur = None
sec_re = re.compile(r"^\[(.+)\](?:\s+\d+)?\s*$")
with open(regfile, "r", encoding="utf-8", errors="surrogateescape") as f:
    for line in f:
        m = sec_re.match(line)
        if m:
            cur = m.group(1).lower()
            continue
        if cur in targets and line.startswith("@="):
            found[cur] = line.strip().split("=", 1)[1].strip('"')
for k, label in targets.items():
    val = found.get(k, "<unset -> Wine default (FEX)>")
    print(f"  {label}: {val}")
PY
  else
    echo "  system.reg: NOT FOUND"
  fi

  echo "=== Prefix system32 DLLs ==="
  for dll in box64ec.dll wowbox64.dll libarm64ecfex.dll libwow64fex.dll; do
    if [[ -L "${sys32}/${dll}" ]]; then
      echo "  ${dll}: symlink -> $(readlink "${sys32}/${dll}")"
    elif [[ -f "${sys32}/${dll}" ]]; then
      echo "  ${dll}: regular file"
    else
      echo "  ${dll}: missing"
    fi
  done

  if [[ -n "$PROTON_DIR" ]]; then
    echo "=== Proton aarch64-windows DLLs (${PROTON_DIR}) ==="
    local pdir="${PROTON_DIR}/files/lib/wine/aarch64-windows"
    for dll in box64ec.dll wowbox64.dll libarm64ecfex.dll libwow64fex.dll; do
      if [[ -f "${pdir}/${dll}" ]]; then
        echo "  ${dll}: present"
      else
        echo "  ${dll}: missing"
      fi
    done
  fi
}

case "$SUBCMD" in
  install)
    install_dlls_to_proton
    ;;
  switch)
    [[ -n "$PREFIX_DIR" ]] || { echo "ERROR: --prefix is required." >&2; exit 1; }
    [[ -n "$MODE" ]] || { echo "ERROR: --mode is required." >&2; exit 1; }
    case "$MODE" in
      box64)
        AMD64_DLL="box64ec.dll"
        X86_DLL="wowbox64.dll"
        ;;
      fex)
        AMD64_DLL="libarm64ecfex.dll"
        X86_DLL="libwow64fex.dll"
        ;;
      box64ec-only)
        AMD64_DLL="box64ec.dll"
        X86_DLL="libwow64fex.dll"
        ;;
      wowbox64-only)
        AMD64_DLL="libarm64ecfex.dll"
        X86_DLL="wowbox64.dll"
        ;;
      *)
        echo "ERROR: Invalid mode '${MODE}'. Expected: box64 | fex | box64ec-only | wowbox64-only" >&2
        exit 1
        ;;
    esac

    [[ "$AMD64_DLL" == "box64ec.dll" ]] && stage_prefix_dll "$PREFIX_DIR" "box64ec.dll"
    [[ "$X86_DLL" == "wowbox64.dll" ]] && stage_prefix_dll "$PREFIX_DIR" "wowbox64.dll"

    update_system_reg "${PREFIX_DIR}/system.reg" "$AMD64_DLL" "$X86_DLL"
    echo ":: Switched ${PREFIX_DIR} to mode '${MODE}' (amd64=${AMD64_DLL}, x86=${X86_DLL})"
    ;;
  status)
    show_status
    ;;
  -h|--help|help)
    usage
    ;;
  *)
    echo "Unknown subcommand: ${SUBCMD}" >&2
    usage >&2
    exit 1
    ;;
esac
