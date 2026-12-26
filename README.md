# Proton ARM64 Box64 Overlay (Out-of-Tree)

Test `box64ec.dll` (x86-64 ARM64EC) and `wowbox64.dll` (32-bit x86 WoW64) inside
ARM64 Proton without modifying `Proton` or its `wine` submodule (keeping them
100% compliant with Proton's `AGENTS.md`).

## Why This Works Without Patching Proton or Wine

Proton's pinned Wine (`m1m1k4tz/wine`) reads the emulator DLL names from the
prefix registry before falling back to FEX:

- **64-bit x86-64 (ARM64EC):** `HKLM\Software\Microsoft\Wow64\amd64` (default value `@`)
  - Default fallback: `libarm64ecfex.dll`
  - Box64: `box64ec.dll`
- **32-bit x86 (WoW64):** `HKLM\Software\Microsoft\Wow64\x86` (default value `@`)
  - Default fallback: `libwow64fex.dll`
  - Box64: `wowbox64.dll`

Both `FlushInstructionCacheHeavy` and `ProcessTerm` (absent from `box64ec.def`)
are null-checked in Wine's `dlls/ntdll/signal_arm64ec.c`.

## 1. Build `box64ec.dll` and `wowbox64.dll`

You can build on Asahi Linux (ARM64) or cross-compile on x86_64 using
`llvm-mingw`:

```bash
./build-box64-dlls.sh --download-llvm-mingw --m1
```

Outputs are written to `./dist/box64ec.dll` and `./dist/wowbox64.dll`.

## 2. Install into Your ARM64 Proton Build

Copies both DLLs alongside FEX's DLLs in `files/lib/wine/aarch64-windows/`:

```bash
./proton-translator.sh install \
  --proton-dir ~/.steam/root/compatibilitytools.d/<your-arm64-proton> \
  --dll-dir ./dist
```

## 3. Switch a Game Prefix Between Box64 and FEX

Launch the game once with ARM64 Proton so the prefix (`system.reg`) is created,
then toggle offline (no `wineserver` or `muvm` required):

```bash
PFX="$HOME/.local/share/Steam/steamapps/compatdata/<APPID>/pfx"
PROTON="$HOME/.steam/root/compatibilitytools.d/<your-arm64-proton>"

# Switch to Box64 (64-bit + 32-bit)
./proton-translator.sh switch --prefix "$PFX" --proton-dir "$PROTON" --mode box64

# Or hybrid A/B modes:
#   --mode box64ec-only   (Box64 for 64-bit, FEX for 32-bit)
#   --mode wowbox64-only  (FEX for 64-bit, Box64 for 32-bit)

# Switch back to FEX
./proton-translator.sh switch --prefix "$PFX" --proton-dir "$PROTON" --mode fex

# Check current state
./proton-translator.sh status --prefix "$PFX" --proton-dir "$PROTON"
```

## 4. Asahi Linux Testing Notes

- **Start inside `muvm` (4 KB page microVM):** Run your first FEX vs Box64 A/B
  comparison inside `muvm` so you isolate translator behavior from 16 KB host
  page-size issues.
- **Steam Launch Options for Box64 debugging:**
  ```text
  PROTON_LOG=1 BOX64_DYNAREC=1 BOX64_LOG=1 %command%
  ```
  (Proton's `proton` script will still export `FEX_*` env vars on `aarch64`;
  Box64 ignores them.)
- **Useful tuning knobs supported by `Box64EC` / `WowBox64`:**
  - `BOX64_DYNAREC_BIGBLOCK=3` (more aggressive block building for Wine)
  - `BOX64_DYNAREC_STRONGMEM=1` (if a game hits memory-ordering races)
  - `BOX64_DYNAREC_X87DOUBLE=1` (if a game has x87 precision glitches)
