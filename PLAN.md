# MoonCUE 项目规划书（11 月黑客松）

> **一句话定位**：`BigSaltyMan/mooncue` —— 纯 MoonBit 实现的 **CUE（Configure, Unify, Execute）配置与数据约束语言引擎**，提供跨 `native` / `js` / `wasm-gc` 三目标核心库、多平台原生 CLI（`mooncue`）及零后端浏览器 Lattice Playground，填补 MoonBit 生态在现代配置约束语言上的关键空白。

---

## 1. 选题论证与初审申报摘要

### 1.1 为什么选 `mooncue`（完全对标主办方导向）

| 评估维度 | 说明 |
|---|---|
| **成熟生态标杆** | 对标 Go 生态旗舰项目 **[cuelang/cue](https://github.com/cue-lang/cue)**（15k+ Stars，Kubernetes / Dagger / Cloudflare / Grafana 等广泛采用的配置、Schema 校验与策略语言），与主办方点名表扬的 `scss` 同属「**规范确定、生态复用价值高、迟早用得上**」的标准语言类基础轮子。 |
| **实时生态查重** | 截至 `2026-11-25`（实测拉取 `mooncakes.io` 全部 **3,975** 个在线模块 + GitHub 检索），MoonBit 生态已有 `Dhall`、`Jsonnet`、`JSONata`、`JSON Schema`，**唯独最主流的 CUE 仍为 0 实现**。 |
| **验收标准客观无歧义** | CUE 拥有严谨的官方语言规范（[CUE Language Specification](https://cuelang.org/docs/reference/spec/)）与官方 `cue` 二进制（`cue eval` / `cue vet` / `cue export` / `cue def` / `cue fmt`）。本项目可在 CI 中直接以官方 `cue` 作为 **Differential Oracle（双向差分基准）** 逐例对拍，杜绝任何「自定规则」或「不知何时算完」的风险。 |
| **高实用价值** | 任何使用 MoonBit 构建后端服务（`moonapi` / `moonzero`）、CLI 工具、云原生编排或浏览器端配置编辑器的开发者，都可以直接 `moon add BigSaltyMan/mooncue` 完成配置合并、类型与范围校验以及 JSON/YAML 导出。 |

### 1.2 可直接用于报名的项目简介（约 220 字）

> **MoonCUE** 是使用纯 MoonBit 从零实现的 **CUE（Configure, Unify, Execute）** 配置与数据约束语言引擎。项目面向 `native` / `js` / `wasm-gc` 三目标构建零外部 C 依赖的核心库，完整实现 CUE 词法语法解析、AST 格式化、值格点（Value Lattice）求值器——涵盖统一运算 `&`、析取 `|` 与默认值、递归封闭定义 `#Def` / `close()`、数值区间与正则约束、`for`/`if`/`let` 推导式、常用内置函数与标准库包，以及带资源护栏的循环检测与精确字段路径诊断。项目同时提供兼容上游命令习惯的原生 CLI（`mooncue eval / vet / export / def / fmt`）、JSON Schema 互转工具与零后端浏览器 Lattice 交互调试台，并在 CI 中引入官方 `cue` CLI 进行自动化差分对拍与多平台验证，最终以 Apache-2.0 协议发布至 `mooncakes.io`。

---

## 2. 对照 11 月黑客松验收指南（9 项硬指标逐条落实）

| # | 官方验收要求 | `MoonCUE` 落地策略与证据产物 |
|---|---|---|
| **1** | MoonBit 为主要实现语言，`moonc >= 0.10.16` | 全核心库、标准库内置包、CLI 与 Playground 核心均使用纯 MoonBit 编写；锁定 `moonc >= 0.10.19` 稳定工具链（`moon.mod` 明确声明）。 |
| **2** | GitHub 公开可访问，提交记录清晰 | 新建公开仓库 `BigSaltyMan/mooncue`；按「词法语法 → 格点核心 → 封闭与推导式 → 内置包 → CLI → 对拍与红队加固 → 文档发布」分阶段清晰提交。 |
| **3** | 源代码结构清晰，能够完成声明的核心功能 | 严格分层拆分 `syntax` / `eval` / `builtins` / `codec` / 根包门面 / `cmd/mooncue` / `cmd/playground`，接口清晰，无巨型单文件堆砌。 |
| **4** | 提供 README，说明目标、安装、用法与示例，且可复现 | 提供中英双版 `README.md` + `README.zh-CN.md`（使用绝对 GitHub 链接适配 `mooncakes.io` 渲染）及分专题文档 `docs/`，所有命令与输出均由 CI 实跑验证可复现。 |
| **5** | 使用 CI 覆盖检查、构建、测试流程 | GitHub Actions 覆盖：`moon fmt --check`、`moon info` 接口一致性、`native`/`js`/`wasm-gc` 三目标 `check --deny-warn` + `test`、**官方 `cue` 二进制差分对拍 Job**、Windows/Linux/macOS 原生 CLI 构建测试、以及 Clean-Source 发布包审计。 |
| **6** | 提供至少一个可运行示例或最小使用样例 | 提供多组最小可运行示例：`examples/basic-vet`（配置校验）、`examples/k8s-template`（多环境统一合并）、`examples/json-schema-import`，以及零后端浏览器交互式 `examples/web-playground`。 |
| **7** | 提供完整测试，覆盖核心功能路径 | 单元测试 + 官方 Spec 语义向量（200+ 用例）+ 格点代数性质测试（交换/结合/幂等律）+ 畸形输入与指数爆炸红队 DoS 测试 + CLI 集成测试。 |
| **8** | 发布到 `mooncakes.io` | 通过 `.moonignore` 裁剪库包体积 + Clean-Source 审计脚本 + 发布 `BigSaltyMan/mooncue` 至 `mooncakes.io` + 全新隔离环境真网 `moon add` 三目标安装验货。 |
| **9** | 采用 OSI 认可开源许可证；参考移植符合原协议 | 采用 **Apache-2.0** 许可证（与上游 `cuelang/cue` 完全一致）；所有独立实现遵循公开语言规范，若引入任何官方测试向量均按原协议保留版权与来源声明。 |

---

## 3. 核心功能范围与技术边界

### 3.1 P0 核心语言与求值引擎（必须 100% 闭环）

1. **词法与语法解析（`syntax`）**
   - 严格 JSON 超集兼容（任意合法 JSON 文档直接是合法 CUE）。
   - 完整词法：行注释 `//`、普通/多行/原始字符串（`#"..."#`）、字符串与字节串插值 `"\(expr)"`、数字字面量（十进制、十六进制 `0x`、八进制 `0o`、二进制 `0b`、下划线分隔、SI/IEC 单位后缀如 `1K`/`1Ki`/`1M`/`1Mi`）。
   - 完整语法：结构体字段（常规/可选 `a?:` / 必填 `a!:` / 隐藏 `_a` / 定义 `#Def` / 隐藏定义 `_#Def`）、动态字段 `"\(k)": v`、模式约束 `[string]: T`、`let` 局部绑定、别名 `X=expr`、嵌入表达式、列表与开放列表 `[T, ...U]`、运算符优先级与全部一元/二元操作符、`package` 声明与 `import`。
   - 保留精准源码行列位置（`Span`），提供友好语法错误定位与 `format` 规范代码格式化（对齐 `cue fmt`）。

2. **值格点与统一求值器（`eval`）**
   - **格点层级（Value Lattice）**：Top（`_`）、Bottom（`_|_`，携带结构化冲突路径与错误原因）、标量类型与具体值（`null`、`bool`、`int`、`float`、`number`、`string`、`bytes`）、边界约束（`<`、`<=`、`>`、`>=`、`!=` 及其区间合并与矛盾检测，如 `>5 & <=10 & <3 -> _|_`）、正则约束（`=~` / `!~`）。
   - **统一运算（Unification `&`）**：严格满足交换律、结合律、幂等律；支持跨结构体深层递归合并、列表逐项统一与开放尾部约束传播。
   - **析取（Disjunction `|`）与默认值（`*default`）**：
     - `&` 对 `|` 的分配律求值与死分支自动消去；
     - 标记默认值 `*v | T` 的传播规则与多默认冲突检测；
     - 在导出具体值时区分唯一具体解、有效默认解与不完整/歧义析取错误。
   - **封闭语义（Closedness）**：
     - `#Definition` 递归封闭其内部所有结构体与列表；
     - `close({...})` 显式封闭；
     - `...` 在封闭结构内显式允许额外字段，模式约束 `[string]: T` 对齐上游封闭校验规则；
     - 精确定位「field not allowed」错误字段路径。
   - **推导式与引用求解（Comprehensions & References）**：
     - 结构体字段推导与列表推导：`for k, v in expr if guard { ... }`、`if cond { ... }`；
     - 词法作用域解析、`let` 绑定、结构体字段路径引用（含跨层级与合法结构递归）；
     - 明确检测非法值循环（Cycle Error）并避免无限展开。
   - **有界资源护栏（`EvalLimits`）**：
     - 默认及可配置上限：`max_source_bytes`、`max_ast_nodes`、`max_eval_steps`、`max_depth`、`max_disjunction_branches`、`max_output_bytes`，彻底防御 `(1|2)&(1|2)&...` 析取爆炸、深层嵌套与自引用 DoS。

3. **具体化导出与数据校验（`codec` & `vet`）**
   - **Concrete Export**：检查所有非隐藏/非定义字段是否完全具体化（concrete），导出确定性键序的 JSON、YAML 或规范化 CUE。
   - **Schema Validation（`vet`）**：支持直接传入 `CUE Schema` + 外部 `JSON / YAML / CUE` 数据执行统一校验，汇总输出所有冲突路径（支持多错误收集而非遇到第一个就停）。

### 3.2 P1 高频标准库内置包与实用增强（拉开轮子实用度）

- **全局内置函数**：`len`、`close`、`and`、`or`、`div`、`mod`、`quo`、`rem`、`matchN`。
- **高频标准库子包（按实际配置场景精选）**：
  - `strings`：`HasPrefix`、`HasSuffix`、`Contains`、`Split`、`Join`、`ToLower`、`ToUpper`、`TrimSpace`、`Replace`、`MinRunes`/`MaxRunes`、`ByteSlice`
  - `list`：`Contains`、`Concat`、`FlattenN`、`Sort`、`UniqueItems`、`MinItems`/`MaxItems`、`Slice`、`Repeat`
  - `math`：`Abs`、`Ceil`、`Floor`、`Round`、`Pow`、`Sqrt`、`MultipleOf`
  - `struct`：`MinFields`、`MaxFields`
  - `regexp`：`Match`、`Find`、`Valid`
  - `encoding/json`：`Marshal`、`Unmarshal`、`Validate`、`Indent`
  - `encoding/yaml`：`Marshal`、`Unmarshal`、`Validate`
  - `encoding/base64` / `encoding/hex`：`Encode`、`Decode`
  - `net`：`IP`、`IPv4`、`IPv6`、`IPCIDR`、`FQDN`
  - `time`：`Time`、`Format`、`Duration`（RFC 3339 校验）
- **JSON Schema ↔ CUE 互转工具（差异化生态利器）**：
  - 支持将常用 JSON Schema（Draft-07 / 2020-12：`type`、`properties`、`required`、`additionalProperties`、`enum`、`const`、`minimum`/`maximum`、`minLength`/`maxLength`、`pattern`、`oneOf`/`anyOf`/`allOf`、`$ref`）直接转换为可读的 CUE `#Definition`；
  - 支持将受限 CUE `#Definition` 反向导出为标准 JSON Schema。

### 3.3 原生 CLI 与零后端 Web Playground

- **原生 CLI（`mooncue`，支持 Windows / Linux / macOS）**：
  - `mooncue eval [FILES...]`：求值并输出简化后的 CUE 结果（支持 `-c` 要求具体值、`-e EXPR` 提取路径）；
  - `mooncue vet [SCHEMA...] [DATA...]`：用 CUE Schema 校验 JSON / YAML / CUE 数据文件（支持 `-d #Def` 指定定义入口、`--json` 结构化错误输出、退出码 `0` 通过 / `1` 校验失败 / `2` 参数错误）；
  - `mooncue export [FILES...]`：导出具体化 `--out json|yaml|cue`；
  - `mooncue def [FILES...]`：打印化简后的定义视图；
  - `mooncue fmt [--check] [FILES...]`：规范格式化 CUE 源码；
  - `mooncue import-schema SCHEMA.json`：将 JSON Schema 一键转为 CUE 定义。
- **零后端浏览器 CUE Lattice Playground（`cmd/playground` + `examples/web-playground/`）**：
  - 将纯 MoonBit 核心直接编译为浏览器 ES Module，离线本地运行，提供 3 个核心交互视图：
    1. **Live `vet` & Export 工作台**：左栏写 CUE Schema、中栏贴 JSON/YAML 数据、右栏实时展示精确错误定位或导出结果（内置 Kubernetes Deployment、微服务配置、API 参数校验等实用模板）；
    2. **Lattice 格点收敛透视器**：输入两段配置 `A` 与 `B`，可视化展示 `A & B` 每个字段的格点收敛过程（Top → Constraint → Concrete，或冲突变红 `_|_`）；
    3. **JSON Schema → CUE 实时转换 & 有界安全压测台**：一键转换 JSON Schema，并内置析取爆炸/循环引用护栏演示。

### 3.4 明确非目标（Out of Scope，避免范围失控）

- 不实现 `cue mod` 远端 OCI 模块拉取与依赖解析协议；
- 不实现 `cue cmd` 外部系统命令/HTTP/文件副作用执行层（Tooling Layer）；
- 不照搬上游全部冷门标准包（如 `tool/*`、`encoding/protobuf`、`crypto/x509`），聚焦配置与数据校验最核心的 10 个高频包，把每一项都做到与官方 `cue` 100% 行为一致。

---

## 4. 仓库与模块化架构设计

```text
mooncue/
├── moon.mod                      # BigSaltyMan/mooncue, Apache-2.0, moonc >= 0.10.19
├── moon.pkg                      # 根包：简洁高层门面 API（跨 native/js/wasm-gc）
├── mooncue.mbt                   # eval / vet / export_json / export_yaml / format
├── syntax/                       # 词法、AST、递归下降解析器、Span 诊断、格式化器
│   ├── token.mbt
│   ├── lexer.mbt
│   ├── ast.mbt
│   ├── parser.mbt
│   └── format.mbt
├── eval/                         # CUE 格点核心求值引擎
│   ├── value.mbt                 # Value 格点表示、Bottom 诊断树、Closedness 上下文
│   ├── bounds.mbt                # 数值区间化简与矛盾判定（Int64 / BigInt / Double）
│   ├── unify.mbt                 # 核心统一算子 & 与封闭结构传播
│   ├── disjunction.mbt           # 析取 | 分配律展开、默认标记消解与分支预算
│   ├── comprehension.mbt         # for / if / let 推导式与作用域求值
│   ├── cycle.mbt                 # 结构递归与非法循环检测
│   └── limits.mbt                # EvalLimits 资源护栏
├── builtins/                     # 全局内置函数与 10 个高频标准库包
│   ├── core.mbt                  # len, close, and, or, div/mod/quo/rem, matchN
│   ├── strings.mbt
│   ├── list.mbt
│   ├── math_struct.mbt
│   ├── encoding.mbt              # json, yaml, base64, hex
│   └── net_time_regexp.mbt       # net, time, regexp
├── codec/                        # JSON/YAML 互转、Concrete 检查、JSON Schema 互转
│   ├── export.mbt
│   ├── yaml.mbt
│   └── json_schema.mbt
├── cmd/
│   ├── mooncue/                  # 原生 CLI（Windows/Linux/macOS）
│   └── playground/               # 编译为浏览器 ESM 的 JS 导出入口
├── examples/
│   ├── basic-vet/                # 最小可运行 MoonBit 消费示例
│   ├── k8s-template/             # 多层环境统一合并示例
│   └── web-playground/           # 零后端浏览器 Lattice 交互工作台
├── testdata/
│   ├── spec/                     # 200+ 官方规范正/负测试向量
│   └── oracle/                   # 与官方 cue CLI 对拍用例集
├── scripts/
│   ├── differential_oracle.py    # 自动调用官方 cue CLI 与 mooncue 逐例差分对拍
│   ├── build_cli.py              # 多平台 CLI 构建与版本同步
│   ├── build_playground.py       # Web Playground 构建脚本
│   ├── test_playground.py        # Node ESM 自动化验收测试
│   └── release_audit.py          # Clean-Source Mooncakes 发布包审计与三目标消费验货
├── docs/
│   ├── language-support.md       # 逐条对照官方 CUE Spec 的支持矩阵
│   ├── architecture.md           # 格点模型、封闭传播与循环检测设计文档
│   ├── cli.md                    # CLI 手册与退出码契约
│   └── builtins.md               # 标准库包与函数参考
├── README.md                     # 英文主页（适配 mooncakes.io）
├── README.zh-CN.md               # 中文主页
├── CHANGELOG.md
└── LICENSE                       # Apache-2.0
```

### 4.1 预期公开 API 示例（根包 `BigSaltyMan/mooncue`）

```moonbit
// 1. 校验外部 JSON 配置是否满足 CUE Schema
let schema =
  #|#Server: {
  #|  host: string | *"127.0.0.1"
  #|  port: int & >=1 & <=65535
  #|  tls?: bool
  #|}
  #|server: #Server
let data = #"{"server": {"port": 8080}}"#

let result = @mooncue.vet_json(schema, data)
// => Ok(Value) 或 Err(CueErrors)（含字段路径 server.port、行号与冲突原因）

// 2. 合并多层配置并导出为规范 JSON
let json_text = @mooncue.export_json([base_cue, prod_overlay_cue])

// 3. 格式化 CUE 源码
let formatted = @mooncue.format(raw_cue)
```

---

## 5. 差分对拍与质量保障体系

1. **官方 `cue` CLI 自动化差分对拍（最硬验收王牌）**
   - 在 GitHub Actions 中直接安装官方固定版本的 `cue` 二进制（如 `v0.12.x`）；
   - `scripts/differential_oracle.py` 批量执行 `testdata/oracle/` 下 **200+ 组涵盖全特性的正/负用例**：
     - 正用例：比对 `mooncue export --out json` 与 `cue export --out json` 的规范化 JSON 语义 **100% 一致**；
     - 负用例：比对 `mooncue vet` 与 `cue vet` 均判定失败且报错指向相同字段路径；
     - 格式化用例：比对 `mooncue fmt` 幂等性（`fmt(fmt(x)) == fmt(x)`）且语义零漂移。
2. **格点代数定律与模糊测试**
   - 自动化验证格点核心公理：`a & b == b & a`（交换律）、`(a & b) & c == a & (b & c)`（结合律）、`a & a == a`（幂等律）、`a & _ == a`（Top 单位元）、`a & _|_ == _|_`（Bottom 吸收元）。
3. **红队抗攻击与边界护栏测试**
   - 专门构造析取组合爆炸、相互循环引用、超深嵌套结构体、非法 UTF-8/截断输入、畸形数值区间边界（`Int64::min_value` / 浮点 NaN/Inf）与 CLI 路径安全测试，验证全部在 `EvalLimits` 内快速 fail-closed，零崩溃、零挂死。
4. **全平台 & 三目标矩阵 CI**
   - 库核心：`native` / `js` / `wasm-gc` 三目标 `--deny-warn` 全量检查与测试；
   - 原生 CLI：Windows `x86_64`、Linux `x86_64`、macOS `arm64` 构建与端到端 CLI 测试；
   - 发布前审计：Clean-Source `git archive` 打包审计 + 隔离环境三目标消费验货。

---

## 6. 四周开发与交付里程碑（按 1 个月周期倒排）

### 第 1 周：工程骨架 + 完整词法/语法/AST + `fmt` + CI 就绪
- **交付目标**：
  - 初始化公开仓库（Apache-2.0、`.github/workflows/ci.yml`、`.moonignore`、`moon.mod`）；
  - 完成 `syntax` 全量词法、递归下降解析器（完整支持 JSON 超集、插值、定义 `#Def`、可选/必填字段、推导式、单位数字）、精确 `Span` 诊断和 `format` 格式化器；
  - 跑通 60+ 语法正/负单测 + `fmt` 幂等测试 + 三目标 CI 绿灯。
- **验收标志**：能无损解析并格式化真实世界的 Kubernetes / CI CUE 配置文件。

### 第 2 周：核心格点求值器 + 封闭语义 + 官方 `cue` 对拍上线
- **交付目标**：
  - 完成 `eval` 核心：值格点、数值区间化简（`bounds.mbt`）、统一运算 `&`、析取 `|` 与默认值 `*v`、递归封闭 `#Def` / `close()` / `...`、模式约束 `[string]: T`；
  - 完成具体化检查与 JSON 导出（`codec/export.mbt`）；
  - **上线 `scripts/differential_oracle.py`**，在 GitHub Actions 中首次拉起官方 `cue` 二进制跑通 **100+ 核心格点与封闭性对拍用例**。
- **验收标志**：核心格点代数律 + 100+ 官方 `cue` 对拍用例 100% 通过。

### 第 3 周：推导式 + 10 个高频标准库包 + 循环检测/护栏 + 原生 CLI
- **交付目标**：
  - 完成 `for`/`if`/`let` 推导式、动态字段名、合法结构递归与非法循环检测、`EvalLimits` 预算护栏；
  - 完成全局内置函数与 10 个高频标准库包（`strings`/`list`/`math`/`struct`/`regexp`/`encoding/json|yaml|base64|hex`/`net`/`time`）+ YAML 编解码；
  - 完成原生 CLI `cmd/mooncue`（`eval` / `vet` / `export` / `def` / `fmt`）及跨平台 CLI 测试套件；
  - 官方 `cue` 差分对拍用例扩充至 **200+**。
- **验收标志**：CLI 可直接替代官方 `cue` 完成常见配置的 `vet` 校验与 `export` 导出。

### 第 4 周：JSON Schema 互转 + Web Playground + 红队加固 + 正式发布
- **交付目标**：
  - 完成 `codec/json_schema.mbt`（JSON Schema Draft-07/2020-12 ↔ CUE 互转）与 `mooncue import-schema`；
  - 完成零后端浏览器 `examples/web-playground`（3 大交互视图）及 `scripts/test_playground.py` Node ESM 自动化验收；
  - 执行一轮针对解析器、求值器、CLI、Playground 的红队边界攻防与修复；
  - 完善中英双版 `README.md` / `README.zh-CN.md`、完整 `docs/` 与可运行示例；
  - 执行 Clean-Source 发布审计，正式发布 `BigSaltyMan/mooncue@0.1.0` 至 `mooncakes.io` + 三目标真网消费验货 + GitHub Release 发行包。
- **验收标志**：9 项黑客松验收指标 100% 绿灯闭环。

---

## 7. 关键技术难点与风险控制

| 技术难点 | 风险说明 | 应对方案 |
|---|---|---|
| **1. 封闭性传播（Closedness）** | CUE 的 `#Def`、`close()`、嵌入和 `&` 组合时，哪些字段允许、哪些拒绝是 CUE 求值器最易出错的语义。 | 采用显式 `ClosednessContext`（记录每个结构体所属定义树与嵌入组，对齐 CUE Evaluator v3 思想），并单列 40+ 组封闭性边界用例与官方 `cue` 逐条对拍。 |
| **2. 析取组合爆炸与死循环** | 多个析取相交会产生笛卡尔积，深层自引用易导致递归爆栈或超时。 | 统一前先做单调剪枝与公共约束下推；在 `EvalLimits` 中强制限制 `max_disjunction_branches`、`max_eval_steps`、`max_depth`，触顶立即返回可诊断错误。 |
| **3. 数值精度与区间化简** | CUE 区分 `int` 与 `float`，支持大整数与混合比较（如 `int & >=1.5 & <4.2` 应等价于 `2 | 3 | 4`）。 | 使用精确数值表示（`Int64` / `BigInt` 与 `Double` 严格分层比较），在 `bounds.mbt` 中对整型边界做上下取整收敛并单独做数学性质单测。 |
| **4. 依赖精简与三目标兼容** | 避免引入只支持单一后端或与工具链冲突的重依赖。 | 核心解析与求值 **零外部依赖**（仅依赖 `moonbitlang/core`），确保 `native` / `js` / `wasm-gc` 三目标开箱即编译通过且产物体积小巧。 |

---

## 8. 正式开干前最后一步确认清单

- [ ] 提交黑客松初审报名前，拉一次最新 `https://mooncakes.io/git/index` 再次确认 `cue` 仍无撞车实现：
  ```sh
  git clone --depth 1 https://mooncakes.io/git/index /tmp/mc-idx && grep -riE 'cuelang|cue config|cue language' /tmp/mc-idx/user/
  ```
- [ ] 在 GitHub 创建公开仓库 `BigSaltyMan/mooncue`（Apache-2.0 协议）并锁定 `moonc >= 0.10.19`；
- [ ] 在本地确认官方 `cue` 二进制（`cue version`）可用，确保第 2 周即可跑通自动化差分对拍。
