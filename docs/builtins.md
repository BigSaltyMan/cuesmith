# Built-in Functions and Standard Library Reference

This document is the source-verified reference for every global built-in function (`eval/eval.mbt`) and standard library package (`builtins/`) implemented in CueSmith (`BigSaltyMan/cuesmith`).

All standard library packages are wired automatically when using the root facade (`@cuesmith.eval`, `@cuesmith.eval_all`, `@cuesmith.vet*`, `@cuesmith.export*`), the CLI (`cuesmith`), or `@builtins.default_eval_config(limits?)`.

---

## Table of Contents

- [Global Built-in Functions (9)](#global-built-in-functions-9)
- [Standard Library Packages (22)](#standard-library-packages-22)
  - [`strings`](#strings)
  - [`list`](#list)
  - [`math`](#math)
  - [`math/bits`](#mathbits)
  - [`struct`](#struct)
  - [`regexp`](#regexp)
  - [`encoding/json`](#encodingjson)
  - [`encoding/yaml`](#encodingyaml)
  - [`encoding/base64`](#encodingbase64)
  - [`encoding/hex`](#encodinghex)
  - [`encoding/csv`](#encodingcsv)
  - [`net`](#net)
  - [`time`](#time)
  - [`strconv`](#strconv)
  - [`path`](#path)
  - [`crypto/md5`](#cryptomd5)
  - [`crypto/sha1`](#cryptosha1)
  - [`crypto/sha256`](#cryptosha256)
  - [`crypto/sha512`](#cryptosha512)
  - [`crypto/hmac`](#cryptohmac)
  - [`uuid`](#uuid)
  - [`html`](#html)
- [Deferred Validator Semantics](#deferred-validator-semantics)

---

## Global Built-in Functions (9)

Global built-ins are available in every CUE file without an `import` statement. Per the CUE specification, any global built-in identifier can be shadowed by a local field, `let` binding, or alias in an enclosing lexical scope.

| Function | Signature | Description & Edge Cases |
| --- | --- | --- |
| `len(x)` | `(string \| bytes \| [..._] \| {...}) -> int` | Returns the UTF-8 **byte length** for `string`, byte count for `bytes`, element count for a closed `list` (open lists yield `Incomplete`), or the count of regular non-optional fields (normal + required `!`; excludes optional `?`, hidden `_`, definitions `#`, and hidden definitions `_#`) for a `struct`. |
| `close(x)` | `(_) -> _` | Recursively closes all regular structs inside `x` (including nested structs inside lists, disjunctions, pattern value constraints, and constrained values). Structs containing an explicit `...` remain open; definitions (`#Def`) and hidden fields (`_x`) are left untouched. |
| `and(list)` | `([..._]) -> _` | Unifies every element of a closed list left-to-right starting from `_` (`Top`). `and([])` evaluates to `_`. Open lists return `Incomplete`. |
| `or(list)` | `([..._]) -> _` | Builds an unmarked disjunction `e1 \| e2 \| ...` from a closed list. `or([])` evaluates to `_\|_` (`ValueConflict`: empty disjunction). Open lists return `Incomplete`. |
| `div(a, b)` | `(int, int) -> int` | Euclidean integer division (`b != 0`) paired with `mod(a, b)` such that `a == b * div(a, b) + mod(a, b)` and `0 <= mod(a, b) < \|b\|`. Also available as infix `a div b`. |
| `mod(a, b)` | `(int, int) -> int` | Non-negative Euclidean integer remainder (`0 <= r < \|b\|`). Also available as infix `a mod b`. |
| `quo(a, b)` | `(int, int) -> int` | Truncated integer division toward zero (`b != 0`) paired with `rem(a, b)` such that `a == b * quo(a, b) + rem(a, b)`. Also available as infix `a quo b`. |
| `rem(a, b)` | `(int, int) -> int` | Truncated integer remainder carrying the sign of dividend `a`. Also available as infix `a rem b`. |
| `matchN(count, patterns)` | `(int_constraint, [..._]) -> validator` | Deferred validator constraint: validates that a deeply concrete candidate unifies cleanly with `k` schemas from the closed list `patterns`, where `k` satisfies `count` (a concrete `int`, numeric bound such as `>=1`, or disjunction such as `1 \| 2`). |

### Examples

```cue
// len, close, and, or
strBytes: len("héllo")        // 6 (UTF-8 byte length)
listLen:  len([1, 2, 3])      // 3
structN:  len({a: 1, b?: 2, _h: 3, #D: {}}) // 1

merged:  and([{a: int}, {a: 42, b: "ok"}]) // {a: 42, b: "ok"}
choices: or(["dev", "staging", "prod"])    // "dev" | "staging" | "prod"
closed:  close({host: string})

// Euclidean vs truncated integer division
qDiv: div(-7, 3) // -3
rMod: mod(-7, 3) //  2   (-7 == 3*(-3) + 2)
qQuo: quo(-7, 3) // -2
rRem: rem(-7, 3) // -1   (-7 == 3*(-2) + (-1))

// matchN: XOR (oneOf) and negation (not)
#Exclusive: matchN(1, [{a: int}, {b: string}])
#NonZero:   number & matchN(0, [0])
```

---

## Standard Library Packages (22)

Import packages by their standard CUE path (for example `import "strings"` or `import j "encoding/json"`). When no explicit alias is written, the default local identifier is the final path segment (e.g. `json` for `"encoding/json"`).

---

### `strings`

`import "strings"` (`builtins/strings.mbt`)

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `strings.HasPrefix` | `(s: string, prefix: string) -> bool` | Function | Returns `true` if `s` starts with `prefix`. |
| `strings.HasSuffix` | `(s: string, suffix: string) -> bool` | Function | Returns `true` if `s` ends with `suffix`. |
| `strings.Contains` | `(s: string, substr: string) -> bool` | Function | Linear-time KMP substring check (`substr == ""` always returns `true`). |
| `strings.Split` | `(s: string, sep: string) -> [...string]` | Function | Splits `s` on all occurrences of `sep`. Empty `sep` splits into individual Unicode scalar values. Output size is bounded by `max_output_bytes`. |
| `strings.Join` | `(list: [...string], sep: string) -> string` | Function | Joins a closed list of concrete strings with `sep`. Output size is bounded by `max_output_bytes`. |
| `strings.ToLower` | `(s: string) -> string` | Function | Unicode 16.0.0 simple 1-to-1 lowercase conversion (matching Go `unicode.ToLower`). |
| `strings.ToUpper` | `(s: string) -> string` | Function | Unicode 16.0.0 simple 1-to-1 uppercase conversion (matching Go `unicode.ToUpper`). |
| `strings.TrimSpace` | `(s: string) -> string` | Function | Trims leading and trailing ASCII and Unicode whitespace (`U+0009..U+000D`, `U+0020`, `U+0085`, `U+00A0`, `U+1680`, `U+2000..U+200A`, `U+2028`, `U+2029`, `U+202F`, `U+205F`, `U+3000`). |
| `strings.Replace` | `(s: string, old: string, new: string, n: int) -> string` | Function | Replaces up to `n` non-overlapping occurrences of `old` with `new`. `n < 0` replaces all; `n == 0` returns `s`; `old == ""` inserts `new` before each rune and at the end. |
| `strings.MinRunes` | `(n: int) -> validator(string)` | Validator | Requires `n >= 0`. Passes when the candidate string contains at least `n` Unicode scalar values (runes). |
| `strings.MaxRunes` | `(n: int) -> validator(string)` | Validator | Requires `n >= 0`. Passes when the candidate string contains at most `n` Unicode scalar values (runes). |
| `strings.ByteSlice` | `(s: string \| bytes, start: int, end: int) -> bytes` | Function | Encodes `string` as UTF-8 bytes if needed and returns the slice `[start:end]` (`0 <= start <= end <= len`). |

```cue
import "strings"

#Username: string & strings.MinRunes(3) & strings.MaxRunes(32)
norm:      strings.ToLower(strings.TrimSpace("  Alice  ")) // "alice"
parts:     strings.Split("a,b,c", ",")                     // ["a", "b", "c"]
joined:    strings.Join(["v1", "users"], "/")              // "v1/users"
replaced:  strings.Replace("foo-bar-foo", "foo", "baz", 1) // "baz-bar-foo"
raw:       strings.ByteSlice("hello", 1, 4)                // 'ell'
```

---

### `list`

`import "list"` (`builtins/list.mbt`)

#### Comparator Constants

- `list.Ascending` — ascending order comparator for `list.Sort`
- `list.Descending` — descending order comparator for `list.Sort`

#### Functions & Validators

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `list.Contains` | `(xs: [..._], v: _) -> bool` | Function | Deep structural equality check across elements of closed list `xs`. Numerically equal `int`/`float` values (such as `1` and `1.0`) compare equal. |
| `list.Concat` | `(lists: [...[..._]]) -> [..._]` | Function | Concatenates a closed list of closed lists into a single closed list. |
| `list.FlattenN` | `(xs: [..._], depth: int) -> [..._]` | Function | Flattens nested closed lists up to `depth` levels (`depth == 0` copies shallowly; `depth < 0` flattens fully within `max_depth`). |
| `list.Sort` | `(xs: [...T], cmp: list.Ascending \| list.Descending) -> [...T]` | Function | Stable merge sort over homogeneous concrete scalars (`number`, `string`, or `bytes`). Custom CUE comparator structs (`{x: _, y: _, less: ...}`) are not supported and return `InvalidArg`. |
| `list.SortStrings` | `(xs: [...string]) -> [...string]` | Function | Stable merge sort over a closed list of concrete strings in ascending lexicographic order. |
| `list.UniqueItems` | `validator([..._])` / `() -> validator([..._])` / `(xs: [..._]) -> bool` | Validator & Function | Usable as a bare validator (`list.UniqueItems`), 0-arg call (`list.UniqueItems()`), or 1-arg predicate (`list.UniqueItems(xs)`). Rejects duplicate concrete elements using deep structural equality. |
| `list.MinItems` | `(n: int) -> validator([..._])` | Validator | Requires `n >= 0`. Passes once fixed prefix length `>= n`; fails on a closed list shorter than `n`. |
| `list.MaxItems` | `(n: int) -> validator([..._])` | Validator | Requires `n >= 0`. Fails immediately if fixed prefix length `> n`; passes on a closed list with `<= n` elements. |
| `list.MatchN` | `(n: int_constraint, schema: _) -> validator([..._])` / `(xs: [..._], n: int_constraint, schema: _) -> bool` | Validator & Function | Checks whether the number of elements in a closed list matching `schema` satisfies integer constraint `n` (concrete `int`, bound such as `>=1`, or disjunction). Also powers JSON Schema `contains` / `minContains` / `maxContains`. |
| `list.Slice` | `(xs: [..._], start: int, end: int) -> [..._]` | Function | Returns sublist `xs[start:end]` (`0 <= start <= end <= len(xs)`). |
| `list.Repeat` | `(xs: [..._], count: int) -> [..._]` | Function | Repeats closed list `xs` `count` times (`count >= 0`; bounded by `max_output_bytes`). |

```cue
import "list"

#Tags: [...string] & list.MinItems(1) & list.MaxItems(8) & list.UniqueItems
sorted: list.Sort([3, 1, 2], list.Ascending)       // [1, 2, 3]
flat:   list.FlattenN([[1, [2]], [3]], -1)         // [1, 2, 3]
hasApi: list.Contains(["web", "api"], "api")       // true
sub:    list.Slice(["a", "b", "c", "d"], 1, 3)     // ["b", "c"]
```

---

### `math`

`import "math"` (`builtins/math_struct.mbt`)

#### Constants (`float`)

| Constant | Value |
| --- | --- |
| `math.Pi` | `3.141592653589793` |
| `math.E` | `2.718281828459045` |
| `math.Phi` | `1.618033988749895` |
| `math.Sqrt2` | `1.4142135623730951` |
| `math.Ln2` | `0.6931471805599453` |
| `math.Ln10` | `2.302585092994046` |
| `math.Log2E` | `1.4426950408889634` |
| `math.Log10E` | `0.4342944819032518` |

#### Functions & Validators

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `math.Abs` | `(x: number) -> int \| float` | Function | Preserves exact arbitrary-precision `int` for `int` inputs and exact base-10 `Decimal` `float` for `float` inputs. |
| `math.Ceil` | `(x: number) -> int` | Function | Exact ceiling on `Decimal` toward `+Inf`, returned as `BigInt`. |
| `math.Floor` | `(x: number) -> int` | Function | Exact floor on `Decimal` toward `-Inf`, returned as `BigInt`. |
| `math.Round` | `(x: number) -> int` | Function | Exact half-away-from-zero rounding on `Decimal` (matching Go `math.Round`), returned as `BigInt`. |
| `math.Pow` | `(x: number, y: number) -> float` | Function | Exponentiation `x^y`: uses exact base-10 `Decimal::mul` fast exponentiation for integer exponents `0 <= y <= 256` within `DECIMAL_MAX_SCALE_OP` (`4096`), falling back to finite `Double` approximation converted to `Decimal` otherwise. Overflow, `NaN`, or negative base with non-integer exponent yields `InvalidOp`. |
| `math.Sqrt` | `(x: number) -> float` | Function | Square root (finite `Double` approximation converted to `Decimal`). Negative `x` yields `InvalidOp`. |
| `math.MultipleOf` | `(m: number) -> validator(number)` | Validator | Requires non-zero `m`. Uses exact `BigInt` modulo for `(Int, Int)` and exact GCD + `2`/`5` factor cancellation without constructing `10^delta` across normalized base-10 `Decimal`s (`[-100_000, 100_000]` exponent range, bounded by `EvalBudget` steps) when either operand is `Float` — preserving arbitrary decimal precision without IEEE-754 rounding. |

```cue
import "math"

#Step100: int & math.MultipleOf(100)
#Whole:   number & math.MultipleOf(1) // accepts 1, 1.0, 2.0; rejects 1.5
area:     math.Pi * math.Pow(3, 2)
rounded:  math.Round(2.5)             // 3
```

---

### `struct`

`import "struct"` (`builtins/math_struct.mbt`)

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `struct.MinFields` | `(n: int) -> validator({...})` | Validator | Requires `n >= 0`. Counts regular normal fields (`f.kind == Regular && f.constraint == Normal`). Fails early if closedness rules prove the struct can never reach `n` fields. |
| `struct.MaxFields` | `(n: int) -> validator({...})` | Validator | Requires `n >= 0`. Fails when regular normal field count exceeds `n`. |

```cue
import "struct"

#Labels: {
	[string]: string
} & struct.MinFields(1) & struct.MaxFields(16)
```

---

### `regexp`

`import "regexp"` (`builtins/net_time_regexp.mbt`)

Uses CueSmith's pure-MoonBit RE2-compatible Thompson NFA engine (`eval/regex.mbt`, `eval/regex_unicode.mbt`, Unicode 16.0.0) with linear `O(states * chars)` execution and zero backtracking.

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `regexp.Match` | `(pattern: string, s: string) -> bool` | Function | Unanchored substring match of `pattern` against `s` (use `^...$` for full-string match). |
| `regexp.Find` | `(pattern: string, s: string) -> string` | Function | Returns the leftmost-first match substring, or `_\|_` (`ValueConflict: "no match"`) if unmatched. |
| `regexp.Valid` | `validator(string)` / `(pattern: string) -> true \| _\|_` | Validator & Function | Bare validator (`regexp.Valid`) or 1-arg call validating that `pattern` compiles under CueSmith's RE2 NFA compiler. |

```cue
import "regexp"

#Pattern: regexp.Valid
matched:  regexp.Match("^[a-z]+-[0-9]+$", "app-42") // true
token:    regexp.Find("[0-9]+", "release-2026-rc1") // "2026"
```

---

### `encoding/json`

`import "encoding/json"` (`builtins/encoding.mbt`)

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `encoding/json.Marshal` | `(v: _) -> string` | Function | Concretizes `v` and serializes compact deterministic RFC 8259 JSON (sorted object keys; `bytes` encoded as standard base64 strings). |
| `encoding/json.Unmarshal` | `(data: string \| bytes) -> _` | Function | Parses strict RFC 8259 JSON (`bytes` decoded as strict UTF-8). Rejects comments, trailing commas, unquoted keys, and non-finite numbers. Duplicate object keys unify under CUE lattice rules. |
| `encoding/json.Validate` | `(schema: _) -> validator(string \| bytes)` / `(data: string \| bytes, schema: _) -> true \| _\|_` | Validator & Function | 1-arg form returns a `string \| bytes` validator; 2-arg form parses strict JSON `data`, unifies with `schema`, checks concreteness, and returns `true` or `_\|_`. |
| `encoding/json.Indent` | `(src: string \| bytes, prefix: string, indent: string) -> string` | Function | Validates and pretty-prints RFC 8259 JSON `src` using `prefix` and `indent` strings (bounded by `max_output_bytes`). |

```cue
import "encoding/json"

#Payload: {id: int, ok: bool}
encoded:  json.Marshal({ok: true, id: 7})               // "{\"id\":7,\"ok\":true}"
decoded:  json.Unmarshal(encoded)                        // {id: 7, ok: true}
rawField: json.Validate(#Payload) & "{\"id\":1,\"ok\":true}"
pretty:   json.Indent(encoded, "", "  ")
```

---

### `encoding/yaml`

`import "encoding/yaml"` (`builtins/encoding.mbt`)

Operates on CueSmith's single-document YAML 1.2 Core Schema subset with string mapping keys (`codec/yaml.mbt`).

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `encoding/yaml.Marshal` | `(v: _) -> string` | Function | Concretizes `v` and serializes deterministic YAML 1.2 Core Schema text (sorted mapping keys; `bytes` exported as base64 strings). Note: output does not append a trailing `\n` (see Known Version Diffs in [`docs/language-support.md`](./language-support.md)). |
| `encoding/yaml.Unmarshal` | `(data: string \| bytes) -> _` | Function | Parses single-document YAML 1.2 Core Schema (`bytes` decoded as strict UTF-8). Multi-document streams, anchors/aliases, and non-string mapping keys are rejected. |
| `encoding/yaml.Validate` | `(schema: _) -> validator(string \| bytes)` / `(data: string \| bytes, schema: _) -> true \| _\|_` | Validator & Function | 1-arg form returns a `string \| bytes` validator; 2-arg form parses YAML `data`, unifies with `schema`, checks concreteness, and returns `true` or `_\|_`. |

```cue
import "encoding/yaml"

#Cfg: {host: string, port: int}
doc:  yaml.Marshal({host: "localhost", port: 8080})
obj:  yaml.Unmarshal("host: localhost\nport: 8080\n")
raw:  yaml.Validate(#Cfg) & "host: localhost\nport: 8080\n"
```

---

### `encoding/base64`

`import "encoding/base64"` (`builtins/encoding.mbt`)

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `encoding/base64.Encode` | `(encoding: null, data: string \| bytes) -> string` | Function | Standard RFC 4648 base64 encoding (`A-Z`, `a-z`, `0-9`, `+`, `/`, `=` padding). `encoding` **must** be `null`; non-null custom encoding structs return `InvalidArg`. |
| `encoding/base64.Decode` | `(encoding: null, s: string) -> bytes` | Function | Strict RFC 4648 base64 decoding returning `bytes`. Rejects lengths not divisible by 4, illegal characters, and non-zero unused padding bits. `encoding` **must** be `null`. |

```cue
import "encoding/base64"

enc: base64.Encode(null, "hello")      // "aGVsbG8="
dec: base64.Decode(null, "aGVsbG8=")   // 'hello'
```

---

### `encoding/hex`

`import "encoding/hex"` (`builtins/encoding.mbt`)

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `encoding/hex.Encode` | `(data: string \| bytes) -> string` | Function | Encodes UTF-8 bytes of `string` or raw `bytes` as lowercase hexadecimal. |
| `encoding/hex.Decode` | `(s: string) -> bytes` | Function | Decodes an even-length hexadecimal string (case-insensitive) into `bytes`. |

```cue
import "encoding/hex"

enc: hex.Encode("hi")     // "6869"
dec: hex.Decode("6869")   // 'hi'
```

---

### `net`

`import "net"` (`builtins/net_time_regexp.mbt`)

Every member in `net` works both as a bare validator (`host: net.IPv4`) and as a 1-argument function call (`ok: net.IPv4("10.0.0.1")`).

| Symbol | Accepted Input Types | Call Return on Invalid | Semantics & Notes |
| --- | --- | --- | --- |
| `net.IP` | `string \| bytes \| [...int]` | `false` | Accepts valid IPv4 or IPv6 strings/UTF-8 bytes, or closed lists of 4 (IPv4) or 16 (IPv6) integer octets (`0..=255`). |
| `net.IPv4` | `string \| bytes \| [...int]` | `false` | Strict dotted-quad IPv4 (`0..=255`, no leading zeros) or closed 4-element octet list (`0..=255`). |
| `net.IPv6` | `string \| bytes \| [...int]` | `false` | RFC 4291/5952 IPv6 (including `::` compression, embedded IPv4 tail, and optional `%zone`), or closed 16-element octet list (`0..=255`). |
| `net.IPCIDR` | `string \| bytes` | `_\|_` (`InvalidArg`) | IPv4 `/0..32` or IPv6 `/0..128` CIDR notation (no zone ID, no leading zeros in prefix length). Returns `true` when valid or `_\|_` when invalid. |
| `net.FQDN` | `string` | `false` | ASCII hostname: total length `1..=253` (excluding optional trailing `.`), at least 2 labels unless terminated by `.`, labels `1..=63` chars `[A-Za-z0-9-]` with no leading/trailing `-`, TLD contains at least one ASCII letter. |

```cue
import "net"

#Network: {
	bind:   net.IPv4 | *"127.0.0.1"
	ipv6?:  net.IPv6
	subnet: net.IPCIDR | *"10.0.0.0/16"
	domain: net.FQDN
}

isV4: net.IPv4([127, 0, 0, 1]) // true
```

---

### `time`

`import "time"` (`builtins/net_time_regexp.mbt`)

#### Standard Layout Constants (`string`)

All 18 Go/CUE reference-time (`Mon Jan 2 15:04:05 MST 2006`) layout constants are provided:

| Constant | Value |
| --- | --- |
| `time.RFC3339` | `"2006-01-02T15:04:05Z07:00"` |
| `time.RFC3339Nano` | `"2006-01-02T15:04:05.999999999Z07:00"` |
| `time.DateOnly` | `"2006-01-02"` |
| `time.TimeOnly` | `"15:04:05"` |
| `time.DateTime` | `"2006-01-02 15:04:05"` |
| `time.RFC822` | `"02 Jan 06 15:04 MST"` |
| `time.RFC822Z` | `"02 Jan 06 15:04 -0700"` |
| `time.RFC850` | `"Monday, 02-Jan-06 15:04:05 MST"` |
| `time.RFC1123` | `"Mon, 02 Jan 2006 15:04:05 MST"` |
| `time.RFC1123Z` | `"Mon, 02 Jan 2006 15:04:05 -0700"` |
| `time.ANSIC` | `"Mon Jan _2 15:04:05 2006"` |
| `time.UnixDate` | `"Mon Jan _2 15:04:05 MST 2006"` |
| `time.RubyDate` | `"Mon Jan 02 15:04:05 -0700 2006"` |
| `time.Kitchen` | `"3:04PM"` |
| `time.Stamp` | `"Jan _2 15:04:05"` |
| `time.StampMilli` | `"Jan _2 15:04:05.000"` |
| `time.StampMicro` | `"Jan _2 15:04:05.000000"` |
| `time.StampNano` | `"Jan _2 15:04:05.000000000"` |

#### Functions & Validators

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `time.Time` | `validator(string)` / `(s: string) -> true \| _\|_` | Validator & Function | Validates strict RFC 3339 timestamps (`YYYY-MM-DD[T\|t]HH:MM:SS[.frac](Z\|z\|±HH:MM)`) with Gregorian leap-year calendar validation. |
| `time.Duration` | `validator(string)` / `(s: string) -> true \| _\|_` | Validator & Function | Validates Go-style signed durations (`0` or concatenated `<num><unit>` terms with units `ns`, `us`/`µs`/`μs`, `ms`, `s`, `m`, `h`). Total nanoseconds are accumulated exactly and checked against signed 64-bit bounds `[-2^63, 2^63 - 1]`. |
| `time.Format` | `(layout: string) -> validator(string)` / `(value: string, layout: string) -> true \| _\|_` | Validator & Function | 1-arg form returns a string validator checking against Go `layout`; 2-arg form validates `value` against `layout` directly (note parameter order `(value, layout)`). Checks leap-year calendar dates, day-of-year (`002`/`__2`) consistency, 12h/24h AM/PM agreement, and `.`/`,` fractional seconds. |

```cue
import "time"

#Schedule: {
	startsAt:  time.Time
	window:    time.Duration | *"15m"
	runDate:   time.Format(time.DateOnly)
}

okDate: time.Format("2026-11-27", time.DateOnly) // true
```

---

### `encoding/csv`

`import "encoding/csv"` (`builtins/csv.mbt`)

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `encoding/csv.Decode` | `(r: string \| bytes) -> [...[...string]]` | Function | Decodes RFC 4180 CSV text (supporting quoted fields, `""` escapes, `\r\n`/`\n`, and `EvalBudget` step/output bounds) into rows of strings. |
| `encoding/csv.Encode` | `(rows: [...[...string]]) -> string` | Function | Encodes closed 2-D string lists into RFC 4180 CSV text (escaping `,`, `"`, `\r`, `\n`), bounded by `max_output_bytes`. |

---

### `strconv`

`import "strconv"` (`builtins/strconv.mbt`)

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `strconv.Atoi` | `(s: string) -> int` | Function | Parses a base-10 signed integer string into an arbitrary-precision `int`. |
| `strconv.ParseInt` | `(s: string, base: int, bitSize: int) -> int` | Function | Parses integer string `s` in `base` (`0` or `2..36`) and validates signed range for `bitSize` (`0..64`). |
| `strconv.ParseUint` | `(s: string, base: int, bitSize: int) -> int` | Function | Parses unsigned integer string `s` in `base` (`0` or `2..36`) and validates range for `bitSize` (`0..64`). |
| `strconv.ParseFloat` | `(s: string, bitSize: int) -> float` | Function | Parses floating-point string `s` into base-10 `Decimal` (validating `32`/`64`-bit range). |
| `strconv.ParseBool` | `(str: string) -> bool` | Function | Parses `"1"`, `"t"`, `"T"`, `"true"`, `"TRUE"`, `"True"` / `"0"`, `"f"`, `"F"`, `"false"`, `"FALSE"`, `"False"`. |
| `strconv.ParseNumber` | `(s: string) -> number` | Function | Parses a CUE numeric literal string including `_` separators and SI/IEC multipliers (`K`..`P`, `Ki`..`Pi`) (CUE v0.16+). |
| `strconv.FormatBool` | `(b: bool) -> string` | Function | Returns `"true"` or `"false"`. |
| `strconv.FormatInt` | `(i: int, base: int) -> string` | Function | Formats signed `int` `i` in `base` (`2..36`). |
| `strconv.FormatUint` | `(i: int, base: int) -> string` | Function | Formats non-negative `int` `i` as unsigned in `base` (`2..36`). |
| `strconv.FormatFloat` | `(f: number, fmt: int, prec: int, bitSize: int) -> string` | Function | Formats `number` `f` using Go `strconv.FormatFloat` format rune code point (e.g. `102` for `'f'`, `'e'`, `'E'`, `'g'`, `'G'`) and precision `prec` (portable CUE code uses `int` code points; CueSmith also accepts single-rune `bytes`). |
| `strconv.Quote` | `(s: string) -> string` | Function | Returns a double-quoted Go/CUE-escaped string literal. |
| `strconv.QuoteToASCII` | `(s: string) -> string` | Function | Returns an ASCII-escaped double-quoted string literal (`\uXXXX` / `\UXXXXXXXX`). |
| `strconv.Unquote` | `(s: string) -> string` | Function | Unquotes a double-quoted, backtick raw, or single-quoted literal. |
| `strconv.IsPrint` | `(r: int) -> bool` | Function | Reports whether Unicode code point `r` (integer or single-rune `bytes` literal such as `'A'`) is printable. |
| `strconv.IsGraphic` | `(r: int) -> bool` | Function | Reports whether Unicode code point `r` is a Unicode graphic character. |

---

### `path`

`import "path"` (`builtins/path.mbt`)

#### OS Constants (`string`)

- `path.Unix` (`"unix"`)
- `path.Windows` (`"windows"`)

#### Functions

All functions accept an optional trailing `os` parameter (`path.Unix` or `path.Windows`, defaulting to Unix lexical path rules when omitted).

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `path.Clean` | `(p: string, os?: OS) -> string` | Function | Returns the shortest lexical equivalent path. |
| `path.Base` | `(p: string, os?: OS) -> string` | Function | Returns the final element of `p`. |
| `path.Dir` | `(p: string, os?: OS) -> string` | Function | Returns all but the final element of `p`. |
| `path.Ext` | `(p: string, os?: OS) -> string` | Function | Returns the file name extension of `p`. |
| `path.IsAbs` | `(p: string, os?: OS) -> bool` | Function | Reports whether `p` is an absolute path for `os`. |
| `path.Split` | `(p: string, os?: OS) -> [string, string]` | Function | Splits `p` immediately after the final separator into `[dir, file]`. |
| `path.SplitList` | `(p: string, os?: OS) -> [...string]` | Function | Splits a list of paths joined by the OS separator (`:` or `;`). |
| `path.Join` | `(elems: [...string], os?: OS) -> string` | Function | Joins `elems` and cleans the resulting path. |
| `path.FromSlash` | `(p: string, os?: OS) -> string` | Function | Replaces `/` with the OS path separator. |
| `path.ToSlash` | `(p: string, os?: OS) -> string` | Function | Replaces OS path separators with `/`. |
| `path.VolumeName` | `(p: string, os?: OS) -> string` | Function | Returns the leading volume name (`C:`, UNC `\\host\share`, or `""`). |
| `path.Resolve` | `(dir: string, sub: string, os?: OS) -> string` | Function | Resolves `sub` relative to `dir`. |
| `path.Rel` | `(base: string, target: string, os?: OS) -> string` | Function | Returns a relative path from `base` to `target` (fails with `InvalidOp` if impossible). |
| `path.Match` | `(pattern: string, name: string, os?: OS) -> bool` | Function | Matches shell glob pattern `pattern` (`*`, `?`, `[abc]`, `[^a-z]`) against `name` (bounded backtracking for DoS safety). |

```cue
import (
	"encoding/csv"
	"path"
	"strconv"
)

rows:   csv.Decode("k,v\nport,8080\n")           // [["k", "v"], ["port", "8080"]]
port:   strconv.Atoi(rows[1][1])                 // 8080
joined: path.Join(["etc", "app", "config.yaml"]) // "etc/app/config.yaml"
```

---

### `crypto/md5`

`import "crypto/md5"` (`builtins/crypto.mbt`)

#### Constants (`int`)

| Constant | Value |
| --- | --- |
| `crypto/md5.Size` | `16` |
| `crypto/md5.BlockSize` | `64` |

#### Functions

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `crypto/md5.Sum` | `(data: bytes \| string) -> bytes` | Function | Computes the RFC 1321 MD5 16-byte digest of `data` (`string` encoded as UTF-8). |

---

### `crypto/sha1`

`import "crypto/sha1"` (`builtins/crypto.mbt`)

#### Constants (`int`)

| Constant | Value |
| --- | --- |
| `crypto/sha1.Size` | `20` |
| `crypto/sha1.BlockSize` | `64` |

#### Functions

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `crypto/sha1.Sum` | `(data: bytes \| string) -> bytes` | Function | Computes the FIPS 180-4 SHA-1 20-byte digest of `data` (`string` encoded as UTF-8). |

---

### `crypto/sha256`

`import "crypto/sha256"` (`builtins/crypto.mbt`)

#### Constants (`int`)

| Constant | Value |
| --- | --- |
| `crypto/sha256.Size` | `32` |
| `crypto/sha256.Size224` | `28` |
| `crypto/sha256.BlockSize` | `64` |

#### Functions

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `crypto/sha256.Sum256` | `(data: bytes \| string) -> bytes` | Function | Computes the FIPS 180-4 SHA-256 32-byte digest of `data`. |
| `crypto/sha256.Sum224` | `(data: bytes \| string) -> bytes` | Function | Computes the FIPS 180-4 SHA-224 28-byte digest of `data`. |

---

### `crypto/sha512`

`import "crypto/sha512"` (`builtins/crypto.mbt`)

#### Constants (`int`)

| Constant | Value |
| --- | --- |
| `crypto/sha512.Size` | `64` |
| `crypto/sha512.Size224` | `28` |
| `crypto/sha512.Size256` | `32` |
| `crypto/sha512.Size384` | `48` |
| `crypto/sha512.BlockSize` | `128` |

#### Functions

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `crypto/sha512.Sum512` | `(data: bytes \| string) -> bytes` | Function | Computes the FIPS 180-4 SHA-512 64-byte digest of `data`. |
| `crypto/sha512.Sum384` | `(data: bytes \| string) -> bytes` | Function | Computes the FIPS 180-4 SHA-384 48-byte digest of `data`. |
| `crypto/sha512.Sum512_224` | `(data: bytes \| string) -> bytes` | Function | Computes the FIPS 180-4 SHA-512/224 28-byte digest of `data`. |
| `crypto/sha512.Sum512_256` | `(data: bytes \| string) -> bytes` | Function | Computes the FIPS 180-4 SHA-512/256 32-byte digest of `data`. |

---

### `crypto/hmac`

`import "crypto/hmac"` (`builtins/crypto.mbt`)

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `crypto/hmac.Sign` | `(hashName: string, key: bytes \| string, data: bytes \| string) -> bytes` | Function | Computes an RFC 2104 HMAC signature with `key` over `data`. `hashName` must be one of `"MD5"`, `"SHA1"`, `"SHA224"`, `"SHA256"`, `"SHA384"`, `"SHA512"`, `"SHA512_224"`, or `"SHA512_256"` (case-sensitive; unrecognized names fail closed with `unsupported hash function`). |

```cue
import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
)

digest: hex.Encode(sha256.Sum256("hello"))
mac:    hex.Encode(hmac.Sign("SHA256", "secret", "payload"))
```

---

### `uuid`

`import "uuid"` (`builtins/uuid.mbt`)

Note: CueSmith exports the 9 core `uuid` symbols below (without `uuid.ns.*` namespace constants).

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `uuid.Valid` | `validator(string)` | Validator | Bare string validator (`uuid.Valid & s`) accepting standard `8-4-4-4-12`, 32-hex, `{8-4-4-4-12}`, and `urn:uuid:...` forms case-insensitively. |
| `uuid.Parse` | `(s: string) -> string` | Function | Validates UUID `s` and returns its canonical lowercase `8-4-4-4-12` representation. |
| `uuid.URN` | `(s: string) -> string` | Function | Returns `"urn:uuid:" + uuid.Parse(s)`. |
| `uuid.Variant` | `(s: string) -> int` | Function | Returns the variant of UUID `s`: `1` (RFC 4122), `2` (NCS/Reserved), `3` (Microsoft), or `4` (Future). |
| `uuid.Version` | `(s: string) -> int` | Function | Returns the 4-bit version number `(byte[6] >> 4) & 0x0f` of UUID `s`. |
| `uuid.ToInt` | `(s: string) -> int` | Function | Validates `s` and converts the raw UTF-8 bytes of `s` as an unsigned big-endian integer (matching `cue v0.12.1`). |
| `uuid.FromInt` | `(n: int) -> string` | Function | Formats an integer `0 <= n < 2^128` as a canonical lowercase `8-4-4-4-12` UUID string. |
| `uuid.SHA1` | `(space: string, data: bytes \| string) -> string` | Function | Generates a version 5 (SHA-1) UUID from namespace UUID `space` and `data`. |
| `uuid.MD5` | `(space: string, data: bytes \| string) -> string` | Function | Generates a version 3 (MD5) UUID from namespace UUID `space` and `data`. |

```cue
import "uuid"

#ID: uuid.Valid
ns:  "6ba7b810-9dad-11d1-80b4-00c04fd430c8"
v5:  uuid.SHA1(ns, "example.com")
urn: uuid.URN(v5)
```

---

### `html`

`import "html"` (`builtins/html.mbt`, `builtins/html_entities.mbt`)

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `html.Escape` | `(s: string) -> string` | Function | Escapes `<`, `>`, `&`, `"`, and `'` to `&lt;`, `&gt;`, `&amp;`, `&#34;`, and `&#39;` (matching Go/`cue v0.12.1`). |
| `html.Unescape` | `(s: string) -> string` | Function | Unescapes WHATWG HTML5 named entities (including 2-codepoint entities and semicolonless legacy entities), numeric decimal/hex entities, Windows-1252 `0x80..0x9F` replacements, and null/surrogate/`>0x10FFFF` -> `U+FFFD`. |

---

### `math/bits`

`import "math/bits"` (`builtins/bits.mbt`)

Arbitrary-precision two's-complement (`BigInt`) bitwise operations matching Go/`cue v0.12.1`.

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `math/bits.And` | `(a: int, b: int) -> int` | Function | Bitwise AND (`a & b`). |
| `math/bits.Or` | `(a: int, b: int) -> int` | Function | Bitwise OR (`a \| b`). |
| `math/bits.Xor` | `(a: int, b: int) -> int` | Function | Bitwise XOR (`a ^ b`). |
| `math/bits.Clear` | `(a: int, b: int) -> int` | Function | Bitwise AND-NOT (`a &^ b`). |
| `math/bits.Lsh` | `(x: int, n: int) -> int` | Function | Left shift `x << n` (`n >= 0`, bounded against `EvalLimits` / `max_output_bytes`). |
| `math/bits.Rsh` | `(x: int, n: int) -> int` | Function | Arithmetic right shift `x >> n` (`n >= 0`). |
| `math/bits.At` | `(x: int, i: int) -> int` | Function | Returns bit `i` (`0` or `1`, `i >= 0`) of two's-complement `x`. |
| `math/bits.Len` | `(x: int) -> int` | Function | Minimum number of bits required to represent `x` (`Len(0) == 0`, `Len(-5) == 3`). |
| `math/bits.Set` | `(x: int, i: int, bit: int) -> int` | Function | Returns `x` with bit `i` (`i >= 0`) set to `bit` (`0` or `1`). |

```cue
import (
	"html"
	"math/bits"
)

escaped: html.Escape("<a href=\"x\">'hi'</a>")
masked:  bits.Xor(0b1100, 0b1010) // 6
bitLen:  bits.Len(-5)             // 3
```

---

## Deferred Validator Semantics

Validators (`matchN`, `strings.MinRunes`/`MaxRunes`, `list.MinItems`/`MaxItems`/`UniqueItems`/`MatchN`, `math.MultipleOf`, `struct.MinFields`/`MaxFields`, `regexp.Valid`, `encoding/json.Validate`, `encoding/yaml.Validate`, `net.*`, `time.Time`/`Duration`/`Format`, `uuid.Valid`) produce `@eval.Value::Constrained(base, constraints)` values during unification:

1. **Non-concrete schemas stay valid**: Unifying a validator with an abstract type (e.g., `name: string & strings.MinRunes(3)`) keeps the constraint pending so incomplete schemas remain inspectable with `cuesmith eval` / `cuesmith def`.
2. **Determined checks run automatically**: `@cuesmith.eval` and `@cuesmith.eval_all` run `@eval.validate_determined_constraints`, surfacing failures as soon as the constrained value is determined (for example, `"ab" & strings.MinRunes(3)` immediately reports `ValueConflict` at its exact field path).
3. **Disjunction pruning before default selection**: During `@eval.resolve_default` and `@codec.check_concrete`, disjunction branches whose concrete candidates violate attached validators are pruned *before* defaults are selected.
4. **Full concreteness validation**: `@cuesmith.vet*` and `@cuesmith.export*` validate every constraint against deeply concrete values, reporting structured errors with exact field paths.
