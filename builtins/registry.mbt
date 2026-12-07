///|
/// Dispatches a CUE stdlib package function call across all 22 supported packages:
/// `strings`, `list`, `math`, `struct`, `regexp`, `strconv`, `path`,
/// `encoding/json`, `encoding/yaml`, `encoding/base64`, `encoding/hex`,
/// `encoding/csv`, `net`, `time`, `crypto/md5`, `crypto/sha1`,
/// `crypto/sha256`, `crypto/sha512`, `crypto/hmac`, `uuid`, `html`, and
/// `math/bits`.
pub fn resolve_call(
  pkg : String,
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match pkg {
    "strings" => eval_strings_call(fn_name, args, budget)
    "list" => eval_list_call(fn_name, args, budget)
    "math" => eval_math_call(fn_name, args, budget)
    "struct" => eval_struct_call(fn_name, args, budget)
    "encoding/json" | "encoding/yaml" | "encoding/base64" | "encoding/hex" =>
      eval_encoding_call(pkg, fn_name, args, budget, validator=validate_builtin)
    "regexp" | "net" | "time" =>
      eval_net_time_regexp_call(pkg, fn_name, args, budget)
    "strconv" => eval_strconv_call(fn_name, args, budget)
    "path" => eval_path_call(fn_name, args, budget)
    "encoding/csv" => eval_csv_call(fn_name, args, budget)
    "crypto/md5"
    | "crypto/sha1"
    | "crypto/sha256"
    | "crypto/sha512"
    | "crypto/hmac" => eval_crypto_call(pkg, fn_name, args, budget)
    "uuid" => eval_uuid_call(fn_name, args, budget)
    "html" => eval_html_call(fn_name, args, budget)
    "math/bits" => eval_bits_call(fn_name, args, budget)
    _ => None
  }
}

///|
/// Dispatches a bare CUE stdlib package member lookup (constants, comparators,
/// and 0-arg validators) across all packages that define member values.
pub fn resolve_value(
  pkg : String,
  member_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match pkg {
    "list" => eval_list_value(member_name, budget)
    "math" => eval_math_value(member_name, budget)
    "regexp" | "net" | "time" =>
      eval_net_time_regexp_value(pkg, member_name, budget)
    "path" => eval_path_value(member_name, budget)
    "encoding/json" => eval_encoding_value(pkg, member_name, budget)
    "strconv" => eval_strconv_value(member_name, budget)
    "crypto/md5"
    | "crypto/sha1"
    | "crypto/sha256"
    | "crypto/sha512"
    | "crypto/hmac" => eval_crypto_value(pkg, member_name, budget)
    "uuid" => eval_uuid_value(member_name, budget)
    _ => None
  }
}

///|
/// Evaluates a deferred builtin validator constraint against `candidate` across
/// all supported CUE stdlib packages.
pub fn validate_builtin(
  pkg : String,
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  match pkg {
    "strings" => validate_strings_builtin(fn_name, args, candidate, budget)
    "list" => validate_list_builtin(fn_name, args, candidate, budget)
    "math" => validate_math_builtin(fn_name, args, candidate, budget)
    "struct" => validate_struct_builtin(fn_name, args, candidate, budget)
    "encoding/json" | "encoding/yaml" =>
      validate_encoding_builtin(
        pkg,
        fn_name,
        args,
        candidate,
        budget,
        validator=validate_builtin,
      )
    "regexp" | "net" | "time" =>
      validate_net_time_regexp_builtin(pkg, fn_name, args, candidate, budget)
    "strconv" => validate_strconv_builtin(fn_name, args, candidate, budget)
    "uuid" => validate_uuid_builtin(fn_name, args, candidate, budget)
    _ => Unknown
  }
}

///|
/// Returns the default `@eval.EvalConfig` wired with the unified CueSmith
/// standard library resolvers and validator callback.
pub fn default_eval_config(
  limits? : @eval.EvalLimits,
  tags~ : Map[String, String?] = Map([]),
) -> @eval.EvalConfig {
  @eval.EvalConfig::new(
    limits?,
    pkg_resolver=resolve_call,
    pkg_value_resolver=resolve_value,
    validator_resolver=validate_builtin,
    tags~,
  )
}
