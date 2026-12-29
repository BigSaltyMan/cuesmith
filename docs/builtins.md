# Built-in Functions and Standard Library Reference

This document is the source-verified reference for every global built-in function (`eval/eval.mbt`) and standard library package (`builtins/`) implemented in CueSmith (`BigSaltyMan/cuesmith`).

All **22** pure CUE `v0.12.1` standard library packages are wired automatically when using the root facade (`@cuesmith.eval`, `@cuesmith.eval_all`, `@cuesmith.vet*`, `@cuesmith.export*`), the CLI (`cuesmith`), or `@builtins.default_eval_config(limits?)`. As of Wave 12, CueSmith implements **337 / 337 (100.0%)** exported CUE `v0.12.1` stdlib symbols across all **22 / 22** pure CUE standard library packages (including all 5 capture-group `regexp` functions and full custom `list.Sort` / `list.SortStable` / `list.IsSorted` comparator structs).

---

## Table of Contents

- [Global Built-in Functions (9)](#global-built-in-functions-9)
- [Standard Library Packages (22)](#standard-library-packages-22)
  - [`strings` (34/34)](#strings)
  - [`list` (26/26)](#list)
  - [`math` (76/76)](#math)
  - [`math/bits` (10/10)](#mathbits)
  - [`struct` (2/2)](#struct)
  - [`regexp` (11/11)](#regexp)
  - [`encoding/json` (9/9)](#encodingjson)
  - [`encoding/yaml` (6/6)](#encodingyaml)
  - [`encoding/base64` (4/4)](#encodingbase64)
  - [`encoding/hex` (5/5)](#encodinghex)
  - [`encoding/csv` (2/2)](#encodingcsv)
  - [`net` (26/26)](#net)
  - [`time` (47/47)](#time)
  - [`strconv` (19/19)](#strconv)
  - [`path` (17/17)](#path)
  - [`crypto/md5` (3/3)](#cryptomd5)
  - [`crypto/sha1` (3/3)](#cryptosha1)
  - [`crypto/sha256` (5/5)](#cryptosha256)
  - [`crypto/sha512` (9/9)](#cryptosha512)
  - [`crypto/hmac` (9/9)](#cryptohmac)
  - [`uuid` (12/12)](#uuid)
  - [`html` (2/2)](#html)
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

`import "strings"` (`builtins/strings.mbt`) — **34 / 34** CUE `v0.12.1` symbols.

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `strings.HasPrefix` | `(s: string, prefix: string) -> bool` | Function | Returns `true` if `s` starts with `prefix`. |
| `strings.HasSuffix` | `(s: string, suffix: string) -> bool` | Function | Returns `true` if `s` ends with `suffix`. |
| `strings.Contains` | `(s: string, substr: string) -> bool` | Function | Linear-time KMP substring check (`substr == ""` always returns `true`). |
| `strings.ContainsAny` | `(s: string, chars: string) -> bool` | Function | Reports whether any Unicode code points in `chars` occur in `s`. |
| `strings.Compare` | `(a: string, b: string) -> int` | Function | Lexicographic UTF-8 comparison returning `-1`, `0`, or `1`. |
| `strings.Count` | `(s: string, substr: string) -> int` | Function | Counts non-overlapping occurrences of `substr` in `s` (`substr == ""` returns `1 + len_runes(s)`). |
| `strings.Index` | `(s: string, substr: string) -> int` | Function | Byte index of the first occurrence of `substr` in `s`, or `-1` if absent. |
| `strings.IndexAny` | `(s: string, chars: string) -> int` | Function | Byte index of the first occurrence of any Unicode code point from `chars` in `s`, or `-1`. |
| `strings.LastIndex` | `(s: string, substr: string) -> int` | Function | Byte index of the last occurrence of `substr` in `s`, or `-1` if absent. |
| `strings.LastIndexAny` | `(s: string, chars: string) -> int` | Function | Byte index of the last occurrence of any Unicode code point from `chars` in `s`, or `-1`. |
| `strings.Split` | `(s: string, sep: string) -> [...string]` | Function | Splits `s` on all occurrences of `sep`. Empty `sep` splits into individual Unicode scalar values. Output size is bounded by `max_output_bytes`. |
| `strings.SplitN` | `(s: string, sep: string, n: int) -> [...string]` | Function | Splits `s` around `sep` returning at most `n` substrings (`n < 0` returns all; `n == 0` returns `[]`). |
| `strings.SplitAfter` | `(s: string, sep: string) -> [...string]` | Function | Splits `s` after each occurrence of `sep`. |
| `strings.SplitAfterN` | `(s: string, sep: string, n: int) -> [...string]` | Function | Splits `s` after `sep` returning at most `n` substrings. |
| `strings.Fields` | `(s: string) -> [...string]` | Function | Splits `s` around runs of one or more Unicode whitespace characters. |
| `strings.Join` | `(list: [...string], sep: string) -> string` | Function | Joins a closed list of concrete strings with `sep`. Output size is bounded by `max_output_bytes`. |
| `strings.Repeat` | `(s: string, count: int) -> string` | Function | Returns `count` copies of `s` (`count >= 0`; output bounded by `max_output_bytes`). |
| `strings.ToLower` | `(s: string) -> string` | Function | Unicode 16.0.0 simple 1-to-1 lowercase conversion (matching Go `unicode.ToLower`). |
| `strings.ToUpper` | `(s: string) -> string` | Function | Unicode 16.0.0 simple 1-to-1 uppercase conversion (matching Go `unicode.ToUpper`). |
| `strings.ToTitle` | `(s: string) -> string` | Function | Maps Unicode letters that begin words to title case. |
| `strings.ToCamel` | `(s: string) -> string` | Function | Converts `s` to lower camelCase by lowercasing its leading uppercase prefix. |
| `strings.Trim` | `(s: string, cutset: string) -> string` | Function | Strips leading and trailing Unicode code points contained in `cutset`. |
| `strings.TrimLeft` | `(s: string, cutset: string) -> string` | Function | Strips leading Unicode code points contained in `cutset`. |
| `strings.TrimRight` | `(s: string, cutset: string) -> string` | Function | Strips trailing Unicode code points contained in `cutset`. |
| `strings.TrimSpace` | `(s: string) -> string` | Function | Trims leading and trailing ASCII and Unicode whitespace (`U+0009..U+000D`, `U+0020`, `U+0085`, `U+00A0`, `U+1680`, `U+2000..U+200A`, `U+2028`, `U+2029`, `U+202F`, `U+205F`, `U+3000`). |
| `strings.TrimPrefix` | `(s: string, prefix: string) -> string` | Function | Removes leading `prefix` if present; otherwise returns `s` unchanged. |
| `strings.TrimSuffix` | `(s: string, suffix: string) -> string` | Function | Removes trailing `suffix` if present; otherwise returns `s` unchanged. |
| `strings.Replace` | `(s: string, old: string, new: string, n: int) -> string` | Function | Replaces up to `n` non-overlapping occurrences of `old` with `new`. `n < 0` replaces all; `n == 0` returns `s`; `old == ""` inserts `new` before each rune and at the end. |
| `strings.MinRunes` | `(n: int) -> validator(string)` | Validator | Requires `n >= 0`. Passes when the candidate string contains at least `n` Unicode scalar values (runes). |
| `strings.MaxRunes` | `(n: int) -> validator(string)` | Validator | Requires `n >= 0`. Passes when the candidate string contains at most `n` Unicode scalar values (runes). |
| `strings.Runes` | `(s: string) -> [...int]` | Function | Returns the list of Unicode code points (runes) in `s`. |
| `strings.SliceRunes` | `(s: string, start: int, end: int) -> string` | Function | Returns the substring spanning rune indices `[start:end]` (`0 <= start <= end <= len_runes(s)`). |
| `strings.ByteAt` | `(b: string \| bytes, i: int) -> int` | Function | Returns the `i`-th UTF-8/raw byte of `b` as an integer in `0..255`. |
| `strings.ByteSlice` | `(b: string \| bytes, start: int, end: int) -> bytes` | Function | Encodes `string` as UTF-8 bytes if needed and returns the slice `[start:end]` (`0 <= start <= end <= len`). |

```cue
import "strings"

#Username: string & strings.MinRunes(3) & strings.MaxRunes(32)
norm:      strings.ToLower(strings.TrimSpace("  Alice  ")) // "alice"
camel:     strings.ToCamel("APIKey")                       // "apiKey"
parts:     strings.Split("a,b,c", ",")                     // ["a", "b", "c"]
joined:    strings.Join(["v1", "users"], "/")              // "v1/users"
sub:       strings.SliceRunes("héllo", 1, 3)               // "él"
raw:       strings.ByteSlice("hello", 1, 4)                // 'ell'
```

---

### `list`

`import "list"` (`builtins/list.mbt`) — **26 / 26** CUE `v0.12.1` symbols.

#### Comparator Schema & Constants

- `list.Comparer` — `{T: _, x: T, y: T, less: bool}` comparator schema template
- `list.Ascending` — ascending order comparator (`number | string`) for `list.Sort` / `list.SortStable` / `list.IsSorted`
- `list.Descending` — descending order comparator (`number | string`) for `list.Sort` / `list.SortStable` / `list.IsSorted`

#### Functions & Validators

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `list.Contains` | `(xs: [..._], v: _) -> bool` | Function | Deep structural equality check across elements of closed list `xs`. Uses CUE typed equality: an integer and a decimal (such as `1` and `1.0`) are distinct, including recursively within compound values. |
| `list.Concat` | `(lists: [...[..._]]) -> [..._]` | Function | Concatenates a closed list of closed lists into a single closed list. |
| `list.FlattenN` | `(xs: [..._], depth: int) -> [..._]` | Function | Flattens nested closed lists up to `depth` levels (`depth == 0` copies shallowly; `depth < 0` flattens fully within `max_depth`). |
| `list.Drop` | `(x: [..._], n: int) -> [..._]` | Function | Returns `x` with the first `n` elements removed (`n >= 0`; returns `[]` if `n >= len(x)`). |
| `list.Take` | `(x: [..._], n: int) -> [..._]` | Function | Returns the first `n` elements of `x` (`n >= 0`; returns `x` if `n >= len(x)`). |
| `list.Slice` | `(xs: [..._], start: int, end: int) -> [..._]` | Function | Returns sublist `xs[start:end]` (`0 <= start <= end <= len(xs)`). |
| `list.Reverse` | `(x: [..._]) -> [..._]` | Function | Returns a new closed list with the elements of `x` in reverse order. |
| `list.Repeat` | `(xs: [..._], count: int) -> [..._]` | Function | Repeats closed list `xs` `count` times (`count >= 0`; bounded by `max_output_bytes`). |
| `list.Sort` | `(xs: [...T], cmp: list.Ascending \| list.Descending \| list.Comparer) -> [...T]` | Function | Stable merge sort over closed list `xs`. Supports `list.Ascending` / `list.Descending` (homogeneous concrete `number`, `string`, or `bytes`) and full custom comparator structs (`{x: ..., y: ..., less: ...}` and `list.Comparer & {...}`). |
| `list.SortStable` | `(xs: [...T], cmp: list.Ascending \| list.Descending \| list.Comparer) -> [...T]` | Function | Stable merge sort preserving relative order of equal elements. Supports `list.Ascending` / `list.Descending` and full custom comparator structs (`{x: ..., y: ..., less: ...}` and `list.Comparer & {...}`). |
| `list.SortStrings` | `(xs: [...string]) -> [...string]` | Function | Stable merge sort over a closed list of concrete strings in ascending lexicographic order. |
| `list.IsSorted` | `(xs: [...T], cmp: list.Ascending \| list.Descending \| list.Comparer) -> bool` | Function | Reports whether `xs` is sorted according to `cmp` (`list.Ascending`, `list.Descending`, or custom comparator struct `{x: ..., y: ..., less: ...}` / `list.Comparer & {...}`). |
| `list.IsSortedStrings` | `validator([...string])` / `(xs: [...string]) -> bool` | Validator & Function | Bare validator or 1-arg predicate checking whether a list of strings is sorted in ascending lexicographic order. |
| `list.UniqueItems` | `validator([..._])` / `() -> validator([..._])` / `(xs: [..._]) -> bool` | Validator & Function | Usable as a bare validator (`list.UniqueItems`), 0-arg call (`list.UniqueItems()`), or 1-arg predicate (`list.UniqueItems(xs)`). Rejects duplicate concrete elements using CUE typed deep equality: integer and decimal kinds remain distinct (for example `1` versus `1.0`), recursively in composite elements. JSON Schema `uniqueItems` instead uses mathematical numeric equality; see the lossless conversion boundary in `language-support.md`. |
| `list.MinItems` | `(n: int) -> validator([..._])` | Validator | Requires `n >= 0`. Passes once fixed prefix length `>= n`; fails on a closed list shorter than `n`. |
| `list.MaxItems` | `(n: int) -> validator([..._])` | Validator | Requires `n >= 0`. Fails immediately if fixed prefix length `> n`; passes on a closed list with `<= n` elements. |
| `list.MatchN` | `(n: int_constraint, schema: _) -> validator([..._])` / `(xs: [..._], n: int_constraint, schema: _) -> bool` | Validator & Function | Checks whether the number of elements in a closed list matching `schema` satisfies integer constraint `n` (concrete `int`, bound such as `>=1`, or disjunction). Also powers JSON Schema `contains` / `minContains` / `maxContains`. |
| `list.Avg` | `(xs: [...number]) -> number` | Function | Arithmetic average of non-empty closed list `xs`. Empty list yields `InvalidArg`. |
| `list.Max` | `(xs: [...number]) -> number` | Function | Maximum value of non-empty closed list `xs`. |
| `list.Min` | `(xs: [...number]) -> number` | Function | Minimum value of non-empty closed list `xs`. |
| `list.Product` | `(xs: [...number]) -> number` | Function | Product of all elements in `xs` (`1` for `[]`). |
| `list.Range` | `(start: number, limit: number, step: number) -> [...number]` | Function | Generates numbers from `start` toward `limit` (exclusive) by non-zero `step` (bounded by `max_output_bytes`). |
| `list.Sum` | `(xs: [...number]) -> number` | Function | Sum of all elements in `xs` (`0` for `[]`). |

```cue
import "list"

#Tags: [...string] & list.MinItems(1) & list.MaxItems(8) & list.UniqueItems & list.IsSortedStrings
sorted: list.Sort([3, 1, 2], list.Ascending)   // [1, 2, 3]
flat:   list.FlattenN([[1, [2]], [3]], -1)     // [1, 2, 3]
nums:   list.Range(0, 5, 2)                    // [0, 2, 4]
avg:    list.Avg([10, 20, 30])                 // 20
```

---

### `math`

`import "math"` (`builtins/math_struct.mbt`) — **76 / 76** CUE `v0.12.1` symbols.

#### Constants (24)

| Constant | Type | Value |
| --- | --- | --- |
| `math.E` | `float` | `2.71828182845904523536028747135266249775724709369995957496696763` |
| `math.Pi` | `float` | `3.14159265358979323846264338327950288419716939937510582097494459` |
| `math.Phi` | `float` | `1.61803398874989484820458683436563811772030917980576286213544861` |
| `math.Sqrt2` | `float` | `1.41421356237309504880168872420969807856967187537694807317667974` |
| `math.SqrtE` | `float` | `1.64872127070012814684865078781416357165377610071014801157507931` |
| `math.SqrtPi` | `float` | `1.77245385090551602729816748334114518279754945612238712821380779` |
| `math.SqrtPhi` | `float` | `1.27201964951406896425242246173749149171560804184009624861664038` |
| `math.Ln2` | `float` | `0.693147180559945309417232121458176568075500134360255254120680009` |
| `math.Log2E` | `float` | `1.442695040888963407359924681001892137426645954152985934135449408` |
| `math.Ln10` | `float` | `2.3025850929940456840179914546843642076011014886287729760333278` |
| `math.Log10E` | `float` | `0.43429448190325182765112891891660508229439700580366656611445378` |
| `math.MaxExp` | `int` | `2147483647` |
| `math.MinExp` | `int` | `-2147483648` |
| `math.MaxPrec` | `int` | `4294967295` |
| `math.ToNearestEven` | `int` | `0` |
| `math.ToNearestAway` | `int` | `1` |
| `math.ToZero` | `int` | `2` |
| `math.AwayFromZero` | `int` | `3` |
| `math.ToNegativeInf` | `int` | `4` |
| `math.ToPositiveInf` | `int` | `5` |
| `math.Below` | `int` | `-1` |
| `math.Exact` | `int` | `0` |
| `math.Above` | `int` | `1` |
| `math.MaxBase` | `int` | `62` |

#### Functions & Validators (52)

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `math.Abs` | `(x: number) -> int \| float` | Function | Preserves exact arbitrary-precision `int` for `int` inputs and exact base-10 `Decimal` `float` for `float` inputs. |
| `math.Ceil` | `(x: number) -> int` | Function | Exact ceiling on `Decimal` toward `+Inf`, returned as `BigInt`. |
| `math.Floor` | `(x: number) -> int` | Function | Exact floor on `Decimal` toward `-Inf`, returned as `BigInt`. |
| `math.Trunc` | `(x: number) -> int` | Function | Exact truncation on `Decimal` toward zero, returned as `BigInt`. |
| `math.Round` | `(x: number) -> int` | Function | Exact half-away-from-zero rounding on `Decimal` (matching Go `math.Round`), returned as `BigInt`. |
| `math.RoundToEven` | `(x: number) -> int` | Function | Exact half-to-even (banker's) rounding on `Decimal`, returned as `BigInt`. |
| `math.Pow` | `(x: number, y: number) -> float` | Function | Exponentiation `x^y`: exact base-10 `Decimal::mul` for integer exponents `0 <= y <= 256` within `DECIMAL_MAX_SCALE_OP` (`4096`), finite `Double` fallback otherwise. |
| `math.Pow10` | `(n: int) -> number` | Function | Returns `10^n` (bounded by `DECIMAL_MIN_EXP`..`DECIMAL_MAX_EXP`). |
| `math.Sqrt` | `(x: number) -> float` | Function | Square root (`x >= 0`; negative `x` yields `InvalidOp`). |
| `math.Cbrt` | `(x: number) -> float` | Function | Cube root of `x`. |
| `math.MultipleOf` | `(m: number) -> validator(number)` | Validator | Requires non-zero `m`. Exact `BigInt` modulo for `(Int, Int)` and exact GCD + `2`/`5` factor cancellation across base-10 `Decimal`s (`[-100_000, 100_000]`). |
| `math.Copysign` | `(f: number, sign: number) -> number` | Function | Returns a value with magnitude `\|f\|` and the sign of `sign`. |
| `math.Dim` | `(x: number, y: number) -> number` | Function | Returns `max(x - y, 0)`. |
| `math.Mod` | `(x: number, y: number) -> float` | Function | Floating-point remainder of `x / y` (sign of `x`). |
| `math.Remainder` | `(x: number, y: number) -> float` | Function | IEEE 754 floating-point remainder of `x / y`. |
| `math.Signbit` | `validator(number)` / `(x: number) -> bool` | Validator & Function | Bare validator or 1-arg predicate reporting whether `x` is negative. |
| `math.Hypot` | `(p: number, q: number) -> float` | Function | Computes `Sqrt(p*p + q*q)` avoiding overflow/underflow. |
| `math.Exp` | `(x: number) -> float` | Function | Base-e exponential `e^x`. |
| `math.Exp2` | `(x: number) -> float` | Function | Base-2 exponential `2^x`. |
| `math.Expm1` | `(x: number) -> float` | Function | Computes `e^x - 1`, accurate near zero. |
| `math.Log` | `(x: number) -> float` | Function | Natural logarithm (`x > 0`). |
| `math.Log10` | `(x: number) -> float` | Function | Base-10 logarithm (`x > 0`). |
| `math.Log2` | `(x: number) -> float` | Function | Base-2 logarithm (`x > 0`). |
| `math.Log1p` | `(x: number) -> float` | Function | Natural logarithm of `1 + x`, accurate near zero (`x > -1`). |
| `math.Logb` | `(x: number) -> float` | Function | Binary exponent of `x` (`x != 0`). |
| `math.Ilogb` | `(x: number) -> int` | Function | Binary exponent of `x` as an integer (`x != 0`). |
| `math.Ldexp` | `(frac: number, exp: int) -> float` | Function | Computes `frac * 2^exp`. |
| `math.Sin` | `(x: number) -> float` | Function | Sine of radian argument `x`. |
| `math.Cos` | `(x: number) -> float` | Function | Cosine of radian argument `x`. |
| `math.Tan` | `(x: number) -> float` | Function | Tangent of radian argument `x`. |
| `math.Asin` | `(x: number) -> float` | Function | Arcsine in radians (`-1 <= x <= 1`). |
| `math.Acos` | `(x: number) -> float` | Function | Arccosine in radians (`-1 <= x <= 1`). |
| `math.Atan` | `(x: number) -> float` | Function | Arctangent in radians. |
| `math.Atan2` | `(y: number, x: number) -> float` | Function | Quadrant-aware arctangent of `y / x`. |
| `math.Sinh` | `(x: number) -> float` | Function | Hyperbolic sine of `x`. |
| `math.Cosh` | `(x: number) -> float` | Function | Hyperbolic cosine of `x`. |
| `math.Tanh` | `(x: number) -> float` | Function | Hyperbolic tangent of `x`. |
| `math.Asinh` | `(x: number) -> float` | Function | Inverse hyperbolic sine of `x`. |
| `math.Acosh` | `(x: number) -> float` | Function | Inverse hyperbolic cosine of `x` (`x >= 1`). |
| `math.Atanh` | `(x: number) -> float` | Function | Inverse hyperbolic tangent of `x` (`-1 < x < 1`). |
| `math.Erf` | `(x: number) -> float` | Function | Error function of `x`. |
| `math.Erfc` | `(x: number) -> float` | Function | Complementary error function `1 - Erf(x)`. |
| `math.Erfinv` | `(x: number) -> float` | Function | Inverse error function (`-1 < x < 1`). |
| `math.Erfcinv` | `(x: number) -> float` | Function | Inverse complementary error function (`0 < x < 2`). |
| `math.Gamma` | `(x: number) -> float` | Function | Gamma function of `x`. |
| `math.J0` | `(x: number) -> float` | Function | Order-zero Bessel function of the first kind. |
| `math.J1` | `(x: number) -> float` | Function | Order-one Bessel function of the first kind. |
| `math.Jn` | `(n: int, x: number) -> float` | Function | Order-`n` Bessel function of the first kind. |
| `math.Y0` | `(x: number) -> float` | Function | Order-zero Bessel function of the second kind (`x > 0`). |
| `math.Y1` | `(x: number) -> float` | Function | Order-one Bessel function of the second kind (`x > 0`). |
| `math.Yn` | `(n: int, x: number) -> float` | Function | Order-`n` Bessel function of the second kind (`x > 0`). |
| `math.Jacobi` | `(x: int, y: int) -> int` | Function | Jacobi symbol `(x/y)` for odd `y`. |

```cue
import "math"

#Step100: int & math.MultipleOf(100)
#Whole:   number & math.MultipleOf(1) // accepts 1, 1.0, 2.0; rejects 1.5
area:     math.Pi * math.Pow(3, 2)
rounded:  math.Round(2.5)             // 3
angle:    math.Atan2(1, 1)
```

---

### `math/bits`

`import "math/bits"` (`builtins/bits.mbt`) — **10 / 10** CUE `v0.12.1` symbols.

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
| `math/bits.OnesCount` | `(x: int) -> int` | Function | Number of one bits (population count) in `x` (`x >= 0`). |
| `math/bits.Set` | `(x: int, i: int, bit: int) -> int` | Function | Returns `x` with bit `i` (`i >= 0`) set to `bit` (`0` or `1`). |

---

### `struct`

`import "struct"` (`builtins/math_struct.mbt`) — **2 / 2** CUE `v0.12.1` symbols.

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

`import "regexp"` (`builtins/net_time_regexp.mbt`) — **11 / 11** CUE `v0.12.1` symbols.

Uses CueSmith's pure-MoonBit RE2-compatible Thompson NFA / PikeVM engine (`eval/regex.mbt`, `eval/regex_unicode.mbt`, Unicode 16.0.0) with linear `O(states * chars)` execution and zero backtracking.

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `regexp.Match` | `(pattern: string, s: string) -> bool` | Function | Unanchored substring match of `pattern` against `s` (use `^...$` for full-string match). |
| `regexp.Find` | `(pattern: string, s: string) -> string` | Function | Returns the leftmost-first match substring, or `_\|_` (`ValueConflict: "no match"`) if unmatched. |
| `regexp.FindAll` | `(pattern: string, s: string, n: int) -> [...string]` | Function | Returns up to `n` non-overlapping matches of `pattern` in `s` (`n < 0` returns all; fails if no match). |
| `regexp.FindSubmatch` | `(pattern: string, s: string) -> [...string]` | Function | Returns the leftmost match of `pattern` in `s` as `[full, group1, ...]` (`""` for unmatched optional groups), or `_\|_` if unmatched. |
| `regexp.FindAllSubmatch` | `(pattern: string, s: string, n: int) -> [...[...string]]` | Function | Returns up to `n` non-overlapping matches of `pattern` in `s`, each as `[full, group1, ...]` (`n < 0` returns all; fails if no match). |
| `regexp.FindNamedSubmatch` | `(pattern: string, s: string) -> {[string]: string}` | Function | Returns a struct mapping named capture groups (`(?P<name>...)`) to matched strings for the leftmost match of `pattern` in `s`, or `_\|_` if unmatched. |
| `regexp.FindAllNamedSubmatch` | `(pattern: string, s: string, n: int) -> [...{[string]: string}]` | Function | Returns up to `n` non-overlapping matches of `pattern` in `s` as structs mapping named capture groups to matched strings (`n < 0` returns all; fails if no match). |
| `regexp.ReplaceAll` | `(pattern: string, s: string, repl: string) -> string` | Function | Replaces all non-overlapping matches of `pattern` in `s` with `repl`, expanding `$1` / `${1}` / `$name` / `${name}` (`$$` for literal `$`) capture group references. |
| `regexp.ReplaceAllLiteral` | `(pattern: string, src: string, repl: string) -> string` | Function | Replaces all non-overlapping matches of `pattern` in `src` with literal `repl` (no `$` group expansion). |
| `regexp.QuoteMeta` | `(s: string) -> string` | Function | Escapes all RE2 regular expression metacharacters inside `s`. |
| `regexp.Valid` | `validator(string)` / `(pattern: string) -> true \| _\|_` | Validator & Function | Bare validator (`regexp.Valid`) or 1-arg call validating that `pattern` compiles under CueSmith's RE2 NFA compiler. |

```cue
import "regexp"

#Pattern: regexp.Valid
matched:  regexp.Match("^[a-z]+-[0-9]+$", "app-42") // true
token:    regexp.Find("[0-9]+", "release-2026-rc1") // "2026"
allNums:  regexp.FindAll("[0-9]+", "a1b22c333", -1) // ["1", "22", "333"]
groups:   regexp.FindSubmatch("([a-z]+)-([0-9]+)", "app-42") // ["app-42", "app", "42"]
named:    regexp.FindNamedSubmatch("(?P<k>[a-z]+)=(?P<v>[0-9]+)", "x=7") // {k: "x", v: "7"}
replaced: regexp.ReplaceAll("([a-z]+)-([0-9]+)", "app-42", "$2:$1") // "42:app"
escaped:  regexp.QuoteMeta("a.b[0]")                // "a\\.b\\[0\\]"
```

---

### `encoding/json`

`import "encoding/json"` (`builtins/encoding.mbt`) — **9 / 9** CUE `v0.12.1` symbols.

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `encoding/json.Marshal` | `(v: _) -> string` | Function | Concretizes `v` and serializes compact deterministic RFC 8259 JSON (sorted object keys; `bytes` encoded as standard base64 strings). |
| `encoding/json.MarshalStream` | `(v: [..._]) -> string` | Function | Serializes a closed list of values as newline-delimited compact JSON lines. |
| `encoding/json.Unmarshal` | `(data: string \| bytes) -> _` | Function | Parses strict RFC 8259 JSON (`bytes` decoded as strict UTF-8). Rejects comments, trailing commas, unquoted keys, and non-finite numbers. Duplicate object keys unify under CUE lattice rules. |
| `encoding/json.UnmarshalStream` | `(data: string \| bytes) -> [..._]` | Function | Parses a whitespace-delimited stream of JSON values into a closed list. |
| `encoding/json.Validate` | `(schema: _) -> validator(string \| bytes)` / `(data: string \| bytes, schema: _) -> true \| _\|_` | Validator & Function | 1-arg form returns a `string \| bytes` validator; 2-arg form parses strict JSON `data`, unifies with `schema`, checks concreteness, and returns `true` or `_\|_`. |
| `encoding/json.Valid` | `validator(string \| bytes)` / `(data: string \| bytes) -> bool` | Validator & Function | Bare validator or 1-arg predicate checking whether `data` is valid RFC 8259 JSON. |
| `encoding/json.Compact` | `(src: string \| bytes) -> string` | Function | Validates and removes insignificant whitespace from JSON `src`. |
| `encoding/json.Indent` | `(src: string \| bytes, prefix: string, indent: string) -> string` | Function | Validates and pretty-prints RFC 8259 JSON `src` using `prefix` and `indent` strings (bounded by `max_output_bytes`). |
| `encoding/json.HTMLEscape` | `(src: string) -> string` | Function | Escapes `<`, `>`, `&`, `U+2028`, and `U+2029` inside JSON string `src` to `\uXXXX` sequences for safe HTML `<script>` embedding. |

```cue
import "encoding/json"

#Payload: {id: int, ok: bool}
encoded:  json.Marshal({ok: true, id: 7})               // "{\"id\":7,\"ok\":true}"
decoded:  json.Unmarshal(encoded)                        // {id: 7, ok: true}
rawField: json.Validate(#Payload) & "{\"id\":1,\"ok\":true}"
isValid:  json.Valid(encoded)                            // true
compact:  json.Compact("{ \"a\": 1 }")                   // "{\"a\":1}"
pretty:   json.Indent(encoded, "", "  ")
```

---

### `encoding/yaml`

`import "encoding/yaml"` (`builtins/encoding.mbt`) — **6 / 6** CUE `v0.12.1` symbols.

Operates on CueSmith's YAML 1.2 Core Schema subset (`codec/yaml.mbt`), including scalar mapping keys (preserving numeric lexemes like `123`, `0x10`, `1.00`, `-5`, `true`/`false`, `null`), explicit `?` block/flow keys, single-pair flow sequence mappings `[k: v]`, anchors/aliases (`&`/`*` with cycle and expansion-budget guards, including typed anchors on keys), merge keys (`<<` single/list/chained), and native multi-document streams (`---`/`...`), while failing closed on collection (`!!seq`/`!!map`) and alias (`*k`) mapping keys.

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `encoding/yaml.Marshal` | `(v: _) -> string` | Function | Concretizes `v` and serializes deterministic YAML 1.2 Core Schema text (sorted mapping keys; `bytes` exported as base64 strings) with a trailing `\n` matching `cue v0.12.1`. |
| `encoding/yaml.MarshalStream` | `(v: [..._]) -> string` | Function | Serializes a closed list of values as a multi-document `---`-delimited YAML stream. |
| `encoding/yaml.Unmarshal` | `(data: string \| bytes) -> _` | Function | Parses single-document YAML 1.2 Core Schema with scalar/explicit `?` mapping keys, anchors/aliases (`&`/`*`), and merge keys (`<<`; `bytes` decoded as strict UTF-8). Multi-document streams, collection (`!!seq`/`!!map`), and alias (`*k`) mapping keys are rejected. |
| `encoding/yaml.UnmarshalStream` | `(data: string \| bytes) -> [..._]` | Function | Parses a native `---`/`...` YAML stream (including cross-document anchors/aliases and merge keys `<<`) into a list of decoded values. |
| `encoding/yaml.Validate` | `(schema: _) -> validator(string \| bytes)` / `(data: string \| bytes, schema: _) -> true \| _\|_` | Validator & Function | 1-arg form returns a `string \| bytes` validator; 2-arg form parses every document in a YAML 1.2 stream `data` (supporting anchors/aliases and merge keys), unifies each with `schema`, checks concreteness, and returns `true` or `_\|_`. |
| `encoding/yaml.ValidatePartial` | `(schema: _) -> validator(string \| bytes)` / `(data: string \| bytes, schema: _) -> true \| _\|_` | Validator & Function | Parses every document in a YAML 1.2 stream `data` and unifies each with `schema` without requiring full concreteness. |

```cue
import "encoding/yaml"

#Cfg: {host: string, port: int}
doc:  yaml.Marshal({host: "localhost", port: 8080})
obj:  yaml.Unmarshal("host: localhost\nport: 8080\n")
raw:  yaml.Validate(#Cfg) & "host: localhost\nport: 8080\n"
part: yaml.ValidatePartial("host: localhost\n", #Cfg) // true
```

---

### `encoding/base64`

`import "encoding/base64"` (`builtins/encoding.mbt`) — **4 / 4** CUE `v0.12.1` symbols.

In `cue v0.12.1` itself, the `encoding` parameter only supports `null` (standard RFC 4648 base64); any non-`null` value fails closed with `InvalidArg`.

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `encoding/base64.Encode` | `(encoding: null, data: string \| bytes) -> string` | Function | Standard RFC 4648 base64 encoding (`A-Z`, `a-z`, `0-9`, `+`, `/`, `=` padding). `encoding` **must** be `null`. |
| `encoding/base64.Decode` | `(encoding: null, s: string) -> bytes` | Function | Strict RFC 4648 base64 decoding returning `bytes`. Rejects lengths not divisible by 4, illegal characters, and non-zero unused padding bits. `encoding` **must** be `null`. |
| `encoding/base64.EncodedLen` | `(encoding: null, n: int) -> int` | Function | Returns the Base64-encoded byte length of an input of `n` bytes (`((n + 2) div 3) * 4`). `encoding` **must** be `null`. |
| `encoding/base64.DecodedLen` | `(encoding: null, n: int) -> int` | Function | Returns the maximum decoded byte length of `n` Base64 bytes (`(n div 4) * 3`). `encoding` **must** be `null`. |

```cue
import "encoding/base64"

enc:  base64.Encode(null, "hello")      // "aGVsbG8="
dec:  base64.Decode(null, "aGVsbG8=")   // 'hello'
elen: base64.EncodedLen(null, 5)        // 8
dlen: base64.DecodedLen(null, 8)        // 6
```

---

### `encoding/hex`

`import "encoding/hex"` (`builtins/encoding.mbt`) — **5 / 5** CUE `v0.12.1` symbols.

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `encoding/hex.Encode` | `(data: string \| bytes) -> string` | Function | Encodes UTF-8 bytes of `string` or raw `bytes` as lowercase hexadecimal. |
| `encoding/hex.Decode` | `(s: string) -> bytes` | Function | Decodes an even-length hexadecimal string (case-insensitive) into `bytes`. |
| `encoding/hex.EncodedLen` | `(n: int) -> int` | Function | Returns the hexadecimal encoded length of `n` bytes (`2 * n`). |
| `encoding/hex.DecodedLen` | `(x: int) -> int` | Function | Returns the decoded byte length of `x` hex bytes (`x div 2`). |
| `encoding/hex.Dump` | `(data: string \| bytes) -> string` | Function | Returns a canonical `hexdump -C` formatted dump of `data`. |

```cue
import "encoding/hex"

enc:  hex.Encode("hi")   // "6869"
dec:  hex.Decode("6869") // 'hi'
elen: hex.EncodedLen(5)  // 10
dlen: hex.DecodedLen(10) // 5
dump: hex.Dump('hi')
```

---

### `encoding/csv`

`import "encoding/csv"` (`builtins/csv.mbt`) — **2 / 2** CUE `v0.12.1` symbols.

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `encoding/csv.Decode` | `(r: string \| bytes) -> [...[...string]]` | Function | Decodes RFC 4180 CSV text (supporting quoted fields, `""` escapes, `\r\n`/`\n`, and `EvalBudget` step/output bounds) into rows of strings. |
| `encoding/csv.Encode` | `(rows: [...[...string]]) -> string` | Function | Encodes closed 2-D string lists into RFC 4180 CSV text (escaping `,`, `"`, `\r`, `\n`), bounded by `max_output_bytes`. |

---

### `net`

`import "net"` (`builtins/net_time_regexp.mbt`) — **26 / 26** CUE `v0.12.1` symbols.

#### Constants (`int`)

| Constant | Value | Description |
| --- | --- | --- |
| `net.IPv4len` | `4` | Byte length of an IPv4 address. |
| `net.IPv6len` | `16` | Byte length of an IPv6 address. |

#### Validators & Functions (24)

Every validator in `net` works both as a bare validator (`host: net.IPv4`) and as a 1-argument function call (`ok: net.IPv4("10.0.0.1")`).

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `net.IP` | `validator(T)` / `(ip: T) -> bool` | Validator & Function | Accepts valid IPv4 or IPv6 strings/`bytes`, or closed lists of 4 (IPv4) or 16 (IPv6) integer octets (`0..=255`). |
| `net.IPv4` | `validator(T)` / `(ip: T) -> bool` | Validator & Function | Strict dotted-quad IPv4 (`0..=255`, no leading zeros) or closed 4-element octet list (`0..=255`). |
| `net.IPv6` | `validator(T)` / `(ip: T) -> bool` | Validator & Function | RFC 4291/5952 IPv6 (including `::` compression, embedded IPv4 tail, and optional `%zone`), or closed 16-element octet list (`0..=255`). |
| `net.IPCIDR` | `validator(string \| bytes)` / `(ip: string \| bytes) -> true \| _\|_` | Validator & Function | IPv4 `/0..32` or IPv6 `/0..128` CIDR notation (no zone ID, no leading zeros in prefix length). |
| `net.FQDN` | `validator(string)` / `(s: string) -> bool` | Validator & Function | ASCII hostname: total length `1..=253` (excluding optional trailing `.`), at least 2 labels unless terminated by `.`, labels `1..=63` chars `[A-Za-z0-9-]` with no leading/trailing `-`, TLD contains at least one ASCII letter. |
| `net.ParseIP` | `(s: string) -> [...int]` | Function | Parses an IPv4 or IPv6 string into a 4- or 16-element octet list. |
| `net.ToIP4` | `(ip: string \| bytes \| [...int]) -> [...int]` | Function | Converts an IPv4 (or IPv4-mapped IPv6) address into a 4-element octet list. |
| `net.ToIP16` | `(ip: string \| bytes \| [...int]) -> [...int]` | Function | Converts an IPv4 or IPv6 address into a 16-element octet list. |
| `net.IPString` | `(ip: string \| bytes \| [...int]) -> string` | Function | Formats an IP address or octet list into canonical IPv4/IPv6 string notation. |
| `net.SplitHostPort` | `(hostport: string) -> [string, string]` | Function | Splits `host:port` (or `[ipv6]:port`) into `[host, port]`. |
| `net.JoinHostPort` | `(host: string, port: string) -> string` | Function | Combines `host` and `port` into `host:port` (bracketing IPv6 hosts containing `:`). |
| `net.LoopbackIP` | `validator(T)` / `(ip: T) -> bool` | Validator & Function | Checks whether `ip` is a loopback address (`127.0.0.0/8` or `::1`). |
| `net.MulticastIP` | `validator(T)` / `(ip: T) -> bool` | Validator & Function | Checks whether `ip` is a multicast address (`224.0.0.0/4` or `ff00::/8`). |
| `net.InterfaceLocalMulticastIP` | `validator(T)` / `(ip: T) -> bool` | Validator & Function | Checks whether `ip` is an IPv6 interface-local multicast address (`ff01::/16`). |
| `net.LinkLocalMulticastIP` | `validator(T)` / `(ip: T) -> bool` | Validator & Function | Checks whether `ip` is a link-local multicast address (`224.0.0.0/24` or `ff02::/16`). |
| `net.LinkLocalUnicastIP` | `validator(T)` / `(ip: T) -> bool` | Validator & Function | Checks whether `ip` is a link-local unicast address (`169.254.0.0/16` or `fe80::/10`). |
| `net.GlobalUnicastIP` | `validator(T)` / `(ip: T) -> bool` | Validator & Function | Checks whether `ip` is a global unicast address. |
| `net.UnspecifiedIP` | `validator(T)` / `(ip: T) -> bool` | Validator & Function | Checks whether `ip` is an unspecified address (`0.0.0.0` or `::`). |
| `net.PathEscape` | `(s: string) -> string` | Function | Percent-escapes `s` for safe placement inside a URL path segment. |
| `net.PathUnescape` | `(s: string) -> string` | Function | Unescapes a URL path segment (inverse of `PathEscape`). |
| `net.QueryEscape` | `(s: string) -> string` | Function | Escapes `s` for safe placement inside a URL query string. |
| `net.QueryUnescape` | `(s: string) -> string` | Function | Unescapes a URL query string (inverse of `QueryEscape`). |
| `net.URL` | `validator(string)` / `(s: string) -> true \| _\|_` | Validator & Function | Validates that `s` parses as a valid RFC 3986 URL. |
| `net.AbsURL` | `validator(string)` / `(s: string) -> true \| _\|_` | Validator & Function | Validates that `s` is an absolute URL (non-empty scheme). |

```cue
import "net"

#Network: {
	bind:     net.IPv4 | *"127.0.0.1"
	ipv6?:    net.IPv6
	subnet:   net.IPCIDR | *"10.0.0.0/16"
	domain:   net.FQDN
	endpoint: net.AbsURL
}

octets: net.ParseIP("127.0.0.1")           // [127, 0, 0, 1]
addr:   net.JoinHostPort("::1", "8080")    // "[::1]:8080"
isV4:   net.IPv4([127, 0, 0, 1])           // true
```

---

### `time`

`import "time"` (`builtins/net_time_regexp.mbt`) — **47 / 47** CUE `v0.12.1` symbols (plus 7 Go/CueSmith layout extensions).

#### Duration Unit Constants (`int`, nanoseconds)

| Constant | Value |
| --- | --- |
| `time.Nanosecond` | `1` |
| `time.Microsecond` | `1000` |
| `time.Millisecond` | `1000000` |
| `time.Second` | `1000000000` |
| `time.Minute` | `60000000000` |
| `time.Hour` | `3600000000000` |

#### Standard Layout Constants (`string`)

All 13 CUE `v0.12.1` reference-time (`Mon Jan 2 15:04:05 MST 2006`) layout constants plus 7 Go/CueSmith layout extensions (`DateOnly`, `TimeOnly`, `DateTime`, `Stamp`, `StampMilli`, `StampMicro`, `StampNano`) are provided:

| Constant | Value |
| --- | --- |
| `time.RFC3339` | `"2006-01-02T15:04:05Z07:00"` |
| `time.RFC3339Nano` | `"2006-01-02T15:04:05.999999999Z07:00"` |
| `time.RFC3339Date` | `"2006-01-02"` |
| `time.DateOnly` *(extension)* | `"2006-01-02"` |
| `time.TimeOnly` *(extension)* | `"15:04:05"` |
| `time.DateTime` *(extension)* | `"2006-01-02 15:04:05"` |
| `time.RFC822` | `"02 Jan 06 15:04 MST"` |
| `time.RFC822Z` | `"02 Jan 06 15:04 -0700"` |
| `time.RFC850` | `"Monday, 02-Jan-06 15:04:05 MST"` |
| `time.RFC1123` | `"Mon, 02 Jan 2006 15:04:05 MST"` |
| `time.RFC1123Z` | `"Mon, 02 Jan 2006 15:04:05 -0700"` |
| `time.ANSIC` | `"Mon Jan _2 15:04:05 2006"` |
| `time.UnixDate` | `"Mon Jan _2 15:04:05 MST 2006"` |
| `time.RubyDate` | `"Mon Jan 02 15:04:05 -0700 2006"` |
| `time.Kitchen` | `"3:04PM"` |
| `time.Kitchen24` | `"15:04"` |
| `time.Stamp` *(extension)* | `"Jan _2 15:04:05"` |
| `time.StampMilli` *(extension)* | `"Jan _2 15:04:05.000"` |
| `time.StampMicro` *(extension)* | `"Jan _2 15:04:05.000000"` |
| `time.StampNano` *(extension)* | `"Jan _2 15:04:05.000000000"` |

#### Month & Weekday Constants (`int`)

- **Months (`1`..`12`)**: `time.January` (`1`), `February` (`2`), `March` (`3`), `April` (`4`), `May` (`5`), `June` (`6`), `July` (`7`), `August` (`8`), `September` (`9`), `October` (`10`), `November` (`11`), `December` (`12`).
- **Weekdays (`0`..`6`)**: `time.Sunday` (`0`), `Monday` (`1`), `Tuesday` (`2`), `Wednesday` (`3`), `Thursday` (`4`), `Friday` (`5`), `Saturday` (`6`).

#### Functions & Validators (9)

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `time.Time` | `validator(string)` / `(s: string) -> true \| _\|_` | Validator & Function | Validates strict RFC 3339 timestamps (`YYYY-MM-DD[T\|t]HH:MM:SS[.frac](Z\|z\|±HH:MM)`) with Gregorian leap-year calendar validation. |
| `time.Duration` | `validator(string)` / `(s: string) -> true \| _\|_` | Validator & Function | Validates Go-style signed durations (`0` or concatenated `<num><unit>` terms with units `ns`, `us`/`µs`/`μs`, `ms`, `s`, `m`, `h`) within signed 64-bit bounds `[-2^63, 2^63 - 1]`. |
| `time.FormatDuration` | `(d: int) -> string` | Function | Formats an integer nanosecond count `d` as a Go/CUE duration string. |
| `time.ParseDuration` | `(s: string) -> int` | Function | Parses Go/CUE duration string `s` into an integer number of nanoseconds. |
| `time.Format` | `(layout: string) -> validator(string)` / `(value: string, layout: string) -> true \| _\|_` | Validator & Function | 1-arg form returns a string validator checking against Go `layout`; 2-arg form validates `value` against `layout` directly (note parameter order `(value, layout)`). |
| `time.FormatString` | `(layout: string, value: string) -> string` | Function | Formats RFC 3339 timestamp `value` according to Go `layout` (note parameter order `(layout, value)`). |
| `time.Parse` | `(layout: string, value: string) -> string` | Function | Parses `value` using Go `layout` and returns the canonical RFC 3339 timestamp. |
| `time.Unix` | `(sec: int, nsec: int) -> string` | Function | Returns the UTC RFC 3339 timestamp corresponding to Unix time `sec` seconds and `nsec` nanoseconds. |
| `time.Split` | `(t: string) -> {year, month, day, hour, minute, second, nanosecond}` | Function | Splits an RFC 3339 timestamp into integer calendar/clock fields. |

```cue
import "time"

#Schedule: {
	startsAt:  time.Time
	window:    time.Duration | *"15m"
	runDate:   time.Format(time.RFC3339Date)
}

okDate: time.Format("2026-11-27", time.RFC3339Date) // true
epoch:  time.Unix(0, 0)                              // "1970-01-01T00:00:00Z"
parts:  time.Split("2026-01-02T03:04:05Z")
```

---

### `strconv`

`import "strconv"` (`builtins/strconv.mbt`) — **19 / 19** CUE `v0.12.1` symbols (plus `ParseNumber`).

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `strconv.IntSize` | `64` | Constant | Size in bits of an `int` or `uint` value (`64`). |
| `strconv.Atoi` | `(s: string) -> int` | Function | Parses a base-10 signed integer string into an arbitrary-precision `int`. |
| `strconv.ParseInt` | `(s: string, base: int, bitSize: int) -> int` | Function | Parses integer string `s` in `base` (`0` or `2..36`) and validates signed range for `bitSize` (`0..64`). |
| `strconv.ParseUint` | `(s: string, base: int, bitSize: int) -> int` | Function | Parses unsigned integer string `s` in `base` (`0` or `2..36`) and validates range for `bitSize` (`0..64`). |
| `strconv.ParseFloat` | `(s: string, bitSize: int) -> float` | Function | Parses floating-point string `s` into base-10 `Decimal` (validating `32`/`64`-bit range). |
| `strconv.ParseBool` | `(str: string) -> bool` | Function | Parses `"1"`, `"t"`, `"T"`, `"true"`, `"TRUE"`, `"True"` / `"0"`, `"f"`, `"F"`, `"false"`, `"FALSE"`, `"False"`. |
| `strconv.ParseNumber` | `(s: string) -> number` | Function | Parses a CUE numeric literal string including `_` separators and SI/IEC multipliers (`K`..`P`, `Ki`..`Pi`) (CUE v0.16+ extension). |
| `strconv.FormatBool` | `(b: bool) -> string` | Function | Returns `"true"` or `"false"`. |
| `strconv.FormatInt` | `(i: int, base: int) -> string` | Function | Formats signed `int` `i` in `base` (`2..36`). |
| `strconv.FormatUint` | `(i: int, base: int) -> string` | Function | Formats non-negative `int` `i` as unsigned in `base` (`2..36`). |
| `strconv.FormatFloat` | `(f: number, fmt: int, prec: int, bitSize: int) -> string` | Function | Formats `number` `f` using Go `strconv.FormatFloat` format rune code point (e.g. `102` for `'f'`, `'e'`, `'E'`, `'g'`, `'G'`) and precision `prec` (CueSmith also accepts single-rune `bytes`). |
| `strconv.Quote` | `(s: string) -> string` | Function | Returns a double-quoted Go/CUE-escaped string literal. |
| `strconv.QuoteToASCII` | `(s: string) -> string` | Function | Returns an ASCII-escaped double-quoted string literal (`\uXXXX` / `\UXXXXXXXX`). |
| `strconv.QuoteToGraphic` | `(s: string) -> string` | Function | Returns a double-quoted string literal escaping non-graphic Unicode characters. |
| `strconv.QuoteRune` | `(r: int) -> string` | Function | Returns a single-quoted Go/CUE rune literal representing code point `r`. |
| `strconv.QuoteRuneToASCII` | `(r: int) -> string` | Function | Returns an ASCII-escaped single-quoted rune literal representing `r`. |
| `strconv.QuoteRuneToGraphic` | `(r: int) -> string` | Function | Returns a single-quoted rune literal escaping non-graphic characters. |
| `strconv.Unquote` | `(s: string) -> string` | Function | Unquotes a double-quoted, backtick raw, or single-quoted literal. |
| `strconv.IsPrint` | `(r: int) -> bool` | Function | Reports whether Unicode code point `r` is printable. |
| `strconv.IsGraphic` | `(r: int) -> bool` | Function | Reports whether Unicode code point `r` is a Unicode graphic character. |

---

### `path`

`import "path"` (`builtins/path.mbt`) — **17 / 17** CUE `v0.12.1` symbols.

#### OS Constants (`string`)

- `path.Unix` (`"unix"`)
- `path.Windows` (`"windows"`)
- `path.Plan9` (`"plan9"`)

#### Functions

All functions accept an optional trailing `os` parameter (`path.Unix`, `path.Windows`, or `path.Plan9`, defaulting to Unix lexical path rules when omitted).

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

`import "crypto/md5"` (`builtins/crypto.mbt`) — **3 / 3** CUE `v0.12.1` symbols.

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

`import "crypto/sha1"` (`builtins/crypto.mbt`) — **3 / 3** CUE `v0.12.1` symbols.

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

`import "crypto/sha256"` (`builtins/crypto.mbt`) — **5 / 5** CUE `v0.12.1` symbols.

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

`import "crypto/sha512"` (`builtins/crypto.mbt`) — **9 / 9** CUE `v0.12.1` symbols.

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

`import "crypto/hmac"` (`builtins/crypto.mbt`) — **9 / 9** CUE `v0.12.1` symbols.

#### Hash Identifier Constants (`string`)

- `crypto/hmac.MD5` (`"MD5"`)
- `crypto/hmac.SHA1` (`"SHA1"`)
- `crypto/hmac.SHA224` (`"SHA224"`)
- `crypto/hmac.SHA256` (`"SHA256"`)
- `crypto/hmac.SHA384` (`"SHA384"`)
- `crypto/hmac.SHA512` (`"SHA512"`)
- `crypto/hmac.SHA512_224` (`"SHA512_224"`)
- `crypto/hmac.SHA512_256` (`"SHA512_256"`)

#### Functions

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `crypto/hmac.Sign` | `(hashName: string, key: bytes \| string, data: bytes \| string) -> bytes` | Function | Computes an RFC 2104 HMAC signature with `key` over `data`. `hashName` must be one of the 8 `crypto/hmac.*` constants above (case-sensitive; unrecognized names fail closed with `unsupported hash function`). |

```cue
import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
)

digest: hex.Encode(sha256.Sum256("hello"))
mac:    hex.Encode(hmac.Sign(hmac.SHA256, "secret", "payload"))
```

---

### `uuid`

`import "uuid"` (`builtins/uuid.mbt`) — **12 / 12** CUE `v0.12.1` symbols.

#### Namespace & Variant Struct Constants

- `uuid.ns`: `{DNS: "6ba7b810-9dad-11d1-80b4-00c04fd430c8", URL: "6ba7b811-9dad-11d1-80b4-00c04fd430c8", OID: "6ba7b812-9dad-11d1-80b4-00c04fd430c8", X500: "6ba7b814-9dad-11d1-80b4-00c04fd430c8", Nil: "00000000-0000-0000-0000-000000000000"}`
- `uuid.variants`: `{Future: 4, Invalid: 0, Microsoft: 3, RFC4122: 1, Reserved: 2}`

#### Functions & Validators

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `uuid.Valid` | `validator(string)` | Validator | Bare string validator (`uuid.Valid & s`) accepting standard `8-4-4-4-12`, 32-hex, `{8-4-4-4-12}`, and `urn:uuid:...` forms case-insensitively. |
| `uuid.Parse` | `(s: string) -> string` | Function | Validates UUID `s` and returns its canonical lowercase `8-4-4-4-12` representation. |
| `uuid.ToString` | `(u: string) -> string` | Function | Returns the canonical lowercase `8-4-4-4-12` string representation of UUID `u`. |
| `uuid.URN` | `(s: string) -> string` | Function | Returns `"urn:uuid:" + uuid.Parse(s)`. |
| `uuid.Variant` | `(s: string) -> int` | Function | Returns the variant of UUID `s`: `1` (`RFC4122`), `2` (`Reserved`), `3` (`Microsoft`), or `4` (`Future`). |
| `uuid.Version` | `(s: string) -> int` | Function | Returns the 4-bit version number `(byte[6] >> 4) & 0x0f` of UUID `s`. |
| `uuid.ToInt` | `(s: string) -> int` | Function | Validates `s` and converts the raw UTF-8 bytes of `s` as an unsigned big-endian integer (matching `cue v0.12.1`). |
| `uuid.FromInt` | `(n: int) -> string` | Function | Formats an integer `0 <= n < 2^128` as a canonical lowercase `8-4-4-4-12` UUID string. |
| `uuid.SHA1` | `(space: string, data: bytes \| string) -> string` | Function | Generates a version 5 (SHA-1) UUID from namespace UUID `space` and `data`. |
| `uuid.MD5` | `(space: string, data: bytes \| string) -> string` | Function | Generates a version 3 (MD5) UUID from namespace UUID `space` and `data`. |

```cue
import "uuid"

#ID: uuid.Valid
v5:  uuid.SHA1(uuid.ns.DNS, "example.com")
urn: uuid.URN(v5)
ok:  uuid.Variant(v5) == uuid.variants.RFC4122
```

---

### `html`

`import "html"` (`builtins/html.mbt`, `builtins/html_entities.mbt`) — **2 / 2** CUE `v0.12.1` symbols.

| Symbol | Signature | Kind | Semantics & Notes |
| --- | --- | --- | --- |
| `html.Escape` | `(s: string) -> string` | Function | Escapes `<`, `>`, `&`, `"`, and `'` to `&lt;`, `&gt;`, `&amp;`, `&#34;`, and `&#39;` (matching Go/`cue v0.12.1`). |
| `html.Unescape` | `(s: string) -> string` | Function | Unescapes WHATWG HTML5 named entities (including 2-codepoint entities and semicolonless legacy entities), numeric decimal/hex entities, Windows-1252 `0x80..0x9F` replacements, and null/surrogate/`>0x10FFFF` -> `U+FFFD`. |

```cue
import (
	"html"
	"math/bits"
)

escaped: html.Escape("<a href=\"x\">'hi'</a>")
masked:  bits.Xor(0b1100, 0b1010) // 6
bitLen:  bits.Len(-5)             // 3
ones:    bits.OnesCount(0b1011)   // 3
```

---

## Deferred Validator Semantics

Validators (`matchN`, `strings.MinRunes`/`MaxRunes`, `list.MinItems`/`MaxItems`/`UniqueItems`/`MatchN`/`IsSortedStrings`, `math.MultipleOf`/`Signbit`, `struct.MinFields`/`MaxFields`, `regexp.Valid`, `encoding/json.Validate`/`Valid`, `encoding/yaml.Validate`/`ValidatePartial`, `net.IP`/`IPv4`/`IPv6`/`IPCIDR`/`FQDN`/`LoopbackIP`/`MulticastIP`/`InterfaceLocalMulticastIP`/`LinkLocalMulticastIP`/`LinkLocalUnicastIP`/`GlobalUnicastIP`/`UnspecifiedIP`/`URL`/`AbsURL`, `time.Time`/`Duration`/`Format`, `uuid.Valid`) produce `@eval.Value::Constrained(base, constraints)` values during unification:

1. **Non-concrete schemas stay valid**: Unifying a validator with an abstract type (e.g., `name: string & strings.MinRunes(3)`) keeps the constraint pending so incomplete schemas remain inspectable with `cuesmith eval` / `cuesmith def`.
2. **Determined checks run automatically**: `@cuesmith.eval` and `@cuesmith.eval_all` run `@eval.validate_determined_constraints`, surfacing failures as soon as the constrained value is determined (for example, `"ab" & strings.MinRunes(3)` immediately reports `ValueConflict` at its exact field path).
3. **Disjunction pruning before default selection**: During `@eval.resolve_default` and `@codec.check_concrete`, disjunction branches whose concrete candidates violate attached validators are pruned *before* defaults are selected.
4. **Full concreteness validation**: `@cuesmith.vet*` and `@cuesmith.export*` validate every constraint against deeply concrete values, reporting structured errors with exact field paths.
