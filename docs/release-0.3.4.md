# CueSmith `v0.3.4` Release Verification Record

This document archives the reproducible post-release verification evidence for **`BigSaltyMan/cuesmith` `v0.3.4`**, generated programmatically from the published GitHub Release assets, `--verify-remote` audit output, and zero-cache `mooncakes.io` consumer verification (`testdata/release/0.3.4.json`).

---

## 1. Release Identity & Workflow Provenance

| Field | Value |
| --- | --- |
| **Module / Version** | `BigSaltyMan/cuesmith` @ **`0.3.4`** (`Apache-2.0`) |
| **Release Tag** | [`v0.3.4`](https://github.com/BigSaltyMan/cuesmith/releases/tag/v0.3.4) (annotated tag object `33b6f575e39c46f1860994e1efd3f5bd70b14a62`) |
| **Release Commit** | `159c185ae36eb7c54c5badf15726b869983b6f3f` (`159c185`) |
| **Frozen Engine Commit** | `a79677658752e706f73b384d9ca15f44965dbc15` (`0` `.mbt`/`.mbti`/`.c` diffs to `159c185`; `0` `.mbti` diffs vs. `v0.3.2` and `v0.3.3`) |
| **Pinned Toolchain** | `moonc v1.0.0-rc1+3c0520448` (`moon 0.1.20261126`) |
| **GitHub Actions CI** | Run [`49757903052`](https://github.com/BigSaltyMan/cuesmith/actions/runs/49757903052) — **9/9 jobs passed** (4-target tests, 4-arch CLI matrix, `cue v0.12.1` oracle, `web-ide`, `release-audit` + `--candidate`, `deploy-pages` -> [https://bigsaltyman.github.io/cuesmith/](https://bigsaltyman.github.io/cuesmith/)) |
| **GitHub Actions Release** | Run [`49759753603`](https://github.com/BigSaltyMan/cuesmith/actions/runs/49759753603) — **7/7 jobs passed** (4-platform CLI packaging + isolated 9-check extraction smoke, Web IDE packaging + smoke, `release-audit`, `publish-release`) |
| **Machine-Readable Record** | [`testdata/release/0.3.4.json`](../testdata/release/0.3.4.json) |

---

## 2. Published GitHub Release Assets & SHA-256 Checksums

All 5 release archives match `SHA256SUMS` and `build-info.json` identically:

| Asset | Size (Bytes) | SHA-256 |
| --- | ---: | --- |
| `cuesmith-v0.3.4-linux-arm64.tar.gz` | `2,526,992` | `6b53b260ef8b274f6c563c2ec1df560cd727d6c0558d7f6e86df2a641bf71490` |
| `cuesmith-v0.3.4-linux-x86_64.tar.gz` | `2,752,766` | `adb2c64cfb97ea14c5dc9718f79efb69e9de86b71edb94687ada69c6d90ec7a0` |
| `cuesmith-v0.3.4-macos-arm64.tar.gz` | `2,359,080` | `d08f38945118eac079c4f2030495860d08ebd4438c976c6e0001165797436e3a` |
| `cuesmith-v0.3.4-web-ide.tar.gz` | `1,086,949` | `f67dceda802c6f08172a7511d27634ceff5d13c125dd7b7b5b0da16fa80562c1` |
| `cuesmith-v0.3.4-windows-x86_64.zip` | `2,105,251` | `97942c12911decfcb065c740dbff95f38297195696be41aef93747ef0c027749` |
| `SHA256SUMS` | `502` | `e348f87482a626974215636b3475838328ed96a4f8751b9784369fbe39068cbd` |
| `build-info.json` | `9,843` | `317dae22e6197dd179a65ea95a22879e1d1f507dc0f95206fe0996dfc425df37` |

### Dynamic-Linker & Runtime Inspection (`build-info.json`)

Every platform binary passed automated dynamic-linker verification with `rpaths = []`, `unexpected_dynamic_imports = []`, `unresolved_dynamic_imports = []`, and `tinycc_dynamic_dependency = false`:

| Platform | Format | Binary Size (Bytes) | Binary SHA-256 | CRT Mode | Observed Dynamic Imports |
| --- | --- | ---: | --- | --- | --- |
| `linux-x86_64` | `elf-x86_64` | `8,413,120` | `37a901fa3817bc766656b189c12613962f845203edee5b65de739c6d8add5dfc` | `system-dynamic-libc` | `libc.so.6`, `libm.so.6` |
| `linux-arm64` | `elf-arm64` | `7,858,176` | `bb539df6c618e9fe5acb8d8657d5099d7761d629f662f34aa35c13ac6299440d` | `system-dynamic-libc` | `ld-linux-aarch64.so.1`, `libc.so.6`, `libm.so.6` |
| `macos-arm64` | `macho-arm64` | `7,921,904` | `d055bf6c77b61d0cd85337b3287dbbcddd4af914a6d4185d4b9ed63fca5554e2` | `system-dynamic-libSystem` | `/usr/lib/libSystem.B.dylib` |
| `windows-x86_64` | `pe-x86_64` | `5,769,728` | `541c3c011bba189fb586990ced471faf06862115dc35e51e459aaaa1376cd991` | `msvc-static-libcmt (/MT)` | `ADVAPI32.dll`, `KERNEL32.dll`, `SHELL32.dll`, `bcrypt.dll`, `dbghelp.dll` |

---

## 3. Remote Tag & Legal Parity Audit (`--verify-remote`)

Executed on a clean `core.autocrlf=false` checkout of tag `v0.3.4` (`159c185ae36eb7c54c5badf15726b869983b6f3f`) **before** `moon publish`:

```sh
git checkout v0.3.4
python3 scripts/release_audit.py --verify-remote --json
```

- **Result**: **5/5 audits passed** (`allow_dirty = false`, `head_archive_file_count = 248`, `zip_entry_count = 139`, all 9 version sites verified, all 10 `.mbti` files unchanged, and `audit_5_remote_tag_legal_urls` verified remote tag `v0.3.4` commit `159c185ae36eb7c54c5badf15726b869983b6f3f` and all 15 legal files `LICENSE`, `NOTICE`, and 13 `LICENSES/*.txt` byte-for-byte).

---

## 4. Live `mooncakes.io` Zero-Cache Consumption Verification

Published from the clean `v0.3.4` tag checkout (`moon publish` -> `200 OK`) and immediately verified from a fresh zero-cache isolated `MOON_HOME` (empty `registry/`, zero `credentials*.json`, no `moon.work`):

```sh
python3 -O scripts/verify_registry_consumer.py --registry 0.3.4 --json
```

| Field | Verified Value |
| --- | --- |
| **Registry Package** | [`BigSaltyMan/cuesmith@0.3.4`](https://mooncakes.io/docs/BigSaltyMan/cuesmith) |
| **Index Timestamp (UTC)** | `2026-12-16T10:34:37.026870+00:00` |
| **Index License / Yanked** | `Apache-2.0` / `yanked = false` |
| **Index Checksum == Downloaded ZIP SHA-256** | `196742c152e0f0855d0e8904821266001cfe491152d8a5dbab4ee6705a7b07d3` (`1,209,232` bytes) |
| **Unpacked `.mooncakes` vs. ZIP Byte Parity** | `139/139` files exact SHA-256 match, zero symlinks/reparse points |
| **Consumer Build & Probe Targets (`--deny-warn`)** | `wasm-gc, js, native` (root facade `vet_json`+`export_json`, `modsys` graph, `compat` SARIF 2.1.0, `trim` self-proof, `lsp` `initialize`+`hover`, `cli` `version == "cuesmith 0.3.4"`) |
