# Editor LSP Setup (`editor-lsp`)

CueSmith ships a zero-dependency **LSP 3.17** language server built into the native CLI (`cuesmith lsp`) communicating over `stdio` using JSON-RPC 2.0 `Content-Length` framing.

## 1. Build the Native CLI

From the repository root, build the release `cuesmith` binary:

```sh
python scripts/build_cli.py
```

This produces:

- **Linux / macOS**: `_build/native/release/build/cmd/cuesmith/cuesmith`
- **Windows**: `_build/native/release/build/cmd/cuesmith/cuesmith.exe`

Add the build output directory (or a copy of the binary) to your `PATH` so editors can invoke `cuesmith lsp`, or set the binary path explicitly in your editor configuration below.

Verify the binary works:

```sh
cuesmith --help
```

## 2. Supported LSP 3.17 Capabilities

`cuesmith lsp` implements **11** core LSP 3.17 capability groups:

1. **`textDocument/publishDiagnostics`** — Live syntax, module-resolution, and CUE evaluation diagnostics on `didOpen`, `didChange` (full and incremental UTF-16 edits), and `didSave`; diagnostics are cleared on `didClose`, and edits re-publish diagnostics for open sibling files in the same package.
2. **`textDocument/hover`** — Markdown hover cards showing declaration kind (`!` / `?`), evaluated lattice value, default value (when present), and adjacent `//` doc comments.
3. **`textDocument/definition` & `textDocument/references`** — Navigation and reference search within a file, across files in the same package, and across `cue.mod` package imports (respecting `context.includeDeclaration`).
4. **`textDocument/documentSymbol`** — Hierarchical `DocumentSymbol` outline for definitions, hidden fields, `let` bindings, and concrete fields.
5. **`workspace/symbol`** — Case-insensitive workspace-wide `#Def`, `_hidden`, and top-level symbol search across open documents and `cue.mod` packages (`SymbolInformation[]`, capped at `200` results).
6. **`textDocument/completion`** — Context-aware completions for all 22 pure CUE `v0.12.1` stdlib packages (337 symbols, including `strings.`, `list.`, `math.`, `math/bits.`, `struct.`, `encoding/json.`, `encoding/yaml.`, `encoding/base64.`, `encoding/hex.`, `encoding/csv.`, `net.`, `time.`, `regexp.`, `strconv.`, `path.`, `crypto/*`, `uuid.`, `html.`), imported user packages, unfilled schema fields (annotated with `!` / `?`), local definitions, built-in types, and keywords.
7. **`textDocument/formatting`** — Comment-preserving canonical CUE formatting (`@syntax.format`) returning full-document edits when changes are needed.
8. **`textDocument/codeAction`** — Proof-verified `"Trim redundant fields"` quick-fix / source action (only offered when trimming changes the source and preserves semantics) plus `"Format CUE document"` when unformatted.
9. **`textDocument/inlayHint`** — Range-filtered inline hints showing resolved defaults (`= ...`) or evaluated/constrained values (`: ...`) for computed, referenced, defaulted, or schema-constrained fields.
10. **`textDocument/prepareRename` & `textDocument/rename`** — Two-phase safe rename guard and atomic cross-file `WorkspaceEdit` (`changes` or versioned `documentChanges`) across same-package and `cue.mod` cross-package references.
11. **`textDocument/semanticTokens/full` & `textDocument/semanticTokens/range`** — Relative delta-encoded semantic token arrays using the fixed 12-type / 4-modifier legend (`namespace`, `type`, `struct`, `property`, `variable`, `function`, `keyword`, `string`, `number`, `operator`, `comment`, `decorator`) with UTF-16 surrogate-pair accuracy and `MAX_SEMANTIC_TOKENS = 50000` budget.

## 3. Multi-File `cue.mod` Support

When a workspace contains `cue.mod/module.cue`:

- `cuesmith lsp` resolves package directories and cross-package imports automatically using `cue.mod`.
- Unsaved in-memory editor buffers (`didOpen` / `didChange`) are overlaid on top of on-disk workspace files, so editing a shared schema in one file immediately updates diagnostics, hover, go-to-definition, references, completion, and `trim` code actions across open sibling files without saving first.
- Single `.cue` files outside a `cue.mod` module are also supported with full evaluation, formatting, trimming, and stdlib completion.

## 4. VS Code Setup

Copy the settings relevant to your installed extension from [`vscode/settings.json`](./vscode/settings.json) into your project's `.vscode/settings.json` (or User Settings):

- **CUE extension (`cuelangorg.vscode-cue`)**: Uses `"cue.cueCommand": "cuesmith"`, which invokes `cuesmith lsp`.
- **Generic LSP client (`glspc` or `lsp_generic_client`)**: Explicitly invokes `cuesmith` with `["lsp"]` for language ID `cue`.

If `cuesmith` is not on your `PATH`, replace `"cuesmith"` with the full path to `_build/native/release/build/cmd/cuesmith/cuesmith` (or `.exe` on Windows).

## 5. Neovim Setup (0.10+ / 0.11+)

Load [`neovim/cuesmith_lsp.lua`](./neovim/cuesmith_lsp.lua) from your `init.lua`:

```lua
dofile("/path/to/cuesmith/examples/editor-lsp/neovim/cuesmith_lsp.lua")
```

Or copy the snippet into `~/.config/nvim/lua/cuesmith_lsp.lua` and `require("cuesmith_lsp")`.

- **Neovim 0.11+**: Uses native `vim.lsp.config("cuesmith", ...)` and `vim.lsp.enable("cuesmith")` with `root_markers = { "cue.mod", ".git" }`.
- **Neovim 0.10**: Automatically falls back to `vim.lsp.start` in a `FileType` (`cue`) autocmd using `vim.fs.root`.
- **Custom binary path**: Set `CUESMITH_BIN=/path/to/cuesmith` in your environment if `cuesmith` is not on `PATH`.

## 6. Protocol Session Reference & Automated E2E Verification

See [`../../testdata/lsp/basic_session.json`](../../testdata/lsp/basic_session.json) for a canonical JSON-RPC 2.0 / LSP 3.17 session walkthrough (`initialize` through `exit`).

Run the full native LSP 3.17 end-to-end test suite and editor example verification from the repository root:

```sh
# Full native `cuesmith lsp` E2E suite (framing, all 11 capabilities, UTF-16, resource guardrails)
python3 scripts/test_lsp_e2e.py

# Editor config validation + live 10-step replay of testdata/lsp/basic_session.json (plus all other examples)
python3 scripts/test_examples.py
```

On Windows PowerShell, substitute `python` for `python3`.
