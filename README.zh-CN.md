# CueSmith (`BigSaltyMan/cuesmith`)

[English](https://github.com/BigSaltyMan/cuesmith/blob/master/README.md) | **简体中文**

**[CUE (Configure, Unify, Execute)](https://cuelang.org/)** 的纯 MoonBit（`moonc >= 1.0.0-rc1`）实现——基于数学值格（Value Lattice）的配置、校验与数据约束语言工具链，除 `moonbitlang/core` 外**零外部库依赖**，完整支持 `wasm-gc`、`js` 与 `native` 三端目标。

> **发布状态（已发布基线：`v0.3.2` | 当前源码树：`v0.3.3` 发布候选）**
>
> [mooncakes.io](https://mooncakes.io/docs/BigSaltyMan/cuesmith)（`moon add BigSaltyMan/cuesmith`）与 [GitHub Releases](https://github.com/BigSaltyMan/cuesmith/releases/tag/v0.3.2) 最新公开发布基线为 **`v0.3.2`**（`2dd2c2e`），零后端在线 Web IDE 已部署至 [bigsaltyman.github.io/cuesmith](https://bigsaltyman.github.io/cuesmith/)。当前本地源码树为 **`v0.3.3` 发布候选**（实现大工作区 LSP 重命名 4 桶最小索引风险挂载优化与白盒等价性回归套件、新增 50/200/500 文件可复现 LSP 工作区基准 `scripts/bench_lsp.py`、加固 `examples/schema-compat-gate` SHA-256 校验 CI 门禁示例、同步 `examples/editor-lsp` 11 项 LSP 3.17 能力文档，并新增 `scripts/test_docs_examples.py` 在 CI 中原样编译运行中英文 README Quickstart）。本地四目标严格 `--frozen --deny-warn` 检查与单元测试（`wasm` **682/682**、`wasm-gc` **682/682**、`js` **709/709**、`native` **685/685**，10 个库包 `.mbti` 零漂移）、原生 CLI E2E、LSP 3.17 E2E、三端可执行 README Quickstart 校验、官方 `cue v0.12.1` 差分预言机（**`334/334`** `common` 一致通过 + **`23/23`** `cuesmith_ext` 自检通过、`0` `known_diff`、`357` 总向量）及 `release_audit.py`/`package_release.py` 发布审计脚本自测均已本地验证；最终候选提交尚须在干净检出中通过严格源码/许可审计（`Apache-2.0`、`Unicode-3.0`、`BSD-3-Clause`、`MIT`）与非预览 Web IDE 产物验收后方可打标发布 `v0.3.3`。

---

## 为什么选择 CueSmith？

| 核心能力 | 单文件 CUE 移植 | 官方 Go `cue` CLI | CueSmith (`BigSaltyMan/cuesmith`) |
| --- | --- | --- | --- |
| **运行时与构建目标** | 单一目标脚本 / 玩具解析器 | 依赖 Go 运行时（原生二进制 / Go-Wasm Playground；无零依赖 MoonBit `wasm-gc` / JS 库嵌入） | **纯三端 MoonBit（`wasm-gc` / `js` / `native`）**——全部 10 个库包零 C 运行时依赖（仅依赖 `moonbitlang/core`） |
| **模块系统与依赖图** | 仅单文件；无 `cue.mod` 支持 | 完整 `cue.mod` 求值（无内置 Mermaid/DOT/JSON 依赖图导出） | **沙箱化 `cue.mod` + `:pkg` 跨包导入 + `cuesmith graph`**（`mermaid` / `dot` / `json` + `--include-stdlib`） |
| **等价自证 `trim`** | 不支持 | `cue trim`（仅 Go 工具；无纯 MoonBit 库 API） | **`cuesmith trim` + 强制裁剪后等价自证**（重解析 + 重求值 + 双向 `subsumes` 证明） |
| **跨格式 Schema Diff 与 CI 门禁** | 不支持 | 分散调用 `vet`/`export`；无内置跨格式 `diff-schema` 门禁 | **OpenAPI 3.0/3.1 + JSON Schema + CUE `diff-schema`**，直接输出 **SARIF 2.1.0 与 Markdown PR 摘要** CI 门禁（`--fail-on-breaking`） |
| **LSP 3.17 与零后端 IDE** | 无 | Go `cue lsp`（仅原生进程；无浏览器 Web Worker IDE） | **单一纯 MoonBit LSP 3.17 内核**同时驱动原生 `cuesmith lsp`（VS Code / Neovim）与零后端 Web Worker **[CueSmith Web IDE](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/web-ide)** |
| **正则安全与差分预言机** | 宿主正则 / 零散测试 | 参考实现（`cue v0.12.1`） | **线性时间 RE2 风格 Thompson NFA + UCD 16.0.0**（含 `(?i)`/`(?m)`/`(?s)`/`(?U)`，零 ReDoS）+ **357 条差分预言机校验**（`334/334` `common` 对齐 `cue v0.12.1`、`23/23` `cuesmith_ext`、`0` `known_diff`） |

### 30 秒旗舰 CLI 速览

```sh
# 1. 跨格式 OpenAPI 兼容性报告（Markdown PR 摘要）
cuesmith diff-schema --format markdown examples/schema-compat-gate/openapi-v1.yaml examples/schema-compat-gate/openapi-v2.yaml

# 2. 语义等价自证裁剪冗余具体字段（可见 unified diff；Bash / POSIX sh）
printf '#Server: { host: string | *"127.0.0.1", port: int | *8080 }\nsrv: #Server & { host: "127.0.0.1", port: 9090 }\n' | cuesmith trim --diff -
# Windows PowerShell 等价命令：
# "#Server: { host: string | *`"127.0.0.1`", port: int | *8080 }`nsrv: #Server & { host: `"127.0.0.1`", port: 9090 }`n" | cuesmith trim --diff -

# 3. 模块包依赖图可视化（Mermaid / Graphviz DOT / RFC 8259 JSON）
cuesmith graph --format mermaid examples/multi-pkg-mod/app
```

预期失败的 SARIF 2.1.0 CI 门禁（检测到破坏性变更时会先原子写出 `compat.sarif`，再按预期以退出码 `1` 拦截）：

```sh
cuesmith diff-schema --format sarif --fail-on-breaking -o compat.sarif examples/schema-compat-gate/schema-v1.cue examples/schema-compat-gate/schema-v2.cue
```

纯 MoonBit LSP 3.17 语言服务器（基于二进制 JSON-RPC 2.0 `stdio` 的常驻服务，由 VS Code / Neovim 等编辑器拉起，不会在终端一次性退出）：

```sh
cuesmith lsp
```

### 10 包分层架构图

```text
  syntax ─► eval ─┬─► codec    ─┬─► compat ──┐
                  ├─► builtins ─┼─► modsys ──┼─► trim ──► lsp ──► cli ──┬─► cmd/cuesmith (原生二进制 + C11 I/O)
                  └─────────────┴────────────┴──────────────────────────┴─► cmd/studio   (浏览器 JS ESM)
                                   ▲
                    BigSaltyMan/cuesmith (顶层门面: cuesmith.mbt)
```

全部 **10** 个库包（`BigSaltyMan/cuesmith`、`syntax`、`eval`、`codec`、`builtins`、`modsys`、`trim`、`compat`、`lsp`、`cli`）均锁定 `.mbti` 公共接口并在 `wasm-gc`、`js`、`native` 三端通过检查与测试；原生 OS / 浏览器宿主胶水严格隔离在 `cmd/cuesmith` 与 `cmd/studio` 中（详见[架构设计指南](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/architecture.md)）。

---

## 核心特性

- **CUE 核心前端与保留注释格式化器（`syntax`）**
  - 支持 UTF-8 字节偏移位置信息的词法分析器（`tokenize`、`tokenize_with_comments`），CRLF 安全注释收集、十六/八/二进制字面量、`_` 数字分隔符、SI/IEC 单位后缀（`K`–`P`、`Ki`–`Pi`）、普通/多行/原始字符串与字节串、以及嵌套 `\(...)` 插值。
  - 核心递归下降解析器：严格兼容 JSON 超集、自动逗号插入、定义（`#Def`）、隐藏/可选/必填/动态/模式/别名字段、`let` 绑定、嵌入、省略号、结构体与列表推导式、全部 7 级二元运算符优先级，以及有界递归深度保护（`MAX_PARSE_DEPTH = 128`）。
  - 规范 `cue fmt` 风格格式化器（`@cuesmith.format`）：保留前导、行内、声明间与文件末尾注释，并验证严格幂等。
- **核心值格求值与封闭性引擎（`eval`）**
  - 满足交换律、结合律、幂等律的统一（Unification，`&`）：支持 `Top`（`_`）、携带 14 种结构化 `CueErrorKind` 及精确字段路径的 `Bottom`（`_|_`）、`null`、`bool`、任意精度 `BigInt` 整数、任意精度十进制 `Decimal` 浮点数（`34` 位有效数字半数远离零除法对齐 `cue v0.12.1`，`-0.0` 规范化为 `0.0`）、`string`、`bytes`、开放/封闭结构体、开放/封闭列表、带默认值（`*`）的析取（`|`）与延迟校验器。
  - 精确数值/字符串/字节串范围化简与矛盾检测、预定义数值范围别名（`uint`、`int8`..`int128`、`uint8`..`uint128`、`rune`、`float32`、`float64`）、AND-of-ORs 结构体封闭性传播、值格包含关系判定（`subsumes` / `subsumes_with_options` / `SubsumesOptions`，支持 `final_mode`、`ignore_closed`、离散 `Int` 区间归一化、保守正则包含检查与封闭性规则）、两阶段推导式求值、外层安全环检测，以及有界 `EvalLimits` 防 DoS 护栏。
- **语义等价自证裁剪引擎（`trim`）**
  - 自动移除由 Schema、默认值、模式约束或推导式蕴含的冗余具体字段，支持单文件、Schema+数据、多文件集及 `cue.mod` 多包目录（`trim_source`、`trim_against_schema`、`trim_sources`、`trim_package`、`unified_diff`、`TrimOptions`）。
  - 内置重复具体兄弟字段守卫（Duplicate Concrete Sibling Guard）、`#Def`/`_hidden`/`?`/`!`/`@attr`/`& {}` 保守保留规则、注释保留格式化，以及强制 fail-closed 的裁剪后重解析 + 重求值 + 双向等价自证（Post-Trim Equivalence Self-Proof）。
- **线性时间 RE2 风格 NFA 正则引擎（`UCD 16.0.0`）**
  - 纯 MoonBit Thompson NFA（`O(states * chars)`），杜绝指数级回溯 ReDoS；内置经 SHA-256 校验的 Unicode 16.0.0 数据表（`eval/regex_unicode.mbt`），支持 Simple Case Folding（`C+S`）、全部 37 个通用分类（30 个子类 + 7 个大类）及 `ASCII`/`Any`（共 39 个属性条目）、全部 171 个 Unicode 脚本、`\p{^...}` / `\P{^...}` 取反与 `(?i)`/`(?m)`/`(?s)`/`(?U)`（及 `(?-...)` / `(?flags:...)`）内联标志。
- **9 个全局内置函数与 22 个标准库包（`builtins`）**
  - 全局内置函数：`len`、`close`、`and`、`or`、`div`、`mod`、`quo`、`rem`、`matchN`。
  - 标准库包（全部 22 个纯 CUE `v0.12.1` 标准库包，**337/337（100.0%）符号对齐**，**全部 22/22 个包均达 100%**）：`strings`、`list`（含 `list.MatchN` 与自定义 `list.Sort`/`list.SortStable`/`list.IsSorted` 比较器结构体）、`math`、`math/bits`、`struct`、`regexp`（全部 11 个函数，含基于 PikeVM 的捕获组 `FindSubmatch`/`FindAllSubmatch`/`FindNamedSubmatch`/`FindAllNamedSubmatch`/`ReplaceAll`）、`encoding/json`、`encoding/yaml`、`encoding/base64`、`encoding/hex`、`encoding/csv`、`net`、`time`、`strconv`、`path`、`crypto/md5`、`crypto/sha1`、`crypto/sha256`、`crypto/sha512`、`crypto/hmac`、`uuid`、`html`。
- **校验、编解码器、JSON Schema 与 OpenAPI 3.0/3.1（`codec`）**
  - 严格 RFC 8259 JSON（`vet_json`、`export_json`）、YAML 1.2 Core Schema（支持锚点/别名 `&`/`*`、合并键 `<<`、原生多文档流 `---`/`...`、非字符串标量键与显式 `?` 标量映射键，对应 `vet_yaml`、`export_yaml`）、具体性检查（`check_concrete`）、规范值渲染（`format_value`）、**JSON Schema 直接校验通道**（`codec/json_schema_eval.mbt`、`codec/json_schema_format.mbt`、`codec/json_schema_idna.mbt`、`@cuesmith.vet_json_schema`、`cuesmith vet --schema-format json-schema [--content-assertion] [--format-assertion]`，已在 Draft 2020-12 根套件达到 **`1,302/0/0` (100%)**、Draft-07 根套件 **`929/0/0` (100%)**、Draft 2020-12 `optional/format` **`890/0/0` (100%)** 与 Draft-07 `optional/format` **`809/0/0` (100%)**，支持 Draft 2020-12 `unevaluatedProperties`/`unevaluatedItems` 全组合注解传播、`contentEncoding`/`contentMediaType`/`contentSchema` 默认注解语义与可选 `--content-assertion` 严格校验、`vocab/format-assertion` 及可选 `--format-assertion` / `assert_format=true` 下的**全部 20 种标准格式校验器**〔含基于 SHA-256 校验 Unicode 16.0.0 数据表的 IDNA 2008 / UTS #46 `hostname`、`idn-hostname` 与 `idn-email`〕、离线自定义 `$schema` 与 Core §8.1.2 `$vocabulary` 词表执行、嵌入式 `$id`、局部 `$anchor`、`$dynamicAnchor`/`$dynamicRef`、内置离线官方 Draft-07/2020-12 元 Schema、ECMA-262 `/u` 正则 `\p{...}`/`\P{...}`/`\c[A-Za-z]` 兼容降级以及显式只读离线映射 `external_resources?` / `--schema-resource` / `--schema-resource-map` 跨文档引用）、严格 fail-closed 的 **JSON Schema Draft-07 / Draft 2020-12 正向导入**（`import_json_schema`，支持 `|exp| <= 1000` 内无损高精度 `Decimal`、内置离线元 Schema、离线自定义 `$schema` 与 `$vocabulary` 执行、显式离线跨文档 `$ref`/`$dynamicRef`、ECMA-262 `/u` 正则 `\p{...}`/`\P{...}`/`\c[A-Za-z]` 兼容降级、`propertyNames`、`contains`/`minContains`/`maxContains`、`dependentRequired`/`dependentSchemas`/`dependencies`、`if`/`then`/`else`，对无法无损静态化的 `unevaluated*`、`content*` 与 `vocab/format-assertion` 明确报 `InvalidArg`），仅限无损 CUE 子集的 **Draft 2020-12 反向导出**（`export_json_schema`），以及 **OpenAPI 3.0 / 3.1 JSON 与 YAML 单向导入**（`codec/openapi.mbt`）。分方言兼容表、阶段演进路线与验证/转换边界详见[语言支持矩阵与分阶段兼容路线](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/language-support.md)。
- **Schema 兼容性分析、Markdown PR 摘要与 SARIF 2.1.0 门禁（`compat`）**
  - 基于 `@eval.subsumes` 不变量的向后兼容性分析引擎（`diff_schemas`、`diff_values`、`diff_packages`、`format_text`、`format_json`、`format_markdown` GFM PR 摘要、`format_sarif` SARIF 2.1.0、`SchemaFormat`、`ChangeSeverity`、`ChangeKind` `CS001`–`CS022`），统一覆盖 CUE、JSON Schema、OpenAPI 3.0/3.1 与 `cue.mod` 多包目录。
- **模块系统、跨包导入与依赖图（`modsys`）**
  - 沙箱化 `ModuleFs` 与确定性 `MemoryFs` 包解析：支持向上查找 `cue.mod/module.cue`、目录级包聚合、`:pkg` 限定符、祖先目录包继承、`cue.mod/{pkg,gen,usr}/...` vendored 依赖解析、包私有 `_hidden` 剥离、`ImportCycle` 诊断、模块沙箱化 `@extern(embed)` + `@embed(file=..., glob=..., type=...)` 文件嵌入，以及 fail-closed 符号链接/路径穿越/资源护栏。
  - 确定性包依赖图构建与格式化器（`build_dep_graph`、`PackageDepGraph`、`format_graph_mermaid`、`format_graph_dot`、`format_graph_json`），支持通过 `include_stdlib` 控制标准库边显隐。
- **纯三端 `cli` 分发器与独立原生 `cuesmith` 可执行文件**
  - 与目标平台无关的 CLI 分发包（`BigSaltyMan/cuesmith/cli`，随库发布并在 `wasm-gc`/`js`/`native` 三端测试）+ 零外部运行时依赖的原生 CLI（`cmd/cuesmith`），提供 `eval`（`-t`/`--inject`）、`vet`（`--schema-format auto|cue|json-schema|openapi`、`-t`/`--inject`）、`export`、`def`、`fmt`、`trim`、`import-schema`、`export-schema`、`diff-schema`（`text|json|markdown|sarif`、`--fail-on-breaking`、`--old-format`、`--new-format`、`-d`、`--indent`、`-o`）、`graph`（`mermaid|dot|json`、`--include-stdlib`、`--indent`、`-o`）、`lsp`、`version` 与 `help`（支持 `./app`、`./multi:alpha` 等目录与 `cue.mod` 包目标）。
- **纯 MoonBit LSP 3.17 语言服务器（`lsp`、`cuesmith lsp`）**
  - 零外部依赖的纯三端 LSP 3.17 / JSON-RPC 2.0 引擎（`BigSaltyMan/cuesmith/lsp`，`lsp/server.mbt`），统一服务于原生 `cuesmith lsp`（基于非缓冲 `cuesmith_read_stdin_chunk` 的 `stdio` 管道通信）与浏览器 Web IDE。
  - 支持 UTF-16 代理对偏移、增量 `didChange`、多文件 `cue.mod` 内存覆盖层以及 **11** 项核心 LSP 3.17 能力：实时 `publishDiagnostics`（含同包兄弟文件联动刷新）、Markdown `hover`（值格求值结果、析取默认值与 `//` 文档注释）、跨包 `definition` 与 `references`、层级化 `documentSymbol`、`workspace/symbol`、22 个标准库包（337 符号）/导入包/Schema 字段 `completion`、保留注释 `formatting`、`codeAction`（`"Trim redundant fields"` 与 `"Format CUE document"`）、范围过滤 `inlayHint`、两阶段 `prepareRename`/`rename`（跨文件原子 `WorkspaceEdit`）以及 `semanticTokens/full` 与 `semanticTokens/range`，配套 VS Code 与 Neovim 配置见 [`examples/editor-lsp`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/editor-lsp)。
- **零后端浏览器 CueSmith Web IDE**
  - 离线 5 视图 Architectural Drafting Studio 架构草图工作室（`cmd/studio` 13 个 ESM 导出 → `examples/web-ide`，在线体验地址：[bigsaltyman.github.io/cuesmith](https://bigsaltyman.github.io/cuesmith/)），支持 **EN / 中文** 无缝切换并在隔离 Module Web Worker 中纯客户端运行 `lsp/`、`modsys/`、`trim/` 与 `compat/`：涵盖 **多文件 `cue.mod` IDE**（实时 LSP 3.17 诊断、实时同步语义着色叠加层、Markdown 悬停、跨文件 `definition` 跳转、`references`、`documentSymbol`、`Ctrl+Shift+O` 工作区符号、`F2`/`Enter` 原子重命名、`completion`、格式化，以及裁剪后统一 Diff 与等价自证）、**跨格式 Schema Diff（人类可读报告 / Markdown PR / SARIF 2.1.0 审计）**（OpenAPI 3.0/3.1、CUE、JSON Schema）、**实时 `vet` 与导出**、**5 状态值格收敛检视器**，以及 **JSON Schema ↔ CUE 互转与 4 个对抗性护栏压测预设**。
- **差分预言机、红队安全加固与多平台发布自动化**
  - 357 条结构化差分向量（离线 `--mode self` `357/357` 全通；`334/334` `common` 向量在 `--mode oracle` 下与固定版本官方 `cue v0.12.1` 完全一致，`23/23` `cuesmith_ext` 自检全通，`0` 条 `known_diff`）。
  - 专用对抗性红队测试套件：[`modsys/redteam_test.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/master/modsys/redteam_test.mbt)（符号链接逃逸零解引用、路径穿越/NUL 字节、大小写碰撞与 Windows 盘符规范化、`ModLimits` 资源炸弹）、[`lsp/redteam_test.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/master/lsp/redteam_test.mbt)（畸形分帧攻击、JSON 深嵌套/代理对 `-32700`、高频增量编辑与恢复、覆盖层符号链接拒绝）、[`trim/redteam_test.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/master/trim/redteam_test.mbt)（24 组语义等价与幂等属性套件、`cue.mod` 跨包裁剪、紧缩预算与 CRLF 组合模糊测试），以及 [`compat/redteam_test.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/master/compat/redteam_test.mbt)（fail-closed OpenAPI 3.0/3.1 负向压测、18 组 `subsumes_with_options` 健全性对偶与严格 JSON/SARIF 2.1.0 转义校验）。
  - 确定性 4 平台发布打包与工作流：[`scripts/package_release.py`](https://github.com/BigSaltyMan/cuesmith/blob/master/scripts/package_release.py)（支持 `windows-x86_64`、`linux-x86_64`、`linux-arm64`、`macos-arm64` 归档及 `SHA256SUMS`、`build-info.json` 生成与合并校验）、基于标签触发的 [`.github/workflows/release.yml`](https://github.com/BigSaltyMan/cuesmith/blob/master/.github/workflows/release.yml) 以及 [`docs/release-checklist.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/release-checklist.md)。

---

## 安装与引入

可直接从 [mooncakes.io](https://mooncakes.io/docs/BigSaltyMan/cuesmith) 安装最新已发布版本：

```sh
moon add BigSaltyMan/cuesmith
```

如需基于本地源码检出做开发联调，也可在消费端项目的 `moon.work` 中关联本仓库路径，并在 `moon.mod` 中声明 `BigSaltyMan/cuesmith@0.3.3`（完整可运行示例参见 [`examples/basic-vet`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/basic-vet)），随后在包的 `moon.pkg` 中引入：

```text
import {
  "BigSaltyMan/cuesmith",
}
```

Mooncakes 发布包完整包含 **10** 个纯三端库包（`BigSaltyMan/cuesmith`、`syntax`、`eval`、`modsys`、`trim`、`codec`、`builtins`、`compat`、`lsp`、`cli`，均锁定 `.mbti` 公共接口），并排除了 `cmd/` 下的原生 C stub 与浏览器 JS 入口，确保下游 `wasm-gc`、`js` 和 `native` 消费方均能零障碍编译通过。

---

## MoonBit 库快速上手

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

| 函数 | 用途 |
| --- | --- |
| `@cuesmith.tokenize(source)` | 将 CUE 源码词法分析为 `Array[@syntax.Token]` |
| `@cuesmith.parse(source)` / `@cuesmith.parse_expr(source)` | 解析完整 CUE 文件（`@syntax.File`）或独立表达式（`@syntax.Expr`） |
| `@cuesmith.format(source)` | 保留注释的规范 CUE 源码格式化 |
| `@cuesmith.eval(source, limits?, tags?)` / `@cuesmith.eval_all(sources, limits?, tags?)` | 在全部 22 个支持的标准库包环境下求值单文件或多文件 CUE（支持确定性 `@tag` 注入与 `@if`/`@ignore` 构建标签） |
| `@cuesmith.eval_module_package(fs, target_dir, pkg_name?, expr?, cwd?, limits?)` | 基于沙箱化 `@modsys.ModuleFs` 解析并求值 `cue.mod` 包 |
| `@cuesmith.eval_memory_module(files, target_dir?, pkg_name?, expr?, limits?)` | 从内存 `(path, source)` 列表解析并求值多包 `cue.mod` 模块图 |
| `@cuesmith.subsumes(a, b, limits?, final_mode?, ignore_closed?)` | 判定 CUE 值格包含关系 `b ⊑ a`（`a` 包含 `b`）并附加标准库校验器 |
| `@cuesmith.trim(source, path?, options?)` | 移除单个 CUE 源码中的冗余具体字段并执行等价自证 |
| `@cuesmith.trim_against_schema(schema, data, data_path?, options?)` | 以只读 `schema` 为基准裁剪 `data` 中的冗余具体字段并自证等价 |
| `@cuesmith.vet(schema, data, def_name?, limits?, tags?)` | 按 CUE Schema 校验 CUE 数据并检查具体性 |
| `@cuesmith.vet_json(schema, json_data, def_name?, limits?, tags?)` | 按 CUE Schema 校验严格 RFC 8259 JSON 数据 |
| `@cuesmith.vet_yaml(schema, yaml_data, def_name?, limits?, tags?)` | 按 CUE Schema 校验 YAML 1.2 Core Schema 数据 |
| `@cuesmith.vet_json_schema(schema_json, data, def_name?, is_yaml_data?, limits?, tags?, external_resources?, assert_content?, assert_format?)` | 直接使用 Draft-07 / Draft 2020-12 JSON Schema 校验严格 JSON 或 YAML 数据 |
| `@cuesmith.export_json(sources, limits?, indent?, tags?)` | 统一多个 CUE 源码并导出确定性 RFC 8259 JSON |
| `@cuesmith.export_yaml(sources, limits?, tags?)` | 统一多个 CUE 源码并导出确定性 YAML 1.2 Core Schema |
| `@cuesmith.import_json_schema(schema_json, def_name?, limits?)` | 将 JSON Schema Draft-07 / Draft 2020-12 导入为自包含 CUE |
| `@cuesmith.import_openapi_schemas(source, schema_name?, limits?)` | 将 OpenAPI 3.0 / 3.1 JSON 或 YAML `components.schemas` 编译为 CUE 定义 |
| `@cuesmith.export_json_schema(cue_source, def_name?, limits?, indent?)` | 将 CUE 定义或值导出为 JSON Schema Draft 2020-12 |
| `@cuesmith.diff_schema(old_source, new_source, options?)` | 跨 CUE / JSON Schema / OpenAPI 3.0/3.1 比对向后兼容性并返回 `@compat.CompatReport` |
| `@cuesmith.diff_schema_values(old_val, new_val, old_label?, new_label?, limits?)` | 比对两个已求值的 `@eval.Value` Schema 并返回 `@compat.CompatReport` |
| `@cuesmith.format_compat_text(report)` / `format_compat_json(report, indent?)` | 将 `@compat.CompatReport` 渲染为人类可读报告或确定性 JSON |
| `@cuesmith.format_compat_markdown(report)` / `format_compat_sarif(report, indent?)` | 将 `@compat.CompatReport` 渲染为 GitHub-Flavored Markdown PR 摘要或 SARIF 2.1.0 |
| `@cuesmith.dep_graph_package(fs, target_dir, pkg_name?, cwd?, include_stdlib?, limits?)` / `dep_graph_memory(files, target_dir?, pkg_name?, include_stdlib?, limits?)` | 从 `@modsys.ModuleFs` 或内存文件映射解析并构建 `@modsys.PackageDepGraph` |
| `@cuesmith.format_dep_graph_mermaid(graph)` / `format_dep_graph_dot(graph)` / `format_dep_graph_json(graph, indent?)` | 将 `@modsys.PackageDepGraph` 渲染为 Mermaid `graph TD`、Graphviz DOT 或 RFC 8259 JSON |
| `@cuesmith.format_value(val)` | 将求值结果 `@eval.Value` 渲染为规范 CUE 文本 |

---

## 原生 CLI 快速上手（`cuesmith`）

在仓库根目录构建独立原生可执行文件（仅依赖 Python 3 标准库）：

```sh
# Linux / macOS
BIN="$(python3 scripts/build_cli.py)"

# Windows (PowerShell)
$BIN = (python scripts/build_cli.py).Trim()
```

常用子命令示例（完整参数与退出码请见 [CLI 参考手册](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli.md)）：

```sh
# 求值 CUE 文件或表达式
"$BIN" eval examples/k8s-template/base.cue examples/k8s-template/staging.cue
"$BIN" eval -c --out json examples/k8s-template/base.cue examples/k8s-template/prod.cue

# 校验 JSON / YAML / CUE 数据（支持 CUE、JSON Schema 与 OpenAPI Schema 直接校验，以及 -d / --schema-format / --json）
"$BIN" vet examples/basic-vet/schema.cue examples/basic-vet/valid.json
"$BIN" vet --schema-format json-schema examples/json-schema-import/service.schema.json examples/json-schema-import/valid.json
"$BIN" vet --json examples/basic-vet/schema.cue examples/basic-vet/invalid.json

# 统一并导出 JSON / YAML / CUE 配置清单
"$BIN" export --out yaml examples/k8s-template/base.cue examples/k8s-template/prod.cue

# 输出规范化、自包含的 CUE 定义
"$BIN" def -e "#Deployment" examples/k8s-template/base.cue

# 保留注释的规范格式化（--check 用于 CI 检查，-w 用于原子写回）
"$BIN" fmt --check examples/basic-vet/schema.cue

# 语义等价自证裁剪冗余字段（--diff 预览差异，--check 用于 CI，-w 原子写回）
"$BIN" trim --diff examples/k8s-template/base.cue examples/k8s-template/prod.cue

# JSON Schema 正向导入（Draft-07/2020-12）与 Draft 2020-12 反向导出（无损 CUE 子集）
"$BIN" import-schema examples/json-schema-import/service.schema.json -d "#Service" -o /tmp/service.cue
"$BIN" vet -d "#Service" /tmp/service.cue examples/json-schema-import/valid.json
"$BIN" export-schema -d "#Service" /tmp/service.cue

# Schema 兼容性检查、Markdown PR 摘要与 SARIF 2.1.0 CI 门禁（支持 OpenAPI / CUE / JSON Schema / cue.mod）
"$BIN" diff-schema examples/schema-compat-gate/openapi-v1.yaml examples/schema-compat-gate/openapi-v2.yaml
"$BIN" diff-schema --format markdown examples/schema-compat-gate/openapi-v1.yaml examples/schema-compat-gate/openapi-v2.yaml
"$BIN" diff-schema --format sarif --fail-on-breaking -o /tmp/compat.sarif \
  examples/schema-compat-gate/schema-v1.cue examples/schema-compat-gate/schema-v2.cue

# 可视化 cue.mod 多包依赖图（Mermaid / Graphviz DOT / JSON）
"$BIN" graph --format mermaid examples/multi-pkg-mod/app
"$BIN" graph --format json --include-stdlib examples/multi-pkg-mod/app

# 启动内置 stdio LSP 3.17 语言服务器（供 VS Code、Neovim 等编辑器接入）
"$BIN" lsp
```

---

## 零后端浏览器 CueSmith Web IDE

- **GitHub Pages 在线体验：** [`https://bigsaltyman.github.io/cuesmith/`](https://bigsaltyman.github.io/cuesmith/) —— 由 [`.github/workflows/pages.yml`](https://github.com/BigSaltyMan/cuesmith/blob/master/.github/workflows/pages.yml) 在每次推送到 `master` 时自动从 `cmd/studio` 构建并部署静态 Web IDE。

在本地将 `cmd/studio` 的 13 个 JS ESM 导出编译并打包至 `_build/web-ide/`（5 视图工作室，完全离线，无任何外部 CDN 请求）：

```sh
python3 scripts/build_studio.py
python3 -m http.server 8080 --directory _build/web-ide
```

使用任意现代浏览器访问 `http://127.0.0.1:8080/`，即可在 Module Web Worker 中体验多文件 `cue.mod` IDE（LSP 3.17、裁剪后统一 Diff/等价自证以及交互式 SVG / Mermaid / DOT / JSON 包依赖图与 `Include stdlib` / 点击跳转）、跨格式 Schema Diff（人类可读报告 / Markdown PR / SARIF 2.1.0 审计）、实时 `vet` 与导出、5 状态值格收敛检视器以及 JSON Schema（Draft-07/2020-12 导入 / Draft 2020-12 导出）与护栏压测实验室。详情与自动化 Node ESM 验收测试（`python3 scripts/test_studio.py`）见 [`examples/web-ide`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/web-ide)。

![CueSmith Web IDE — 多文件 LSP 3.17 编辑器与交互式包依赖图](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/assets/web-ide-ide.png?raw=true)

![CueSmith Web IDE — OpenAPI Schema Diff 与 Markdown PR 摘要](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/assets/web-ide-compat.png?raw=true)

---

## 原生 CLI 基准测试（`scripts/bench.py`）

使用 [`scripts/bench.py`](https://github.com/BigSaltyMan/cuesmith/blob/master/scripts/bench.py) 实测（`python3 scripts/bench.py --runs 7 --markdown`）：

- **测量口径：** 原生 CLI 端到端挂钟耗时（**包含操作系统进程启动开销**；不含编译构建时间，使用只读 `examples/` 夹具）
- **实测环境：** 基线提交 `258ba5b`（Commit 16 CLI 可执行文件），OS `Windows-11-10.0.26300-SP0`（`AMD64`），Python `3.14.6`，warmup=2，runs=7

| 工作负载 | 说明 | 最小值 (ms) | 中位数 (ms) | p95 (ms) | 均值 (ms) |
| :--- | :--- | ---: | ---: | ---: | ---: |
| `eval` | 求值多包模块 `./app` 为具体 JSON | 35.96 | **38.12** | 42.59 | 38.80 |
| `vet` | 校验多包模块 `./app` 约束 | 36.64 | **42.63** | 50.69 | 43.02 |
| `diff-schema` | OpenAPI v1/v2 破坏性变更 diff（`--format json`） | 39.30 | **41.50** | 53.86 | 42.88 |
| `trim` | 对 `./app` 执行等价自证 `trim --check` | 38.12 | **43.35** | 49.62 | 43.59 |
| `graph` | 解析并输出含标准库的包依赖图 JSON | 37.88 | **40.27** | 41.79 | 40.20 |
| `fmt` | 通过只读 stdin 格式化 CUE 源码 | 31.71 | **33.20** | 36.42 | 33.62 |

若本地 `PATH` 中安装了官方 `cue`，可通过 `python3 scripts/bench.py --compare-cue` 输出同口径对比表。

### 多文件工作区 LSP 3.17 基准测试（`scripts/bench_lsp.py`）

使用 [`scripts/bench_lsp.py`](https://github.com/BigSaltyMan/cuesmith/blob/master/scripts/bench_lsp.py) 实测（`python3 scripts/bench_lsp.py --scales 50,200,500 --workload both --warmup 3 --runs 20 --compare-bin /path/to/cuesmith-v0.3.2 --markdown`），在精确 `50` / `200` / `500` 个业务 `.cue` 文件的 `cue.mod` 工作区上同机对比 `cuesmith 0.3.3`（4 桶风险索引优化，SHA-256 前 12 位 `91c566993e96`）与已发布基线 `cuesmith 0.3.2`（`2dd2c2e`，SHA-256 前 12 位 `7f6bf368da80`），OS `Windows-11-10.0.26300-SP0`（`AMD64`），Python `3.14.6`：

| 工作负载 | `.cue` 文件数（包数） | 重命名编辑数 | 冷打开 (ms) | `workspace/symbol` P50/P95 (ms) | `prepareRename` P50/P95 (ms) | `rename` P50/P95 (ms) | `v0.3.2` `rename` P50/P95 (ms) | `rename` 加速比 | `semanticTokens` [单文件] P50/P95 (ms) | 峰值工作集 |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `standard` | 50 (11) | 51 (50 URIs) | 29.16 | 23.60 / 25.22 | 33.44 / 36.64 | **55.43** / 57.55 | 52.92 / 56.27 | **0.95x** | 1.55 / 2.11 | 19.04 MiB |
| `standard` | 200 (41) | 201 (200 URIs) | 29.52 | 84.19 / 86.25 | 132.05 / 139.22 | **218.66** / 226.48 | 224.38 / 230.38 | **1.03x** | 1.47 / 1.84 | 40.47 MiB |
| `standard` | 500 (101) | 501 (500 URIs) | 30.13 | 204.40 / 215.54 | 337.28 / 356.00 | **560.54** / 598.47 | 549.94 / 567.43 | **0.98x** | 1.95 / 2.67 | 84.45 MiB |
| `risk-dense` | 50 (11) | 51 (50 URIs) | 31.27 | 29.09 / 31.08 | 45.71 / 48.70 | **79.49** / 84.87 | 81.39 / 88.16 | **1.02x** | 1.64 / 2.49 | 24.65 MiB |
| `risk-dense` | 200 (41) | 201 (200 URIs) | 30.03 | 107.89 / 111.07 | 187.32 / 196.18 | **330.82** / 345.64 | 342.75 / 359.59 | **1.04x** | 1.56 / 2.07 | 63.71 MiB |
| `risk-dense` | 500 (101) | 501 (500 URIs) | 29.47 | 264.10 / 279.76 | 468.10 / 503.76 | **858.32** / 912.30 | 925.17 / 959.30 | **1.08x** | 1.64 / 2.04 | 141.25 MiB |

本次同机 20 轮实测中，标准负载的重命名中位延迟相对 `v0.3.2` 变化范围为 `-2.55%` 至 `+4.74%`；高风险密度负载在 50、200、500 文件规模下分别获得 `1.02x`、`1.04x`、`1.08x` 的实测中位加速（500 文件 `prepareRename + rename` 综合中位加速 `1.09x`）。以上数据仅反映该实测环境下的观测结果，不构成普遍性能保证。（`semanticTokens` 测量单文件 `schema/types.cue` [520 字节、69 tokens]；`workspace/symbol` 返回上限为 `MAX_WORKSPACE_SYMBOLS = 200`；`risk-dense` 按规模线性生成静态字符串索引表达式并同步验证风险字段 fail-closed 拒绝，详细口径与复杂度说明见[CLI 参考手册](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli.md)。）

---

## 示例与参考文档

### 可运行示例

- [`examples/basic-vet`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/basic-vet) — CLI `vet` 校验流程 + 在三端调用 `@cuesmith.vet_json` / `@cuesmith.export_json` 的独立 MoonBit 消费项目。
- [`examples/k8s-template`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/k8s-template) — 多环境 Kubernetes `Deployment` 基础 Schema 与 `staging`/`prod` 覆盖层统一导出示例。
- [`examples/json-schema-import`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/json-schema-import) — Draft 2020-12 JSON Schema（含 `$defs`/`$ref`）导入 CUE `#Schema` 并配合 `vet` 校验的完整流程。
- [`examples/multi-pkg-mod`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/multi-pkg-mod) — 多包 `cue.mod` 模块示例，展示跨包 Schema/默认值导入、同包多文件统一以及 CLI `export`/`vet`/`def`/`export-schema`/`trim`/`graph` 工作流。
- [`examples/schema-compat-gate`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/schema-compat-gate) — OpenAPI 3.0.3（`openapi-v1.yaml`/`openapi-v2.yaml`）与 CUE（`schema-v1.cue`/`schema-v2.cue`）兼容性 diff、Markdown PR 摘要及 SARIF 2.1.0 CI 门禁示例（配套跨格式测试夹具位于 [`testdata/compat`](https://github.com/BigSaltyMan/cuesmith/tree/master/testdata/compat)）。
- [`examples/editor-lsp`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/editor-lsp) — `cuesmith lsp` 的 VS Code 与 Neovim 0.10+/0.11+ 编辑器接入配置（标准协议会话参考见 [`testdata/lsp/basic_session.json`](https://github.com/BigSaltyMan/cuesmith/blob/master/testdata/lsp/basic_session.json)）。
- [`examples/web-ide`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/web-ide) — 基于 `cmd/studio` 13 个 ESM 导出与 Module Web Worker 的零后端 5 视图浏览器 CueSmith Web IDE（多文件 `cue.mod` LSP 3.17、裁剪自证与包依赖图、Schema Diff 人类报告 / Markdown PR / SARIF 2.1.0、实时 `vet`、值格检视器、JSON Schema ↔ CUE 与压测实验室）。

### 参考文档

- [语言支持矩阵与分阶段兼容路线](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/language-support.md) — `v0.3.3` 候选版（基于已发布 `v0.3.2`）全核心方言直验与长尾演进路线、分方言实测统计、34 位高精度 `Decimal` / RE2 `(?U)` 与依赖字段 Schema 可复现案例、验证完整性与转换可表达性边界，以及 357 条 `cue v0.12.1` 差分预言机结果（`334/334` `common`、`23/23` `cuesmith_ext`、`0` `known_diff`）。
- [架构设计指南](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/architecture.md) — 10 包依赖 DAG、值格表示、AND-of-ORs 封闭性、推导式、环检测、RE2 NFA + UCD 16.0.0 正则引擎、值格包含判定、`trim` 等价自证、`modsys` 依赖图构建器、`compat` Markdown/SARIF 2.1.0 引擎、`lsp` 3.17 引擎、CLI 分层架构以及 13 导出 `cmd/studio` Web Worker Web IDE。
- [内置函数与标准库参考](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/builtins.md) — 9 个全局内置函数与 22 个标准库包（337/337 CUE `v0.12.1` 符号，100.0%）的精确签名与边界语义。
- [CLI 参考手册](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli.md) — 全部子命令（`eval`、`vet`、`export`、`def`、`fmt`、`trim`、`import-schema`、`export-schema`、`diff-schema`、`graph`、`lsp`）、选项、退出码、`vet --json` 输出格式与原子写回。
- [发布检查清单](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/release-checklist.md) — 发布前基线检查、`release_audit.py` / `package_release.py` 自检、`mooncakes.io` 发布与 4 平台 GitHub Release 流程。
- [变更日志（CHANGELOG）](https://github.com/BigSaltyMan/cuesmith/blob/master/CHANGELOG.md) — 版本历史与发布说明。

---

## 开发与验证命令

要求 MoonBit 工具链 `moonc >= 1.0.0-rc1`：

```sh
# 1. 代码格式化与公开接口基线（.mbti）漂移检查
moon fmt --check
moon info --frozen && git diff --exit-code -- '*.mbti'

# 2. 三端严格类型检查（--frozen --deny-warn）与单元测试
moon check --frozen --deny-warn --target wasm-gc && moon test --frozen --deny-warn --target wasm-gc
moon check --frozen --deny-warn --target js      && moon test --frozen --deny-warn --target js
moon check --frozen --deny-warn --target native  && moon test --frozen --deny-warn --target native

# 3. 原生 CLI 构建、真实子进程 CLI 与 LSP E2E 测试、可执行 README Quickstart 校验与 357 条差分预言机自检
python3 scripts/build_cli.py --self-test
python3 scripts/build_cli.py
python3 scripts/test_cli_native.py
python3 scripts/test_lsp_e2e.py
python3 scripts/test_docs_examples.py --self-test
python3 scripts/test_docs_examples.py
python3 scripts/differential_oracle.py --self-test
python3 scripts/differential_oracle.py --mode self

# 4. Web IDE 静态包构建、Node ESM 验收测试与 CLI / LSP 基准测试
python3 scripts/build_studio.py
python3 scripts/test_studio.py
python3 scripts/bench.py --self-test
python3 scripts/bench.py --runs 7 --markdown
python3 scripts/bench_lsp.py --self-test
python3 scripts/bench_lsp.py --scales 50,200,500 --warmup 3 --runs 20 --markdown

# 5. 发布打包器自检与双产物 Clean-Source / Mooncakes 发布包全量审计
python3 scripts/package_release.py --self-test
python3 scripts/release_audit.py --self-test
python3 scripts/release_audit.py
```

---

## 许可证与第三方声明

> **版本引用说明**：下方许可与声明链接使用与 `moon.mod` 一致的 `v0.3.3` 版本引用。当前候选版本仍在本地验收，请先查阅本地同名文件。发布后可用 `scripts/release_audit.py --verify-remote` 核对远端版本对应的提交及法律文件内容。

- **CueSmith** 基于 [Apache License, Version 2.0](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSE) 开源；依据 Apache-2.0 第 4(d) 条编写的分章节第三方版权声明、适用许可正文、免责条款与分产物映射全文见 [`NOTICE`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/NOTICE)。
- **Unicode UCD 16.0.0（`Unicode-3.0`）**：[`eval/regex_unicode.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/eval/regex_unicode.mbt)（`scripts/gen_regex_unicode.py`）、[`builtins/strings.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/builtins/strings.mbt)（`str_lower_ranges`、`str_upper_ranges`、`str_char_to_title`、`str_is_space`）、[`builtins/strconv.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/builtins/strconv.mbt)（`scv_cat_c_ranges`、`scv_is_non_ascii_zs`）与 [`codec/json_schema_idna_tables.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/codec/json_schema_idna_tables.mbt)（`scripts/gen_idna_unicode.py`）派生查找表遵循 [Unicode License v3（`Unicode-3.0`）](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/Unicode-3.0.txt)（官方原文：[`unicode.org/license.txt`](https://www.unicode.org/license.txt)）。
- **WHATWG HTML Living Standard（`BSD-3-Clause`）**：[`builtins/html_entities.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/builtins/html_entities.mbt)（`scripts/gen_html_entities.py`，对齐 CUE `v0.12.1` / Go `html/entity.go`）的命名实体表与 [`builtins/html.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/builtins/html.mbt) 的 `html_win1252_table`（`#numeric-character-reference-end-state`）遵循 [WHATWG BSD 3-Clause 许可](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/WHATWG-BSD-3-Clause.txt)。
- **JSON Schema 官方元 Schema（`BSD-3-Clause`）**：[`codec/json_schema_metaschema.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/codec/json_schema_metaschema.mbt) 中逐字嵌入的 10 份固定快照 Draft-07（`567f768506aaa33a38e552c85bf0586029ef1b32`）与 Draft 2020-12（`601a66c8b0f25246bf0e1fb488c5b5f030a79b72`）官方元 Schema（上游 `json-schema-org/json-schema-spec` 双许可 `BSD-3-Clause OR AFL-3.0`）按 [JSON Schema BSD 3-Clause 许可](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/JSON-Schema-BSD-3-Clause.txt) 分发。
- **JSON Schema Test Suite 测试向量与夹具（`MIT`）**：固定提交 `55719286` 的测试向量与改编夹具分布在 [`codec/json_schema_wbtest.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/codec/json_schema_wbtest.mbt)（168 条格式向量 + 改编 `metaschema-*.json`/`ref.json` URN）、[`codec/json_schema_test.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/codec/json_schema_test.mbt)、[`cli/cli_test.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/cli/cli_test.mbt) 与 [`scripts/test_cli_native.py`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/scripts/test_cli_native.py)（仅 Git 源码），均保留 [JSON Schema Test Suite MIT 许可](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/JSON-Schema-Test-Suite-MIT.txt)（仅测试源码，不编入发行二进制）。
- **Go 标准库 / Google UUID / Sun fdlibm（1993 & 2004） / Cephes 派生辅助函数**：[`builtins/html.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/builtins/html.mbt) 中的 `html_unescape_entity`（`src/html/escape.go`）、[`builtins/net_time_regexp.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/builtins/net_time_regexp.mbt) 中的 `net_split_host_port`/`net_should_escape_url`/`net_url_unescape_bytes`/`net_check_url_escapes`/`net_validate_url`/`tm_fmt_frac`/`tm_format_duration`（`src/net/ipsock.go`、`src/net/url/url.go`、`src/time/time.go`）、[`builtins/uuid.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/builtins/uuid.mbt) 中的 `uuid_parse_bytes`（`google/uuid` v1.6.0）与 [`builtins/math_struct.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/builtins/math_struct.mbt) 中的 `mth_ln`/`mth_exp`/`Jacobi`/`Frexp`/`Ilogb`/`Mod`/`Remainder`/`Erf`/`Erfc`/`Gamma` 辅助实现保留 [Go BSD 3-Clause 许可](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/Go-BSD-3-Clause.txt)、[Google UUID BSD 3-Clause 许可](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/Google-UUID-BSD-3-Clause.txt)、[Sun fdlibm 1993 声明](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/fdlibm-Sun.txt)、[Sun fdlibm 2004 声明](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/fdlibm-Sun-2004.txt) 与 [Cephes 声明](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/Cephes-Moshier.txt)。
- **编译期 `moonbitlang/core`、MoonBit 原生运行时与平台运行库**：发行 CLI 与 Web IDE 统一采用 SHA-256 锁定工具链 `1.0.0-rc1+3c0520448`（`scripts/install_moonbit_pinned.py`）并通过 CLI 本地构建清单、独立发行资产 `build-info.json` 与 Web IDE 内置 `build-manifest.json` 记录对应产物的摘要及构建信息。原生 CLI 静态编入 `moonbitlang/core`（Apache-2.0 + [`LICENSES/MoonBit-Core-NOTICE.txt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/MoonBit-Core-NOTICE.txt)，含 native 与 wasm 目标选用的 Go 派生 `bigint/arith_wide.mbt`、`bigint/bigint_wide.mbt` 与 Ryu `double_ryu_nonjs.mbt`；JS Web IDE 使用 JS `bigint_js.mbt` 且不含 Ryu）并随附 [simdutf（`MIT`）](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/simdutf-MIT.txt)、[GCC libbacktrace（`BSD-3-Clause`）](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/libbacktrace-BSD-3-Clause.txt) 与 [Microsoft mimalloc v2.1.7（`MIT`）](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/mimalloc-MIT.txt) 许可，平台 C/OS 运行库（Windows MSVC `/MT` 静态 `libcmt.lib` 及系统 DLL、Linux/macOS 系统共享库与 `libgcc`/`compiler-rt`，检查 TinyCC 动态依赖）详见 `NOTICE` 第 9d 节。全部源码归档、CLI 归档与 Web IDE 静态包均随附并 SHA-256 核验 `LICENSE`、`NOTICE` 及全部 13 份 `LICENSES/*.txt`。
