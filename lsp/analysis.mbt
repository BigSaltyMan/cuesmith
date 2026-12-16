///|
/// An open text document managed in memory by the LSP server.
pub struct OpenDoc {
  uri : String
  path : String
  norm_path : String
  version : Int32
  text : String
  line_index : LineIndex
}

///|
/// LSP diagnostic entry produced by document/package analysis.
#derive(Eq, Debug)
pub(all) struct LspDiagnostic {
  range : LspRange
  severity : Int32
  source : String
  message : String
}

///|
/// LSP source location (`uri` + `range`) for definition and references.
#derive(Eq, Debug)
pub(all) struct LspLocation {
  uri : String
  range : LspRange
}

///|
/// Hierarchical LSP `DocumentSymbol` entry.
#derive(Eq, Debug)
pub(all) struct LspDocumentSymbol {
  name : String
  detail : String
  kind : Int32
  range : LspRange
  selection_range : LspRange
  children : Array[LspDocumentSymbol]
}

///|
/// LSP completion item returned by `textDocument/completion`.
#derive(Eq, Debug)
pub(all) struct LspCompletionItem {
  label : String
  kind : Int32
  detail : String
  documentation : String
  insert_text : String
  sort_text : String
}

///|
/// LSP 3.17 `InlayHint` item returned by `textDocument/inlayHint`.
#derive(Eq, Debug)
pub(all) struct LspInlayHint {
  position : LspPosition
  label : String
  kind : Int32 // 1 = Type, 2 = Parameter
  padding_left : Bool
  padding_right : Bool
}

///|
/// Stdlib completion catalog entry derived from `builtins/*.mbt`.
priv struct StdlibEntry {
  name : String
  kind : Int32 // 3 = Function, 21 = Constant, 22 = Struct
  detail : String
  doc : String
}

///|
fn stdlib_entries_for_package(pkg : String) -> Array[StdlibEntry] {
  match pkg {
    "strings" =>
      [
        {
          name: "HasPrefix",
          kind: 3,
          detail: "strings.HasPrefix(s: string, prefix: string) -> bool",
          doc: "Checks if `s` starts with `prefix`.",
        },
        {
          name: "HasSuffix",
          kind: 3,
          detail: "strings.HasSuffix(s: string, suffix: string) -> bool",
          doc: "Checks if `s` ends with `suffix`.",
        },
        {
          name: "Contains",
          kind: 3,
          detail: "strings.Contains(s: string, substr: string) -> bool",
          doc: "Checks if `substr` occurs anywhere inside `s`.",
        },
        {
          name: "ContainsAny",
          kind: 3,
          detail: "strings.ContainsAny(s: string, chars: string) -> bool",
          doc: "Checks if `s` shares at least one scalar character with `chars`.",
        },
        {
          name: "Compare",
          kind: 3,
          detail: "strings.Compare(a: string, b: string) -> int",
          doc: "Compares `a` and `b` in UTF-8 order, yielding -1, 0, or 1.",
        },
        {
          name: "Count",
          kind: 3,
          detail: "strings.Count(s: string, substr: string) -> int",
          doc: "Counts non-overlapping matches. An empty `substr` gives the scalar count of `s` plus one.",
        },
        {
          name: "Index",
          kind: 3,
          detail: "strings.Index(s: string, substr: string) -> int",
          doc: "Locates the first match of `substr` by UTF-8 byte position. Missing matches yield -1.",
        },
        {
          name: "IndexAny",
          kind: 3,
          detail: "strings.IndexAny(s: string, chars: string) -> int",
          doc: "Finds the earliest UTF-8 byte offset in `s` matching any character of `chars`, or -1.",
        },
        {
          name: "LastIndex",
          kind: 3,
          detail: "strings.LastIndex(s: string, substr: string) -> int",
          doc: "Locates the last match of `substr` by UTF-8 byte position. Missing matches yield -1.",
        },
        {
          name: "LastIndexAny",
          kind: 3,
          detail: "strings.LastIndexAny(s: string, chars: string) -> int",
          doc: "Finds the final UTF-8 byte offset in `s` matching any character of `chars`, or -1.",
        },
        {
          name: "Split",
          kind: 3,
          detail: "strings.Split(s: string, sep: string) -> [...string]",
          doc: "Divides `s` at every occurrence of delimiter `sep`.",
        },
        {
          name: "SplitN",
          kind: 3,
          detail: "strings.SplitN(s: string, sep: string, n: int) -> [...string]",
          doc: "Splits on `sep`, with zero pieces for `n == 0` and no limit for negative `n`.",
        },
        {
          name: "SplitAfter",
          kind: 3,
          detail: "strings.SplitAfter(s: string, sep: string) -> [...string]",
          doc: "Divides `s` immediately following each `sep`, keeping the delimiter attached.",
        },
        {
          name: "SplitAfterN",
          kind: 3,
          detail: "strings.SplitAfterN(s: string, sep: string, n: int) -> [...string]",
          doc: "Keeps each delimiter with the preceding piece. Negative `n` removes the piece limit.",
        },
        {
          name: "Fields",
          kind: 3,
          detail: "strings.Fields(s: string) -> [...string]",
          doc: "Breaks `s` into tokens separated by runs of Unicode whitespace.",
        },
        {
          name: "Join",
          kind: 3,
          detail: "strings.Join(elems: [...string], sep: string) -> string",
          doc: "Joins list items in `elems` with `sep` inserted between neighbors.",
        },
        {
          name: "Repeat",
          kind: 3,
          detail: "strings.Repeat(s: string, count: int) -> string",
          doc: "Produces `s` concatenated `count` times.",
        },
        {
          name: "ToLower",
          kind: 3,
          detail: "strings.ToLower(s: string) -> string",
          doc: "Applies Unicode simple lowercase conversion to every character in `s`.",
        },
        {
          name: "ToUpper",
          kind: 3,
          detail: "strings.ToUpper(s: string) -> string",
          doc: "Applies Unicode simple uppercase conversion to every character in `s`.",
        },
        {
          name: "ToTitle",
          kind: 3,
          detail: "strings.ToTitle(s: string) -> string",
          doc: "Title-cases the first character and each character immediately following Unicode whitespace.",
        },
        {
          name: "ToCamel",
          kind: 3,
          detail: "strings.ToCamel(s: string) -> string",
          doc: "Lowercases only the initial Unicode scalar and leaves the rest of `s` unchanged.",
        },
        {
          name: "Trim",
          kind: 3,
          detail: "strings.Trim(s: string, cutset: string) -> string",
          doc: "Strips any characters belonging to `cutset` from both ends of `s`.",
        },
        {
          name: "TrimLeft",
          kind: 3,
          detail: "strings.TrimLeft(s: string, cutset: string) -> string",
          doc: "Strips any characters belonging to `cutset` from the start of `s`.",
        },
        {
          name: "TrimRight",
          kind: 3,
          detail: "strings.TrimRight(s: string, cutset: string) -> string",
          doc: "Strips any characters belonging to `cutset` from the end of `s`.",
        },
        {
          name: "TrimSpace",
          kind: 3,
          detail: "strings.TrimSpace(s: string) -> string",
          doc: "Strips Unicode whitespace from the start and end of `s`.",
        },
        {
          name: "TrimPrefix",
          kind: 3,
          detail: "strings.TrimPrefix(s: string, prefix: string) -> string",
          doc: "Removes a single leading `prefix` from `s` if present.",
        },
        {
          name: "TrimSuffix",
          kind: 3,
          detail: "strings.TrimSuffix(s: string, suffix: string) -> string",
          doc: "Removes a single trailing `suffix` from `s` if present.",
        },
        {
          name: "Replace",
          kind: 3,
          detail: "strings.Replace(s: string, old: string, new: string, n: int) -> string",
          doc: "Substitutes up to `n` disjoint matches of `old` with `new` (`n < 0` replaces all).",
        },
        {
          name: "MinRunes",
          kind: 3,
          detail: "strings.MinRunes(n: int) -> string validator",
          doc: "Constraint requiring a string to contain at least `n` Unicode scalars.",
        },
        {
          name: "MaxRunes",
          kind: 3,
          detail: "strings.MaxRunes(n: int) -> string validator",
          doc: "Constraint requiring a string to contain at most `n` Unicode scalars.",
        },
        {
          name: "Runes",
          kind: 3,
          detail: "strings.Runes(s: string) -> [...int]",
          doc: "Converts `s` into its list of integer Unicode scalar values.",
        },
        {
          name: "SliceRunes",
          kind: 3,
          detail: "strings.SliceRunes(s: string, start: int, end: int) -> string",
          doc: "Extracts the scalar slice `[start, end)` from `s`.",
        },
        {
          name: "ByteAt",
          kind: 3,
          detail: "strings.ByteAt(b: string | bytes, i: int) -> int",
          doc: "Reads byte index `i` of `b` as an unsigned integer in `0..255`.",
        },
        {
          name: "ByteSlice",
          kind: 3,
          detail: "strings.ByteSlice(b: string | bytes, start: int, end: int) -> bytes",
          doc: "Extracts UTF-8 byte range `[start, end)` from `b`.",
        },
      ]
    "list" =>
      [
        {
          name: "Comparer",
          kind: 22,
          detail: "list.Comparer: {T: _, x: T, y: T, less: bool}",
          doc: "Schema template for custom list sorting comparators.",
        },
        {
          name: "Ascending",
          kind: 21,
          detail: "list.Ascending",
          doc: "Comparator value sorting elements in ascending order.",
        },
        {
          name: "Descending",
          kind: 21,
          detail: "list.Descending",
          doc: "Comparator value sorting elements in descending order.",
        },
        {
          name: "UniqueItems",
          kind: 3,
          detail: "list.UniqueItems | list.UniqueItems(list) -> bool",
          doc: "Validates or checks that all elements in a list are distinct.",
        },
        {
          name: "Contains",
          kind: 3,
          detail: "list.Contains(list: [...], elem: _) -> bool",
          doc: "Reports whether `elem` is contained in `list`.",
        },
        {
          name: "Concat",
          kind: 3,
          detail: "list.Concat(lists: [...[...]]) -> [...]",
          doc: "Concatenates a list of lists into a single list.",
        },
        {
          name: "FlattenN",
          kind: 3,
          detail: "list.FlattenN(list: [...], depth: int) -> [...]",
          doc: "Flattens nested lists up to `depth` levels.",
        },
        {
          name: "Drop",
          kind: 3,
          detail: "list.Drop(x: [...], n: int) -> [...]",
          doc: "Returns `x` with the first `n` elements removed.",
        },
        {
          name: "Take",
          kind: 3,
          detail: "list.Take(x: [...], n: int) -> [...]",
          doc: "Returns the first `n` elements of `x`.",
        },
        {
          name: "Slice",
          kind: 3,
          detail: "list.Slice(list: [...], start: int, end: int) -> [...]",
          doc: "Returns the slice `list[start:end]`.",
        },
        {
          name: "Reverse",
          kind: 3,
          detail: "list.Reverse(x: [...]) -> [...]",
          doc: "Returns a new list with the elements of `x` in reverse order.",
        },
        {
          name: "Repeat",
          kind: 3,
          detail: "list.Repeat(list: [...], count: int) -> [...]",
          doc: "Returns `list` repeated `count` times.",
        },
        {
          name: "Sort",
          kind: 3,
          detail: "list.Sort(list: [...], cmp: _) -> [...]",
          doc: "Sorts `list` according to comparator `cmp`.",
        },
        {
          name: "SortStable",
          kind: 3,
          detail: "list.SortStable(list: [...], cmp: _) -> [...]",
          doc: "Uses `cmp` to order `list`, preserving input order for ties.",
        },
        {
          name: "SortStrings",
          kind: 3,
          detail: "list.SortStrings(list: [...string]) -> [...string]",
          doc: "Sorts a list of strings lexicographically.",
        },
        {
          name: "IsSorted",
          kind: 3,
          detail: "list.IsSorted(list: [...], cmp: _) -> bool",
          doc: "Reports whether `list` is sorted according to comparator `cmp`.",
        },
        {
          name: "IsSortedStrings",
          kind: 3,
          detail: "list.IsSortedStrings | list.IsSortedStrings(list: [...string]) -> bool",
          doc: "Validates or reports whether a list of strings is sorted in ascending order.",
        },
        {
          name: "MinItems",
          kind: 3,
          detail: "list.MinItems(n: int) -> list validator",
          doc: "Validates that a list has at least `n` items.",
        },
        {
          name: "MaxItems",
          kind: 3,
          detail: "list.MaxItems(n: int) -> list validator",
          doc: "Validates that a list has at most `n` items.",
        },
        {
          name: "MatchN",
          kind: 3,
          detail: "list.MatchN(n, schema) | list.MatchN(list, n, schema) -> bool",
          doc: "Checks whether the number of list elements matching `schema` satisfies constraint `n`.",
        },
        {
          name: "Avg",
          kind: 3,
          detail: "list.Avg(xs: [...number]) -> number",
          doc: "Returns the arithmetic average of non-empty number list `xs`.",
        },
        {
          name: "Max",
          kind: 3,
          detail: "list.Max(xs: [...number]) -> number",
          doc: "Returns the maximum element of non-empty number list `xs`.",
        },
        {
          name: "Min",
          kind: 3,
          detail: "list.Min(xs: [...number]) -> number",
          doc: "Returns the minimum element of non-empty number list `xs`.",
        },
        {
          name: "Product",
          kind: 3,
          detail: "list.Product(xs: [...number]) -> number",
          doc: "Returns the product of all elements in number list `xs` (`1` for `[]`).",
        },
        {
          name: "Range",
          kind: 3,
          detail: "list.Range(start: number, limit: number, step: number) -> [...number]",
          doc: "Generates a list of numbers from `start` toward `limit` (exclusive) by `step`.",
        },
        {
          name: "Sum",
          kind: 3,
          detail: "list.Sum(xs: [...number]) -> number",
          doc: "Returns the sum of all elements in number list `xs` (`0` for `[]`).",
        },
      ]
    "math" =>
      [
        {
          name: "Pi",
          kind: 21,
          detail: "math.Pi: float",
          doc: "Mathematical constant pi (3.14159265358979323846264338327950288419716939937510582097494459).",
        },
        {
          name: "E",
          kind: 21,
          detail: "math.E: float",
          doc: "Euler's number e (2.71828182845904523536028747135266249775724709369995957496696763).",
        },
        {
          name: "Phi",
          kind: 21,
          detail: "math.Phi: float",
          doc: "Golden ratio phi (1.61803398874989484820458683436563811772030917980576286213544861).",
        },
        {
          name: "Sqrt2",
          kind: 21,
          detail: "math.Sqrt2: float",
          doc: "Square root of 2 (1.41421356237309504880168872420969807856967187537694807317667974).",
        },
        {
          name: "SqrtE",
          kind: 21,
          detail: "math.SqrtE: float",
          doc: "Square root of e (1.64872127070012814684865078781416357165377610071014801157507931).",
        },
        {
          name: "SqrtPi",
          kind: 21,
          detail: "math.SqrtPi: float",
          doc: "Square root of pi (1.77245385090551602729816748334114518279754945612238712821380779).",
        },
        {
          name: "SqrtPhi",
          kind: 21,
          detail: "math.SqrtPhi: float",
          doc: "Square root of phi (1.27201964951406896425242246173749149171560804184009624861664038).",
        },
        {
          name: "Ln2",
          kind: 21,
          detail: "math.Ln2: float",
          doc: "Natural logarithm of 2 (0.693147180559945309417232121458176568075500134360255254120680009).",
        },
        {
          name: "Ln10",
          kind: 21,
          detail: "math.Ln10: float",
          doc: "Natural logarithm of 10 (2.3025850929940456840179914546843642076011014886287729760333278).",
        },
        {
          name: "Log2E",
          kind: 21,
          detail: "math.Log2E: float",
          doc: "Base-2 logarithm of e (1.442695040888963407359924681001892137426645954152985934135449408).",
        },
        {
          name: "Log10E",
          kind: 21,
          detail: "math.Log10E: float",
          doc: "Base-10 logarithm of e (0.43429448190325182765112891891660508229439700580366656611445378).",
        },
        {
          name: "MaxExp",
          kind: 21,
          detail: "math.MaxExp: int (2147483647)",
          doc: "Largest supported exponent constant.",
        },
        {
          name: "MinExp",
          kind: 21,
          detail: "math.MinExp: int (-2147483648)",
          doc: "Smallest supported exponent constant.",
        },
        {
          name: "MaxPrec",
          kind: 21,
          detail: "math.MaxPrec: int (4294967295)",
          doc: "Precision-limit constant with the integer value 4294967295.",
        },
        {
          name: "ToNearestEven",
          kind: 21,
          detail: "math.ToNearestEven: int (0)",
          doc: "Selects nearest-value rounding with even results preferred at midpoints.",
        },
        {
          name: "ToNearestAway",
          kind: 21,
          detail: "math.ToNearestAway: int (1)",
          doc: "Selects nearest-value rounding with midpoint results farther from zero.",
        },
        {
          name: "ToZero",
          kind: 21,
          detail: "math.ToZero: int (2)",
          doc: "Rounding mode constant: round toward zero.",
        },
        {
          name: "AwayFromZero",
          kind: 21,
          detail: "math.AwayFromZero: int (3)",
          doc: "Rounding mode constant: round away from zero.",
        },
        {
          name: "ToNegativeInf",
          kind: 21,
          detail: "math.ToNegativeInf: int (4)",
          doc: "Rounding mode constant: round toward -Inf.",
        },
        {
          name: "ToPositiveInf",
          kind: 21,
          detail: "math.ToPositiveInf: int (5)",
          doc: "Rounding mode constant: round toward +Inf.",
        },
        {
          name: "Below",
          kind: 21,
          detail: "math.Below: int (-1)",
          doc: "Accuracy constant indicating value is below exact result.",
        },
        {
          name: "Exact",
          kind: 21,
          detail: "math.Exact: int (0)",
          doc: "Accuracy constant indicating value equals exact result.",
        },
        {
          name: "Above",
          kind: 21,
          detail: "math.Above: int (1)",
          doc: "Accuracy constant indicating value is above exact result.",
        },
        {
          name: "MaxBase",
          kind: 21,
          detail: "math.MaxBase: int (62)",
          doc: "Largest accepted base for string formatting/parsing (62).",
        },
        {
          name: "Abs",
          kind: 3,
          detail: "math.Abs(x: number) -> number",
          doc: "Computes the non-negative magnitude `|x|`.",
        },
        {
          name: "Ceil",
          kind: 3,
          detail: "math.Ceil(x: number) -> int",
          doc: "Rounds `x` upward to the smallest integer `>= x`.",
        },
        {
          name: "Floor",
          kind: 3,
          detail: "math.Floor(x: number) -> int",
          doc: "Rounds `x` downward to the largest integer `<= x`.",
        },
        {
          name: "Trunc",
          kind: 3,
          detail: "math.Trunc(x: number) -> int",
          doc: "Drops the fractional part of `x`, rounding toward zero.",
        },
        {
          name: "Round",
          kind: 3,
          detail: "math.Round(x: number) -> int",
          doc: "Rounds `x` to the closest integer, breaking ties away from zero.",
        },
        {
          name: "RoundToEven",
          kind: 3,
          detail: "math.RoundToEven(x: number) -> int",
          doc: "Rounds `x` to the closest integer, breaking midpoint ties toward the even integer.",
        },
        {
          name: "Pow",
          kind: 3,
          detail: "math.Pow(x: number, y: number) -> float",
          doc: "Computes `x` raised to exponent `y`.",
        },
        {
          name: "Pow10",
          kind: 3,
          detail: "math.Pow10(n: int) -> number",
          doc: "Computes `10^n` for integer exponent `n`.",
        },
        {
          name: "Sqrt",
          kind: 3,
          detail: "math.Sqrt(x: number) -> float",
          doc: "Computes the principal square root of `x`.",
        },
        {
          name: "Cbrt",
          kind: 3,
          detail: "math.Cbrt(x: number) -> float",
          doc: "Computes the real cube root of `x`.",
        },
        {
          name: "MultipleOf",
          kind: 3,
          detail: "math.MultipleOf(m: number) -> number validator",
          doc: "Constraint requiring a number to be evenly divisible by `m`.",
        },
        {
          name: "Copysign",
          kind: 3,
          detail: "math.Copysign(f: number, sign: number) -> number",
          doc: "Combines the absolute magnitude of `f` with the sign of `sign`.",
        },
        {
          name: "Dim",
          kind: 3,
          detail: "math.Dim(x: number, y: number) -> number",
          doc: "Computes the positive difference `max(x - y, 0)`.",
        },
        {
          name: "Mod",
          kind: 3,
          detail: "math.Mod(x: number, y: number) -> float",
          doc: "Computes the truncated floating-point remainder of `x` divided by `y`.",
        },
        {
          name: "Remainder",
          kind: 3,
          detail: "math.Remainder(x: number, y: number) -> float",
          doc: "Computes the IEEE-754 nearest-integer remainder of `x` divided by `y`.",
        },
        {
          name: "Signbit",
          kind: 3,
          detail: "math.Signbit | math.Signbit(x: number) -> bool",
          doc: "Validator or predicate checking whether `x` is negative.",
        },
        {
          name: "Hypot",
          kind: 3,
          detail: "math.Hypot(p: number, q: number) -> float",
          doc: "Computes Euclidean distance `sqrt(p^2 + q^2)` with overflow-safe scaling.",
        },
        {
          name: "Exp",
          kind: 3,
          detail: "math.Exp(x: number) -> float",
          doc: "Computes the natural exponential `e^x`.",
        },
        {
          name: "Exp2",
          kind: 3,
          detail: "math.Exp2(x: number) -> float",
          doc: "Computes the binary exponential `2^x`.",
        },
        {
          name: "Expm1",
          kind: 3,
          detail: "math.Expm1(x: number) -> float",
          doc: "Computes `e^x - 1` while preserving precision for small `|x|`.",
        },
        {
          name: "Log",
          kind: 3,
          detail: "math.Log(x: number) -> float",
          doc: "Computes the natural logarithm `ln(x)`.",
        },
        {
          name: "Log10",
          kind: 3,
          detail: "math.Log10(x: number) -> float",
          doc: "Computes the base-10 logarithm of `x`.",
        },
        {
          name: "Log2",
          kind: 3,
          detail: "math.Log2(x: number) -> float",
          doc: "Computes the base-2 logarithm of `x`.",
        },
        {
          name: "Log1p",
          kind: 3,
          detail: "math.Log1p(x: number) -> float",
          doc: "Computes `ln(1 + x)` while preserving precision for small `|x|`.",
        },
        {
          name: "Logb",
          kind: 3,
          detail: "math.Logb(x: number) -> float",
          doc: "Extracts the unbiased IEEE-754 binary exponent of `x` as a float.",
        },
        {
          name: "Ilogb",
          kind: 3,
          detail: "math.Ilogb(x: number) -> int",
          doc: "Gets the base-2 exponent of the magnitude of `x`. Zero maps to -2147483648.",
        },
        {
          name: "Ldexp",
          kind: 3,
          detail: "math.Ldexp(frac: number, exp: int) -> float",
          doc: "Scales `frac` by `2^exp`.",
        },
        {
          name: "Sin",
          kind: 3,
          detail: "math.Sin(x: number) -> float",
          doc: "Computes the sine of angle `x` in radians.",
        },
        {
          name: "Cos",
          kind: 3,
          detail: "math.Cos(x: number) -> float",
          doc: "Computes the cosine of angle `x` in radians.",
        },
        {
          name: "Tan",
          kind: 3,
          detail: "math.Tan(x: number) -> float",
          doc: "Computes the tangent of angle `x` in radians.",
        },
        {
          name: "Asin",
          kind: 3,
          detail: "math.Asin(x: number) -> float",
          doc: "Computes the inverse sine of `x` in radians.",
        },
        {
          name: "Acos",
          kind: 3,
          detail: "math.Acos(x: number) -> float",
          doc: "Computes the inverse cosine of `x` in radians.",
        },
        {
          name: "Atan",
          kind: 3,
          detail: "math.Atan(x: number) -> float",
          doc: "Computes the inverse tangent of `x` in radians.",
        },
        {
          name: "Atan2",
          kind: 3,
          detail: "math.Atan2(y: number, x: number) -> float",
          doc: "Computes the quadrant-aware polar angle of `(x, y)` in radians.",
        },
        {
          name: "Sinh",
          kind: 3,
          detail: "math.Sinh(x: number) -> float",
          doc: "Computes the hyperbolic sine of `x`.",
        },
        {
          name: "Cosh",
          kind: 3,
          detail: "math.Cosh(x: number) -> float",
          doc: "Computes the hyperbolic cosine of `x`.",
        },
        {
          name: "Tanh",
          kind: 3,
          detail: "math.Tanh(x: number) -> float",
          doc: "Computes the hyperbolic tangent of `x`.",
        },
        {
          name: "Asinh",
          kind: 3,
          detail: "math.Asinh(x: number) -> float",
          doc: "Finds the real argument whose hyperbolic sine equals `x`.",
        },
        {
          name: "Acosh",
          kind: 3,
          detail: "math.Acosh(x: number) -> float",
          doc: "Finds the non-negative real argument whose hyperbolic cosine equals `x`.",
        },
        {
          name: "Atanh",
          kind: 3,
          detail: "math.Atanh(x: number) -> float",
          doc: "Finds the real argument whose hyperbolic tangent equals `x` for `-1 < x < 1`.",
        },
        {
          name: "Erf",
          kind: 3,
          detail: "math.Erf(x: number) -> float",
          doc: "Computes the Gauss error function `erf(x)`.",
        },
        {
          name: "Erfc",
          kind: 3,
          detail: "math.Erfc(x: number) -> float",
          doc: "Computes the complementary error function `1 - erf(x)`.",
        },
        {
          name: "Erfinv",
          kind: 3,
          detail: "math.Erfinv(x: number) -> float",
          doc: "Computes the inverse error function for `x` in `(-1, 1)`.",
        },
        {
          name: "Erfcinv",
          kind: 3,
          detail: "math.Erfcinv(x: number) -> float",
          doc: "Computes the inverse complementary error function for `x` in `(0, 2)`.",
        },
        {
          name: "Gamma",
          kind: 3,
          detail: "math.Gamma(x: number) -> float",
          doc: "Computes Euler's Gamma function at `x`.",
        },
        {
          name: "J0",
          kind: 3,
          detail: "math.J0(x: number) -> float",
          doc: "Computes the Bessel function `J_0(x)` of the first kind.",
        },
        {
          name: "J1",
          kind: 3,
          detail: "math.J1(x: number) -> float",
          doc: "Computes the Bessel function `J_1(x)` of the first kind.",
        },
        {
          name: "Jn",
          kind: 3,
          detail: "math.Jn(n: int, x: number) -> float",
          doc: "Computes the integer-order Bessel function `J_n(x)` of the first kind.",
        },
        {
          name: "Y0",
          kind: 3,
          detail: "math.Y0(x: number) -> float",
          doc: "Computes the Bessel function `Y_0(x)` of the second kind.",
        },
        {
          name: "Y1",
          kind: 3,
          detail: "math.Y1(x: number) -> float",
          doc: "Computes the Bessel function `Y_1(x)` of the second kind.",
        },
        {
          name: "Yn",
          kind: 3,
          detail: "math.Yn(n: int, x: number) -> float",
          doc: "Computes the integer-order Bessel function `Y_n(x)` of the second kind.",
        },
        {
          name: "Jacobi",
          kind: 3,
          detail: "math.Jacobi(x: int, y: int) -> int",
          doc: "Computes the number-theoretic Jacobi symbol `(x / y)` for odd integer `y`.",
        },
      ]
    "struct" =>
      [
        {
          name: "MinFields",
          kind: 3,
          detail: "struct.MinFields(n: int) -> struct validator",
          doc: "Validates that a struct has at least `n` regular fields.",
        },
        {
          name: "MaxFields",
          kind: 3,
          detail: "struct.MaxFields(n: int) -> struct validator",
          doc: "Validates that a struct has at most `n` regular fields.",
        },
      ]
    "encoding/json" =>
      [
        {
          name: "Marshal",
          kind: 3,
          detail: "encoding/json.Marshal(v: _) -> string",
          doc: "Encodes `v` as a JSON string.",
        },
        {
          name: "MarshalStream",
          kind: 3,
          detail: "encoding/json.MarshalStream(v: [..._]) -> string",
          doc: "Encodes a list of values as newline-delimited JSON.",
        },
        {
          name: "Unmarshal",
          kind: 3,
          detail: "encoding/json.Unmarshal(s: string | bytes) -> _",
          doc: "Decodes JSON text into a CUE value.",
        },
        {
          name: "UnmarshalStream",
          kind: 3,
          detail: "encoding/json.UnmarshalStream(data: string | bytes) -> [..._]",
          doc: "Decodes a stream of JSON values into a list.",
        },
        {
          name: "Validate",
          kind: 3,
          detail: "encoding/json.Validate(schema) | Validate(s, schema) -> bool",
          doc: "Validates JSON text against a CUE schema.",
        },
        {
          name: "Valid",
          kind: 3,
          detail: "encoding/json.Valid | Valid(b: string | bytes) -> bool",
          doc: "Validates or reports whether `b` is a valid JSON encoding.",
        },
        {
          name: "Compact",
          kind: 3,
          detail: "encoding/json.Compact(src: string | bytes) -> string",
          doc: "Compacts JSON `src` by removing insignificant whitespace.",
        },
        {
          name: "Indent",
          kind: 3,
          detail: "encoding/json.Indent(src: string | bytes, prefix: string, indent: string) -> string",
          doc: "Formats JSON `src` with `prefix` and `indent`.",
        },
        {
          name: "HTMLEscape",
          kind: 3,
          detail: "encoding/json.HTMLEscape(src: string) -> string",
          doc: "Escapes `<`, `>`, `&`, U+2028, and U+2029 in JSON string `src` for safe HTML embedding.",
        },
      ]
    "encoding/yaml" =>
      [
        {
          name: "Marshal",
          kind: 3,
          detail: "encoding/yaml.Marshal(v: _) -> string",
          doc: "Encodes `v` as a YAML string.",
        },
        {
          name: "MarshalStream",
          kind: 3,
          detail: "encoding/yaml.MarshalStream(v: [..._]) -> string",
          doc: "Encodes a list of values as a multi-document `---` YAML stream.",
        },
        {
          name: "Unmarshal",
          kind: 3,
          detail: "encoding/yaml.Unmarshal(s: string | bytes) -> _",
          doc: "Decodes YAML text into a CUE value.",
        },
        {
          name: "UnmarshalStream",
          kind: 3,
          detail: "encoding/yaml.UnmarshalStream(data: string | bytes) -> [..._]",
          doc: "Decodes a multi-document YAML stream into a list of values.",
        },
        {
          name: "Validate",
          kind: 3,
          detail: "encoding/yaml.Validate(schema) | Validate(s, schema) -> bool",
          doc: "Validates YAML text against a CUE schema.",
        },
        {
          name: "ValidatePartial",
          kind: 3,
          detail: "encoding/yaml.ValidatePartial(schema) | ValidatePartial(s, schema) -> bool",
          doc: "Validates YAML text against a CUE schema without requiring full concreteness.",
        },
      ]
    "encoding/base64" =>
      [
        {
          name: "Encode",
          kind: 3,
          detail: "encoding/base64.Encode(encoding: null, data: string | bytes) -> string",
          doc: "Encodes `data` into standard Base64.",
        },
        {
          name: "Decode",
          kind: 3,
          detail: "encoding/base64.Decode(encoding: null, s: string) -> bytes",
          doc: "Decodes standard Base64 string `s` into bytes.",
        },
        {
          name: "EncodedLen",
          kind: 3,
          detail: "encoding/base64.EncodedLen(encoding: null, n: int) -> int",
          doc: "Returns the Base64 encoded byte length of an input of length `n`.",
        },
        {
          name: "DecodedLen",
          kind: 3,
          detail: "encoding/base64.DecodedLen(encoding: null, n: int) -> int",
          doc: "Returns the maximum decoded byte length of `n` Base64 bytes.",
        },
      ]
    "encoding/hex" =>
      [
        {
          name: "Encode",
          kind: 3,
          detail: "encoding/hex.Encode(data: string | bytes) -> string",
          doc: "Encodes `data` into lowercase hexadecimal.",
        },
        {
          name: "Decode",
          kind: 3,
          detail: "encoding/hex.Decode(s: string) -> bytes",
          doc: "Decodes hexadecimal string `s` into bytes.",
        },
        {
          name: "EncodedLen",
          kind: 3,
          detail: "encoding/hex.EncodedLen(n: int) -> int",
          doc: "Returns the hexadecimal encoded length of `n` bytes (`2 * n`).",
        },
        {
          name: "DecodedLen",
          kind: 3,
          detail: "encoding/hex.DecodedLen(x: int) -> int",
          doc: "Returns the decoded byte length of `x` hex bytes (`x / 2`).",
        },
        {
          name: "Dump",
          kind: 3,
          detail: "encoding/hex.Dump(data: string | bytes) -> string",
          doc: "Returns a canonical `hexdump -C` formatted dump of `data`.",
        },
      ]
    "regexp" =>
      [
        {
          name: "Match",
          kind: 3,
          detail: "regexp.Match(pattern: string, s: string) -> bool",
          doc: "Reports whether string `s` matches regular expression `pattern`.",
        },
        {
          name: "Find",
          kind: 3,
          detail: "regexp.Find(pattern: string, s: string) -> string",
          doc: "Finds the leftmost match of `pattern` in `s`.",
        },
        {
          name: "FindAll",
          kind: 3,
          detail: "regexp.FindAll(pattern: string, s: string, n: int) -> [...string]",
          doc: "Returns a list of up to `n` successive matches of `pattern` in `s` (`n < 0` for all).",
        },
        {
          name: "FindSubmatch",
          kind: 3,
          detail: "regexp.FindSubmatch(pattern: string, s: string) -> list[string]",
          doc: "Finds the leftmost match of `pattern` in `s` and returns its submatch strings.",
        },
        {
          name: "FindAllSubmatch",
          kind: 3,
          detail: "regexp.FindAllSubmatch(pattern: string, s: string, n: int) -> list[list[string]]",
          doc: "Returns up to `n` successive matches of `pattern` in `s` with capture group submatches (`n < 0` for all).",
        },
        {
          name: "FindNamedSubmatch",
          kind: 3,
          detail: "regexp.FindNamedSubmatch(pattern: string, s: string) -> struct",
          doc: "Finds the leftmost match of `pattern` in `s` and returns a struct mapping named capture groups to matched strings.",
        },
        {
          name: "FindAllNamedSubmatch",
          kind: 3,
          detail: "regexp.FindAllNamedSubmatch(pattern: string, s: string, n: int) -> list[struct]",
          doc: "Returns up to `n` successive matches of `pattern` in `s` as structs mapping named capture groups (`n < 0` for all).",
        },
        {
          name: "ReplaceAll",
          kind: 3,
          detail: "regexp.ReplaceAll(pattern: string, s: string, repl: string) -> string",
          doc: "Replaces matches of `pattern` in `s` with `repl`, expanding `$1` / `${name}` capture group references.",
        },
        {
          name: "ReplaceAllLiteral",
          kind: 3,
          detail: "regexp.ReplaceAllLiteral(pattern: string, src: string, repl: string) -> string",
          doc: "Replaces matches of `pattern` in `src` with literal replacement string `repl`.",
        },
        {
          name: "QuoteMeta",
          kind: 3,
          detail: "regexp.QuoteMeta(s: string) -> string",
          doc: "Quotes pattern operators so that `s` can be matched as literal text.",
        },
        {
          name: "Valid",
          kind: 3,
          detail: "regexp.Valid | regexp.Valid(pattern: string) -> bool",
          doc: "Validates that a string is a valid RE2 regular expression.",
        },
      ]
    "net" =>
      [
        {
          name: "IPv4len",
          kind: 21,
          detail: "net.IPv4len: int (4)",
          doc: "Byte length of an IPv4 address (4).",
        },
        {
          name: "IPv6len",
          kind: 21,
          detail: "net.IPv6len: int (16)",
          doc: "Byte length of an IPv6 address (16).",
        },
        {
          name: "IP",
          kind: 3,
          detail: "net.IP | net.IP(v) -> bool",
          doc: "Validates an IPv4 or IPv6 address (string, bytes, or octet list).",
        },
        {
          name: "IPv4",
          kind: 3,
          detail: "net.IPv4 | net.IPv4(v) -> bool",
          doc: "Validates an IPv4 address.",
        },
        {
          name: "IPv6",
          kind: 3,
          detail: "net.IPv6 | net.IPv6(v) -> bool",
          doc: "Validates an IPv6 address.",
        },
        {
          name: "IPCIDR",
          kind: 3,
          detail: "net.IPCIDR | net.IPCIDR(v) -> bool",
          doc: "Validates an IP CIDR block.",
        },
        {
          name: "FQDN",
          kind: 3,
          detail: "net.FQDN | net.FQDN(v) -> bool",
          doc: "Validates a fully qualified domain name.",
        },
        {
          name: "ParseIP",
          kind: 3,
          detail: "net.ParseIP(s: string) -> [...int]",
          doc: "Parses an IPv4 or IPv6 string into a 4- or 16-octet integer list.",
        },
        {
          name: "ToIP4",
          kind: 3,
          detail: "net.ToIP4(ip: string | bytes | [...int]) -> [...int]",
          doc: "Converts an IPv4 address into a 4-byte octet list.",
        },
        {
          name: "ToIP16",
          kind: 3,
          detail: "net.ToIP16(ip: string | bytes | [...int]) -> [...int]",
          doc: "Converts an IPv4 or IPv6 address into a 16-byte octet list.",
        },
        {
          name: "IPString",
          kind: 3,
          detail: "net.IPString(ip: string | bytes | [...int]) -> string",
          doc: "Formats an IP address or octet list into its canonical string form.",
        },
        {
          name: "SplitHostPort",
          kind: 3,
          detail: "net.SplitHostPort(hostport: string) -> [string, string]",
          doc: "Separates a `host:port` (or `[ipv6]:port`) endpoint into a two-element `[host, port]` list.",
        },
        {
          name: "JoinHostPort",
          kind: 3,
          detail: "net.JoinHostPort(host: string, port: string) -> string",
          doc: "Formats `host` and `port` as `host:port`, wrapping literal IPv6 hosts in brackets.",
        },
        {
          name: "LoopbackIP",
          kind: 3,
          detail: "net.LoopbackIP | net.LoopbackIP(ip) -> bool",
          doc: "Checks for IPv4 loopback space or the IPv6 loopback endpoint.",
        },
        {
          name: "MulticastIP",
          kind: 3,
          detail: "net.MulticastIP | net.MulticastIP(ip) -> bool",
          doc: "Tests membership in the IPv4 or IPv6 multicast ranges.",
        },
        {
          name: "InterfaceLocalMulticastIP",
          kind: 3,
          detail: "net.InterfaceLocalMulticastIP | net.InterfaceLocalMulticastIP(ip) -> bool",
          doc: "Accepts IPv6 multicast addresses with interface-local scope.",
        },
        {
          name: "LinkLocalMulticastIP",
          kind: 3,
          detail: "net.LinkLocalMulticastIP | net.LinkLocalMulticastIP(ip) -> bool",
          doc: "Checks IPv4 local-network multicast or IPv6 multicast with link-local scope.",
        },
        {
          name: "LinkLocalUnicastIP",
          kind: 3,
          detail: "net.LinkLocalUnicastIP | net.LinkLocalUnicastIP(ip) -> bool",
          doc: "Checks the IPv4 169.254/16 or IPv6 fe80::/10 link-local unicast range.",
        },
        {
          name: "GlobalUnicastIP",
          kind: 3,
          detail: "net.GlobalUnicastIP | net.GlobalUnicastIP(ip) -> bool",
          doc: "Checks global-unicast classification. Private addresses may also qualify.",
        },
        {
          name: "UnspecifiedIP",
          kind: 3,
          detail: "net.UnspecifiedIP | net.UnspecifiedIP(ip) -> bool",
          doc: "Checks that every octet is zero, covering both IPv4 and IPv6.",
        },
        {
          name: "PathEscape",
          kind: 3,
          detail: "net.PathEscape(s: string) -> string",
          doc: "Percent-encodes `s` for use as a single URL path segment.",
        },
        {
          name: "PathUnescape",
          kind: 3,
          detail: "net.PathUnescape(s: string) -> string",
          doc: "Decodes a percent-encoded URL path segment.",
        },
        {
          name: "QueryEscape",
          kind: 3,
          detail: "net.QueryEscape(s: string) -> string",
          doc: "Encodes `s` for use in a URL query component (encoding spaces as `+`).",
        },
        {
          name: "QueryUnescape",
          kind: 3,
          detail: "net.QueryUnescape(s: string) -> string",
          doc: "Decodes a URL query component (converting `+` back to space).",
        },
        {
          name: "URL",
          kind: 3,
          detail: "net.URL | net.URL(s: string) -> bool",
          doc: "Checks URL syntax using CueSmith's URL parser.",
        },
        {
          name: "AbsURL",
          kind: 3,
          detail: "net.AbsURL | net.AbsURL(s: string) -> bool",
          doc: "Validates or reports whether `s` is an absolute URL (has a non-empty scheme).",
        },
      ]
    "time" =>
      [
        {
          name: "Nanosecond",
          kind: 21,
          detail: "time.Nanosecond: int (1)",
          doc: "Duration constant representing 1 nanosecond.",
        },
        {
          name: "Microsecond",
          kind: 21,
          detail: "time.Microsecond: int (1000)",
          doc: "Duration constant representing 1 microsecond (1000 nanoseconds).",
        },
        {
          name: "Millisecond",
          kind: 21,
          detail: "time.Millisecond: int (1000000)",
          doc: "Duration constant representing 1 millisecond.",
        },
        {
          name: "Second",
          kind: 21,
          detail: "time.Second: int (1000000000)",
          doc: "Duration constant representing 1 second.",
        },
        {
          name: "Minute",
          kind: 21,
          detail: "time.Minute: int (60000000000)",
          doc: "Duration constant representing 1 minute.",
        },
        {
          name: "Hour",
          kind: 21,
          detail: "time.Hour: int (3600000000000)",
          doc: "Duration constant representing 1 hour.",
        },
        {
          name: "Time",
          kind: 3,
          detail: "time.Time | time.Time(s: string) -> bool",
          doc: "Validates an RFC 3339 timestamp.",
        },
        {
          name: "Duration",
          kind: 3,
          detail: "time.Duration | time.Duration(s: string) -> bool",
          doc: "Validates a Go/CUE duration string.",
        },
        {
          name: "FormatDuration",
          kind: 3,
          detail: "time.FormatDuration(d: int) -> string",
          doc: "Formats nanosecond duration `d` as a Go/CUE duration string.",
        },
        {
          name: "ParseDuration",
          kind: 3,
          detail: "time.ParseDuration(s: string) -> int",
          doc: "Parses duration string `s` into an integer number of nanoseconds.",
        },
        {
          name: "Format",
          kind: 3,
          detail: "time.Format(layout) | time.Format(s, layout) -> bool",
          doc: "Validates a timestamp against a Go time layout.",
        },
        {
          name: "FormatString",
          kind: 3,
          detail: "time.FormatString(layout: string, value: string) -> string",
          doc: "Formats RFC 3339 timestamp `value` according to Go time `layout`.",
        },
        {
          name: "Parse",
          kind: 3,
          detail: "time.Parse(layout: string, value: string) -> string",
          doc: "Parses `value` according to `layout` and returns an RFC 3339 timestamp.",
        },
        {
          name: "Unix",
          kind: 3,
          detail: "time.Unix(sec: int, nsec: int) -> string",
          doc: "Converts epoch seconds and the nanosecond adjustment to an RFC 3339 value in UTC.",
        },
        {
          name: "Split",
          kind: 3,
          detail: "time.Split(t: string) -> {year, month, day, hour, minute, second, nanosecond}",
          doc: "Splits an RFC 3339 timestamp into calendar and clock integer components.",
        },
        {
          name: "RFC3339",
          kind: 21,
          detail: "time.RFC3339: \"2006-01-02T15:04:05Z07:00\"",
          doc: "RFC 3339 timestamp layout constant.",
        },
        {
          name: "RFC3339Nano",
          kind: 21,
          detail: "time.RFC3339Nano: \"2006-01-02T15:04:05.999999999Z07:00\"",
          doc: "RFC 3339 with nanoseconds layout constant.",
        },
        {
          name: "RFC3339Date",
          kind: 21,
          detail: "time.RFC3339Date: \"2006-01-02\"",
          doc: "RFC 3339 full-date layout constant.",
        },
        {
          name: "DateOnly",
          kind: 21,
          detail: "time.DateOnly: \"2006-01-02\"",
          doc: "Date-only layout constant.",
        },
        {
          name: "TimeOnly",
          kind: 21,
          detail: "time.TimeOnly: \"15:04:05\"",
          doc: "Time-only layout constant.",
        },
        {
          name: "DateTime",
          kind: 21,
          detail: "time.DateTime: \"2006-01-02 15:04:05\"",
          doc: "Date-time layout constant.",
        },
        {
          name: "RFC822",
          kind: 21,
          detail: "time.RFC822: \"02 Jan 06 15:04 MST\"",
          doc: "RFC 822 layout constant.",
        },
        {
          name: "RFC822Z",
          kind: 21,
          detail: "time.RFC822Z: \"02 Jan 06 15:04 -0700\"",
          doc: "RFC 822 with numeric zone layout constant.",
        },
        {
          name: "RFC850",
          kind: 21,
          detail: "time.RFC850: \"Monday, 02-Jan-06 15:04:05 MST\"",
          doc: "RFC 850 layout constant.",
        },
        {
          name: "RFC1123",
          kind: 21,
          detail: "time.RFC1123: \"Mon, 02 Jan 2006 15:04:05 MST\"",
          doc: "RFC 1123 layout constant.",
        },
        {
          name: "RFC1123Z",
          kind: 21,
          detail: "time.RFC1123Z: \"Mon, 02 Jan 2006 15:04:05 -0700\"",
          doc: "RFC 1123 with numeric zone layout constant.",
        },
        {
          name: "ANSIC",
          kind: 21,
          detail: "time.ANSIC: \"Mon Jan _2 15:04:05 2006\"",
          doc: "ANSIC layout constant.",
        },
        {
          name: "UnixDate",
          kind: 21,
          detail: "time.UnixDate: \"Mon Jan _2 15:04:05 MST 2006\"",
          doc: "UnixDate layout constant.",
        },
        {
          name: "RubyDate",
          kind: 21,
          detail: "time.RubyDate: \"Mon Jan 02 15:04:05 -0700 2006\"",
          doc: "RubyDate layout constant.",
        },
        {
          name: "Kitchen",
          kind: 21,
          detail: "time.Kitchen: \"3:04PM\"",
          doc: "Kitchen 12-hour time layout constant.",
        },
        {
          name: "Kitchen24",
          kind: 21,
          detail: "time.Kitchen24: \"15:04\"",
          doc: "Kitchen 24-hour time layout constant.",
        },
        {
          name: "Stamp",
          kind: 21,
          detail: "time.Stamp: \"Jan _2 15:04:05\"",
          doc: "Stamp layout constant.",
        },
        {
          name: "StampMilli",
          kind: 21,
          detail: "time.StampMilli: \"Jan _2 15:04:05.000\"",
          doc: "StampMilli layout constant.",
        },
        {
          name: "StampMicro",
          kind: 21,
          detail: "time.StampMicro: \"Jan _2 15:04:05.000000\"",
          doc: "StampMicro layout constant.",
        },
        {
          name: "StampNano",
          kind: 21,
          detail: "time.StampNano: \"Jan _2 15:04:05.000000000\"",
          doc: "StampNano layout constant.",
        },
        {
          name: "January",
          kind: 21,
          detail: "time.January: int (1)",
          doc: "Month constant for January (1).",
        },
        {
          name: "February",
          kind: 21,
          detail: "time.February: int (2)",
          doc: "Month constant for February (2).",
        },
        {
          name: "March",
          kind: 21,
          detail: "time.March: int (3)",
          doc: "Month constant for March (3).",
        },
        {
          name: "April",
          kind: 21,
          detail: "time.April: int (4)",
          doc: "Month constant for April (4).",
        },
        {
          name: "May",
          kind: 21,
          detail: "time.May: int (5)",
          doc: "Month constant for May (5).",
        },
        {
          name: "June",
          kind: 21,
          detail: "time.June: int (6)",
          doc: "Month constant for June (6).",
        },
        {
          name: "July",
          kind: 21,
          detail: "time.July: int (7)",
          doc: "Month constant for July (7).",
        },
        {
          name: "August",
          kind: 21,
          detail: "time.August: int (8)",
          doc: "Month constant for August (8).",
        },
        {
          name: "September",
          kind: 21,
          detail: "time.September: int (9)",
          doc: "Month constant for September (9).",
        },
        {
          name: "October",
          kind: 21,
          detail: "time.October: int (10)",
          doc: "Month constant for October (10).",
        },
        {
          name: "November",
          kind: 21,
          detail: "time.November: int (11)",
          doc: "Month constant for November (11).",
        },
        {
          name: "December",
          kind: 21,
          detail: "time.December: int (12)",
          doc: "Month constant for December (12).",
        },
        {
          name: "Sunday",
          kind: 21,
          detail: "time.Sunday: int (0)",
          doc: "Weekday constant for Sunday (0).",
        },
        {
          name: "Monday",
          kind: 21,
          detail: "time.Monday: int (1)",
          doc: "Weekday constant for Monday (1).",
        },
        {
          name: "Tuesday",
          kind: 21,
          detail: "time.Tuesday: int (2)",
          doc: "Weekday constant for Tuesday (2).",
        },
        {
          name: "Wednesday",
          kind: 21,
          detail: "time.Wednesday: int (3)",
          doc: "Weekday constant for Wednesday (3).",
        },
        {
          name: "Thursday",
          kind: 21,
          detail: "time.Thursday: int (4)",
          doc: "Weekday constant for Thursday (4).",
        },
        {
          name: "Friday",
          kind: 21,
          detail: "time.Friday: int (5)",
          doc: "Weekday constant for Friday (5).",
        },
        {
          name: "Saturday",
          kind: 21,
          detail: "time.Saturday: int (6)",
          doc: "Weekday constant for Saturday (6).",
        },
      ]
    "strconv" =>
      [
        {
          name: "IntSize",
          kind: 21,
          detail: "strconv.IntSize: int (64)",
          doc: "Bit width constant (64) used for platform-sized integer parsing.",
        },
        {
          name: "Atoi",
          kind: 3,
          detail: "strconv.Atoi(s: string) -> int",
          doc: "Decodes a signed base-10 integer string.",
        },
        {
          name: "ParseInt",
          kind: 3,
          detail: "strconv.ParseInt(s: string, base: int, bitSize: int) -> int",
          doc: "Decodes signed integer text `s` using radix `base` and bit-width range `bitSize`.",
        },
        {
          name: "ParseUint",
          kind: 3,
          detail: "strconv.ParseUint(s: string, base: int, bitSize: int) -> int",
          doc: "Decodes unsigned integer text `s` using radix `base` and bit-width range `bitSize`.",
        },
        {
          name: "ParseFloat",
          kind: 3,
          detail: "strconv.ParseFloat(s: string, bitSize: int) -> float",
          doc: "Decodes floating-point text `s` with 32- or 64-bit range validation.",
        },
        {
          name: "ParseBool",
          kind: 3,
          detail: "strconv.ParseBool(str: string) -> bool",
          doc: "Decodes a boolean string (`true`/`false`/`1`/`0`/`t`/`f`) into a bool.",
        },
        {
          name: "ParseNumber",
          kind: 3,
          detail: "strconv.ParseNumber(s: string) -> number",
          doc: "Decodes a CUE numeric literal string, supporting bases and SI/IEC suffixes.",
        },
        {
          name: "FormatBool",
          kind: 3,
          detail: "strconv.FormatBool(b: bool) -> string",
          doc: "Formats boolean `b` as `\"true\"` or `\"false\"`.",
        },
        {
          name: "FormatInt",
          kind: 3,
          detail: "strconv.FormatInt(i: int, base: int) -> string",
          doc: "Formats signed integer `i` in radix `base` (`2..36`).",
        },
        {
          name: "FormatUint",
          kind: 3,
          detail: "strconv.FormatUint(i: int, base: int) -> string",
          doc: "Formats non-negative integer `i` in radix `base` (`2..36`).",
        },
        {
          name: "FormatFloat",
          kind: 3,
          detail: "strconv.FormatFloat(f: number, fmt: int, prec: int, bitSize: int) -> string",
          doc: "Formats numeric value `f` using verb `fmt` (`f`/`e`/`E`/`g`/`G`) and precision `prec`.",
        },
        {
          name: "Quote",
          kind: 3,
          detail: "strconv.Quote(s: string) -> string",
          doc: "Encodes `s` as a double-quoted escaped string literal.",
        },
        {
          name: "QuoteToASCII",
          kind: 3,
          detail: "strconv.QuoteToASCII(s: string) -> string",
          doc: "Encodes `s` as a double-quoted literal escaping non-ASCII and non-printable characters.",
        },
        {
          name: "QuoteToGraphic",
          kind: 3,
          detail: "strconv.QuoteToGraphic(s: string) -> string",
          doc: "Encodes `s` as a double-quoted literal escaping non-graphic Unicode characters.",
        },
        {
          name: "QuoteRune",
          kind: 3,
          detail: "strconv.QuoteRune(r: int) -> string",
          doc: "Encodes Unicode scalar `r` as a single-quoted character literal.",
        },
        {
          name: "QuoteRuneToASCII",
          kind: 3,
          detail: "strconv.QuoteRuneToASCII(r: int) -> string",
          doc: "Encodes Unicode scalar `r` as an ASCII-only single-quoted character literal.",
        },
        {
          name: "QuoteRuneToGraphic",
          kind: 3,
          detail: "strconv.QuoteRuneToGraphic(r: int) -> string",
          doc: "Encodes Unicode scalar `r` as a single-quoted literal escaping non-graphic scalars.",
        },
        {
          name: "Unquote",
          kind: 3,
          detail: "strconv.Unquote(s: string) -> string",
          doc: "Decodes a double-quoted, backtick-quoted, or single-quoted string/rune literal.",
        },
        {
          name: "IsPrint",
          kind: 3,
          detail: "strconv.IsPrint(r: int) -> bool",
          doc: "Checks whether Unicode scalar `r` is printable.",
        },
        {
          name: "IsGraphic",
          kind: 3,
          detail: "strconv.IsGraphic(r: int) -> bool",
          doc: "Checks whether Unicode scalar `r` is graphic.",
        },
      ]
    "path" =>
      [
        {
          name: "Unix",
          kind: 21,
          detail: "path.Unix: \"unix\"",
          doc: "OS selector for slash-delimited Unix paths.",
        },
        {
          name: "Windows",
          kind: 21,
          detail: "path.Windows: \"windows\"",
          doc: "OS selector for Windows volume and backslash path rules.",
        },
        {
          name: "Plan9",
          kind: 21,
          detail: "path.Plan9: \"plan9\"",
          doc: "OS selector for Plan 9 path conventions.",
        },
        {
          name: "Clean",
          kind: 3,
          detail: "path.Clean(p: string, os?: OS) -> string",
          doc: "Simplifies `p` lexically by collapsing separators and `.`/`..` segments.",
        },
        {
          name: "Base",
          kind: 3,
          detail: "path.Base(p: string, os?: OS) -> string",
          doc: "Extracts the final path segment of `p`.",
        },
        {
          name: "Dir",
          kind: 3,
          detail: "path.Dir(p: string, os?: OS) -> string",
          doc: "Extracts the cleaned parent directory portion of `p`.",
        },
        {
          name: "Ext",
          kind: 3,
          detail: "path.Ext(p: string, os?: OS) -> string",
          doc: "Extracts the trailing dot-extension from the final segment of `p`.",
        },
        {
          name: "IsAbs",
          kind: 3,
          detail: "path.IsAbs(p: string, os?: OS) -> bool",
          doc: "Checks whether `p` is rooted according to the selected OS rules.",
        },
        {
          name: "Split",
          kind: 3,
          detail: "path.Split(p: string, os?: OS) -> [string, string]",
          doc: "Separates `p` right after its final path separator into `[dir, file]`.",
        },
        {
          name: "SplitList",
          kind: 3,
          detail: "path.SplitList(p: string, os?: OS) -> [...string]",
          doc: "Breaks an OS-delimited search path (`:` on Unix, `;` on Windows, NUL on Plan 9) into entries.",
        },
        {
          name: "Join",
          kind: 3,
          detail: "path.Join(elems: [...string], os?: OS) -> string",
          doc: "Concatenates non-empty path segments with the OS separator and cleans the result.",
        },
        {
          name: "FromSlash",
          kind: 3,
          detail: "path.FromSlash(p: string, os?: OS) -> string",
          doc: "Converts `/` separators in `p` to the OS native separator.",
        },
        {
          name: "ToSlash",
          kind: 3,
          detail: "path.ToSlash(p: string, os?: OS) -> string",
          doc: "Converts OS native path separators in `p` to `/`.",
        },
        {
          name: "VolumeName",
          kind: 3,
          detail: "path.VolumeName(p: string, os?: OS) -> string",
          doc: "Extracts the leading drive or UNC volume prefix of `p` (Windows).",
        },
        {
          name: "Resolve",
          kind: 3,
          detail: "path.Resolve(dir: string, sub: string, os?: OS) -> string",
          doc: "Resolves relative or absolute path `sub` against base directory `dir`.",
        },
        {
          name: "Rel",
          kind: 3,
          detail: "path.Rel(base: string, target: string, os?: OS) -> string",
          doc: "Computes a cleaned relative path leading from `base` to `target`.",
        },
        {
          name: "Match",
          kind: 3,
          detail: "path.Match(pattern: string, name: string, os?: OS) -> bool",
          doc: "Checks whether path `name` matches wildcard glob `pattern`.",
        },
      ]
    "encoding/csv" =>
      [
        {
          name: "Decode",
          kind: 3,
          detail: "encoding/csv.Decode(r: string | bytes) -> [...[...string]]",
          doc: "Decodes RFC 4180 CSV text into rows of strings.",
        },
        {
          name: "Encode",
          kind: 3,
          detail: "encoding/csv.Encode(rows: [...[...string]]) -> string",
          doc: "Encodes rows of strings into RFC 4180 CSV format.",
        },
      ]
    "crypto/md5" =>
      [
        {
          name: "Size",
          kind: 21,
          detail: "crypto/md5.Size: int (16)",
          doc: "MD5 digest length in bytes (16).",
        },
        {
          name: "BlockSize",
          kind: 21,
          detail: "crypto/md5.BlockSize: int (64)",
          doc: "MD5 compression block width in bytes (64).",
        },
        {
          name: "Sum",
          kind: 3,
          detail: "crypto/md5.Sum(data: bytes | string) -> bytes",
          doc: "Computes the 16-byte MD5 digest of `data`.",
        },
      ]
    "crypto/sha1" =>
      [
        {
          name: "Size",
          kind: 21,
          detail: "crypto/sha1.Size: int (20)",
          doc: "SHA-1 digest length in bytes (20).",
        },
        {
          name: "BlockSize",
          kind: 21,
          detail: "crypto/sha1.BlockSize: int (64)",
          doc: "SHA-1 compression block width in bytes (64).",
        },
        {
          name: "Sum",
          kind: 3,
          detail: "crypto/sha1.Sum(data: bytes | string) -> bytes",
          doc: "Computes the 20-byte SHA-1 digest of `data`.",
        },
      ]
    "crypto/sha256" =>
      [
        {
          name: "Size",
          kind: 21,
          detail: "crypto/sha256.Size: int (32)",
          doc: "SHA-256 digest length in bytes (32).",
        },
        {
          name: "Size224",
          kind: 21,
          detail: "crypto/sha256.Size224: int (28)",
          doc: "SHA-224 digest length in bytes (28).",
        },
        {
          name: "BlockSize",
          kind: 21,
          detail: "crypto/sha256.BlockSize: int (64)",
          doc: "SHA-256/SHA-224 compression block width in bytes (64).",
        },
        {
          name: "Sum256",
          kind: 3,
          detail: "crypto/sha256.Sum256(data: bytes | string) -> bytes",
          doc: "Computes the 32-byte SHA-256 digest of `data`.",
        },
        {
          name: "Sum224",
          kind: 3,
          detail: "crypto/sha256.Sum224(data: bytes | string) -> bytes",
          doc: "Computes the 28-byte SHA-224 digest of `data`.",
        },
      ]
    "crypto/sha512" =>
      [
        {
          name: "Size",
          kind: 21,
          detail: "crypto/sha512.Size: int (64)",
          doc: "SHA-512 digest length in bytes (64).",
        },
        {
          name: "Size224",
          kind: 21,
          detail: "crypto/sha512.Size224: int (28)",
          doc: "SHA-512/224 digest length in bytes (28).",
        },
        {
          name: "Size256",
          kind: 21,
          detail: "crypto/sha512.Size256: int (32)",
          doc: "SHA-512/256 digest length in bytes (32).",
        },
        {
          name: "Size384",
          kind: 21,
          detail: "crypto/sha512.Size384: int (48)",
          doc: "SHA-384 digest length in bytes (48).",
        },
        {
          name: "BlockSize",
          kind: 21,
          detail: "crypto/sha512.BlockSize: int (128)",
          doc: "SHA-512 family compression block width in bytes (128).",
        },
        {
          name: "Sum512",
          kind: 3,
          detail: "crypto/sha512.Sum512(data: bytes | string) -> bytes",
          doc: "Computes the 64-byte SHA-512 digest of `data`.",
        },
        {
          name: "Sum384",
          kind: 3,
          detail: "crypto/sha512.Sum384(data: bytes | string) -> bytes",
          doc: "Computes the 48-byte SHA-384 digest of `data`.",
        },
        {
          name: "Sum512_224",
          kind: 3,
          detail: "crypto/sha512.Sum512_224(data: bytes | string) -> bytes",
          doc: "Computes the 28-byte SHA-512/224 digest of `data`.",
        },
        {
          name: "Sum512_256",
          kind: 3,
          detail: "crypto/sha512.Sum512_256(data: bytes | string) -> bytes",
          doc: "Computes the 32-byte SHA-512/256 digest of `data`.",
        },
      ]
    "crypto/hmac" =>
      [
        {
          name: "MD5",
          kind: 21,
          detail: "crypto/hmac.MD5: \"MD5\"",
          doc: "Hash identifier constant for HMAC-MD5.",
        },
        {
          name: "SHA1",
          kind: 21,
          detail: "crypto/hmac.SHA1: \"SHA1\"",
          doc: "Hash identifier constant for HMAC-SHA1.",
        },
        {
          name: "SHA224",
          kind: 21,
          detail: "crypto/hmac.SHA224: \"SHA224\"",
          doc: "Hash identifier constant for HMAC-SHA224.",
        },
        {
          name: "SHA256",
          kind: 21,
          detail: "crypto/hmac.SHA256: \"SHA256\"",
          doc: "Hash identifier constant for HMAC-SHA256.",
        },
        {
          name: "SHA384",
          kind: 21,
          detail: "crypto/hmac.SHA384: \"SHA384\"",
          doc: "Hash identifier constant for HMAC-SHA384.",
        },
        {
          name: "SHA512",
          kind: 21,
          detail: "crypto/hmac.SHA512: \"SHA512\"",
          doc: "Hash identifier constant for HMAC-SHA512.",
        },
        {
          name: "SHA512_224",
          kind: 21,
          detail: "crypto/hmac.SHA512_224: \"SHA512_224\"",
          doc: "Hash identifier constant for HMAC-SHA512/224.",
        },
        {
          name: "SHA512_256",
          kind: 21,
          detail: "crypto/hmac.SHA512_256: \"SHA512_256\"",
          doc: "Hash identifier constant for HMAC-SHA512/256.",
        },
        {
          name: "Sign",
          kind: 3,
          detail: "crypto/hmac.Sign(hashName: string, key: bytes | string, data: bytes | string) -> bytes",
          doc: "Authenticates `data` with `key` and the selected hash algorithm, yielding HMAC bytes.",
        },
      ]
    "uuid" =>
      [
        {
          name: "Valid",
          kind: 3,
          detail: "uuid.Valid -> string validator",
          doc: "Validates that a string is a properly formatted UUID.",
        },
        {
          name: "Parse",
          kind: 3,
          detail: "uuid.Parse(s: string) -> string",
          doc: "Parses a UUID string into its canonical lowercase 8-4-4-4-12 form.",
        },
        {
          name: "ToString",
          kind: 3,
          detail: "uuid.ToString(u: string) -> string",
          doc: "Formats `u` in the lowercase UUID form with 8-4-4-4-12 hexadecimal digits.",
        },
        {
          name: "URN",
          kind: 3,
          detail: "uuid.URN(s: string) -> string",
          doc: "Returns the RFC 2141 URN form (`urn:uuid:...`) of UUID `s`.",
        },
        {
          name: "Variant",
          kind: 3,
          detail: "uuid.Variant(s: string) -> int",
          doc: "Returns the variant number of UUID `s` (1=RFC4122, 2=Reserved/NCS, 3=Microsoft, 4=Future).",
        },
        {
          name: "Version",
          kind: 3,
          detail: "uuid.Version(s: string) -> int",
          doc: "Returns the version number of UUID `s`.",
        },
        {
          name: "ToInt",
          kind: 3,
          detail: "uuid.ToInt(s: string) -> int",
          doc: "Returns the integer representation of UUID `s`.",
        },
        {
          name: "FromInt",
          kind: 3,
          detail: "uuid.FromInt(n: int) -> string",
          doc: "Formats an integer in `0..2^128-1` as a canonical lowercase UUID string.",
        },
        {
          name: "SHA1",
          kind: 3,
          detail: "uuid.SHA1(space: string, data: bytes | string) -> string",
          doc: "Generates a version 5 UUID from namespace UUID `space` and `data` using SHA-1.",
        },
        {
          name: "MD5",
          kind: 3,
          detail: "uuid.MD5(space: string, data: bytes | string) -> string",
          doc: "Generates a version 3 UUID from namespace UUID `space` and `data` using MD5.",
        },
        {
          name: "ns",
          kind: 22,
          detail: "uuid.ns: {DNS, URL, OID, X500, Nil}",
          doc: "Standard RFC 4122 namespace UUID constants (`DNS`, `URL`, `OID`, `X500`, `Nil`).",
        },
        {
          name: "variants",
          kind: 22,
          detail: "uuid.variants: {Future, Invalid, Microsoft, RFC4122, Reserved}",
          doc: "UUID variant constants (`Future`, `Invalid`, `Microsoft`, `RFC4122`, `Reserved`).",
        },
      ]
    "html" =>
      [
        {
          name: "Escape",
          kind: 3,
          detail: "html.Escape(s: string) -> string",
          doc: "Escapes special HTML characters (`<`, `>`, `&`, `'`, `\"`) in `s`.",
        },
        {
          name: "Unescape",
          kind: 3,
          detail: "html.Unescape(s: string) -> string",
          doc: "Unescapes HTML5 named and numeric character entities in `s`.",
        },
      ]
    "math/bits" =>
      [
        {
          name: "And",
          kind: 3,
          detail: "math/bits.And(a: int, b: int) -> int",
          doc: "Computes bitwise AND of integers `a` and `b`.",
        },
        {
          name: "Or",
          kind: 3,
          detail: "math/bits.Or(a: int, b: int) -> int",
          doc: "Computes bitwise OR of integers `a` and `b`.",
        },
        {
          name: "Xor",
          kind: 3,
          detail: "math/bits.Xor(a: int, b: int) -> int",
          doc: "Computes bitwise XOR of integers `a` and `b`.",
        },
        {
          name: "Clear",
          kind: 3,
          detail: "math/bits.Clear(a: int, b: int) -> int",
          doc: "Computes bitwise AND-NOT (`a &^ b`), zeroing bits set in `b`.",
        },
        {
          name: "Lsh",
          kind: 3,
          detail: "math/bits.Lsh(x: int, n: int) -> int",
          doc: "Shifts integer `x` left by `n` bit positions (`n >= 0`).",
        },
        {
          name: "Rsh",
          kind: 3,
          detail: "math/bits.Rsh(x: int, n: int) -> int",
          doc: "Shifts integer `x` right by `n` bit positions (`n >= 0`).",
        },
        {
          name: "At",
          kind: 3,
          detail: "math/bits.At(x: int, i: int) -> int",
          doc: "Reads bit position `i` (`0` or `1`) of `x` (`i >= 0`).",
        },
        {
          name: "Len",
          kind: 3,
          detail: "math/bits.Len(x: int) -> int",
          doc: "Measures the binary digit count of `abs(x)`, with zero requiring no bits.",
        },
        {
          name: "OnesCount",
          kind: 3,
          detail: "math/bits.OnesCount(x: int) -> int",
          doc: "Counts the set bits in the magnitude of `x`, ignoring its sign.",
        },
        {
          name: "Set",
          kind: 3,
          detail: "math/bits.Set(x: int, i: int, bit: int) -> int",
          doc: "Produces `x` with bit position `i` (`i >= 0`) updated to `bit` (`0` or `1`).",
        },
      ]
    _ => []
  }
}

///|
fn stdlib_nested_entries_for_path(
  pkg : String,
  parent_name : String,
) -> Array[StdlibEntry] {
  match (pkg, parent_name) {
    ("uuid", "ns") =>
      [
        {
          name: "DNS",
          kind: 21,
          detail: "uuid.ns.DNS: \"6ba7b810-9dad-11d1-80b4-00c04fd430c8\"",
          doc: "RFC 4122 DNS namespace UUID.",
        },
        {
          name: "URL",
          kind: 21,
          detail: "uuid.ns.URL: \"6ba7b811-9dad-11d1-80b4-00c04fd430c8\"",
          doc: "RFC 4122 URL namespace UUID.",
        },
        {
          name: "OID",
          kind: 21,
          detail: "uuid.ns.OID: \"6ba7b812-9dad-11d1-80b4-00c04fd430c8\"",
          doc: "RFC 4122 ISO OID namespace UUID.",
        },
        {
          name: "X500",
          kind: 21,
          detail: "uuid.ns.X500: \"6ba7b814-9dad-11d1-80b4-00c04fd430c8\"",
          doc: "RFC 4122 X.500 DN namespace UUID.",
        },
        {
          name: "Nil",
          kind: 21,
          detail: "uuid.ns.Nil: \"00000000-0000-0000-0000-000000000000\"",
          doc: "Nil (all-zeros) UUID.",
        },
      ]
    ("uuid", "variants") =>
      [
        {
          name: "Future",
          kind: 21,
          detail: "uuid.variants.Future: int (4)",
          doc: "UUID variant constant for future definition (4).",
        },
        {
          name: "Invalid",
          kind: 21,
          detail: "uuid.variants.Invalid: int (0)",
          doc: "UUID variant constant for invalid UUID (0).",
        },
        {
          name: "Microsoft",
          kind: 21,
          detail: "uuid.variants.Microsoft: int (3)",
          doc: "UUID variant constant for Microsoft backward compatibility (3).",
        },
        {
          name: "RFC4122",
          kind: 21,
          detail: "uuid.variants.RFC4122: int (1)",
          doc: "UUID variant constant for RFC 4122 (1).",
        },
        {
          name: "Reserved",
          kind: 21,
          detail: "uuid.variants.Reserved: int (2)",
          doc: "UUID variant constant for NCS backward compatibility (2).",
        },
      ]
    _ => []
  }
}

///|
fn find_stdlib_entry(pkg : String, name : String) -> StdlibEntry? {
  for entry in stdlib_entries_for_package(pkg) {
    if entry.name == name {
      return Some(entry)
    }
  }
  None
}

///|
fn find_stdlib_nested_entry(
  pkg : String,
  parent_name : String,
  sub : String,
) -> StdlibEntry? {
  for entry in stdlib_nested_entries_for_path(pkg, parent_name) {
    if entry.name == sub {
      return Some(entry)
    }
  }
  None
}

///|
/// Normalizes a filesystem path using the same slash/dot rules as `modsys`.
pub fn mod_normalize_path(path : String) -> String {
  let slash = normalize_slashes(path)
  if slash.is_empty() {
    return "."
  }
  let chars = slash.to_array()
  let (prefix, rest_start) = if chars.length() >= 2 &&
    is_ascii_alpha(chars[0]) &&
    chars[1] == ':' &&
    (chars.length() == 2 || chars[2] == '/') {
    let p = StringBuilder()
    p.write_char(chars[0])
    p.write_string(":/")
    let start : Int32 = if chars.length() >= 3 { 3 } else { 2 }
    (p.to_string(), start)
  } else if chars[0] == '/' {
    ("/", 1)
  } else {
    ("", 0)
  }
  let rest_buf = StringBuilder()
  for i in rest_start..<chars.length() {
    rest_buf.write_char(chars[i])
  }
  let raw_segs = split_by_char(rest_buf.to_string(), '/')
  let stack : Array[String] = []
  for seg in raw_segs {
    if seg.is_empty() || seg == "." {
      continue
    }
    if seg == ".." {
      if !stack.is_empty() && stack[stack.length() - 1] != ".." {
        let _ = stack.pop()
      } else if prefix.is_empty() {
        stack.push("..")
      }
    } else {
      stack.push(seg)
    }
  }
  if prefix.is_empty() {
    if stack.is_empty() {
      "."
    } else {
      stack.join("/")
    }
  } else if stack.is_empty() {
    prefix
  } else {
    let joined = stack.join("/")
    "\{prefix}\{joined}"
  }
}

///|
fn split_by_char(s : String, sep : Char) -> Array[String] {
  let out : Array[String] = []
  let buf = StringBuilder()
  for ch in s {
    if ch == sep {
      out.push(buf.to_string())
      buf.reset()
    } else {
      buf.write_char(ch)
    }
  }
  out.push(buf.to_string())
  out
}

///|
fn mod_parent_dir(norm_path : String) -> String? {
  if norm_path == "." || norm_path == "/" {
    return None
  }
  let chars = norm_path.to_array()
  if chars.length() == 3 &&
    is_ascii_alpha(chars[0]) &&
    chars[1] == ':' &&
    chars[2] == '/' {
    return None
  }
  let mut last_slash : Int32 = -1
  for i, ch in chars {
    if ch == '/' {
      last_slash = i
    }
  }
  if last_slash < 0 {
    return Some(".")
  }
  if last_slash == 0 {
    return Some("/")
  }
  if last_slash == 2 && is_ascii_alpha(chars[0]) && chars[1] == ':' {
    let buf = StringBuilder()
    buf.write_char(chars[0])
    buf.write_string(":/")
    return Some(buf.to_string())
  }
  Some(slice_chars(chars, 0, last_slash))
}

///|
fn mod_direct_parent_and_name(norm_path : String) -> (String, String)? {
  match mod_parent_dir(norm_path) {
    None => None
    Some(p) => {
      let chars = norm_path.to_array()
      let mut last_sep : Int32 = -1
      for i, ch in chars {
        if ch == '/' {
          last_sep = i
        }
      }
      Some((p, slice_chars(chars, last_sep + 1, chars.length())))
    }
  }
}

///|
fn contains_nul_char(s : String) -> Bool {
  for ch in s {
    if ch == '\u{0000}' {
      return true
    }
  }
  false
}

///|
fn utf8_len_bounded_i64(s : String, limit : Int64) -> Int64 {
  let mut total : Int64 = 0L
  for ch in s {
    let n = utf8_len_of_codepoint(ch.to_int()).to_int64()
    total += n
    if limit >= 0L && total > limit {
      return total
    }
  }
  total
}

///|
/// Builds an overlay `@modsys.ModuleFs` combining unsaved `docs` over optional
/// `backing_fs`, while preserving symlink and path-escape checks from `backing_fs`.
pub fn build_overlay_fs(
  docs : Array[OpenDoc],
  backing_fs : @modsys.ModuleFs?,
) -> @modsys.ModuleFs {
  let overlay_files : Map[String, String] = Map([])
  let overlay_dirs : Map[String, Bool] = Map([(".", true)])
  for doc in docs {
    overlay_files.set(doc.norm_path, doc.text)
    let mut cur = mod_parent_dir(doc.norm_path)
    while cur is Some(dir) {
      overlay_dirs.set(dir, true)
      cur = mod_parent_dir(dir)
    }
  }
  let path_kind = fn(
    raw_path : String,
  ) -> Result[@modsys.FsPathKind, @modsys.FsError] {
    if contains_nul_char(raw_path) {
      return Err(@modsys.FsError::PathEscape("path contains NUL byte"))
    }
    let norm = mod_normalize_path(raw_path)
    match backing_fs {
      Some(bfs) =>
        match (bfs.path_kind)(raw_path) {
          Err(e) => return Err(e)
          Ok(SymlinkOrSpecial) => return Ok(SymlinkOrSpecial)
          Ok(disk_kind) =>
            if overlay_files.contains(norm) {
              return Ok(File)
            } else if overlay_dirs.contains(norm) {
              return Ok(Dir)
            } else {
              return Ok(disk_kind)
            }
        }
      None =>
        if overlay_files.contains(norm) {
          Ok(File)
        } else if overlay_dirs.contains(norm) {
          Ok(Dir)
        } else {
          Ok(Missing)
        }
    }
  }
  let read_file = fn(
    raw_path : String,
    max_bytes : Int32,
  ) -> Result[String, @modsys.FsError] {
    if contains_nul_char(raw_path) {
      return Err(@modsys.FsError::PathEscape("path contains NUL byte"))
    }
    let norm = mod_normalize_path(raw_path)
    match backing_fs {
      Some(bfs) =>
        match (bfs.path_kind)(raw_path) {
          Err(e) => return Err(e)
          Ok(SymlinkOrSpecial) =>
            return Err(
              @modsys.FsError::SymlinkRejected("symlink rejected: \{raw_path}"),
            )
          Ok(_) => ()
        }
      None => ()
    }
    match overlay_files.get(norm) {
      Some(content) => {
        let max_i64 = max_bytes.to_int64()
        let byte_len = utf8_len_bounded_i64(content, max_i64)
        if max_i64 < 0L || byte_len > max_i64 {
          let actual : Int32 = if byte_len > 2147483647L {
            2147483647
          } else {
            byte_len.to_int()
          }
          Err(@modsys.FsError::TooLarge(actual, max_bytes))
        } else {
          Ok(content)
        }
      }
      None =>
        if overlay_dirs.contains(norm) {
          Err(@modsys.FsError::IoFailure("path is a directory: \{raw_path}"))
        } else {
          match backing_fs {
            Some(bfs) => (bfs.read_file)(raw_path, max_bytes)
            None =>
              Err(@modsys.FsError::NotFound("file not found: \{raw_path}"))
          }
        }
    }
  }
  let list_dir = fn(
    raw_path : String,
    max_entries : Int32,
  ) -> Result[Array[String], @modsys.FsError] {
    if contains_nul_char(raw_path) {
      return Err(@modsys.FsError::PathEscape("path contains NUL byte"))
    }
    let norm = mod_normalize_path(raw_path)
    let seen : Map[String, Bool] = Map([])
    let mut found_dir = overlay_dirs.contains(norm)
    match backing_fs {
      Some(bfs) =>
        match (bfs.list_dir)(raw_path, max_entries) {
          Ok(entries) => {
            found_dir = true
            for e in entries {
              seen.set(e, true)
            }
          }
          Err(NotFound(_)) => ()
          Err(e) => return Err(e)
        }
      None => ()
    }
    if !found_dir {
      if overlay_files.contains(norm) {
        return Err(
          @modsys.FsError::IoFailure("path is not a directory: \{raw_path}"),
        )
      }
      return Err(@modsys.FsError::NotFound("directory not found: \{raw_path}"))
    }
    for k, _ in overlay_files {
      match mod_direct_parent_and_name(k) {
        Some((p, name)) if p == norm => seen.set(name, true)
        _ => ()
      }
    }
    for k, _ in overlay_dirs {
      match mod_direct_parent_and_name(k) {
        Some((p, name)) if p == norm => seen.set(name, true)
        _ => ()
      }
    }
    let out : Array[String] = []
    for name, _ in seen {
      out.push(name)
    }
    out.sort()
    if max_entries < 0 || out.length() > max_entries {
      return Err(@modsys.FsError::TooLarge(out.length(), max_entries))
    }
    Ok(out)
  }
  { read_file, list_dir, path_kind, }
}

///|
fn strip_comment_prefix(raw : String) -> String {
  let chars = raw.to_array()
  let mut start : Int32 = 0
  if chars.length() >= 2 && chars[0] == '/' && chars[1] == '/' {
    start = 2
    if start < chars.length() && chars[start] == ' ' {
      start += 1
    }
  }
  slice_chars(chars, start, chars.length())
}

///|
fn build_code_line_set(tokens : Array[@syntax.Token]) -> Map[Int32, Bool] {
  let lines : Map[Int32, Bool] = Map([])
  for tok in tokens {
    if tok.kind == Eof {
      continue
    }
    for line in tok.span.start.line..<=tok.span.end.line {
      lines.set(line, true)
    }
  }
  lines
}

///|
/// Per-unit standalone `//` comment index with memoized lookup per
/// `decl_start_line` so multiple declarations on the same physical line
/// (e.g. `a: 1, b: 2, ...` below a large comment block) never re-scan or
/// re-join the block.
priv struct DocCommentIndex {
  by_line : Map[Int32, String]
  cache : Map[Int32, String]
  mut compute_count : Int32
}

///|
fn DocCommentIndex::new(
  comments : Array[@syntax.Comment],
  code_lines : Map[Int32, Bool],
) -> DocCommentIndex {
  let by_line : Map[Int32, String] = Map([])
  for c in comments {
    let ln = c.span.start.line
    if !code_lines.contains(ln) {
      by_line.set(ln, strip_comment_prefix(c.text))
    }
  }
  { by_line, cache: Map([]), compute_count: 0, }
}

///|
fn DocCommentIndex::leading_for_line(
  self : DocCommentIndex,
  decl_start_line : Int32,
) -> String {
  if decl_start_line <= 1 || self.by_line.is_empty() {
    return ""
  }
  match self.cache.get(decl_start_line) {
    Some(cached) => return cached
    None => ()
  }
  if self.compute_count < 2147483647 {
    self.compute_count += 1
  }
  let collected : Array[String] = []
  let mut cur = decl_start_line - 1
  while cur >= 1 {
    match self.by_line.get(cur) {
      Some(line_text) => {
        collected.push(line_text)
        cur -= 1
      }
      None => break
    }
  }
  let result = if collected.is_empty() {
    ""
  } else {
    let ordered : Array[String] = []
    let mut i = collected.length() - 1
    while i >= 0 {
      ordered.push(collected[i])
      i -= 1
    }
    ordered.join("\n")
  }
  self.cache.set(decl_start_line, result)
  result
}

///|
/// Parsed file metadata including URI, tokens, comments, AST, and imports.
pub struct ParsedDocUnit {
  uri : String
  norm_path : String
  source : String
  line_index : LineIndex
  ast : @syntax.File
  comments : Array[@syntax.Comment]
  code_lines : Map[Int32, Bool]
  imports : Array[ImportBinding]
}

///|
/// Import declaration resolved for a single file.
pub struct ImportBinding {
  alias_name : String
  raw_path : String
  base_path : String
  pkg_name : String
  is_stdlib : Bool
  span : @syntax.Span
}

///|
fn last_segment_of(path : String) -> String {
  let chars = path.to_array()
  let mut last_sep : Int32 = -1
  for i, ch in chars {
    if ch == '/' {
      last_sep = i
    }
  }
  slice_chars(chars, last_sep + 1, chars.length())
}

///|
fn parse_import_binding(spec : @syntax.ImportSpec) -> ImportBinding {
  let raw = spec.path
  let chars = raw.to_array()
  let mut colon_idx : Int32 = -1
  for i, ch in chars {
    if ch == ':' {
      colon_idx = i
    }
  }
  let (base_path, pkg_name) = if colon_idx >= 0 {
    (
      slice_chars(chars, 0, colon_idx),
      slice_chars(chars, colon_idx + 1, chars.length()),
    )
  } else {
    (raw, last_segment_of(raw))
  }
  let alias_name = match spec.alias_name {
    Some(a) => a
    None => pkg_name
  }
  let is_stdlib = @modsys.is_stdlib_import(base_path)
  {
    alias_name,
    raw_path: raw,
    base_path,
    pkg_name,
    is_stdlib,
    span: spec.span,
  }
}

///|
fn build_parsed_doc_unit_from_lexed(
  uri : String,
  norm_path : String,
  source : String,
  tokens : Array[@syntax.Token],
  comments : Array[@syntax.Comment],
) -> Result[ParsedDocUnit, @syntax.SyntaxError] {
  let ast = match @syntax.parse_file(source) {
    Ok(f) => f
    Err(se) => return Err(se)
  }
  let imports : Array[ImportBinding] = []
  for imp in ast.imports {
    for spec in imp.specs {
      imports.push(parse_import_binding(spec))
    }
  }
  Ok({
    uri,
    norm_path,
    source,
    line_index: LineIndex::new(source),
    ast,
    comments,
    code_lines: build_code_line_set(tokens),
    imports,
  })
}

///|
fn build_parsed_doc_unit(
  uri : String,
  norm_path : String,
  source : String,
) -> Result[ParsedDocUnit, @syntax.SyntaxError] {
  let (tokens, comments) = match @syntax.tokenize_with_comments(source) {
    Ok(pair) => pair
    Err(le) => return Err(@syntax.SyntaxError::Lex(le))
  }
  build_parsed_doc_unit_from_lexed(uri, norm_path, source, tokens, comments)
}

///|
fn find_import_by_alias(unit : ParsedDocUnit, name : String) -> ImportBinding? {
  for imp in unit.imports {
    if imp.alias_name == name {
      return Some(imp)
    }
  }
  None
}

///|
/// Resolved package context for evaluating and querying a target document.
pub struct AnalyzedPackage {
  target_unit : ParsedDocUnit?
  fallback_imports : Array[ImportBinding]
  pkg_units : Array[ParsedDocUnit]
  deps : Array[@eval.PackageUnit]
  dep_units : Array[(String, String, Array[ParsedDocUnit])] // (import_path, pkg_name, files)
  eval_value : @eval.Value
  diagnostics_by_uri : Array[(String, Array[LspDiagnostic])]
}

///|
fn span_contains_offset_inclusive(span : @syntax.Span, offset : Int32) -> Bool {
  offset >= span.start.offset && offset <= span.end.offset
}

///|
fn expr_contains_span(expr : @syntax.Expr, target : @syntax.Span) -> Bool {
  if expr.span() == target {
    return true
  }
  match expr {
    Null(_)
    | Bool(_, _)
    | Int(_, _)
    | Float(_, _)
    | String(_, _)
    | Bytes(_, _)
    | Bottom(_)
    | Ident(_, _, _) => false
    StringInterp(parts, _) => {
      for part in parts {
        match part {
          Expr(e) => if expr_contains_span(e, target) { return true }
          Text(_) => ()
        }
      }
      false
    }
    BytesInterp(parts, _) => {
      for part in parts {
        match part {
          Expr(e) => if expr_contains_span(e, target) { return true }
          BytesChunk(_) => ()
        }
      }
      false
    }
    Unary(_, inner, _) | Paren(inner, _) | Alias(_, inner, _) =>
      expr_contains_span(inner, target)
    Binary(_, l, r, _) =>
      expr_contains_span(l, target) || expr_contains_span(r, target)
    Struct(decls, _) => {
      for d in decls {
        if decl_contains_span(d, target) {
          return true
        }
      }
      false
    }
    List(elems, tail, _, _) => {
      for elem in elems {
        match elem {
          Expr(e) => if expr_contains_span(e, target) { return true }
          Comprehension(clauses, body, _) => {
            for c in clauses {
              if clause_contains_span(c, target) {
                return true
              }
            }
            if expr_contains_span(body, target) {
              return true
            }
          }
        }
      }
      match tail {
        Some(t) => expr_contains_span(t, target)
        None => false
      }
    }
    Selector(base, _, _) => expr_contains_span(base, target)
    Index(base, idx, _) =>
      expr_contains_span(base, target) || expr_contains_span(idx, target)
    Slice(base, lo, hi, _) => {
      if expr_contains_span(base, target) {
        return true
      }
      match lo {
        Some(e) => if expr_contains_span(e, target) { return true }
        None => ()
      }
      match hi {
        Some(e) => expr_contains_span(e, target)
        None => false
      }
    }
    Call(callee, args, _) => {
      if expr_contains_span(callee, target) {
        return true
      }
      for a in args {
        if expr_contains_span(a, target) {
          return true
        }
      }
      false
    }
  }
}

///|
fn clause_contains_span(clause : @syntax.Clause, target : @syntax.Span) -> Bool {
  if clause.span() == target {
    return true
  }
  match clause {
    For(_, _, src, _) => expr_contains_span(src, target)
    If(cond, _) => expr_contains_span(cond, target)
    Let(_, rhs, _) => expr_contains_span(rhs, target)
  }
}

///|
fn label_contains_span(label : @syntax.Label, target : @syntax.Span) -> Bool {
  if label.span() == target {
    return true
  }
  match label {
    Ident(_, _, _) | StringLit(_, _) => false
    DynamicExpr(e, _) | Pattern(_, e, _) => expr_contains_span(e, target)
    DynamicInterp(parts, _) => {
      for p in parts {
        match p {
          Expr(e) => if expr_contains_span(e, target) { return true }
          Text(_) => ()
        }
      }
      false
    }
  }
}

///|
fn decl_contains_span(decl : @syntax.Decl, target : @syntax.Span) -> Bool {
  if decl.span() == target {
    return true
  }
  match decl {
    Field(labels, expr, _, _) => {
      for lbl in labels {
        if lbl.span == target || label_contains_span(lbl.label, target) {
          return true
        }
      }
      expr_contains_span(expr, target)
    }
    Let(_, expr, _) | Embed(expr, _, _) => expr_contains_span(expr, target)
    Ellipsis(_) | Attribute(_) => false
    Comprehension(clauses, body, _) => {
      for c in clauses {
        if clause_contains_span(c, target) {
          return true
        }
      }
      for d in body {
        if decl_contains_span(d, target) {
          return true
        }
      }
      false
    }
  }
}

///|
fn file_contains_span(file : @syntax.File, target : @syntax.Span) -> Bool {
  if file.span == target {
    return true
  }
  for imp in file.imports {
    if imp.span == target {
      return true
    }
    for spec in imp.specs {
      if spec.span == target {
        return true
      }
    }
  }
  for d in file.decls {
    if decl_contains_span(d, target) {
      return true
    }
  }
  false
}

///|
fn push_diag(
  map : Map[String, Array[LspDiagnostic]],
  uri : String,
  diag : LspDiagnostic,
) -> Unit {
  match map.get(uri) {
    Some(list) => if !list.contains(diag) { list.push(diag) }
    None => map.set(uri, [diag])
  }
}

///|
fn resolve_uri_for_path(docs : Array[OpenDoc], raw_path : String) -> String {
  let norm = mod_normalize_path(raw_path)
  for doc in docs {
    if doc.norm_path == norm {
      return doc.uri
    }
  }
  path_to_uri(raw_path)
}

///|
fn line_index_for_uri(
  docs : Array[OpenDoc],
  pkg_units : Array[ParsedDocUnit],
  uri : String,
) -> LineIndex? {
  for doc in docs {
    if doc.uri == uri {
      return Some(doc.line_index)
    }
  }
  for unit in pkg_units {
    if unit.uri == uri {
      return Some(unit.line_index)
    }
  }
  None
}

///|
fn fallback_range_at_origin() -> LspRange {
  { start: { line: 0, character: 0, }, end: { line: 0, character: 0, }, }
}

///|
fn syntax_span_to_range_or_origin(
  idx : LineIndex?,
  span : @syntax.Span?,
) -> LspRange {
  match (idx, span) {
    (Some(li), Some(sp)) => li.span_to_range(sp)
    _ => fallback_range_at_origin()
  }
}

///|
fn find_error_path_span_in_expr(
  expr : @syntax.Expr,
  path : Array[String],
  idx : Int32,
) -> @syntax.Span? {
  match expr {
    Struct(decls, _) => find_error_path_span_in_decls(decls, path, idx)
    Paren(inner, _) => find_error_path_span_in_expr(inner, path, idx)
    Binary(_, l, r, _) =>
      match find_error_path_span_in_expr(l, path, idx) {
        Some(sp) => Some(sp)
        None => find_error_path_span_in_expr(r, path, idx)
      }
    _ => None
  }
}

///|
fn find_error_path_span_in_decls(
  decls : Array[@syntax.Decl],
  path : Array[String],
  idx : Int32,
) -> @syntax.Span? {
  if idx >= path.length() {
    return None
  }
  let mut fallback_span : @syntax.Span? = None
  for decl in decls {
    match decl {
      Field(labels, rhs, _, field_span) =>
        if labels.length() > 0 && idx + labels.length() <= path.length() {
          let mut all_match = true
          for k in 0..<labels.length() {
            match field_label_static_name(labels[k]) {
              Some((name, _)) =>
                if name != path[idx + k] {
                  all_match = false
                  break
                }
              None => {
                all_match = false
                break
              }
            }
          }
          if all_match {
            let next_idx = idx + labels.length()
            if next_idx == path.length() {
              return Some(field_span)
            }
            match find_error_path_span_in_expr(rhs, path, next_idx) {
              Some(sub_sp) => return Some(sub_sp)
              None =>
                if fallback_span is None {
                  fallback_span = Some(field_span)
                }
            }
          }
        }
      Embed(e, _, _) =>
        match find_error_path_span_in_expr(e, path, idx) {
          Some(sp) => return Some(sp)
          None => ()
        }
      Comprehension(_, body, _) =>
        match find_error_path_span_in_decls(body, path, idx) {
          Some(sp) => return Some(sp)
          None => ()
        }
      _ => ()
    }
  }
  fallback_span
}

///|
fn resolve_error_span_from_path(
  target_unit : ParsedDocUnit,
  pkg_units : Array[ParsedDocUnit],
  path : Array[String],
) -> (String?, @syntax.Span?) {
  if path.is_empty() {
    return (None, None)
  }
  match find_error_path_span_in_decls(target_unit.ast.decls, path, 0) {
    Some(sp) => return (Some(target_unit.uri), Some(sp))
    None => ()
  }
  for pu in pkg_units {
    if pu.uri != target_unit.uri {
      match find_error_path_span_in_decls(pu.ast.decls, path, 0) {
        Some(sp) => return (Some(pu.uri), Some(sp))
        None => ()
      }
    }
  }
  (None, None)
}

///|
fn evaluate_with_deps(
  pkg_asts : Array[@syntax.File],
  deps : Array[@eval.PackageUnit],
  limits : @eval.EvalLimits,
) -> @eval.Value {
  let cfg = @builtins.default_eval_config(limits~)
  let raw_val = @eval.eval_package_graph_with_config(deps, pkg_asts, cfg)
  let budget = @eval.EvalBudget::new(limits)
  @eval.validate_determined_constraints(
    raw_val,
    budget,
    validator?=cfg.validator_resolver,
  )
}

///|
fn build_dep_parsed_units(
  deps : Array[@eval.PackageUnit],
  overlay_fs : @modsys.ModuleFs,
  docs : Array[OpenDoc],
  target_norm_path : String,
  limits : @eval.EvalLimits,
) -> Array[(String, String, Array[ParsedDocUnit])] {
  let out : Array[(String, String, Array[ParsedDocUnit])] = []
  let mod_limits : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    eval_limits: limits,
  }
  let target_dir = mod_parent_dir(target_norm_path).unwrap_or(".")
  let manifest : @modsys.ModuleManifest? = match
    @modsys.load_module_manifest(overlay_fs, target_dir, limits=mod_limits) {
    Ok(Some(m)) => Some(m)
    _ => None
  }
  for dep in deps {
    let units : Array[ParsedDocUnit] = []
    match manifest {
      Some(m) => {
        let base_path = match split_import_base_pkg(dep.import_path) {
          (b, _) => b
        }
        let sub_dir = if base_path == m.import_prefix {
          Some(m.root_dir)
        } else {
          let prefix_slash = "\{m.import_prefix}/"
          if base_path.has_prefix(prefix_slash) {
            let bchars = base_path.to_array()
            let pchars = prefix_slash.to_array()
            let rel = slice_chars(bchars, pchars.length(), bchars.length())
            Some(mod_normalize_path("\{m.root_dir}/\{rel}"))
          } else {
            None
          }
        }
        match sub_dir {
          Some(dir) =>
            match
              @modsys.resolve_package(
                overlay_fs,
                dir,
                pkg_name=dep.pkg_name,
                limits=mod_limits,
              ) {
              Ok(g) =>
                for lf in g.root.files {
                  let u = resolve_uri_for_path(docs, lf.path)
                  match
                    build_parsed_doc_unit(
                      u,
                      mod_normalize_path(lf.path),
                      lf.source,
                    ) {
                    Ok(pu) => units.push(pu)
                    Err(_) => ()
                  }
                }
              Err(_) => ()
            }
          None => ()
        }
      }
      None => ()
    }
    out.push((dep.import_path, dep.pkg_name, units))
  }
  out
}

///|
fn split_import_base_pkg(raw : String) -> (String, String) {
  let chars = raw.to_array()
  let mut colon_idx : Int32 = -1
  for i, ch in chars {
    if ch == ':' {
      colon_idx = i
    }
  }
  if colon_idx >= 0 {
    (
      slice_chars(chars, 0, colon_idx),
      slice_chars(chars, colon_idx + 1, chars.length()),
    )
  } else {
    (raw, last_segment_of(raw))
  }
}

///|
fn extract_header_from_tokens(
  source : String,
) -> (@syntax.PackageClause?, Array[@syntax.ImportDecl], Array[ImportBinding]) {
  let tokens = match @syntax.tokenize(source) {
    Ok(t) => t
    Err(_) => return (None, [], [])
  }
  let mut pkg_clause : @syntax.PackageClause? = None
  let import_decls : Array[@syntax.ImportDecl] = []
  let bindings : Array[ImportBinding] = []
  let mut i : Int32 = 0
  let n = tokens.length()
  while i < n {
    match tokens[i].kind {
      Package if i + 1 < n =>
        match tokens[i + 1].kind {
          Ident(pname) => {
            pkg_clause = Some({ name: pname, span: tokens[i + 1].span, })
            i += 2
            continue
          }
          _ => ()
        }
      Import if i + 1 < n =>
        if tokens[i + 1].kind == LParen {
          let specs : Array[@syntax.ImportSpec] = []
          let start_sp = tokens[i].span
          let mut end_sp = tokens[i + 1].span
          i += 2
          while i < n && tokens[i].kind != RParen {
            match tokens[i].kind {
              Ident(alias_name) if i + 1 < n =>
                match tokens[i + 1].kind {
                  StringLit(path) => {
                    let sp : @syntax.Span = {
                      start: tokens[i].span.start,
                      end: tokens[i + 1].span.end,
                    }
                    let spec : @syntax.ImportSpec = {
                      alias_name: Some(alias_name),
                      path,
                      span: sp,
                    }
                    specs.push(spec)
                    bindings.push(parse_import_binding(spec))
                    end_sp = tokens[i + 1].span
                    i += 2
                    continue
                  }
                  _ => ()
                }
              StringLit(path) => {
                let spec : @syntax.ImportSpec = {
                  alias_name: None,
                  path,
                  span: tokens[i].span,
                }
                specs.push(spec)
                bindings.push(parse_import_binding(spec))
                end_sp = tokens[i].span
              }
              _ => ()
            }
            i += 1
          }
          if !specs.is_empty() {
            import_decls.push({
              grouped: true,
              specs,
              span: { start: start_sp.start, end: end_sp.end, },
            })
          }
        } else {
          match tokens[i + 1].kind {
            Ident(alias_name) if i + 2 < n =>
              match tokens[i + 2].kind {
                StringLit(path) => {
                  let sp : @syntax.Span = {
                    start: tokens[i].span.start,
                    end: tokens[i + 2].span.end,
                  }
                  let spec : @syntax.ImportSpec = {
                    alias_name: Some(alias_name),
                    path,
                    span: sp,
                  }
                  import_decls.push({ grouped: false, specs: [spec], span: sp, })
                  bindings.push(parse_import_binding(spec))
                  i += 3
                  continue
                }
                _ => ()
              }
            StringLit(path) => {
              let sp : @syntax.Span = {
                start: tokens[i].span.start,
                end: tokens[i + 1].span.end,
              }
              let spec : @syntax.ImportSpec = {
                alias_name: None,
                path,
                span: tokens[i + 1].span,
              }
              import_decls.push({ grouped: false, specs: [spec], span: sp, })
              bindings.push(parse_import_binding(spec))
              i += 2
              continue
            }
            _ => ()
          }
        }
      _ => ()
    }
    i += 1
  }
  (pkg_clause, import_decls, bindings)
}

///|
/// Analyzes `target_doc` in the context of all open documents and optional
/// `backing_fs`, returning diagnostics, package AST units, and evaluated lattice value.
pub fn analyze_document(
  target_doc : OpenDoc,
  docs : Array[OpenDoc],
  backing_fs : @modsys.ModuleFs?,
  limits : @eval.EvalLimits,
) -> AnalyzedPackage {
  let diag_map : Map[String, Array[LspDiagnostic]] = Map([])
  diag_map.set(target_doc.uri, [])
  let overlay_fs = build_overlay_fs(docs, backing_fs)
  let mod_limits : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    eval_limits: limits,
  }
  let doc_dir = mod_parent_dir(target_doc.norm_path).unwrap_or(".")
  let parsed_res = build_parsed_doc_unit(
    target_doc.uri,
    target_doc.norm_path,
    target_doc.text,
  )
  let target_unit = match parsed_res {
    Ok(u) => u
    Err(err) => {
      let range = target_doc.line_index.span_to_range(err.span())
      push_diag(diag_map, target_doc.uri, {
        range,
        severity: 1,
        source: "cuesmith",
        message: err.message(),
      })
      let diagnostics_by_uri : Array[(String, Array[LspDiagnostic])] = []
      for k, v in diag_map {
        diagnostics_by_uri.push((k, v))
      }
      let (pkg_clause, import_decls, fallback_imports) = extract_header_from_tokens(
        target_doc.text,
      )
      let stub_ast : @syntax.File = {
        pre_package_attrs: [],
        package_clause: pkg_clause,
        imports: import_decls,
        decls: [],
        span: err.span(),
      }
      let fallback_deps = match
        @modsys.resolve_files_imports(
          overlay_fs,
          [target_doc.norm_path],
          [stub_ast],
          cwd=doc_dir,
          limits=mod_limits,
        ) {
        Ok(d) => d
        Err(_) => []
      }
      let dep_units = build_dep_parsed_units(
        fallback_deps,
        overlay_fs,
        docs,
        target_doc.norm_path,
        limits,
      )
      return {
        target_unit: None,
        fallback_imports,
        pkg_units: [],
        deps: fallback_deps,
        dep_units,
        eval_value: @eval.Value::Top,
        diagnostics_by_uri,
      }
    }
  }
  let pkg_units : Array[ParsedDocUnit] = []
  let mut deps : Array[@eval.PackageUnit] = []
  let mut has_mod_error = false
  match target_unit.ast.package_clause {
    Some(pc) =>
      match
        @modsys.resolve_package(
          overlay_fs,
          doc_dir,
          pkg_name=pc.name,
          limits=mod_limits,
        ) {
        Ok(graph) => {
          deps = graph.deps
          for lf in graph.root.files {
            let f_uri = resolve_uri_for_path(docs, lf.path)
            let f_norm = mod_normalize_path(lf.path)
            if f_norm == target_doc.norm_path {
              pkg_units.push(target_unit)
            } else {
              match build_parsed_doc_unit(f_uri, f_norm, lf.source) {
                Ok(pu) => pkg_units.push(pu)
                Err(_) => ()
              }
            }
          }
        }
        Err(mod_errs) => {
          has_mod_error = true
          for me in mod_errs {
            let err_uri = if me.path.is_empty() ||
              mod_normalize_path(me.path) == doc_dir {
              target_doc.uri
            } else {
              resolve_uri_for_path(docs, me.path)
            }
            let idx = line_index_for_uri(docs, [], err_uri)
            let range = syntax_span_to_range_or_origin(idx, me.span)
            push_diag(diag_map, err_uri, {
              range,
              severity: 1,
              source: "cuesmith",
              message: me.message,
            })
            if err_uri != target_doc.uri {
              push_diag(diag_map, target_doc.uri, {
                range: fallback_range_at_origin(),
                severity: 1,
                source: "cuesmith",
                message: me.format(),
              })
            }
          }
        }
      }
    None =>
      match
        @modsys.resolve_files_imports(
          overlay_fs,
          [target_doc.norm_path],
          [target_unit.ast],
          cwd=doc_dir,
          limits=mod_limits,
        ) {
        Ok(resolved_deps) => {
          deps = resolved_deps
          pkg_units.push(target_unit)
        }
        Err(mod_errs) => {
          has_mod_error = true
          for me in mod_errs {
            let range = syntax_span_to_range_or_origin(
              Some(target_doc.line_index),
              me.span,
            )
            push_diag(diag_map, target_doc.uri, {
              range,
              severity: 1,
              source: "cuesmith",
              message: me.message,
            })
          }
        }
      }
  }
  if pkg_units.is_empty() {
    pkg_units.push(target_unit)
  }
  let eval_value = if has_mod_error {
    // Still evaluate standalone file so hover/completion stay useful
    let cfg = @builtins.default_eval_config(limits~)
    @eval.eval_file_with_config(target_unit.ast, cfg)
  } else {
    let asts = pkg_units.map(fn(u) { u.ast })
    let v = evaluate_with_deps(asts, deps, limits)
    let errs = @eval.collect_errors(v)
    for err in errs {
      let mut assigned_uri : String? = None
      let mut resolved_span : @syntax.Span? = err.span
      match err.span {
        Some(sp) =>
          if file_contains_span(target_unit.ast, sp) {
            assigned_uri = Some(target_doc.uri)
          } else {
            for pu in pkg_units {
              if pu.uri != target_doc.uri && file_contains_span(pu.ast, sp) {
                assigned_uri = Some(pu.uri)
                break
              }
            }
          }
        None => {
          let (path_uri, path_sp) = resolve_error_span_from_path(
            target_unit,
            pkg_units,
            err.path,
          )
          assigned_uri = path_uri
          resolved_span = path_sp
        }
      }
      let diag_uri = assigned_uri.unwrap_or(target_doc.uri)
      let idx = line_index_for_uri(docs, pkg_units, diag_uri)
      let range = syntax_span_to_range_or_origin(idx, resolved_span)
      push_diag(diag_map, diag_uri, {
        range,
        severity: 1,
        source: "cuesmith",
        message: err.format(),
      })
    }
    v
  }
  let dep_units = build_dep_parsed_units(
    deps,
    overlay_fs,
    docs,
    target_doc.norm_path,
    limits,
  )
  let diagnostics_by_uri : Array[(String, Array[LspDiagnostic])] = []
  for k, v in diag_map {
    diagnostics_by_uri.push((k, v))
  }
  return {
    target_unit: Some(target_unit),
    fallback_imports: target_unit.imports,
    pkg_units,
    deps,
    dep_units,
    eval_value,
    diagnostics_by_uri,
  }
}

///|
fn field_label_display(fl : @syntax.FieldLabel) -> (String, @syntax.IdentKind) {
  match fl.label {
    Ident(name, kind, _) => (name, kind)
    StringLit(s, _) => (s, Regular)
    DynamicExpr(e, _) => (@syntax.format_expr(e), Regular)
    DynamicInterp(_, _) => ("\"...\"", Regular)
    Pattern(_, e, _) => ("[\{@syntax.format_expr(e)}]", Regular)
  }
}

///|
fn field_label_static_name(
  fl : @syntax.FieldLabel,
) -> (String, @syntax.IdentKind)? {
  match fl.label {
    Ident(name, kind, _) => Some((name, kind))
    StringLit(s, _) => Some((s, Regular))
    _ => None
  }
}

///|
fn constraint_suffix(c : @syntax.FieldConstraint) -> String {
  match c {
    Normal => ""
    Optional => "?"
    Required => "!"
  }
}

///|
fn span_cover(a : LspRange, b : LspRange) -> LspRange {
  let start = if a.start.line < b.start.line ||
    (a.start.line == b.start.line && a.start.character <= b.start.character) {
    a.start
  } else {
    b.start
  }
  let end = if a.end.line > b.end.line ||
    (a.end.line == b.end.line && a.end.character >= b.end.character) {
    a.end
  } else {
    b.end
  }
  { start, end, }
}

///|
fn expr_symbols(
  unit : ParsedDocUnit,
  expr : @syntax.Expr,
) -> Array[LspDocumentSymbol] {
  match expr {
    Struct(decls, _) => decls_to_symbols(unit, decls)
    Binary(_, l, r, _) => {
      let out = expr_symbols(unit, l)
      for s in expr_symbols(unit, r) {
        out.push(s)
      }
      out
    }
    Paren(inner, _) | Unary(_, inner, _) | Alias(_, inner, _) =>
      expr_symbols(unit, inner)
    _ => []
  }
}

///|
fn decls_to_symbols(
  unit : ParsedDocUnit,
  decls : Array[@syntax.Decl],
) -> Array[LspDocumentSymbol] {
  let out : Array[LspDocumentSymbol] = []
  for decl in decls {
    match decl {
      Field(labels, expr, _, decl_span) => {
        let mut children = expr_symbols(unit, expr)
        let mut i = labels.length() - 1
        while i >= 0 {
          let fl = labels[i]
          let (raw_name, kind) = field_label_display(fl)
          let sym_name = raw_name + constraint_suffix(fl.constraint)
          let sym_kind : Int32 = match kind {
            Def | HiddenDef => 23 // Struct / Definition
            Hidden => 8 // Field
            Regular =>
              if children.is_empty() {
                8 // Field
              } else {
                23 // Struct
              }
          }
          let sel = unit.line_index.span_to_range(fl.label.span())
          let outer_span : @syntax.Span = {
            start: fl.span.start,
            end: decl_span.end,
          }
          let range = span_cover(unit.line_index.span_to_range(outer_span), sel)
          let detail = match kind {
            Def => "definition"
            HiddenDef => "hidden definition"
            Hidden => "hidden field"
            Regular =>
              match fl.constraint {
                Required => "required field"
                Optional => "optional field"
                Normal => "field"
              }
          }
          let sym : LspDocumentSymbol = {
            name: sym_name,
            detail,
            kind: sym_kind,
            range,
            selection_range: sel,
            children,
          }
          children = [sym]
          i -= 1
        }
        for s in children {
          out.push(s)
        }
      }
      Let(name, expr, decl_span) => {
        let children = expr_symbols(unit, expr)
        let decl_range = unit.line_index.span_to_range(decl_span)
        // Selection range covers `let <name>` start cleanly inside decl_range
        let sel : LspRange = {
          start: decl_range.start,
          end: {
            line: decl_range.start.line,
            character: decl_range.start.character + 4 + name.length(),
          },
        }
        let clamped_sel : LspRange = if sel.end.line > decl_range.end.line ||
          (
            sel.end.line == decl_range.end.line &&
            sel.end.character > decl_range.end.character
          ) {
          decl_range
        } else {
          sel
        }
        out.push({
          name: "let \{name}",
          detail: "let binding",
          kind: 13, // Variable
          range: span_cover(decl_range, clamped_sel),
          selection_range: clamped_sel,
          children,
        })
      }
      Embed(expr, _, _) =>
        for s in expr_symbols(unit, expr) {
          out.push(s)
        }
      Comprehension(_, body, _) =>
        for s in decls_to_symbols(unit, body) {
          out.push(s)
        }
      Ellipsis(_) | Attribute(_) => ()
    }
  }
  out
}

///|
/// Builds the hierarchical `DocumentSymbol[]` tree for `unit`.
pub fn document_symbols(unit : ParsedDocUnit) -> Array[LspDocumentSymbol] {
  decls_to_symbols(unit, unit.ast.decls)
}

///|
/// A lexical or declaration binding collected during AST scope traversal.
priv struct AstDeclInfo {
  unit : ParsedDocUnit
  path : Array[String]
  name : String
  kind : @syntax.IdentKind
  constraint : @syntax.FieldConstraint
  is_let : Bool
  label_span : @syntax.Span
  doc_comment : String
}

///|
fn collect_decls_in_expr(
  unit : ParsedDocUnit,
  doc_comments : DocCommentIndex,
  prefix : Array[String],
  expr : @syntax.Expr,
  out : Array[AstDeclInfo],
) -> Unit {
  match expr {
    Struct(decls, _) =>
      collect_decls_in_list(unit, doc_comments, prefix, decls, out)
    Binary(_, l, r, _) => {
      collect_decls_in_expr(unit, doc_comments, prefix, l, out)
      collect_decls_in_expr(unit, doc_comments, prefix, r, out)
    }
    Paren(inner, _) | Unary(_, inner, _) | Alias(_, inner, _) =>
      collect_decls_in_expr(unit, doc_comments, prefix, inner, out)
    _ => ()
  }
}

///|
fn collect_decls_in_list(
  unit : ParsedDocUnit,
  doc_comments : DocCommentIndex,
  prefix : Array[String],
  decls : Array[@syntax.Decl],
  out : Array[AstDeclInfo],
) -> Unit {
  for decl in decls {
    match decl {
      Field(labels, expr, _, decl_span) => {
        let doc_comment = doc_comments.leading_for_line(decl_span.start.line)
        let cur_path = prefix.copy()
        let mut all_static = true
        for i, fl in labels {
          match field_label_static_name(fl) {
            Some((name, kind)) => {
              cur_path.push(name)
              let c = if i == 0 { doc_comment } else { "" }
              out.push({
                unit,
                path: cur_path.copy(),
                name,
                kind,
                constraint: fl.constraint,
                is_let: false,
                label_span: fl.label.span(),
                doc_comment: c,
              })
            }
            None => {
              all_static = false
              break
            }
          }
        }
        if all_static {
          collect_decls_in_expr(unit, doc_comments, cur_path, expr, out)
        }
      }
      Let(name, expr, decl_span) => {
        let doc_comment = doc_comments.leading_for_line(decl_span.start.line)
        let p = prefix.copy()
        p.push(name)
        out.push({
          unit,
          path: p.copy(),
          name,
          kind: Regular,
          constraint: Normal,
          is_let: true,
          label_span: decl_span,
          doc_comment,
        })
        collect_decls_in_expr(unit, doc_comments, p, expr, out)
      }
      Embed(expr, _, _) =>
        collect_decls_in_expr(unit, doc_comments, prefix, expr, out)
      Comprehension(_, body, _) =>
        collect_decls_in_list(unit, doc_comments, prefix, body, out)
      Ellipsis(_) | Attribute(_) => ()
    }
  }
}

///|
fn collect_package_decls(units : Array[ParsedDocUnit]) -> Array[AstDeclInfo] {
  let out : Array[AstDeclInfo] = []
  for u in units {
    let doc_comments = DocCommentIndex::new(u.comments, u.code_lines)
    collect_decls_in_list(u, doc_comments, [], u.ast.decls, out)
  }
  out
}

///|
fn lookup_eval_path(
  root : @eval.Value,
  path : Array[String],
) -> (@eval.Value, @syntax.FieldConstraint)? {
  if path.is_empty() {
    return Some((root, Normal))
  }
  let mut cur = root
  let mut last_constraint : @syntax.FieldConstraint = Normal
  for seg in path {
    let unwrapped = unwrap_constrained_val(cur)
    match unwrapped {
      Struct(s) => {
        let mut found : @eval.StructField? = None
        for f in s.fields {
          if f.name == seg {
            found = Some(f)
            break
          }
        }
        match found {
          Some(f) => {
            cur = f.value
            last_constraint = f.constraint
          }
          None => return None
        }
      }
      _ => return None
    }
  }
  Some((cur, last_constraint))
}

///|
fn unwrap_constrained_val(val : @eval.Value) -> @eval.Value {
  let mut cur = val
  while true {
    match cur {
      Constrained(inner, _) => cur = inner
      _ => return cur
    }
  }
  cur
}

///|
fn format_hover_markdown(
  title : String,
  val : @eval.Value?,
  constraint : @syntax.FieldConstraint,
  doc_comment : String,
  limits : @eval.EvalLimits,
) -> String {
  let sections : Array[String] = []
  let header = match constraint {
    Required => "**\{title}** `(required !)`"
    Optional => "**\{title}** `(optional ?)`"
    Normal => "**\{title}**"
  }
  sections.push(header)
  match val {
    Some(v) => {
      let formatted = @codec.format_value(v)
      sections.push("```cue\n\{formatted}\n```")
      let budget = @eval.EvalBudget::new(limits)
      let def_val = @eval.resolve_default(
        v,
        budget,
        validator=@builtins.validate_builtin,
      )
      if def_val != v && !def_val.is_bottom() {
        let def_str = @codec.format_value(def_val)
        sections.push("Default: `\{def_str}`")
      }
    }
    None => ()
  }
  if !doc_comment.is_empty() {
    sections.push(doc_comment)
  }
  sections.join("\n\n")
}

///|
priv enum CursorTarget {
  TargetImport(ImportBinding)
  TargetFieldLabel(
    Array[String],
    String,
    @syntax.IdentKind,
    @syntax.FieldConstraint,
    @syntax.Span,
  )
  TargetLetDecl(Array[String], String, @syntax.Span)
  TargetIdent(Array[String], String, @syntax.IdentKind)
  TargetSelector(Array[String], @syntax.Expr, String, @syntax.IdentKind)
}

///|
fn selector_label_info(
  sel : @syntax.SelectorLabel,
) -> (String, @syntax.IdentKind) {
  match sel {
    Ident(name, kind) => (name, kind)
    StringLit(s) => (s, Regular)
  }
}

///|
fn find_target_in_expr(
  struct_path : Array[String],
  expr : @syntax.Expr,
  offset : Int32,
) -> CursorTarget? {
  if !span_contains_offset_inclusive(expr.span(), offset) {
    return None
  }
  match expr {
    Ident(name, kind, span) =>
      if span_contains_offset_inclusive(span, offset) {
        Some(TargetIdent(struct_path.copy(), name, kind))
      } else {
        None
      }
    Selector(base, sel_lbl, span) => {
      match find_target_in_expr(struct_path, base, offset) {
        Some(found) => return Some(found)
        None => ()
      }
      if span_contains_offset_inclusive(span, offset) {
        let (sname, skind) = selector_label_info(sel_lbl)
        Some(TargetSelector(struct_path.copy(), base, sname, skind))
      } else {
        None
      }
    }
    Struct(decls, _) => find_target_in_decls(struct_path, decls, offset)
    Unary(_, inner, _) | Paren(inner, _) =>
      find_target_in_expr(struct_path, inner, offset)
    Alias(_, inner, _) => find_target_in_expr(struct_path, inner, offset)
    Binary(_, l, r, _) =>
      match find_target_in_expr(struct_path, l, offset) {
        Some(t) => Some(t)
        None => find_target_in_expr(struct_path, r, offset)
      }
    Call(callee, args, _) => {
      match find_target_in_expr(struct_path, callee, offset) {
        Some(t) => return Some(t)
        None => ()
      }
      for a in args {
        match find_target_in_expr(struct_path, a, offset) {
          Some(t) => return Some(t)
          None => ()
        }
      }
      None
    }
    Index(base, idx, _) =>
      match find_target_in_expr(struct_path, base, offset) {
        Some(t) => Some(t)
        None => find_target_in_expr(struct_path, idx, offset)
      }
    Slice(base, lo, hi, _) => {
      match find_target_in_expr(struct_path, base, offset) {
        Some(t) => return Some(t)
        None => ()
      }
      match lo {
        Some(e) =>
          match find_target_in_expr(struct_path, e, offset) {
            Some(t) => return Some(t)
            None => ()
          }
        None => ()
      }
      match hi {
        Some(e) => find_target_in_expr(struct_path, e, offset)
        None => None
      }
    }
    List(elems, tail, _, _) => {
      for elem in elems {
        match elem {
          Expr(e) =>
            match find_target_in_expr(struct_path, e, offset) {
              Some(t) => return Some(t)
              None => ()
            }
          Comprehension(clauses, body, _) => {
            for c in clauses {
              match find_target_in_clause(struct_path, c, offset) {
                Some(t) => return Some(t)
                None => ()
              }
            }
            match find_target_in_expr(struct_path, body, offset) {
              Some(t) => return Some(t)
              None => ()
            }
          }
        }
      }
      match tail {
        Some(t) => find_target_in_expr(struct_path, t, offset)
        None => None
      }
    }
    StringInterp(parts, _) => {
      for p in parts {
        match p {
          Expr(e) =>
            match find_target_in_expr(struct_path, e, offset) {
              Some(t) => return Some(t)
              None => ()
            }
          Text(_) => ()
        }
      }
      None
    }
    BytesInterp(parts, _) => {
      for p in parts {
        match p {
          Expr(e) =>
            match find_target_in_expr(struct_path, e, offset) {
              Some(t) => return Some(t)
              None => ()
            }
          BytesChunk(_) => ()
        }
      }
      None
    }
    Null(_)
    | Bool(_, _)
    | Int(_, _)
    | Float(_, _)
    | String(_, _)
    | Bytes(_, _)
    | Bottom(_) => None
  }
}

///|
fn find_target_in_clause(
  struct_path : Array[String],
  clause : @syntax.Clause,
  offset : Int32,
) -> CursorTarget? {
  match clause {
    For(_, _, src, _) => find_target_in_expr(struct_path, src, offset)
    If(cond, _) => find_target_in_expr(struct_path, cond, offset)
    Let(_, rhs, _) => find_target_in_expr(struct_path, rhs, offset)
  }
}

///|
fn find_target_in_decls(
  struct_path : Array[String],
  decls : Array[@syntax.Decl],
  offset : Int32,
) -> CursorTarget? {
  for decl in decls {
    if !span_contains_offset_inclusive(decl.span(), offset) {
      continue
    }
    match decl {
      Field(labels, expr, _, _) => {
        let cur_path = struct_path.copy()
        for fl in labels {
          let lspan = fl.label.span()
          if span_contains_offset_inclusive(lspan, offset) {
            match field_label_static_name(fl) {
              Some((name, kind)) => {
                cur_path.push(name)
                return Some(
                  TargetFieldLabel(cur_path, name, kind, fl.constraint, lspan),
                )
              }
              None => ()
            }
          }
          match fl.label {
            DynamicExpr(e, _) | Pattern(_, e, _) =>
              match find_target_in_expr(struct_path, e, offset) {
                Some(t) => return Some(t)
                None => ()
              }
            DynamicInterp(parts, _) =>
              for p in parts {
                match p {
                  Expr(e) =>
                    match find_target_in_expr(struct_path, e, offset) {
                      Some(t) => return Some(t)
                      None => ()
                    }
                  Text(_) => ()
                }
              }
            _ => ()
          }
          match field_label_static_name(fl) {
            Some((name, _)) => cur_path.push(name)
            None => ()
          }
        }
        match find_target_in_expr(cur_path, expr, offset) {
          Some(t) => return Some(t)
          None => ()
        }
      }
      Let(name, expr, span) => {
        // Check rhs first; if not in rhs, cursor is on `let <name>`
        match find_target_in_expr(struct_path, expr, offset) {
          Some(t) => return Some(t)
          None => ()
        }
        return Some(TargetLetDecl(struct_path.copy(), name, span))
      }
      Embed(expr, _, _) =>
        match find_target_in_expr(struct_path, expr, offset) {
          Some(t) => return Some(t)
          None => ()
        }
      Comprehension(clauses, body, _) => {
        for c in clauses {
          match find_target_in_clause(struct_path, c, offset) {
            Some(t) => return Some(t)
            None => ()
          }
        }
        match find_target_in_decls(struct_path, body, offset) {
          Some(t) => return Some(t)
          None => ()
        }
      }
      Ellipsis(_) | Attribute(_) => ()
    }
  }
  None
}

///|
fn find_cursor_target(unit : ParsedDocUnit, offset : Int32) -> CursorTarget? {
  for imp in unit.imports {
    if span_contains_offset_inclusive(imp.span, offset) {
      return Some(TargetImport(imp))
    }
  }
  find_target_in_decls([], unit.ast.decls, offset)
}

///|
fn extract_selector_chain(
  expr : @syntax.Expr,
) -> Array[(String, @syntax.IdentKind)]? {
  match expr {
    Ident(name, kind, _) => Some([(name, kind)])
    Selector(base, sel, _) =>
      match extract_selector_chain(base) {
        Some(chain) => {
          chain.push(selector_label_info(sel))
          Some(chain)
        }
        None => None
      }
    Paren(inner, _) => extract_selector_chain(inner)
    _ => None
  }
}

///|
fn resolve_local_decl(
  decls : Array[AstDeclInfo],
  scope_path : Array[String],
  name : String,
  kind : @syntax.IdentKind,
) -> Array[AstDeclInfo] {
  // Walk scope_path from innermost to root ([]).
  let mut depth = scope_path.length()
  while depth >= 0 {
    let prefix : Array[String] = []
    for i in 0..<depth {
      prefix.push(scope_path[i])
    }
    let wanted = prefix.copy()
    wanted.push(name)
    let matches : Array[AstDeclInfo] = []
    for d in decls {
      if d.path == wanted && (d.is_let || d.kind == kind) {
        matches.push(d)
      }
    }
    if !matches.is_empty() {
      return matches
    }
    depth -= 1
  }
  []
}

///|
fn join_doc_comments(decls : Array[AstDeclInfo]) -> String {
  let parts : Array[String] = []
  for d in decls {
    if !d.doc_comment.is_empty() && !parts.contains(d.doc_comment) {
      parts.push(d.doc_comment)
    }
  }
  parts.join("\n\n")
}

///|
fn find_matching_dep_units(
  analyzed : AnalyzedPackage,
  imp : ImportBinding,
) -> (String, Array[ParsedDocUnit])? {
  for entry in analyzed.dep_units {
    let (imp_path, pkg_name, units) = entry
    let (base, _) = split_import_base_pkg(imp_path)
    if base == imp.base_path && pkg_name == imp.pkg_name {
      return Some((imp_path, units))
    }
  }
  None
}

///|
fn eval_dep_package_value(
  analyzed : AnalyzedPackage,
  imp_path : String,
  limits : @eval.EvalLimits,
) -> @eval.Value? {
  for dep in analyzed.deps {
    if dep.import_path == imp_path {
      return Some(evaluate_with_deps(dep.files, analyzed.deps, limits))
    }
  }
  None
}

///|
/// Computes Markdown hover text for `pos` in `doc`.
pub fn hover_at_position(
  doc : OpenDoc,
  analyzed : AnalyzedPackage,
  pos : LspPosition,
  limits : @eval.EvalLimits,
) -> String? {
  let unit = match analyzed.target_unit {
    Some(u) => u
    None => return None
  }
  let offset = doc.line_index.position_to_offset(pos)
  let pkg_decls = collect_package_decls(analyzed.pkg_units)
  match find_cursor_target(unit, offset) {
    None => None
    Some(TargetImport(imp)) => {
      let kind_str = if imp.is_stdlib {
        "standard library package"
      } else {
        "module package"
      }
      Some(
        "```cue\nimport \{imp.alias_name} \"\{imp.raw_path}\"\n```\n\n(\{kind_str})",
      )
    }
    Some(TargetLetDecl(_, name, _)) =>
      Some("**let \{name}**\n\nLocal `let` binding.")
    Some(TargetFieldLabel(path, name, kind, constraint, _)) => {
      let matching = pkg_decls.filter(fn(d) { d.path == path && d.kind == kind })
      let doc_comment = join_doc_comments(matching)
      let label_title = name
      match lookup_eval_path(analyzed.eval_value, path) {
        Some((val, eff_constraint)) => {
          let c = if constraint != Normal { constraint } else { eff_constraint }
          Some(
            format_hover_markdown(
              label_title,
              Some(val),
              c,
              doc_comment,
              limits,
            ),
          )
        }
        None =>
          Some(
            format_hover_markdown(
              label_title,
              None,
              constraint,
              doc_comment,
              limits,
            ),
          )
      }
    }
    Some(TargetIdent(scope_path, name, kind)) => {
      match find_import_by_alias(unit, name) {
        Some(imp) if kind == Regular =>
          return Some(
            "```cue\npackage \{imp.pkg_name} (\"\{imp.raw_path}\")\n```",
          )
        _ => ()
      }
      let resolved = resolve_local_decl(pkg_decls, scope_path, name, kind)
      if resolved.is_empty() {
        return None
      }
      let target_path = resolved[0].path
      let doc_comment = join_doc_comments(resolved)
      if resolved[0].is_let {
        return Some(
          format_hover_markdown(
            "let \{name}",
            None,
            Normal,
            doc_comment,
            limits,
          ),
        )
      }
      match lookup_eval_path(analyzed.eval_value, target_path) {
        Some((val, c)) =>
          Some(format_hover_markdown(name, Some(val), c, doc_comment, limits))
        None =>
          Some(
            format_hover_markdown(
              name,
              None,
              resolved[0].constraint,
              doc_comment,
              limits,
            ),
          )
      }
    }
    Some(TargetSelector(scope_path, base, mem_name, kind)) => {
      match base {
        Ident(alias_name, Regular, _) =>
          match find_import_by_alias(unit, alias_name) {
            Some(imp) => {
              if imp.is_stdlib {
                match find_stdlib_entry(imp.base_path, mem_name) {
                  Some(entry) =>
                    return Some("```cue\n\{entry.detail}\n```\n\n\{entry.doc}")
                  None => return None
                }
              }
              match find_matching_dep_units(analyzed, imp) {
                Some((imp_path, dep_files)) => {
                  let dep_decls = collect_package_decls(dep_files)
                  let matched = dep_decls.filter(fn(d) {
                    d.path == [mem_name] && d.kind == kind
                  })
                  let doc_comment = join_doc_comments(matched)
                  let dep_val = eval_dep_package_value(
                    analyzed, imp_path, limits,
                  )
                  match dep_val {
                    Some(dv) =>
                      match lookup_eval_path(dv, [mem_name]) {
                        Some((mv, c)) =>
                          return Some(
                            format_hover_markdown(
                              "\{alias_name}.\{mem_name}",
                              Some(mv),
                              c,
                              doc_comment,
                              limits,
                            ),
                          )
                        None => ()
                      }
                    None => ()
                  }
                  if !matched.is_empty() {
                    return Some(
                      format_hover_markdown(
                        "\{alias_name}.\{mem_name}",
                        None,
                        matched[0].constraint,
                        doc_comment,
                        limits,
                      ),
                    )
                  }
                }
                None => ()
              }
            }
            None => ()
          }
        _ => ()
      }
      // Fallback: nested stdlib member hover (e.g. uuid.ns.DNS) or selector chain on local/package value
      match extract_selector_chain(base) {
        Some(chain) if !chain.is_empty() => {
          let (head_name, head_kind) = chain[0]
          if chain.length() == 2 && head_kind == Regular {
            match find_import_by_alias(unit, head_name) {
              Some(imp) if imp.is_stdlib =>
                match
                  find_stdlib_nested_entry(imp.base_path, chain[1].0, mem_name) {
                  Some(entry) =>
                    return Some("```cue\n\{entry.detail}\n```\n\n\{entry.doc}")
                  None => return None
                }
              _ => ()
            }
          }
          let resolved = resolve_local_decl(
            pkg_decls, scope_path, head_name, head_kind,
          )
          let full_path = if !resolved.is_empty() {
            let p = resolved[0].path.copy()
            for i in 1..<chain.length() {
              p.push(chain[i].0)
            }
            p.push(mem_name)
            p
          } else {
            let p : Array[String] = []
            for seg in chain {
              p.push(seg.0)
            }
            p.push(mem_name)
            p
          }
          let matched = pkg_decls.filter(fn(d) {
            d.path == full_path && d.kind == kind
          })
          let doc_comment = join_doc_comments(matched)
          match lookup_eval_path(analyzed.eval_value, full_path) {
            Some((mv, c)) =>
              Some(
                format_hover_markdown(
                  mem_name,
                  Some(mv),
                  c,
                  doc_comment,
                  limits,
                ),
              )
            None => None
          }
        }
        _ => None
      }
    }
  }
}

///|
/// Symbol identity used to match declarations and references across files/packages.
priv enum SymbolKey {
  SamePkgSymbol(Array[String], @syntax.IdentKind, Bool) // (path, kind, is_let)
  CrossPkgSymbol(String, String, String, @syntax.IdentKind) // (base_import, pkg_name, member, kind)
}

///|
fn collect_expr_refs_in_expr(
  unit : ParsedDocUnit,
  analyzed : AnalyzedPackage,
  pkg_decls : Array[AstDeclInfo],
  scope_path : Array[String],
  expr : @syntax.Expr,
  key : SymbolKey,
  out : Array[LspLocation],
) -> Unit {
  match expr {
    Ident(name, kind, span) =>
      match key {
        SamePkgSymbol(target_path, target_kind, target_is_let) =>
          if kind == target_kind || target_is_let {
            let res = resolve_local_decl(pkg_decls, scope_path, name, kind)
            if !res.is_empty() &&
              res[0].path == target_path &&
              res[0].is_let == target_is_let {
              out.push({
                uri: unit.uri,
                range: unit.line_index.span_to_range(span),
              })
            }
          }
        CrossPkgSymbol(_, _, _, _) => ()
      }
    Selector(base, sel_lbl, span) => {
      collect_expr_refs_in_expr(
        unit, analyzed, pkg_decls, scope_path, base, key, out,
      )
      let (mem_name, mkind) = selector_label_info(sel_lbl)
      match (base, key) {
        (
          Ident(alias_name, Regular, _),
          CrossPkgSymbol(target_base, target_pkg, target_member, target_kind),
        ) =>
          match find_import_by_alias(unit, alias_name) {
            Some(imp) if !imp.is_stdlib &&
              imp.base_path == target_base &&
              imp.pkg_name == target_pkg &&
              mem_name == target_member &&
              mkind == target_kind => {
              let sel_start_off = base.span().end.offset + 1
              let sel_span : @syntax.Span = {
                start: {
                  offset: sel_start_off,
                  line: span.end.line,
                  column: span.end.column,
                },
                end: span.end,
              }
              out.push({
                uri: unit.uri,
                range: unit.line_index.span_to_range(sel_span),
              })
            }
            _ => ()
          }
        (Ident(_, _, _), SamePkgSymbol(target_path, target_kind, _)) =>
          match extract_selector_chain(base) {
            Some(chain) if !chain.is_empty() => {
              let res = resolve_local_decl(
                pkg_decls,
                scope_path,
                chain[0].0,
                chain[0].1,
              )
              if !res.is_empty() {
                let p = res[0].path.copy()
                for i in 1..<chain.length() {
                  p.push(chain[i].0)
                }
                p.push(mem_name)
                if p == target_path && mkind == target_kind {
                  let sel_start_off = base.span().end.offset + 1
                  let sel_span : @syntax.Span = {
                    start: {
                      offset: sel_start_off,
                      line: span.end.line,
                      column: span.end.column,
                    },
                    end: span.end,
                  }
                  out.push({
                    uri: unit.uri,
                    range: unit.line_index.span_to_range(sel_span),
                  })
                }
              }
            }
            _ => ()
          }
        _ => ()
      }
    }
    Struct(decls, _) =>
      collect_expr_refs_in_decls(
        unit, analyzed, pkg_decls, scope_path, decls, key, out,
      )
    Unary(_, inner, _) | Paren(inner, _) | Alias(_, inner, _) =>
      collect_expr_refs_in_expr(
        unit, analyzed, pkg_decls, scope_path, inner, key, out,
      )
    Binary(_, l, r, _) => {
      collect_expr_refs_in_expr(
        unit, analyzed, pkg_decls, scope_path, l, key, out,
      )
      collect_expr_refs_in_expr(
        unit, analyzed, pkg_decls, scope_path, r, key, out,
      )
    }
    Call(callee, args, _) => {
      collect_expr_refs_in_expr(
        unit, analyzed, pkg_decls, scope_path, callee, key, out,
      )
      for a in args {
        collect_expr_refs_in_expr(
          unit, analyzed, pkg_decls, scope_path, a, key, out,
        )
      }
    }
    Index(base, idx, _) => {
      collect_expr_refs_in_expr(
        unit, analyzed, pkg_decls, scope_path, base, key, out,
      )
      collect_expr_refs_in_expr(
        unit, analyzed, pkg_decls, scope_path, idx, key, out,
      )
    }
    Slice(base, lo, hi, _) => {
      collect_expr_refs_in_expr(
        unit, analyzed, pkg_decls, scope_path, base, key, out,
      )
      match lo {
        Some(e) =>
          collect_expr_refs_in_expr(
            unit, analyzed, pkg_decls, scope_path, e, key, out,
          )
        None => ()
      }
      match hi {
        Some(e) =>
          collect_expr_refs_in_expr(
            unit, analyzed, pkg_decls, scope_path, e, key, out,
          )
        None => ()
      }
    }
    List(elems, tail, _, _) => {
      for elem in elems {
        match elem {
          Expr(e) =>
            collect_expr_refs_in_expr(
              unit, analyzed, pkg_decls, scope_path, e, key, out,
            )
          Comprehension(clauses, body, _) => {
            for c in clauses {
              match c {
                For(_, _, e, _) | If(e, _) | Let(_, e, _) =>
                  collect_expr_refs_in_expr(
                    unit, analyzed, pkg_decls, scope_path, e, key, out,
                  )
              }
            }
            collect_expr_refs_in_expr(
              unit, analyzed, pkg_decls, scope_path, body, key, out,
            )
          }
        }
      }
      match tail {
        Some(e) =>
          collect_expr_refs_in_expr(
            unit, analyzed, pkg_decls, scope_path, e, key, out,
          )
        None => ()
      }
    }
    StringInterp(parts, _) =>
      for p in parts {
        match p {
          Expr(e) =>
            collect_expr_refs_in_expr(
              unit, analyzed, pkg_decls, scope_path, e, key, out,
            )
          Text(_) => ()
        }
      }
    BytesInterp(parts, _) =>
      for p in parts {
        match p {
          Expr(e) =>
            collect_expr_refs_in_expr(
              unit, analyzed, pkg_decls, scope_path, e, key, out,
            )
          BytesChunk(_) => ()
        }
      }
    Null(_)
    | Bool(_, _)
    | Int(_, _)
    | Float(_, _)
    | String(_, _)
    | Bytes(_, _)
    | Bottom(_) => ()
  }
}

///|
fn collect_expr_refs_in_decls(
  unit : ParsedDocUnit,
  analyzed : AnalyzedPackage,
  pkg_decls : Array[AstDeclInfo],
  scope_path : Array[String],
  decls : Array[@syntax.Decl],
  key : SymbolKey,
  out : Array[LspLocation],
) -> Unit {
  for decl in decls {
    match decl {
      Field(labels, expr, _, _) => {
        let cur_path = scope_path.copy()
        for fl in labels {
          match field_label_static_name(fl) {
            Some((name, _)) => cur_path.push(name)
            None => ()
          }
        }
        collect_expr_refs_in_expr(
          unit, analyzed, pkg_decls, cur_path, expr, key, out,
        )
      }
      Let(_, expr, _) | Embed(expr, _, _) =>
        collect_expr_refs_in_expr(
          unit, analyzed, pkg_decls, scope_path, expr, key, out,
        )
      Comprehension(clauses, body, _) => {
        for c in clauses {
          match c {
            For(_, _, e, _) | If(e, _) | Let(_, e, _) =>
              collect_expr_refs_in_expr(
                unit, analyzed, pkg_decls, scope_path, e, key, out,
              )
          }
        }
        collect_expr_refs_in_decls(
          unit, analyzed, pkg_decls, scope_path, body, key, out,
        )
      }
      Ellipsis(_) | Attribute(_) => ()
    }
  }
}

///|
fn dedup_locations(locs : Array[LspLocation]) -> Array[LspLocation] {
  let out : Array[LspLocation] = []
  for loc in locs {
    if !out.contains(loc) {
      out.push(loc)
    }
  }
  out
}

///|
/// Computes the module-relative import base & package name for `doc` if it sits
/// inside a `cue.mod` module.
fn module_package_identity_of(
  doc_norm_path : String,
  pkg_name : String?,
  overlay_fs : @modsys.ModuleFs,
  limits : @eval.EvalLimits,
) -> (String, String)? {
  let p = match pkg_name {
    Some(n) => n
    None => return None
  }
  let dir = mod_parent_dir(doc_norm_path).unwrap_or(".")
  let mod_limits : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    eval_limits: limits,
  }
  match @modsys.load_module_manifest(overlay_fs, dir, limits=mod_limits) {
    Ok(Some(m)) => {
      let root = m.root_dir
      let rel = if dir == root {
        ""
      } else {
        let prefix = if root.has_suffix("/") { root } else { "\{root}/" }
        if dir.has_prefix(prefix) {
          let dchars = dir.to_array()
          let pchars = prefix.to_array()
          slice_chars(dchars, pchars.length(), dchars.length())
        } else {
          return None
        }
      }
      let base = if rel.is_empty() {
        m.import_prefix
      } else {
        "\{m.import_prefix}/\{rel}"
      }
      Some((base, p))
    }
    _ => None
  }
}

///|
fn normalize_workspace_roots(workspace_roots : Array[String]) -> Array[String] {
  let eff : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  for r in workspace_roots {
    let nr = mod_normalize_path(r)
    if !nr.is_empty() && !seen.contains(nr) {
      seen[nr] = true
      eff.push(nr)
    }
  }
  eff
}

///|
/// Shared request-lifetime budget for `textDocument/references`, tracking
/// real disk read work across pre-analysis (`analyze_document` +
/// `build_dep_parsed_units`) and workspace BFS scanning, plus deduplicated
/// accepted source bytes. `exhausted` is sticky so callers fail closed
/// (`-32803`) even if an inner `@modsys` call swallows an I/O error.
priv struct RefRequestBudget {
  total_budget : Int64
  per_file_max : Int32
  mut read_work_bytes : Int64
  mut accepted_bytes : Int64
  accepted_paths : Map[String, Bool]
  mut exhausted : Bool
}

///|
fn RefRequestBudget::new(limits : @eval.EvalLimits) -> RefRequestBudget {
  let per_file_max : Int32 = if limits.max_source_bytes <= 0 {
    0
  } else {
    limits.max_source_bytes
  }
  {
    total_budget: adv_effective_total_budget(limits),
    per_file_max,
    read_work_bytes: 0L,
    accepted_bytes: 0L,
    accepted_paths: Map([]),
    exhausted: false,
  }
}

///|
fn RefRequestBudget::accept_unit(
  self : RefRequestBudget,
  norm_path : String,
  source : String,
) -> Bool {
  let norm = mod_normalize_path(norm_path)
  if self.accepted_paths.contains(norm) {
    return true
  }
  let u8 = adv_utf8_byte_len(source).to_int64()
  if u8 > self.per_file_max.to_int64() ||
    self.accepted_bytes + u8 > self.total_budget {
    self.exhausted = true
    return false
  }
  self.accepted_bytes += u8
  self.accepted_paths.set(norm, true)
  true
}

///|
fn path_base_name(norm_path : String) -> String {
  let (_, segs) = adv_split_segments(norm_path)
  if segs.is_empty() {
    norm_path
  } else {
    segs[segs.length() - 1]
  }
}

///|
/// Single-layer FS wrapper for `textDocument/references` enforcing both:
/// 1. Strict `workspace_roots` confinement (when roots are empty, preserves
///    standalone mode; when target is outside explicit roots, restricts
///    `list_dir` to `target_dir` only and `read_file`/`path_kind` to
///    `target_norm` and same-dir `.cue` sibling files, never child subdirs or
///    non-CUE files);
/// 2. Request-wide `read_work_bytes` accounting against `budget.total_budget`
///    across `analyze_document`, `build_dep_parsed_units`, and workspace BFS.
fn wrap_backing_fs_for_refs(
  backing_fs : @modsys.ModuleFs?,
  workspace_roots : Array[String],
  target_norm_path : String,
  budget : RefRequestBudget,
) -> @modsys.ModuleFs? {
  let fs = match backing_fs {
    Some(f) => f
    None => return None
  }
  let eff_roots = normalize_workspace_roots(workspace_roots)
  let has_roots = !eff_roots.is_empty()
  let target_norm = mod_normalize_path(target_norm_path)
  let target_dir = mod_parent_dir(target_norm).unwrap_or(".")
  let target_in_roots = !has_roots ||
    is_in_explicit_workspace(target_norm, eff_roots)
  let is_same_dir_cue = fn(norm : String) -> Bool {
    match mod_parent_dir(norm) {
      Some(pd) =>
        pd == target_dir && adv_is_cue_file_entry(path_base_name(norm))
      None => false
    }
  }
  let allow_read = fn(raw_path : String) -> Bool {
    if !has_roots {
      return true
    }
    let norm = mod_normalize_path(raw_path)
    if is_in_explicit_workspace(norm, eff_roots) {
      return true
    }
    if !target_in_roots {
      return norm == target_norm || is_same_dir_cue(norm)
    }
    false
  }
  let allow_list = fn(raw_path : String) -> Bool {
    if !has_roots {
      return true
    }
    let norm = mod_normalize_path(raw_path)
    if is_in_explicit_workspace(norm, eff_roots) {
      return true
    }
    if !target_in_roots {
      return norm == target_dir
    }
    false
  }
  let allow_kind = fn(raw_path : String) -> Bool {
    if !has_roots {
      return true
    }
    let norm = mod_normalize_path(raw_path)
    if is_in_explicit_workspace(norm, eff_roots) {
      return true
    }
    if !target_in_roots {
      return norm == target_norm || norm == target_dir || is_same_dir_cue(norm)
    }
    false
  }
  Some({
    read_file: fn(path, max_bytes) {
      if !allow_read(path) {
        return Err(
          PathEscape("path outside authorized workspace roots: '\{path}'"),
        )
      }
      if budget.exhausted {
        return Err(
          TooLarge(
            clamp_i64_to_i32(budget.read_work_bytes),
            clamp_i64_to_i32(budget.total_budget),
          ),
        )
      }
      let rem_work = budget.total_budget - budget.read_work_bytes
      if rem_work <= 0L {
        budget.exhausted = true
        return Err(
          TooLarge(
            clamp_i64_to_i32(budget.read_work_bytes),
            clamp_i64_to_i32(budget.total_budget),
          ),
        )
      }
      let eff_max : Int32 = if max_bytes <= 0 {
        max_bytes
      } else {
        let cap_i64 = if rem_work + 1L < max_bytes.to_int64() {
          rem_work + 1L
        } else {
          max_bytes.to_int64()
        }
        clamp_i64_to_i32(cap_i64)
      }
      match (fs.read_file)(path, eff_max) {
        Ok(src) => {
          let u8 = adv_utf8_byte_len(src).to_int64()
          budget.read_work_bytes += u8
          if budget.read_work_bytes > budget.total_budget {
            budget.exhausted = true
            Err(
              TooLarge(
                clamp_i64_to_i32(budget.read_work_bytes),
                clamp_i64_to_i32(budget.total_budget),
              ),
            )
          } else {
            Ok(src)
          }
        }
        Err(TooLarge(a, b)) => {
          let charge = if eff_max > 0 { eff_max.to_int64() } else { 0L }
          budget.read_work_bytes += charge
          if eff_max < max_bytes ||
            budget.read_work_bytes >= budget.total_budget {
            budget.exhausted = true
          }
          Err(TooLarge(a, b))
        }
        Err(NotFound(m)) => Err(NotFound(m))
        Err(other) => {
          let charge = if eff_max > 0 { eff_max.to_int64() } else { 0L }
          budget.read_work_bytes += charge
          if budget.read_work_bytes >= budget.total_budget {
            budget.exhausted = true
          }
          Err(other)
        }
      }
    },
    list_dir: fn(path, max_entries) {
      if !allow_list(path) {
        return Err(
          PathEscape("path outside authorized workspace roots: '\{path}'"),
        )
      }
      (fs.list_dir)(path, max_entries)
    },
    path_kind: fn(path) {
      if allow_kind(path) {
        (fs.path_kind)(path)
      } else {
        Ok(Missing)
      }
    },
  })
}

///|
/// Collects all workspace CUE files (open docs + disk files under target's
/// enclosing module root) for cross-package `references`, strictly sharing the
/// request-wide `RefRequestBudget` and already-confined `budgeted_fs`.
fn collect_workspace_units_bounded(
  target_doc : OpenDoc,
  docs : Array[OpenDoc],
  budgeted_fs : @modsys.ModuleFs?,
  analyzed : AnalyzedPackage,
  workspace_roots : Array[String],
  limits : @eval.EvalLimits,
  budget : RefRequestBudget,
) -> (Array[ParsedDocUnit], Bool) {
  if budget.exhausted {
    return ([], true)
  }
  let eff_roots = normalize_workspace_roots(workspace_roots)
  let target_dir = mod_parent_dir(target_doc.norm_path).unwrap_or(".")
  let target_in_roots = eff_roots.is_empty() ||
    is_in_explicit_workspace(target_doc.norm_path, eff_roots)
  let seen_norm : Map[String, Bool] = Map([])
  let out : Array[ParsedDocUnit] = []
  let mut truncated = false

  // Charge deduplicated accepted bytes for pkg_units AND dep_units from pre-analysis
  for pu in analyzed.pkg_units {
    let norm = mod_normalize_path(pu.norm_path)
    if !budget.accept_unit(norm, pu.source) {
      truncated = true
      break
    }
    if !seen_norm.contains(norm) {
      seen_norm.set(norm, true)
      out.push(pu)
    }
  }
  if !truncated {
    for dep_entry in analyzed.dep_units {
      for du in dep_entry.2 {
        let norm = mod_normalize_path(du.norm_path)
        if !budget.accept_unit(norm, du.source) {
          truncated = true
          break
        }
      }
      if truncated {
        break
      }
    }
  }
  if truncated || budget.exhausted {
    return (out, true)
  }

  let overlay_fs = build_overlay_fs(docs, budgeted_fs)
  let mod_limits : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    eval_limits: limits,
  }
  let dir_mod_root_cache : Map[String, String?] = Map([])
  let cached_module_root = fn(dir : String) -> String? {
    let nd = mod_normalize_path(dir)
    match dir_mod_root_cache.get(nd) {
      Some(cached) => cached
      None => {
        let found : String? = match @modsys.find_module_root(overlay_fs, nd) {
          Ok(Some(r)) => {
            let nr = mod_normalize_path(r)
            if eff_roots.is_empty() || is_in_explicit_workspace(nr, eff_roots) {
              Some(nr)
            } else {
              None
            }
          }
          _ => None
        }
        dir_mod_root_cache.set(nd, found)
        found
      }
    }
  }

  // Determine the target document's module root FIRST so open documents from
  // other roots or separate modules with the same import prefix are never mixed in.
  let mod_root : String? = if target_in_roots {
    cached_module_root(target_dir)
  } else {
    None
  }
  if budget.exhausted {
    return (out, true)
  }

  for doc in docs {
    let norm = mod_normalize_path(doc.norm_path)
    if seen_norm.contains(norm) {
      continue
    }
    let doc_dir = mod_parent_dir(norm).unwrap_or(".")
    let eligible = match mod_root {
      Some(target_root) =>
        (eff_roots.is_empty() || is_in_explicit_workspace(norm, eff_roots)) &&
        cached_module_root(doc_dir) == Some(target_root)
      None => doc_dir == target_dir
    }
    if budget.exhausted {
      return (out, true)
    }
    if !eligible {
      continue
    }
    if !budget.accept_unit(norm, doc.text) {
      truncated = true
      break
    }
    match build_parsed_doc_unit(doc.uri, norm, doc.text) {
      Ok(pu) => {
        seen_norm.set(norm, true)
        out.push(pu)
      }
      Err(_) => ()
    }
  }
  if truncated || budget.exhausted || !target_in_roots {
    return (out, truncated || budget.exhausted)
  }

  match mod_root {
    Some(root) => {
      let queue : Array[String] = [root]
      let mut q_head : Int32 = 0
      let visited_dirs : Map[String, Bool] = Map([])
      let mut dirs_scanned : Int32 = 0
      let mut files_scanned : Int32 = 0
      while q_head < queue.length() && !truncated && !budget.exhausted {
        if dirs_scanned >= ADV_MAX_SCAN_DIRS {
          truncated = true
          break
        }
        let dir = queue[q_head]
        q_head += 1
        if visited_dirs.contains(dir) {
          continue
        }
        if !eff_roots.is_empty() && !is_in_explicit_workspace(dir, eff_roots) {
          continue
        }
        // Skip nested separate modules beneath `root`, matching `@modsys.find_module_root`:
        // only a `cue.mod` directory with `module.cue` regular file starts a new module;
        // a `cue.mod` dir without `module.cue` stays part of `root`, while abnormal
        // symlink/special/error boundaries are skipped conservatively.
        if dir != root {
          let nested_cue_mod = if dir.has_suffix("/") {
            "\{dir}cue.mod"
          } else {
            "\{dir}/cue.mod"
          }
          match (overlay_fs.path_kind)(nested_cue_mod) {
            Ok(SymlinkOrSpecial) | Err(_) => continue
            Ok(Dir) =>
              match (overlay_fs.path_kind)("\{nested_cue_mod}/module.cue") {
                Ok(Missing) => ()
                Ok(File) | Ok(Dir) | Ok(SymlinkOrSpecial) | Err(_) => continue
              }
            Ok(Missing) | Ok(File) => ()
          }
        }
        visited_dirs.set(dir, true)
        dirs_scanned += 1
        match (overlay_fs.list_dir)(dir, mod_limits.max_dir_entries) {
          Ok(entries) =>
            for entry in entries {
              if truncated || budget.exhausted {
                break
              }
              if adv_should_skip_scan_dir(entry) {
                continue
              }
              let full = if dir == "." {
                entry
              } else if dir.has_suffix("/") {
                "\{dir}\{entry}"
              } else {
                "\{dir}/\{entry}"
              }
              let norm = mod_normalize_path(full)
              if !eff_roots.is_empty() &&
                !is_in_explicit_workspace(norm, eff_roots) {
                continue
              }
              match (overlay_fs.path_kind)(full) {
                Ok(Dir) =>
                  if !visited_dirs.contains(norm) {
                    if queue.length() >= ADV_MAX_SCAN_DIRS {
                      truncated = true
                      break
                    }
                    queue.push(norm)
                  }
                Ok(File) if adv_is_cue_file_entry(entry) => {
                  if seen_norm.contains(norm) {
                    continue
                  }
                  if files_scanned >= mod_limits.max_files {
                    truncated = true
                    break
                  }
                  let rem_acc = budget.total_budget - budget.accepted_bytes
                  let rem_work = budget.total_budget - budget.read_work_bytes
                  if rem_acc <= 0L || rem_work <= 0L {
                    budget.exhausted = true
                    truncated = true
                    break
                  }
                  let rem_cap = if rem_acc < rem_work {
                    rem_acc
                  } else {
                    rem_work
                  }
                  let read_limit_i64 = if rem_cap + 1L <
                    budget.per_file_max.to_int64() {
                    rem_cap + 1L
                  } else {
                    budget.per_file_max.to_int64()
                  }
                  let read_limit = clamp_i64_to_i32(read_limit_i64)
                  files_scanned += 1
                  match (overlay_fs.read_file)(full, read_limit) {
                    Ok(src) => {
                      if budget.exhausted || !budget.accept_unit(norm, src) {
                        truncated = true
                        break
                      }
                      match
                        build_parsed_doc_unit(
                          resolve_uri_for_path(docs, full),
                          norm,
                          src,
                        ) {
                        Ok(pu) => {
                          seen_norm.set(norm, true)
                          out.push(pu)
                        }
                        Err(_) => ()
                      }
                    }
                    Err(TooLarge(_, _)) => {
                      budget.exhausted = true
                      truncated = true
                      break
                    }
                    Err(_) =>
                      if budget.exhausted {
                        truncated = true
                        break
                      }
                  }
                }
                _ => ()
              }
            }
          Err(TooLarge(_, _)) => truncated = true
          Err(_) => ()
        }
      }
    }
    None => ()
  }
  (out, truncated || budget.exhausted)
}

///|
/// Resolves `textDocument/definition` locations for `pos` in `doc`.
pub fn definition_at_position(
  doc : OpenDoc,
  analyzed : AnalyzedPackage,
  pos : LspPosition,
) -> Array[LspLocation] {
  let unit = match analyzed.target_unit {
    Some(u) => u
    None => return []
  }
  let offset = doc.line_index.position_to_offset(pos)
  let pkg_decls = collect_package_decls(analyzed.pkg_units)
  let out : Array[LspLocation] = []
  match find_cursor_target(unit, offset) {
    None => ()
    Some(TargetImport(imp)) =>
      if !imp.is_stdlib {
        match find_matching_dep_units(analyzed, imp) {
          Some((_, dep_files)) if !dep_files.is_empty() => {
            let first = dep_files[0]
            let sp = match first.ast.package_clause {
              Some(pc) => pc.span
              None => first.ast.span
            }
            out.push({
              uri: first.uri,
              range: first.line_index.span_to_range(sp),
            })
          }
          _ => ()
        }
      }
    Some(TargetFieldLabel(path, _, kind, _, span)) => {
      let matches = pkg_decls.filter(fn(d) { d.path == path && d.kind == kind })
      for m in matches {
        out.push({
          uri: m.unit.uri,
          range: m.unit.line_index.span_to_range(m.label_span),
        })
      }
      if out.is_empty() {
        out.push({ uri: doc.uri, range: doc.line_index.span_to_range(span), })
      }
    }
    Some(TargetLetDecl(_, _, span)) =>
      out.push({ uri: doc.uri, range: doc.line_index.span_to_range(span), })
    Some(TargetIdent(scope_path, name, kind)) => {
      match find_import_by_alias(unit, name) {
        Some(imp) if kind == Regular => {
          if !imp.is_stdlib {
            match find_matching_dep_units(analyzed, imp) {
              Some((_, dep_files)) if !dep_files.is_empty() => {
                let first = dep_files[0]
                let sp = match first.ast.package_clause {
                  Some(pc) => pc.span
                  None => first.ast.span
                }
                out.push({
                  uri: first.uri,
                  range: first.line_index.span_to_range(sp),
                })
                return dedup_locations(out)
              }
              _ => ()
            }
          }
          out.push({
            uri: doc.uri,
            range: doc.line_index.span_to_range(imp.span),
          })
          return dedup_locations(out)
        }
        _ => ()
      }
      let resolved = resolve_local_decl(pkg_decls, scope_path, name, kind)
      for r in resolved {
        out.push({
          uri: r.unit.uri,
          range: r.unit.line_index.span_to_range(r.label_span),
        })
      }
    }
    Some(TargetSelector(scope_path, base, mem_name, kind)) => {
      match base {
        Ident(alias_name, Regular, _) =>
          match find_import_by_alias(unit, alias_name) {
            Some(imp) => {
              if !imp.is_stdlib {
                match find_matching_dep_units(analyzed, imp) {
                  Some((_, dep_files)) => {
                    let dep_decls = collect_package_decls(dep_files)
                    for d in dep_decls {
                      if d.path == [mem_name] && d.kind == kind {
                        out.push({
                          uri: d.unit.uri,
                          range: d.unit.line_index.span_to_range(d.label_span),
                        })
                      }
                    }
                  }
                  None => ()
                }
              }
              return dedup_locations(out)
            }
            None => ()
          }
        _ => ()
      }
      match extract_selector_chain(base) {
        Some(chain) if !chain.is_empty() => {
          let resolved = resolve_local_decl(
            pkg_decls,
            scope_path,
            chain[0].0,
            chain[0].1,
          )
          if !resolved.is_empty() {
            let full_path = resolved[0].path.copy()
            for i in 1..<chain.length() {
              full_path.push(chain[i].0)
            }
            full_path.push(mem_name)
            for d in pkg_decls {
              if d.path == full_path && d.kind == kind {
                out.push({
                  uri: d.unit.uri,
                  range: d.unit.line_index.span_to_range(d.label_span),
                })
              }
            }
          }
        }
        _ => ()
      }
    }
  }
  dedup_locations(out)
}

///|
/// Package-private checked implementation of `textDocument/references` sharing
/// a single request-lifetime `RefRequestBudget` and `budgeted_fs` wrapper
/// across pre-analysis, dependency resolution, and workspace scanning.
fn references_at_position_checked(
  doc : OpenDoc,
  docs : Array[OpenDoc],
  budgeted_fs : @modsys.ModuleFs?,
  analyzed : AnalyzedPackage,
  pos : LspPosition,
  include_declaration : Bool,
  workspace_roots : Array[String],
  limits : @eval.EvalLimits,
  budget : RefRequestBudget,
) -> Result[Array[LspLocation], LspRequestError] {
  if budget.exhausted {
    return Err(
      adv_err(
        RequestFailed,
        "references workspace scan exceeded resource budget",
      ),
    )
  }
  let unit = match analyzed.target_unit {
    Some(u) => u
    None => return Ok([])
  }
  let offset = doc.line_index.position_to_offset(pos)
  let pkg_decls = collect_package_decls(analyzed.pkg_units)
  let overlay_fs = build_overlay_fs(docs, budgeted_fs)
  let out : Array[LspLocation] = []
  match find_cursor_target(unit, offset) {
    None => ()
    Some(TargetImport(_)) => ()
    Some(TargetLetDecl(scope_path, name, _)) => {
      let target_path = scope_path.copy()
      target_path.push(name)
      let res = resolve_local_decl(pkg_decls, scope_path, name, Regular)
      if include_declaration {
        for r in res {
          if r.is_let {
            out.push({
              uri: r.unit.uri,
              range: r.unit.line_index.span_to_range(r.label_span),
            })
          }
        }
      }
      collect_expr_refs_in_decls(
        unit,
        analyzed,
        pkg_decls,
        [],
        unit.ast.decls,
        SamePkgSymbol(target_path, Regular, true),
        out,
      )
    }
    Some(TargetFieldLabel(path, name, kind, _, _)) => {
      if include_declaration {
        for d in pkg_decls {
          if d.path == path && d.kind == kind {
            out.push({
              uri: d.unit.uri,
              range: d.unit.line_index.span_to_range(d.label_span),
            })
          }
        }
      }
      for pu in analyzed.pkg_units {
        collect_expr_refs_in_decls(
          pu,
          analyzed,
          pkg_decls,
          [],
          pu.ast.decls,
          SamePkgSymbol(path, kind, false),
          out,
        )
      }
      if path.length() == 1 && (kind == Regular || kind == Def) {
        let pkg_name = match unit.ast.package_clause {
          Some(pc) => Some(pc.name)
          None => None
        }
        match
          module_package_identity_of(
            doc.norm_path,
            pkg_name,
            overlay_fs,
            limits,
          ) {
          Some((base_imp, p_name)) => {
            let (ws_units, truncated) = collect_workspace_units_bounded(
              doc, docs, budgeted_fs, analyzed, workspace_roots, limits, budget,
            )
            if truncated || budget.exhausted {
              return Err(
                adv_err(
                  RequestFailed,
                  "references workspace scan exceeded resource budget",
                ),
              )
            }
            let cross_key = CrossPkgSymbol(base_imp, p_name, name, kind)
            for wu in ws_units {
              collect_expr_refs_in_decls(
                wu,
                analyzed,
                [],
                [],
                wu.ast.decls,
                cross_key,
                out,
              )
            }
          }
          None =>
            if budget.exhausted {
              return Err(
                adv_err(
                  RequestFailed,
                  "references workspace scan exceeded resource budget",
                ),
              )
            }
        }
      }
    }
    Some(TargetIdent(scope_path, name, kind)) => {
      let resolved = resolve_local_decl(pkg_decls, scope_path, name, kind)
      if !resolved.is_empty() {
        let target_path = resolved[0].path
        let is_let = resolved[0].is_let
        if include_declaration {
          for r in resolved {
            out.push({
              uri: r.unit.uri,
              range: r.unit.line_index.span_to_range(r.label_span),
            })
          }
        }
        for pu in analyzed.pkg_units {
          collect_expr_refs_in_decls(
            pu,
            analyzed,
            pkg_decls,
            [],
            pu.ast.decls,
            SamePkgSymbol(target_path, kind, is_let),
            out,
          )
        }
        if !is_let &&
          target_path.length() == 1 &&
          (kind == Regular || kind == Def) {
          let pkg_name = match unit.ast.package_clause {
            Some(pc) => Some(pc.name)
            None => None
          }
          match
            module_package_identity_of(
              doc.norm_path,
              pkg_name,
              overlay_fs,
              limits,
            ) {
            Some((base_imp, p_name)) => {
              let (ws_units, truncated) = collect_workspace_units_bounded(
                doc, docs, budgeted_fs, analyzed, workspace_roots, limits, budget,
              )
              if truncated || budget.exhausted {
                return Err(
                  adv_err(
                    RequestFailed,
                    "references workspace scan exceeded resource budget",
                  ),
                )
              }
              let cross_key = CrossPkgSymbol(base_imp, p_name, name, kind)
              for wu in ws_units {
                collect_expr_refs_in_decls(
                  wu,
                  analyzed,
                  [],
                  [],
                  wu.ast.decls,
                  cross_key,
                  out,
                )
              }
            }
            None =>
              if budget.exhausted {
                return Err(
                  adv_err(
                    RequestFailed,
                    "references workspace scan exceeded resource budget",
                  ),
                )
              }
          }
        }
      }
    }
    Some(TargetSelector(scope_path, base, mem_name, kind)) => {
      let mut handled_cross = false
      match base {
        Ident(alias_name, Regular, _) =>
          match find_import_by_alias(unit, alias_name) {
            Some(imp) => {
              handled_cross = true
              if !imp.is_stdlib {
                if include_declaration {
                  match find_matching_dep_units(analyzed, imp) {
                    Some((_, dep_files)) =>
                      for d in collect_package_decls(dep_files) {
                        if d.path == [mem_name] && d.kind == kind {
                          out.push({
                            uri: d.unit.uri,
                            range: d.unit.line_index.span_to_range(d.label_span),
                          })
                        }
                      }
                    None => ()
                  }
                }
                let (ws_units, truncated) = collect_workspace_units_bounded(
                  doc, docs, budgeted_fs, analyzed, workspace_roots, limits, budget,
                )
                if truncated || budget.exhausted {
                  return Err(
                    adv_err(
                      RequestFailed,
                      "references workspace scan exceeded resource budget",
                    ),
                  )
                }
                let cross_key = CrossPkgSymbol(
                  imp.base_path,
                  imp.pkg_name,
                  mem_name,
                  kind,
                )
                for wu in ws_units {
                  collect_expr_refs_in_decls(
                    wu,
                    analyzed,
                    [],
                    [],
                    wu.ast.decls,
                    cross_key,
                    out,
                  )
                }
              }
            }
            None => ()
          }
        _ => ()
      }
      if !handled_cross {
        match extract_selector_chain(base) {
          Some(chain) if !chain.is_empty() => {
            let resolved = resolve_local_decl(
              pkg_decls,
              scope_path,
              chain[0].0,
              chain[0].1,
            )
            if !resolved.is_empty() {
              let full_path = resolved[0].path.copy()
              for i in 1..<chain.length() {
                full_path.push(chain[i].0)
              }
              full_path.push(mem_name)
              if include_declaration {
                for d in pkg_decls {
                  if d.path == full_path && d.kind == kind {
                    out.push({
                      uri: d.unit.uri,
                      range: d.unit.line_index.span_to_range(d.label_span),
                    })
                  }
                }
              }
              for pu in analyzed.pkg_units {
                collect_expr_refs_in_decls(
                  pu,
                  analyzed,
                  pkg_decls,
                  [],
                  pu.ast.decls,
                  SamePkgSymbol(full_path, kind, false),
                  out,
                )
              }
            }
          }
          _ => ()
        }
      }
    }
  }
  if budget.exhausted {
    return Err(
      adv_err(
        RequestFailed,
        "references workspace scan exceeded resource budget",
      ),
    )
  }
  Ok(dedup_locations(out))
}

///|
/// Resolves `textDocument/references` locations for `pos` in `doc`.
pub fn references_at_position(
  doc : OpenDoc,
  docs : Array[OpenDoc],
  backing_fs : @modsys.ModuleFs?,
  analyzed : AnalyzedPackage,
  pos : LspPosition,
  include_declaration : Bool,
  limits : @eval.EvalLimits,
) -> Array[LspLocation] {
  let budget = RefRequestBudget::new(limits)
  let budgeted_fs = wrap_backing_fs_for_refs(
    backing_fs,
    [],
    doc.norm_path,
    budget,
  )
  match
    references_at_position_checked(
      doc,
      docs,
      budgeted_fs,
      analyzed,
      pos,
      include_declaration,
      [],
      limits,
      budget,
    ) {
    Ok(locs) => locs
    Err(_) => []
  }
}

///|
fn is_cue_ident_char(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') ||
  (ch >= 'A' && ch <= 'Z') ||
  (ch >= '0' && ch <= '9') ||
  ch == '_' ||
  ch == '#' ||
  ch == '$'
}

///|
/// Extracts `(dot_prefix_opt, typed_word)` immediately before `offset` in `source`.
fn completion_prefix_before(
  source : String,
  offset : Int32,
) -> (Array[String], String) {
  let bytes_limit = offset
  let chars : Array[Char] = []
  let mut utf8_acc : Int32 = 0
  for ch in source {
    let clen = utf8_len_of_codepoint(ch.to_int())
    if utf8_acc + clen > bytes_limit {
      break
    }
    chars.push(ch)
    utf8_acc += clen
  }
  let mut i = chars.length() - 1
  while i >= 0 && is_cue_ident_char(chars[i]) {
    i -= 1
  }
  let typed = slice_chars(chars, i + 1, chars.length())
  let chain : Array[String] = []
  while i >= 0 && chars[i] == '.' {
    let end_seg = i
    i -= 1
    let mut start_seg = i
    while start_seg >= 0 && is_cue_ident_char(chars[start_seg]) {
      start_seg -= 1
    }
    let seg = slice_chars(chars, start_seg + 1, end_seg)
    if seg.is_empty() {
      break
    }
    chain.push(seg)
    i = start_seg
  }
  let ordered : Array[String] = []
  let mut j = chain.length() - 1
  while j >= 0 {
    ordered.push(chain[j])
    j -= 1
  }
  (ordered, typed)
}

///|
/// Finds the enclosing struct path `(path, existing_field_names)` at `offset`.
fn find_enclosing_struct_in_decls(
  cur_path : Array[String],
  decls : Array[@syntax.Decl],
  offset : Int32,
) -> (Array[String], Array[String])? {
  let existing : Array[String] = []
  for d in decls {
    match d {
      Field(labels, _, _, _) if !labels.is_empty() =>
        match field_label_static_name(labels[0]) {
          Some((name, _)) => existing.push(name)
          None => ()
        }
      _ => ()
    }
  }
  for d in decls {
    if !span_contains_offset_inclusive(d.span(), offset) {
      continue
    }
    match d {
      Field(labels, expr, _, _) => {
        let next_path = cur_path.copy()
        for fl in labels {
          match field_label_static_name(fl) {
            Some((name, _)) => next_path.push(name)
            None => ()
          }
        }
        match find_enclosing_struct_in_expr(next_path, expr, offset) {
          Some(found) => return Some(found)
          None => ()
        }
      }
      Embed(expr, _, _) =>
        match find_enclosing_struct_in_expr(cur_path, expr, offset) {
          Some(found) => return Some(found)
          None => ()
        }
      Comprehension(_, body, _) =>
        match find_enclosing_struct_in_decls(cur_path, body, offset) {
          Some(found) => return Some(found)
          None => ()
        }
      _ => ()
    }
  }
  None
}

///|
fn find_enclosing_struct_in_expr(
  cur_path : Array[String],
  expr : @syntax.Expr,
  offset : Int32,
) -> (Array[String], Array[String])? {
  if !span_contains_offset_inclusive(expr.span(), offset) {
    return None
  }
  match expr {
    Struct(decls, _) =>
      match find_enclosing_struct_in_decls(cur_path, decls, offset) {
        Some(deeper) => Some(deeper)
        None => {
          let existing : Array[String] = []
          for d in decls {
            match d {
              Field(labels, _, _, _) if !labels.is_empty() =>
                match field_label_static_name(labels[0]) {
                  Some((name, _)) => existing.push(name)
                  None => ()
                }
              _ => ()
            }
          }
          Some((cur_path.copy(), existing))
        }
      }
    Binary(_, l, r, _) =>
      match find_enclosing_struct_in_expr(cur_path, l, offset) {
        Some(found) => Some(found)
        None => find_enclosing_struct_in_expr(cur_path, r, offset)
      }
    Paren(inner, _) | Unary(_, inner, _) | Alias(_, inner, _) =>
      find_enclosing_struct_in_expr(cur_path, inner, offset)
    _ => None
  }
}

///|
fn infer_enclosing_struct_via_tokens(
  source : String,
  offset : Int32,
) -> (Array[String], Array[String])? {
  let tokens = match @syntax.tokenize(source) {
    Ok(toks) => toks
    Err(_) => return None
  }
  let brace_stack : Array[(Array[String], Array[String])] = []
  let mut cur_fields : Array[String] = []
  let mut last_label : String? = None
  let mut expecting_struct = false
  let mut i : Int32 = 0
  while i < tokens.length() {
    let tok = tokens[i]
    if tok.kind == Eof || tok.span.start.offset >= offset {
      break
    }
    match tok.kind {
      Ident(s) | DefIdent(s) | HiddenIdent(s) | HiddenDefIdent(s) =>
        if i + 1 < tokens.length() {
          let next_k = tokens[i + 1].kind
          if next_k == Colon || next_k == Question || next_k == Bang {
            last_label = Some(s)
            expecting_struct = true
            if !cur_fields.contains(s) {
              cur_fields.push(s)
            }
          }
        }
      LBrace => {
        let base_path = if brace_stack.is_empty() {
          []
        } else {
          brace_stack[brace_stack.length() - 1].0.copy()
        }
        if expecting_struct {
          match last_label {
            Some(lbl) => base_path.push(lbl)
            None => ()
          }
        }
        brace_stack.push((base_path, cur_fields))
        cur_fields = []
        last_label = None
        expecting_struct = false
      }
      RBrace =>
        if !brace_stack.is_empty() {
          let (_, prev_fields) = brace_stack.pop().unwrap()
          cur_fields = prev_fields
          last_label = None
          expecting_struct = false
        }
      Comma => {
        last_label = None
        expecting_struct = false
      }
      _ => ()
    }
    i += 1
  }
  if brace_stack.is_empty() {
    None
  } else {
    Some((brace_stack[brace_stack.length() - 1].0, cur_fields))
  }
}

///|
fn add_completion_if_absent(
  items : Array[LspCompletionItem],
  seen : Map[String, Bool],
  item : LspCompletionItem,
) -> Unit {
  if !seen.contains(item.label) {
    seen.set(item.label, true)
    items.push(item)
  }
}

///|
fn struct_field_completion_items(
  s : @eval.StructValue,
  existing : Array[String],
  typed : String,
  items : Array[LspCompletionItem],
  seen : Map[String, Bool],
) -> Unit {
  for f in s.fields {
    if (f.kind == Hidden || f.kind == HiddenDef) && !typed.has_prefix("_") {
      continue
    }
    if existing.contains(f.name) {
      continue
    }
    let val_str = @codec.format_value(f.value)
    let (marker, prio) = match f.constraint {
      Required => ("! ", "0_req_")
      Optional => ("? ", "1_opt_")
      Normal => ("", "2_fld_")
    }
    let detail = "\{marker}\{val_str}"
    add_completion_if_absent(items, seen, {
      label: f.name,
      kind: if f.kind == Def || f.kind == HiddenDef {
        22
      } else {
        5
      }, // Struct / Field
      detail,
      documentation: "",
      insert_text: "\{f.name}: ",
      sort_text: prio + f.name,
    })
  }
}

///|
/// Computes context-aware `textDocument/completion` items at `pos` in `doc`.
pub fn completions_at_position(
  doc : OpenDoc,
  analyzed : AnalyzedPackage,
  pos : LspPosition,
  limits : @eval.EvalLimits,
) -> Array[LspCompletionItem] {
  let offset = doc.line_index.position_to_offset(pos)
  let (chain, typed) = completion_prefix_before(doc.text, offset)
  let items : Array[LspCompletionItem] = []
  let seen : Map[String, Bool] = Map([])
  // Recover imports even when current buffer is mid-edit by checking parsed unit or tokens
  let imports : Array[ImportBinding] = match analyzed.target_unit {
    Some(u) => u.imports
    None => analyzed.fallback_imports
  }
  if !chain.is_empty() {
    let head = chain[0]
    if chain.length() == 2 {
      for imp in imports {
        if imp.alias_name == head && imp.is_stdlib {
          for entry in stdlib_nested_entries_for_path(imp.base_path, chain[1]) {
            if typed.is_empty() || entry.name.has_prefix(typed) {
              add_completion_if_absent(items, seen, {
                label: entry.name,
                kind: entry.kind,
                detail: entry.detail,
                documentation: entry.doc,
                insert_text: entry.name,
                sort_text: "0_std_" + entry.name,
              })
            }
          }
          return items
        }
      }
    }
    if chain.length() == 1 {
      for imp in imports {
        if imp.alias_name == head {
          if imp.is_stdlib {
            for entry in stdlib_entries_for_package(imp.base_path) {
              if typed.is_empty() || entry.name.has_prefix(typed) {
                add_completion_if_absent(items, seen, {
                  label: entry.name,
                  kind: entry.kind,
                  detail: entry.detail,
                  documentation: entry.doc,
                  insert_text: entry.name,
                  sort_text: "0_std_" + entry.name,
                })
              }
            }
            return items
          }
          match find_matching_dep_units(analyzed, imp) {
            Some((imp_path, dep_files)) => {
              let dep_val = eval_dep_package_value(analyzed, imp_path, limits)
              match dep_val {
                Some(Struct(s)) =>
                  struct_field_completion_items(s, [], typed, items, seen)
                _ => ()
              }
              for d in collect_package_decls(dep_files) {
                if d.path.length() == 1 && (d.kind == Regular || d.kind == Def) {
                  if typed.is_empty() || d.name.has_prefix(typed) {
                    add_completion_if_absent(items, seen, {
                      label: d.name,
                      kind: if d.kind == Def {
                        22
                      } else {
                        5
                      },
                      detail: if d.kind == Def {
                        "definition"
                      } else {
                        "field"
                      },
                      documentation: d.doc_comment,
                      insert_text: d.name,
                      sort_text: "0_pkg_" + d.name,
                    })
                  }
                }
              }
              return items
            }
            None => ()
          }
        }
      }
    }
    // Member completion on an evaluated struct path
    match lookup_eval_path(analyzed.eval_value, chain) {
      Some((val, _)) =>
        match unwrap_constrained_val(val) {
          Struct(s) => struct_field_completion_items(s, [], typed, items, seen)
          _ => ()
        }
      None => ()
    }
    return items
  }
  // 1. Schema unfilled fields inside enclosing struct literal
  let enclosing : (Array[String], Array[String])? = match analyzed.target_unit {
    Some(u) => find_enclosing_struct_in_decls([], u.ast.decls, offset)
    None => infer_enclosing_struct_via_tokens(doc.text, offset)
  }
  match enclosing {
    Some((struct_path, existing)) =>
      match lookup_eval_path(analyzed.eval_value, struct_path) {
        Some((val, _)) =>
          match unwrap_constrained_val(val) {
            Struct(s) =>
              struct_field_completion_items(s, existing, typed, items, seen)
            _ => ()
          }
        None => ()
      }
    None => ()
  }
  // 2. Package declarations, definitions, lets, and imports
  for d in collect_package_decls(analyzed.pkg_units) {
    if d.path.length() == 1 || d.is_let {
      if typed.is_empty() || d.name.has_prefix(typed) {
        let kind : Int32 = if d.is_let {
          6 // Variable
        } else if d.kind == Def || d.kind == HiddenDef {
          22 // Struct
        } else {
          5 // Field
        }
        add_completion_if_absent(items, seen, {
          label: d.name,
          kind,
          detail: if d.is_let {
            "let binding"
          } else if d.kind == Def {
            "definition"
          } else {
            "field"
          },
          documentation: d.doc_comment,
          insert_text: d.name,
          sort_text: "3_loc_" + d.name,
        })
      }
    }
  }
  for imp in imports {
    if typed.is_empty() || imp.alias_name.has_prefix(typed) {
      add_completion_if_absent(items, seen, {
        label: imp.alias_name,
        kind: 9, // Module
        detail: "import \"\{imp.raw_path}\"",
        documentation: "",
        insert_text: imp.alias_name,
        sort_text: "4_imp_" + imp.alias_name,
      })
    }
  }
  // 3. Supported predeclared types & global builtins
  let builtin_types : Array[(String, String)] = [
    ("string", "predeclared string type"),
    ("bytes", "predeclared bytes type"),
    ("bool", "predeclared boolean type"),
    ("int", "predeclared integer type"),
    ("float", "predeclared floating-point type"),
    ("number", "predeclared number type"),
    ("null", "null value/type"),
    ("uint", "non-negative integer (>=0)"),
    ("uint8", "8-bit unsigned integer (0..255)"),
    ("int8", "8-bit signed integer (-128..127)"),
    ("uint16", "16-bit unsigned integer (0..65535)"),
    ("int16", "16-bit signed integer (-32768..32767)"),
    ("uint32", "32-bit unsigned integer"),
    ("int32", "32-bit signed integer"),
    ("rune", "Unicode code point (0..0x10FFFF)"),
    ("uint64", "64-bit unsigned integer"),
    ("int64", "64-bit signed integer"),
    ("uint128", "128-bit unsigned integer"),
    ("int128", "128-bit signed integer"),
    ("float32", "32-bit IEEE-754 float"),
    ("float64", "64-bit IEEE-754 float"),
  ]
  for pair in builtin_types {
    if typed.is_empty() || pair.0.has_prefix(typed) {
      add_completion_if_absent(items, seen, {
        label: pair.0,
        kind: 14, // Keyword
        detail: pair.1,
        documentation: "",
        insert_text: pair.0,
        sort_text: "5_typ_" + pair.0,
      })
    }
  }
  let global_builtins : Array[(String, String)] = [
    ("close", "close(struct) -> closed struct"),
    ("len", "len(x) -> int"),
    ("and", "and(list) -> unified value"),
    ("or", "or(list) -> disjunction"),
    ("div", "div(a, b) -> int"),
    ("mod", "mod(a, b) -> int"),
    ("quo", "quo(a, b) -> int"),
    ("rem", "rem(a, b) -> int"),
    ("matchN", "matchN(n, patterns) -> validator"),
  ]
  for pair in global_builtins {
    if typed.is_empty() || pair.0.has_prefix(typed) {
      add_completion_if_absent(items, seen, {
        label: pair.0,
        kind: 3, // Function
        detail: pair.1,
        documentation: "",
        insert_text: pair.0,
        sort_text: "6_blt_" + pair.0,
      })
    }
  }
  let keywords : Array[String] = [
    "package", "import", "let", "for", "in", "if", "true", "false",
  ]
  for kw in keywords {
    if typed.is_empty() || kw.has_prefix(typed) {
      add_completion_if_absent(items, seen, {
        label: kw,
        kind: 14, // Keyword
        detail: "CUE keyword",
        documentation: "",
        insert_text: kw,
        sort_text: "7_kw_" + kw,
      })
    }
  }
  items
}

///|
/// Computes `"Trim redundant fields"` result for `doc` if changed AND proof-verified.
pub fn compute_trim_replacement(
  doc : OpenDoc,
  analyzed : AnalyzedPackage,
  limits : @eval.EvalLimits,
) -> String? {
  let readonly_sources : Array[(String, String)] = []
  for pu in analyzed.pkg_units {
    if pu.norm_path != doc.norm_path {
      readonly_sources.push((pu.norm_path, pu.source))
    }
  }
  let opts : @trim.TrimOptions = {
    max_probes: @trim.DEFAULT_MAX_TRIM_PROBES,
    limits,
  }
  let res = if readonly_sources.is_empty() && analyzed.deps.is_empty() {
    match @trim.trim_source(doc.text, path=doc.norm_path, options=opts) {
      Ok(file_res) =>
        if file_res.changed && file_res.proof_verified {
          Some(file_res.trimmed)
        } else {
          None
        }
      Err(_) => None
    }
  } else {
    match
      @trim.trim_sources(
        [(doc.norm_path, doc.text)],
        readonly_sources~,
        package_deps=analyzed.deps,
        options=opts,
      ) {
      Ok(trim_res) =>
        if trim_res.changed &&
          trim_res.proof_verified &&
          !trim_res.files.is_empty() &&
          trim_res.files[0].changed &&
          trim_res.files[0].proof_verified {
          Some(trim_res.files[0].trimmed)
        } else {
          None
        }
      Err(_) => None
    }
  }
  res
}

///|
fn compute_format_replacement_bounded(
  doc : OpenDoc,
  max_output_bytes : Int32,
) -> Result[String?, String] {
  let (_, comments) = match @syntax.tokenize_with_comments(doc.text) {
    Ok(res) => res
    Err(_) => return Ok(None)
  }
  let file = match @syntax.parse_file(doc.text) {
    Ok(f) => f
    Err(_) => return Ok(None)
  }
  match
    @syntax.format_file_with_comments_bounded(file, comments, max_output_bytes) {
    Ok(formatted) =>
      Ok(if formatted != doc.text { Some(formatted) } else { None })
    Err(msg) => Err(msg)
  }
}

///|
/// Computes full-document formatting result when bounded formatting succeeds
/// and changes `doc.text`.
pub fn compute_format_replacement(doc : OpenDoc) -> String? {
  match
    compute_format_replacement_bounded(
      doc,
      @eval.EvalLimits::default().max_output_bytes,
    ) {
    Ok(opt) => opt
    Err(_) => None
  }
}

///|
fn pos_le(a : LspPosition, b : LspPosition) -> Bool {
  a.line < b.line || (a.line == b.line && a.character <= b.character)
}

///|
fn pos_lt(a : LspPosition, b : LspPosition) -> Bool {
  a.line < b.line || (a.line == b.line && a.character < b.character)
}

///|
fn expr_is_hint_worthy(expr : @syntax.Expr) -> Bool {
  match expr {
    Ident(_, _, _)
    | Selector(_, _, _)
    | Binary(_, _, _, _)
    | Call(_, _, _)
    | Index(_, _, _)
    | Slice(_, _, _, _)
    | StringInterp(_, _)
    | BytesInterp(_, _) => true
    Unary(op, inner, _) =>
      match op {
        Default | Neq | Lt | Le | Gt | Ge | Match | NotMatch => true
        Plus | Minus | Not => expr_is_hint_worthy(inner)
      }
    Paren(inner, _) | Alias(_, inner, _) => expr_is_hint_worthy(inner)
    List(elems, tail, _, _) => {
      if tail is Some(_) {
        return true
      }
      for elem in elems {
        match elem {
          Comprehension(_, _, _) => return true
          Expr(e) => if expr_is_hint_worthy(e) { return true }
        }
      }
      false
    }
    Struct(_, _)
    | Null(_)
    | Bool(_, _)
    | Int(_, _)
    | Float(_, _)
    | String(_, _)
    | Bytes(_, _)
    | Bottom(_) => false
  }
}

///|
fn compact_single_line_hint(raw : String, max_chars : Int32) -> String {
  let sb = StringBuilder()
  let mut prev_space = false
  let mut has_output = false
  for ch in raw {
    if ch == '\r' || ch == '\n' || ch == '\t' || ch == ' ' {
      if !prev_space && has_output {
        sb.write_char(' ')
        prev_space = true
      }
    } else {
      sb.write_char(ch)
      has_output = true
      prev_space = false
    }
  }
  let normalized = sb.to_string().trim().to_owned()
  let mut count = 0
  for _ in normalized {
    count += 1
  }
  if count <= max_chars {
    return normalized
  }
  let keep = if max_chars > 3 { max_chars - 3 } else { max_chars }
  let out = StringBuilder()
  let mut i = 0
  for ch in normalized {
    if i >= keep {
      break
    }
    out.write_char(ch)
    i += 1
  }
  out.write_string("...")
  out.to_string()
}

///|
fn format_inlay_hint_label(
  val : @eval.Value,
  limits : @eval.EvalLimits,
) -> String? {
  if val.is_bottom() {
    return None
  }
  match unwrap_constrained_val(val) {
    @eval.Value::Top => return None
    _ => ()
  }
  let budget = @eval.EvalBudget::new(limits)
  let def_val = @eval.resolve_default(
    val,
    budget,
    validator=@builtins.validate_builtin,
  )
  let (prefix, target_val) = if def_val != val && !def_val.is_bottom() {
    ("= ", def_val)
  } else {
    (": ", val)
  }
  let preview_limits : @eval.EvalLimits = {
    ..limits,
    max_output_bytes: if limits.max_output_bytes < 512 {
      limits.max_output_bytes
    } else {
      512
    },
    max_eval_steps: if limits.max_eval_steps < 10000 {
      limits.max_eval_steps
    } else {
      10000
    },
  }
  let preview_budget = @eval.EvalBudget::new(preview_limits)
  let formatted = match
    @codec.format_value_with_budget(target_val, preview_budget) {
    Ok(s) => s
    Err(_) => return None
  }
  match unwrap_constrained_val(target_val) {
    Struct(_) => if formatted.contains("\n") { return None }
    _ => ()
  }
  let compact = compact_single_line_hint(formatted, 48 - prefix.length())
  if compact.is_empty() {
    None
  } else {
    Some(prefix + compact)
  }
}

///|
fn collect_inlay_hints_in_expr(
  unit : ParsedDocUnit,
  eval_root : @eval.Value,
  prefix : Array[String],
  in_def : Bool,
  expr : @syntax.Expr,
  range : LspRange,
  limits : @eval.EvalLimits,
  out : Array[LspInlayHint],
) -> Unit {
  if out.length() >= 200 {
    return
  }
  match expr {
    Struct(decls, _) =>
      collect_inlay_hints_in_decls(
        unit, eval_root, prefix, in_def, decls, range, limits, out,
      )
    Binary(_, l, r, _) => {
      collect_inlay_hints_in_expr(
        unit, eval_root, prefix, in_def, l, range, limits, out,
      )
      collect_inlay_hints_in_expr(
        unit, eval_root, prefix, in_def, r, range, limits, out,
      )
    }
    Paren(inner, _) | Unary(_, inner, _) | Alias(_, inner, _) =>
      collect_inlay_hints_in_expr(
        unit, eval_root, prefix, in_def, inner, range, limits, out,
      )
    _ => ()
  }
}

///|
fn collect_inlay_hints_in_decls(
  unit : ParsedDocUnit,
  eval_root : @eval.Value,
  prefix : Array[String],
  in_def : Bool,
  decls : Array[@syntax.Decl],
  range : LspRange,
  limits : @eval.EvalLimits,
  out : Array[LspInlayHint],
) -> Unit {
  for decl in decls {
    if out.length() >= 200 {
      return
    }
    match decl {
      Field(labels, expr, _, _) => {
        let cur_path = prefix.copy()
        let mut all_static = true
        let mut field_in_def = in_def
        let mut leaf : @syntax.FieldLabel? = None
        for fl in labels {
          match field_label_static_name(fl) {
            Some((name, kind)) => {
              cur_path.push(name)
              match kind {
                Def | HiddenDef => field_in_def = true
                Regular | Hidden => ()
              }
              leaf = Some(fl)
            }
            None => {
              all_static = false
              break
            }
          }
        }
        if all_static && !field_in_def {
          match leaf {
            Some(fl) => {
              let label_range = unit.line_index.span_to_range(fl.label.span())
              if pos_le(range.start, label_range.end) &&
                pos_lt(label_range.end, range.end) &&
                expr_is_hint_worthy(expr) {
                match lookup_eval_path(eval_root, cur_path) {
                  Some((val, _)) =>
                    match format_inlay_hint_label(val, limits) {
                      Some(label) =>
                        out.push({
                          position: label_range.end,
                          label,
                          kind: 1,
                          padding_left: true,
                          padding_right: false,
                        })
                      None => ()
                    }
                  None => ()
                }
              }
            }
            None => ()
          }
          collect_inlay_hints_in_expr(
            unit, eval_root, cur_path, field_in_def, expr, range, limits, out,
          )
        }
      }
      Embed(expr, _, _) =>
        collect_inlay_hints_in_expr(
          unit, eval_root, prefix, in_def, expr, range, limits, out,
        )
      Let(_, _, _) | Comprehension(_, _, _) | Ellipsis(_) | Attribute(_) => ()
    }
  }
}

///|
/// Computes LSP 3.17 inlay hints for evaluated, defaulted, or constrained fields
/// within `range` for `doc`.
pub fn inlay_hints_in_range(
  doc : OpenDoc,
  analyzed : AnalyzedPackage,
  range : LspRange,
  limits : @eval.EvalLimits,
) -> Array[LspInlayHint] {
  let unit = match analyzed.target_unit {
    Some(u) if u.norm_path == doc.norm_path => u
    _ => {
      let mut found : ParsedDocUnit? = None
      for pu in analyzed.pkg_units {
        if pu.norm_path == doc.norm_path {
          found = Some(pu)
          break
        }
      }
      match found {
        Some(u) => u
        None => return []
      }
    }
  }
  let out : Array[LspInlayHint] = []
  collect_inlay_hints_in_decls(
    unit,
    analyzed.eval_value,
    [],
    false,
    unit.ast.decls,
    range,
    limits,
    out,
  )
  out
}
