# CueSmith CLI Installation & Verification Guide

This guide covers installing prebuilt native `cuesmith` binaries from GitHub Releases, verifying `SHA256SUMS` integrity, building from source, and installing the MoonBit library from `mooncakes.io`.

> **Published Release Baseline**: Prebuilt release download examples below pin **`v0.3.2`** ([GitHub Releases](https://github.com/BigSaltyMan/cuesmith/releases/tag/v0.3.2)), the latest publicly published release. Building from the current local source checkout builds the version declared in [`moon.mod`](../moon.mod).

---

## 1. Release Asset Layout & Build Policies

### Published Release Assets (`v0.3.2` and subsequent releases)

Each tagged GitHub Release publishes 4 native CLI archives, the offline Web IDE archive, and two standalone release-level metadata assets (`SHA256SUMS` and `build-info.json`):

| Asset | Archive / Filename (`v<VER>`) | Contents |
| --- | --- | --- |
| Linux `x86_64` CLI | `cuesmith-v<VER>-linux-x86_64.tar.gz` | `cuesmith`, `LICENSE`, `NOTICE`, all 13 `LICENSES/*.txt` |
| Linux `arm64` CLI | `cuesmith-v<VER>-linux-arm64.tar.gz` | `cuesmith`, `LICENSE`, `NOTICE`, all 13 `LICENSES/*.txt` |
| macOS `arm64` CLI | `cuesmith-v<VER>-macos-arm64.tar.gz` | `cuesmith`, `LICENSE`, `NOTICE`, all 13 `LICENSES/*.txt` |
| Windows `x86_64` CLI | `cuesmith-v<VER>-windows-x86_64.zip` | `cuesmith.exe`, `LICENSE`, `NOTICE`, all 13 `LICENSES/*.txt` |
| Offline Web IDE | `cuesmith-v<VER>-web-ide.tar.gz` | `index.html`, `styles.css`, `app.js`, `worker.js`, `cuesmith-studio.js`, `build-manifest.json`, `LICENSE`, `NOTICE`, all 13 `LICENSES/*.txt` |
| Checksums & Build Metadata | `SHA256SUMS`, `build-info.json` | Release-level SHA-256 checksums and per-platform build/link provenance (local CLI builds also emit a build manifest beside the compiled binary) |

### Runtime Linkage Verification Policy

- **Published `v0.3.2` baseline**: Verified standard host OS dynamic imports (`libc.so.6` / `libm.so.6` on Linux `x86_64`, `ld-linux-aarch64.so.1` / `libc.so.6` / `libm.so.6` on Linux `arm64`, `/usr/lib/libSystem.B.dylib` on macOS `arm64`, and static MSVC `/MT` `LIBCMT` + standard Windows system DLLs on Windows `x86_64`, rejecting TinyCC dynamic dependencies).
- **`v0.3.3` candidate release pipeline (`scripts/build_cli.py`, `scripts/package_release.py`)**: Additionally enforces strict automated dynamic-linker gates (zero `RPATH`/`RUNPATH` and `linux-vdso.so*`-only pathless allowlist on Linux via `readelf -d`/`ldd`, zero `LC_RPATH` on macOS via `otool -l`, `api-ms-win-crt-*` dynamic-CRT rejection on Windows) plus isolated extraction smoke testing on all 4 native runners and the Web IDE archive.

---

## 2. Linux (`x86_64` and `arm64`)

Replace `ARCH` with `linux-x86_64` or `linux-arm64` (requires `bash`, `curl`, `awk`, `sha256sum`, `tar`, `install`):

```bash
(
  set -euo pipefail

  VERSION="0.3.2"
  ARCH="linux-x86_64"   # or "linux-arm64"
  ARCHIVE="cuesmith-v${VERSION}-${ARCH}.tar.gz"
  BASE_URL="https://github.com/BigSaltyMan/cuesmith/releases/download/v${VERSION}"
  WORKDIR="$(mktemp -d)"
  trap 'rm -rf -- "${WORKDIR}"' EXIT

  curl -fsSL "${BASE_URL}/${ARCHIVE}" -o "${WORKDIR}/${ARCHIVE}"
  curl -fsSL "${BASE_URL}/SHA256SUMS" -o "${WORKDIR}/SHA256SUMS"

  # Strict unique 2-field SHA-256 verification
  expected="$(
    awk -v file="${ARCHIVE}" '
      $2 == file && NF == 2 { n++; hash = $1 }
      END { if (n != 1) exit 1; print hash }
    ' "${WORKDIR}/SHA256SUMS"
  )"
  [[ "${expected}" =~ ^[0-9a-fA-F]{64}$ ]]
  (cd "${WORKDIR}" && printf '%s  %s\n' "${expected}" "${ARCHIVE}" | sha256sum -c -)

  tar -xzf "${WORKDIR}/${ARCHIVE}" -C "${WORKDIR}"
  BIN="${HOME}/.local/bin/cuesmith"
  install -Dm755 "${WORKDIR}/cuesmith-v${VERSION}-${ARCH}/cuesmith" "${BIN}"

  # Smoke test the exact newly installed binary (independent of PATH)
  actual_ver="$("${BIN}" version)"
  [[ "${actual_ver}" == "cuesmith ${VERSION}" ]]
  printf 'a: int & >0\na: 42\n' | "${BIN}" eval --out json -
)
```

To invoke `cuesmith` directly without the full path, add `${HOME}/.local/bin` to your shell profile (e.g. `export PATH="${HOME}/.local/bin:${PATH}"` in `~/.bashrc` or `~/.zshrc`).

---

## 3. macOS (`arm64` / Apple Silicon)

Requires `bash`, `curl`, `awk`, `shasum`, `tar`, `install`:

```bash
(
  set -euo pipefail

  VERSION="0.3.2"
  ARCH="macos-arm64"
  ARCHIVE="cuesmith-v${VERSION}-${ARCH}.tar.gz"
  BASE_URL="https://github.com/BigSaltyMan/cuesmith/releases/download/v${VERSION}"
  WORKDIR="$(mktemp -d)"
  trap 'rm -rf -- "${WORKDIR}"' EXIT

  curl -fsSL "${BASE_URL}/${ARCHIVE}" -o "${WORKDIR}/${ARCHIVE}"
  curl -fsSL "${BASE_URL}/SHA256SUMS" -o "${WORKDIR}/SHA256SUMS"

  expected="$(
    awk -v file="${ARCHIVE}" '
      $2 == file && NF == 2 { n++; hash = $1 }
      END { if (n != 1) exit 1; print hash }
    ' "${WORKDIR}/SHA256SUMS"
  )"
  [[ "${expected}" =~ ^[0-9a-fA-F]{64}$ ]]
  (cd "${WORKDIR}" && printf '%s  %s\n' "${expected}" "${ARCHIVE}" | shasum -a 256 -c -)

  tar -xzf "${WORKDIR}/${ARCHIVE}" -C "${WORKDIR}"
  mkdir -p "${HOME}/.local/bin"
  BIN="${HOME}/.local/bin/cuesmith"
  install -m 755 "${WORKDIR}/cuesmith-v${VERSION}-${ARCH}/cuesmith" "${BIN}"

  # Smoke test the exact newly installed binary (independent of PATH)
  actual_ver="$("${BIN}" version)"
  [[ "${actual_ver}" == "cuesmith ${VERSION}" ]]
  printf 'a: int & >0\na: 42\n' | "${BIN}" eval --out json -
)
```

To invoke `cuesmith` directly without the full path, add `export PATH="${HOME}/.local/bin:${PATH}"` to `~/.zshrc` (or `~/.bash_profile`).

---

## 4. Windows (`x86_64`, PowerShell 5.1+)

```powershell
$ErrorActionPreference = "Stop"

$Version    = "0.3.2"
$Archive    = "cuesmith-v$Version-windows-x86_64.zip"
$BaseUrl    = "https://github.com/BigSaltyMan/cuesmith/releases/download/v$Version"
$WorkDir    = Join-Path ([System.IO.Path]::GetTempPath()) ("cuesmith-install-" + [Guid]::NewGuid().ToString("N"))
$InstallDir = Join-Path $env:LOCALAPPDATA "cuesmith\bin"
$Bin        = Join-Path $InstallDir "cuesmith.exe"

New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
try {
    Invoke-WebRequest -Uri "$BaseUrl/$Archive"   -OutFile (Join-Path $WorkDir $Archive)
    Invoke-WebRequest -Uri "$BaseUrl/SHA256SUMS" -OutFile (Join-Path $WorkDir "SHA256SUMS")

    # Strict unique 2-field SHA-256 verification
    $hashRows = @(
        Get-Content (Join-Path $WorkDir "SHA256SUMS") |
            ForEach-Object {
                $parts = @($_ -split '\s+' | Where-Object { $_ -ne "" })
                if ($parts.Count -eq 2 -and $parts[1] -ceq $Archive) {
                    $parts[0]
                }
            }
    )
    if ($hashRows.Count -ne 1 -or $hashRows[0] -notmatch '^[0-9a-fA-F]{64}$') {
        throw "Failed to resolve unique 64-hex SHA-256 entry for ${Archive}"
    }
    $expectedHash = $hashRows[0].ToLowerInvariant()
    $actualHash = (Get-FileHash -Algorithm SHA256 (Join-Path $WorkDir $Archive)).Hash.ToLowerInvariant()
    if ($actualHash -ne $expectedHash) {
        throw "SHA-256 mismatch for ${Archive}: expected $expectedHash, got $actualHash"
    }

    Expand-Archive -Path (Join-Path $WorkDir $Archive) -DestinationPath $WorkDir -Force
    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
    Copy-Item (Join-Path $WorkDir "cuesmith-v$Version-windows-x86_64\cuesmith.exe") $Bin -Force
} finally {
    Remove-Item -Recurse -Force $WorkDir -ErrorAction SilentlyContinue
}

# Smoke test the exact newly installed binary (independent of PATH)
$actualVer = (& $Bin version | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $actualVer -ne "cuesmith $Version") {
    throw "Unexpected version output (exit=$LASTEXITCODE): $actualVer"
}
$evalOut = ("a: int & >0`na: 42`n" | & $Bin eval --out json - | Out-String).Trim()
if ($LASTEXITCODE -ne 0) {
    throw "Smoke eval failed (exit=$LASTEXITCODE): $evalOut"
}
Write-Output $actualVer
Write-Output $evalOut
```

Add `$env:LOCALAPPDATA\cuesmith\bin` to your user `Path` environment variable if you want `cuesmith` available in new terminals.

> **Integrity scope note**: Checking against the release's same-origin `SHA256SUMS` protects against corrupted or truncated downloads; see [`SECURITY.md`](../SECURITY.md) for the full trust boundary disclosure.

---

## 5. Building from Source (Any Supported Host)

Requires the MoonBit toolchain (`moonc >= 1.0.0-rc1`; CI pins `1.0.0-rc1+3c0520448` via `scripts/install_moonbit_pinned.py`) and Python 3 (standard library only):

```sh
# Linux / macOS
BIN="$(python3 scripts/build_cli.py)"
"$BIN" version

# Copy binary to a custom destination path
python3 scripts/build_cli.py --out "$HOME/.local/bin/cuesmith"
```

```powershell
# Windows (PowerShell)
$BIN = (python scripts/build_cli.py).Trim()
& $BIN version
```

Default release output paths:

- Linux / macOS: `_build/native/release/build/cmd/cuesmith/cuesmith`
- Windows: `_build/native/release/build/cmd/cuesmith/cuesmith.exe`

---

## 6. Installing the MoonBit Library (`mooncakes.io`)

To embed CueSmith's 10 pure 3-target MoonBit packages (`wasm-gc`, `js`, `native`) inside your own MoonBit project:

```sh
moon add BigSaltyMan/cuesmith
```

Then import `"BigSaltyMan/cuesmith"` (or any subpackage such as `"BigSaltyMan/cuesmith/lsp"` or `"BigSaltyMan/cuesmith/compat"`) in your `moon.pkg`:

```text
import {
  "BigSaltyMan/cuesmith",
}
```
