# CueSmith (`BigSaltyMan/cuesmith`)

[English](https://github.com/BigSaltyMan/cuesmith/blob/master/README.md) | **简体中文**

**[CUE (Configure, Unify, Execute)](https://cuelang.org/)** 的纯 MoonBit（`moonc >= 1.0.0-rc3`）实现——基于数学值格（Value Lattice）的配置、校验与数据约束语言工具链，除 `moonbitlang/core` 外**零外部库依赖**，完整支持 `wasm`、`wasm-gc`、`js` 与 `native` 目标。

> **CueSmith 源码候选 `v0.3.5`（尚未发布），当前公开版本仍为 `v0.3.4`**
>
> 本地源码请按下方开发说明使用 `moon.work`；公开安装、下载及 Web IDE 入口仍指向现有发布。下方许可证链接预留给正式 `v0.3.5` 标签，当前尚不可访问时，请以本候选源码及候选发行包内的 `LICENSE`、`NOTICE`、`LICENSES/` 文件为准。
>
> 先前冻结候选（原生 SHA-256 `04f4ff2fc8d182023afd92a8157e624841f6bb94cf4de5eb5c3337b8bad2a8eb`）在固定 30,000 条语料中，与 CUE v0.12.1 的接受/拒绝判定和成功 JSON 值一致；仍保留诊断差异与 46 个无效生成器关系，不代表完整 CUE 兼容。
>
> 分发入口：MoonBit 库见 [mooncakes.io](https://mooncakes.io/docs/BigSaltyMan/cuesmith)（`moon add BigSaltyMan/cuesmith`），四平台预编译原生 CLI 归档见 [GitHub Releases](https://github.com/BigSaltyMan/cuesmith/releases)，零后端在线 Web IDE 见 [bigsaltyman.github.io/cuesmith](https://bigsaltyman.github.io/cuesmith/)。`v0.3.4` 提供增量/规范 `FrameReader` 分帧、`workspace_roots` 限定 `16 MiB` `textDocument/references` 请求预算、双层 Token+AST `WorkspaceScanBudget` 与根目录缓存清单、迭代 `And` 链去重与嵌入缓存（LSP `rename` 较 `v0.3.3` 提速 **1.06x–1.37x**）、线性内存 2 行滚动 DP `@embed(glob=...)`、有界 LSP 格式化与 Studio compat 输出、统一 CLI 退出码、2 个新独立三端 MoonBit 库示例（`lib-modsys-graph`、`lib-schema-diff`，共 9 个示例）、`scripts/verify_registry_consumer.py`（`--candidate` 与零缓存 `--registry`）及脱敏 20 轮基准数据（[`testdata/benchmarks/v0.3.4.json`](https://github.com/BigSaltyMan/cuesmith/blob/master/testdata/benchmarks/v0.3.4.json)），并保持全部 10 个库包 **`.mbti` 零漂移**。全部 10 个纯库包覆盖 `wasm-gc`/`js`/`native` 三端（核心包同时通过 `wasm`；各目标测试数不同是因为 `native` 额外包含 `cmd/cuesmith` C11 垫片测试、`js` 额外包含 `cmd/studio` Web IDE 测试），差分预言机共 **357** 条向量（**334** 条 `common` 严格对齐 `cue v0.12.1` + **23** 条 `cuesmith_ext`，`0` 条 `known_diff`）。

---

## 为什么选择 CueSmith？

| 核心能力 | 单文件 CUE 移植 | 官方 Go `cue` CLI | CueSmith (`BigSaltyMan/cuesmith`) |
| --- | --- | --- | --- |
| **运行时与构建目标** | 单一目标脚本 / 玩具解析器 | Go 运行时（无零依赖 MoonBit `wasm-gc`/JS 嵌入库） | **纯三端 MoonBit（`wasm-gc` / `js` / `native`）**——全部 10 个库包零 C 依赖（仅 `moonbitlang/core`） |
| **模块系统与依赖图** | 仅单文件 | 完整 `cue.mod` 求值（无内置 Mermaid/DOT/JSON 图） | **沙箱化 `cue.mod` + `:pkg` 导入 + `@embed` + `cuesmith graph`**（`mermaid` / `dot` / `json` + `--include-stdlib`） |
| **等价自证 `trim`** | 不支持 | `cue trim`（仅 Go 工具；无 MoonBit 库 API） | **`cuesmith trim` + 强制裁剪后等价自证**（重解析 + 重求值 + 双向 `subsumes` 证明） |
| **跨格式 Schema Diff** | 不支持 | 分散 `vet`/`export`；无内置跨格式 CI 门禁 | **OpenAPI 3.0/3.1 + JSON Schema + CUE `diff-schema`**，直接输出 **Markdown PR 摘要与 SARIF 2.1.0**（`--fail-on-breaking`） |
| **LSP 3.17 与零后端 IDE** | 无 | Go `cue lsp`（仅原生） | **单一纯 MoonBit 11 能力 LSP 3.17 内核**，同时驱动原生 `cuesmith lsp`（VS Code / Neovim）与离线 Web Worker IDE |
| **正则安全与预言机对齐** | 宿主正则 / 零散测试 | 参考实现（`cue v0.12.1`） | **线性时间 Thompson NFA + UCD 16.0.0**（零 ReDoS）+ **357 条差分预言机**（`334/334` `common` 对齐 `cue v0.12.1`，`0` `known_diff`） |

---

## 在线试用 — 零后端浏览器 Web IDE

直接打开 **[https://bigsaltyman.github.io/cuesmith/](https://bigsaltyman.github.io/cuesmith/)**（内置 EN / 中文切换，零后端、零 CDN），在浏览器隔离 Module Web Worker 中纯客户端运行 `lsp/`、`modsys/`、`trim/` 与 `compat/`：

- **多文件 `cue.mod` IDE**：实时 LSP 3.17 诊断、语义着色叠加层、悬停、跨文件 `definition`/`references`、`Ctrl+Shift+O` 工作区符号、`F2` 原子跨文件 `rename`、等价自证 `trim`，以及交互式 SVG/Mermaid/DOT/JSON 包依赖图。
- **跨格式 Schema Diff 与 SARIF 2.1.0**、**实时 `vet` 与导出**、**5 状态值格收敛检视器**，以及 **JSON Schema ↔ CUE 与 4 组护栏压测预设**。

![CueSmith Web IDE — 多文件 LSP 3.17、等价自证裁剪与依赖图](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/assets/web-ide-ide.png?raw=true)

![CueSmith Web IDE — 跨格式 OpenAPI Schema Diff 与 SARIF 2.1.0 审计](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/assets/web-ide-compat.png?raw=true)

---

## 下载 CLI 或安装 MoonBit 库

### 预编译原生 CLI（`linux-x86_64`、`linux-arm64`、`macos-arm64`、`windows-x86_64`）

从 [GitHub Releases](https://github.com/BigSaltyMan/cuesmith/releases) 获取零外部运行时依赖的预编译包（附 `SHA256SUMS` 与 `build-info.json`），四平台下载、校验与安装步骤详见 [`docs/cli-install.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli-install.md)。

也可在本地源码检出直接构建（仅需 Python 3 标准库）：

```sh
# Linux / macOS
BIN="$(python3 scripts/build_cli.py)"
```

```powershell
# Windows (PowerShell)
$BIN = (python scripts/build_cli.py).Trim()
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $BIN -PathType Leaf)) {
  throw "build_cli.py failed: $BIN"
}
```

### MoonBit 库安装（`mooncakes.io`）

直接从 [mooncakes.io](https://mooncakes.io/docs/BigSaltyMan/cuesmith) 安装最新已发布版本：

```sh
moon add BigSaltyMan/cuesmith
```

如需基于当前本地源码开发联调，可通过 `moon.work` 关联本仓库并在 `moon.mod` 中声明 `BigSaltyMan/cuesmith@0.3.5`（3 个独立可运行 MoonBit 库示例见 [`examples/basic-vet`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/basic-vet)、[`examples/lib-modsys-graph`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/lib-modsys-graph) 与 [`examples/lib-schema-diff`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/lib-schema-diff)），再在包的 `moon.pkg` 中引入：

```text
import {
  "BigSaltyMan/cuesmith",
}
```

Mooncakes 发布包完整包含 **10** 个纯三端库包（`BigSaltyMan/cuesmith`、`syntax`、`eval`、`modsys`、`trim`、`codec`、`builtins`、`compat`、`lsp`、`cli`，均锁定 `.mbti` 接口），并排除 `cmd/` 宿主胶水代码。

---

## 30 秒旗舰 CLI 速览

完整子命令参数、退出码与 `--json` 协议详见 [`docs/cli.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli.md)。以下示例直接使用上方源码构建得到的 `BIN` / `$BIN`（若已将 `cuesmith` 加入 `PATH`，也可直接替换为 `cuesmith`）：

```sh
# 1. 跨格式 OpenAPI 兼容性报告（Markdown PR 摘要）
"$BIN" diff-schema --format markdown examples/schema-compat-gate/openapi-v1.yaml examples/schema-compat-gate/openapi-v2.yaml

# 2. 语义等价自证裁剪冗余具体字段（可见 unified diff；Bash / POSIX sh）
printf '#Server: { host: string | *"127.0.0.1", port: int | *8080 }\nsrv: #Server & { host: "127.0.0.1", port: 9090 }\n' | "$BIN" trim --diff -
# Windows PowerShell 等价命令（使用上方 $BIN）：
# "#Server: { host: string | *`"127.0.0.1`", port: int | *8080 }`nsrv: #Server & { host: `"127.0.0.1`", port: 9090 }`n" | & $BIN trim --diff -

# 3. 模块包依赖图可视化（Mermaid / Graphviz DOT / RFC 8259 JSON）
"$BIN" graph --format mermaid examples/multi-pkg-mod/app
```

预期失败的 SARIF 2.1.0 CI 门禁（写出到临时目录避免污染仓库根目录；检测到破坏性变更时会先原子写出 SARIF，再按预期以退出码 `1` 拦截）：

```sh
"$BIN" diff-schema --format sarif --fail-on-breaking -o "${TMPDIR:-/tmp}/cuesmith-compat.sarif" examples/schema-compat-gate/schema-v1.cue examples/schema-compat-gate/schema-v2.cue
```

纯 MoonBit LSP 3.17 语言服务器（基于二进制 JSON-RPC 2.0 `stdio` 的常驻服务，由 VS Code / Neovim 等编辑器拉起，请勿在交互终端中裸跑期待退出，配置见 [`examples/editor-lsp`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/editor-lsp)；可用 `--help` 做快速无阻塞冒烟）：

```sh
"$BIN" lsp --help
```

---

## MoonBit 库快速上手

下方两个示例函数由 [`scripts/test_docs_examples.py`](https://github.com/BigSaltyMan/cuesmith/blob/master/scripts/test_docs_examples.py) 在 CI 中原样抽取并在 `wasm-gc`、`js`、`native` 三端编译运行校验。

### 1. 校验 JSON / YAML（`vet_json`、`vet_yaml`）并导出统一配置（`export_json`、`export_yaml`）

```moonbit
///|
fn demo_vet_and_export() -> Unit {
  let schema =
    #|import (
    #|  "net"
    #|  "time"
    #|)
    #|
    #|#Server: {
    #|  host:    net.IPv4 | *"127.0.0.1"
    #|  port:    int & >=1 & <=65535 | *8080
    #|  timeout: time.Duration | *"30s"
    #|  env:     "dev" | "staging" | "prod" | *"dev"
    #|  tls?:    bool
    #|}
    #|
    #|server: #Server

  let json_data =
    #|{"server": {"port": 8443, "env": "prod"}}

  match @cuesmith.vet_json(schema, json_data) {
    Ok(val) => println(@cuesmith.format_value(val))
    Err(errs) =>
      for err in errs {
        println(err.format())
      }
  }

  let yaml_data =
    #|server:
    #|  host: 10.0.0.10
    #|  port: 8080
    #|  timeout: 1m

  match @cuesmith.vet_yaml(schema, yaml_data) {
    Ok(val) => println(@cuesmith.format_value(val))
    Err(errs) =>
      for err in errs {
        println(err.format())
      }
  }

  let prod_overlay =
    #|server: {
    #|  host: "10.0.1.25"
    #|  env:  "prod"
    #|}

  match @cuesmith.export_json([schema, prod_overlay], indent=2) {
    Ok(json_text) => println(json_text)
    Err(errs) =>
      for err in errs {
        println(err.format())
      }
  }

  match @cuesmith.export_yaml([schema, prod_overlay]) {
    Ok(yaml_text) => println(yaml_text)
    Err(errs) =>
      for err in errs {
        println(err.format())
      }
  }
}
```

### 2. 格式化 CUE（`format`）、导入 JSON Schema（Draft-07/2020-12）与导出 Draft 2020-12（`import_json_schema`、`export_json_schema`）

```moonbit
///|
fn demo_format_and_schema() -> Unit {
  let raw_cue =
    #|// 服务端口约束
    #|#Port:int&>=1&<=65535
    #|port:#Port| *8080

  match @cuesmith.format(raw_cue) {
    Ok(formatted) => println(formatted)
    Err(err) => println(err.message())
  }

  let json_schema =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "object",
    #|  "required": ["name", "replicas"],
    #|  "additionalProperties": false,
    #|  "properties": {
    #|    "name": { "type": "string", "minLength": 3, "pattern": "^[a-z][a-z0-9-]*$" },
    #|    "replicas": { "type": "integer", "minimum": 1, "maximum": 50 }
    #|  }
    #|}

  match @cuesmith.import_json_schema(json_schema, def_name="#Service") {
    Ok(cue_schema) => {
      println(cue_schema)
      match
        @cuesmith.export_json_schema(cue_schema, def_name="#Service", indent=2) {
        Ok(roundtrip_json) => println(roundtrip_json)
        Err(errs) =>
          for err in errs {
            println(err.format())
          }
      }
    }
    Err(errs) =>
      for err in errs {
        println(err.format())
      }
  }
}
```

### 顶层 API 速览（`cuesmith.mbt`）

| API 分组 | 导出函数 |
| --- | --- |
| **语法与格式化** | `tokenize`、`parse`、`parse_expr`、`format`、`format_value` |
| **求值与模块图** | `eval`、`eval_all`、`eval_module_package`、`eval_memory_module`、`dep_graph_package`、`dep_graph_memory`、`format_dep_graph_{mermaid,dot,json}` |
| **校验与编解码** | `vet`、`vet_json`、`vet_yaml`、`vet_json_schema(..., external_resources?, assert_content?, assert_format?)`、`export_json`、`export_yaml` |
| **Schema 互操作** | `import_json_schema(schema_json, def_name?, limits?, external_resources?)`、`import_openapi_schemas`、`export_json_schema` |
| **包含、裁剪与兼容** | `subsumes`、`trim`、`trim_against_schema`、`diff_schema`、`diff_schema_values`、`format_compat_{text,json,markdown,sarif}` |

---

## 核心架构、能力与边界

```text
  syntax ─► eval ─┬─► codec    ─┬─► compat ──┐
                  ├─► builtins ─┼─► modsys ──┼─► trim ──► lsp ──► cli ──┬─► cmd/cuesmith (原生二进制 + C11 I/O)
                  └─────────────┴────────────┴──────────────────────────┴─► cmd/studio   (浏览器 JS ESM)
                                   ▲
                    BigSaltyMan/cuesmith (顶层门面: cuesmith.mbt)
```

- **CUE 语法与值格引擎（`syntax`、`eval`）**：精确 `BigInt` 与 34 位半数远离零十进制 `Decimal`、AND-of-ORs 结构体封闭性、析取默认代数、两阶段推导式、外层安全环检测、值格 `subsumes`，以及基于 UCD 16.0.0 的线性时间 RE2 风格 Thompson NFA / PikeVM 正则引擎。
- **100% 纯 CUE `v0.12.1` 标准库（`builtins`）**：全部 **9** 个全局内置函数与全部 **22/22** 个纯标准库包（**`337/337` 导出符号**，详见 [`docs/builtins.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/builtins.md)）。
- **JSON、YAML 1.2、JSON Schema 与 OpenAPI 3.0/3.1（`codec`）**：严格 RFC 8259 JSON、YAML 1.2 Core Schema（锚点/别名、`<<` 合并键、多文档流、非字符串/显式 `?` 标量键）、直接 JSON Schema 校验（Draft 2020-12 根套件 `1,302/0/0`、Draft-07 根套件 `929/0/0`，以及启用 `--format-assertion` 时的 `optional/format` `890/0/0` 与 `809/0/0`，全 20 种格式含 UCD 16.0.0 IDNA 2008、离线自定义 `$schema`/`$vocabulary`、显式离线 `external_resources?`）、Draft-07/2020-12 导入、无损 Draft 2020-12 导出，以及 OpenAPI 3.0/3.1 单向导入。
- **沙箱模块、`trim`、`compat` 与 11 能力 LSP 3.17（`modsys`、`trim`、`compat`、`lsp`）**：`cue.mod` + `:pkg` + `@extern(embed)` + 依赖图；等价自证 `trim`；跨格式 `diff-schema`（`CS001`–`CS022`、Markdown PR 与 SARIF 2.1.0）；完整 11 能力 LSP 3.17（`publishDiagnostics`、`hover`、`definition`、`references`、`documentSymbol`、`workspace/symbol`、`completion`、`formatting`、`codeAction`、`inlayHint`、`prepareRename`/`rename`、`semanticTokens/full` 与 `range`）。
- **文档与示例导航**：[`docs/architecture.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/architecture.md) · [`docs/language-support.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/language-support.md) · [`docs/cli.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli.md) · [`docs/cli-install.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli-install.md) · [`docs/builtins.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/builtins.md) · [`docs/benchmarks.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/benchmarks.md) · [`docs/contest-acceptance.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/contest-acceptance.md) · [`examples/`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples)（9 个端到端验证示例目录，含 3 个独立可运行 MoonBit 库示例：`basic-vet`、`lib-modsys-graph`、`lib-schema-diff`）。

---

## 验收复现与性能摘要

### 一键验收入口

使用验收编排脚本快速复现（完整 11 项验收自查、6 项评优信号与公开渠道验证见 [`docs/contest-acceptance.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/contest-acceptance.md)）：

```sh
# 评委快速复现（~1–2 分钟）：fmt/info/.mbti、wasm-gc 单测、原生 CLI 构建 + CLI/LSP E2E、全 9 示例（3 个库示例跑 wasm-gc；Web IDE 静态检查）、wasm-gc Quickstart、357 条预言机（自动检测 PATH 中的 cue，未安装则跑 self）
python3 scripts/acceptance.py --quick

# 完整发布级验收：四目标全量单测、三端 Quickstart 与 3 个库示例、完整 Web IDE Node 测试、预言机（自动检测 PATH 或手动传入 --cue-bin <path>）与严格 release_audit.py
python3 scripts/acceptance.py --full --json
```

### 20 轮实测基准摘要（`Windows-11 AMD64`，`warmup=3`，`runs=20`）

完整环境元数据、64 位二进制 SHA-256、全部 9 组 LSP 数据、峰值工作集、脱敏基准统计结果 JSON（[`testdata/benchmarks/v0.3.4.json`](https://github.com/BigSaltyMan/cuesmith/blob/master/testdata/benchmarks/v0.3.4.json)）与方法说明详见 [`docs/benchmarks.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/benchmarks.md)。下表加速比统一采用 `基线中位数 / CueSmith 中位数`（`> 1.00x` 表示 CueSmith 更快）。

| 基准项 | 工作负载 | `cuesmith 0.3.4` 中位 / P95 | 基线对比与加速比 | 核验与说明 |
| --- | --- | ---: | ---: | --- |
| **CLI**（`scripts/bench.py`） | `eval`（`./app` -> JSON） | **32.68** / 33.64 ms | `cue v0.12.1`：50.87 ms（**快 1.56x**） | 全 20 轮稳定性 + 精确 `Decimal` JSON 语义等价校验 |
| **CLI**（`scripts/bench.py`） | `vet`（`./app`） | **32.33** / 35.45 ms | `cue v0.12.1`：51.13 ms（**快 1.58x**） | 全 20 轮同输入退出语义一致性校验 |
| **CLI**（`scripts/bench.py`） | `fmt -`（stdin） | **27.75** / 43.76 ms | `cue v0.12.1`：46.10 ms（**快 1.66x**） | 有效性、双向交叉解析、幂等性与 3×2 语义等价校验 |
| **LSP**（`scripts/bench_lsp.py`） | `standard` 500 文件 `rename`（501 处） | **484.50** / 509.42 ms | `v0.3.3`：522.64 ms（**快 1.08x**） | 峰值工作集 64.73 MiB vs 84.36 MiB（`-23.3%`，源码 0.10 MiB） |
| **LSP**（`scripts/bench_lsp.py`） | `risk-dense` 500 文件 `rename`（501 处） | **742.72** / 774.57 ms | `v0.3.3`：783.79 ms（**快 1.06x**） | 峰值工作集 118.08 MiB vs 141.50 MiB（`-16.6%`，源码 0.23 MiB） |
| **LSP**（`scripts/bench_lsp.py`） | `large-source` 500 文件 `rename`（2.89 MiB） | **7,363.14** / 8,324.82 ms | `v0.3.3`：9,013.95 ms（**快 1.22x**） | `>16 MiB` 拒绝 `-32803`；峰值工作集 1,377.34 MiB（历史 `v0.3.2` 拒绝 `-32803`） |

---

## 安全策略、许可证与第三方声明

- **安全策略与信任边界**：详见 [`SECURITY.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/SECURITY.md)（CLI no-follow 读取与原子写、离线默认 JSON Schema 与 `modsys` 沙箱、LSP 会话与工作区预算、逻辑预算与 OS 内存差异披露及 `SHA256SUMS` 校验范围）。

> **版本引用说明**：下方绝对许可与声明链接指向已发布的 `v0.3.4` 标签。当前检出源码采用更新的 RC3 工具链及本地版权声明，标签所附文件仍是历史 RC1 记录。核对已发布版本时请先 `git checkout v0.3.4`，再运行 `scripts/release_audit.py --verify-remote`；不要将未发布的当前候选与旧标签混同。

- **CueSmith** 基于 [Apache License, Version 2.0](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSE) 开源；依据 Apache-2.0 第 4(d) 条编写的分章节第三方版权声明、适用许可正文、免责条款与分产物映射全文见 [`NOTICE`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/NOTICE)。
- **Unicode UCD 16.0.0（`Unicode-3.0`）**：[`eval/regex_unicode.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/eval/regex_unicode.mbt)（`scripts/gen_regex_unicode.py`）、[`builtins/strings.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/builtins/strings.mbt)（`str_lower_ranges`、`str_upper_ranges`、`str_char_to_title`、`str_is_space`）、[`builtins/strconv.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/builtins/strconv.mbt)（`scv_cat_c_ranges`、`scv_is_non_ascii_zs`）与 [`codec/json_schema_idna_tables.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/codec/json_schema_idna_tables.mbt)（`scripts/gen_idna_unicode.py`）派生查找表遵循 [Unicode License v3（`Unicode-3.0`）](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/Unicode-3.0.txt)（官方原文：[`unicode.org/license.txt`](https://www.unicode.org/license.txt)）。
- **WHATWG HTML Living Standard（`BSD-3-Clause`）**：[`builtins/html_entities.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/builtins/html_entities.mbt)（`scripts/gen_html_entities.py`，对齐 CUE `v0.12.1` / Go `html/entity.go`）的命名实体表与 [`builtins/html.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/builtins/html.mbt) 的 `html_win1252_table`（`#numeric-character-reference-end-state`）遵循 [WHATWG BSD 3-Clause 许可](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/WHATWG-BSD-3-Clause.txt)。
- **JSON Schema 官方元 Schema（`BSD-3-Clause`）**：[`codec/json_schema_metaschema.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/codec/json_schema_metaschema.mbt) 中逐字嵌入的 10 份固定快照 Draft-07（`567f768506aaa33a38e552c85bf0586029ef1b32`）与 Draft 2020-12（`601a66c8b0f25246bf0e1fb488c5b5f030a79b72`）官方元 Schema（上游 `json-schema-org/json-schema-spec` 双许可 `BSD-3-Clause OR AFL-3.0`）按 [JSON Schema BSD 3-Clause 许可](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/JSON-Schema-BSD-3-Clause.txt) 分发。
- **JSON Schema Test Suite 测试向量与夹具（`MIT`）**：固定提交 `55719286` 的测试向量与改编夹具分布在 [`codec/json_schema_wbtest.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/codec/json_schema_wbtest.mbt)（168 条格式向量 + 改编 `metaschema-*.json`/`ref.json` URN）、[`codec/json_schema_test.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/codec/json_schema_test.mbt)、[`cli/cli_test.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/cli/cli_test.mbt) 与 [`scripts/test_cli_native.py`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/scripts/test_cli_native.py)（仅 Git 源码），均保留 [JSON Schema Test Suite MIT 许可](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/JSON-Schema-Test-Suite-MIT.txt)（仅测试源码，不编入发行二进制）。
- **Go 标准库 / Google UUID / Sun fdlibm（1993 & 2004） / Cephes 派生辅助函数**：[`builtins/html.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/builtins/html.mbt) 中的 `html_unescape_entity`（`src/html/escape.go`）、[`builtins/net_time_regexp.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/builtins/net_time_regexp.mbt) 中的 `net_split_host_port`/`net_should_escape_url`/`net_url_unescape_bytes`/`net_check_url_escapes`/`net_validate_url`/`tm_fmt_frac`/`tm_format_duration`（`src/net/ipsock.go`、`src/net/url/url.go`、`src/time/time.go`）、[`builtins/uuid.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/builtins/uuid.mbt) 中的 `uuid_parse_bytes`（`google/uuid` v1.6.0）与 [`builtins/math_struct.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/builtins/math_struct.mbt) 中的 `mth_ln`/`mth_exp`/`Jacobi`/`Frexp`/`Ilogb`/`Mod`/`Remainder`/`Erf`/`Erfc`/`Gamma` 辅助实现保留 [Go BSD 3-Clause 许可](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/Go-BSD-3-Clause.txt)、[Google UUID BSD 3-Clause 许可](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/Google-UUID-BSD-3-Clause.txt)、[Sun fdlibm 1993 声明](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/fdlibm-Sun.txt)、[Sun fdlibm 2004 声明](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/fdlibm-Sun-2004.txt) 与 [Cephes 声明](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/Cephes-Moshier.txt)。
- **编译期 `moonbitlang/core`、MoonBit 原生运行时与平台运行库**：当前源码的 CLI 与 Web IDE 发布构建统一采用 SHA-256 锁定工具链 `1.0.0-rc3+59b6157b9`（`scripts/install_moonbit_pinned.py`）并通过 CLI 本地构建清单、独立发行资产 `build-info.json` 与 Web IDE 内置 `build-manifest.json` 记录对应产物的摘要及构建信息。原生 CLI 静态编入 `moonbitlang/core`（Apache-2.0 + [`LICENSES/MoonBit-Core-NOTICE.txt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/MoonBit-Core-NOTICE.txt)，含 native 与 wasm 目标选用的 Go 派生 `bigint/arith_wide.mbt`、`bigint/bigint_wide.mbt` 与 Ryu `double_ryu_nonjs.mbt`；JS Web IDE 使用 JS `bigint_js.mbt` 且不含 Ryu）并随附 [simdutf（`MIT`）](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/simdutf-MIT.txt)、[GCC libbacktrace（`BSD-3-Clause`）](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/libbacktrace-BSD-3-Clause.txt) 与 [Microsoft mimalloc v2.1.7（`MIT`）](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/mimalloc-MIT.txt) 许可，平台 C/OS 运行库（Windows MSVC `/MT` 静态 `libcmt.lib` 及系统 DLL、Linux/macOS 系统共享库与 `libgcc`/`compiler-rt`，检查 TinyCC 动态依赖）详见 `NOTICE` 第 9d 节。全部源码归档、CLI 归档与 Web IDE 静态包均随附并 SHA-256 核验 `LICENSE`、`NOTICE` 及全部 13 份 `LICENSES/*.txt`。 已发布的 v0.3.4 制品保留历史 RC1 构建记录；当前源码的声明见当前 `LICENSES/MoonBit-Core-NOTICE.txt`。
