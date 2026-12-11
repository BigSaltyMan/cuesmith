///|
fn uuid_hex_val(ch : Char) -> Int32? {
  if ch >= '0' && ch <= '9' {
    Some(ch.to_int() - 48)
  } else if ch >= 'a' && ch <= 'f' {
    Some(ch.to_int() - 87)
  } else if ch >= 'A' && ch <= 'F' {
    Some(ch.to_int() - 55)
  } else {
    None
  }
}

///|
fn uuid_lower_hex_digit(n : Int32) -> Char {
  if n < 10 {
    Int32::unsafe_to_char(48 + n)
  } else {
    Int32::unsafe_to_char(87 + n)
  }
}

///|
fn uuid_has_urn_prefix(chars : Array[Char]) -> Bool {
  let target : FixedArray[Char] = ['u', 'r', 'n', ':', 'u', 'u', 'i', 'd', ':']
  if chars.length() < 9 {
    return false
  }
  for i in 0..<9 {
    let ch = chars[i]
    let lower = if ch >= 'A' && ch <= 'Z' {
      Int32::unsafe_to_char(ch.to_int() + 32)
    } else {
      ch
    }
    if lower != target[i] {
      return false
    }
  }
  true
}

///|
fn uuid_parse_hex_pair(hi_ch : Char, lo_ch : Char) -> Byte? {
  match (uuid_hex_val(hi_ch), uuid_hex_val(lo_ch)) {
    (Some(hi), Some(lo)) => Some(((hi << 4) | lo).to_byte())
    _ => None
  }
}

// Third-Party Implementation Notice (`SPDX-License-Identifier: BSD-3-Clause`):
// `uuid_parse_bytes` below is adapted from `github.com/google/uuid` v1.6.0
// (`uuid.go` `Parse`/`Validate`; Copyright 2018 Google Inc.; root LICENSE:
// Copyright (c) 2009,2014 Google Inc. All rights reserved., licensed under the
// BSD 3-Clause License; see `NOTICE` and `LICENSES/Google-UUID-BSD-3-Clause.txt`).

///|
fn uuid_parse_bytes(s : String) -> Result[Array[Byte], String] {
  let chars = s.to_array()
  let len = chars.length()
  let mut start = 0
  let mut has_hyphens = true
  if len == 32 {
    has_hyphens = false
  } else if len == 36 {
    start = 0
  } else if len == 38 {
    if chars[0] != '{' || chars[37] != '}' {
      return Err("invalid UUID format")
    }
    start = 1
  } else if len == 45 {
    if !uuid_has_urn_prefix(chars) {
      return Err("invalid UUID format")
    }
    start = 9
  } else {
    return Err("invalid UUID length: \{len}")
  }
  let out : Array[Byte] = Array::make(16, b'\x00')
  if !has_hyphens {
    for i in 0..<16 {
      match uuid_parse_hex_pair(chars[i * 2], chars[i * 2 + 1]) {
        Some(b) => out[i] = b
        None => return Err("invalid UUID format")
      }
    }
    return Ok(out)
  }
  if chars[start + 8] != '-' ||
    chars[start + 13] != '-' ||
    chars[start + 18] != '-' ||
    chars[start + 23] != '-' {
    return Err("invalid UUID format")
  }
  let offsets : FixedArray[Int32] = [
    0, 2, 4, 6, 9, 11, 14, 16, 19, 21, 24, 26, 28, 30, 32, 34,
  ]
  for i in 0..<16 {
    let idx = start + offsets[i]
    match uuid_parse_hex_pair(chars[idx], chars[idx + 1]) {
      Some(b) => out[i] = b
      None => return Err("invalid UUID format")
    }
  }
  Ok(out)
}

///|
fn uuid_format_canonical(bytes : Array[Byte]) -> String {
  let sb = StringBuilder()
  for i in 0..<16 {
    if i == 4 || i == 6 || i == 8 || i == 10 {
      sb.write_char('-')
    }
    let b = bytes[i].to_int()
    sb.write_char(uuid_lower_hex_digit((b >> 4) & 0x0F))
    sb.write_char(uuid_lower_hex_digit(b & 0x0F))
  }
  sb.to_string()
}

///|
fn uuid_expect_int(
  val : @eval.Value,
  fn_name : String,
  budget : @eval.EvalBudget,
) -> Result[BigInt, Array[@eval.CueError]] {
  let resolved = mth_resolve_arg(val, budget)
  match resolved {
    Int(n) => Ok(n)
    Bottom(errs) => Err(errs)
    Top | Disjunction(_) =>
      Err([
        @eval.CueError::new(
          Incomplete,
          "uuid.\{fn_name}: incomplete integer argument",
        ),
      ])
    NumKind(nb) =>
      match nb.kind {
        Float =>
          Err([
            @eval.CueError::new(
              InvalidArg,
              "uuid.\{fn_name}: expected integer argument",
            ),
          ])
        Int | Number =>
          Err([
            @eval.CueError::new(
              Incomplete,
              "uuid.\{fn_name}: incomplete integer argument",
            ),
          ])
      }
    _ =>
      Err([
        @eval.CueError::new(
          InvalidArg,
          "uuid.\{fn_name}: expected integer argument",
        ),
      ])
  }
}

///|
fn uuid_name_hash(
  fn_name : String,
  args : Array[@eval.Value],
  is_sha1 : Bool,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  if args.length() != 2 {
    return @eval.bottom_err(
      InvalidArg,
      "uuid.\{fn_name} expects 2 arguments, got \{args.length()}",
    )
  }
  let space_str = match enc_expect_string("uuid.\{fn_name}", args[0], budget) {
    Ok(s) => s
    Err(errs) => return Bottom(errs)
  }
  let space_bytes = match uuid_parse_bytes(space_str) {
    Ok(bs) => bs
    Err(msg) => return @eval.bottom_err(InvalidArg, "uuid.\{fn_name}: \{msg}")
  }
  let data = match crypto_expect_bytes("uuid.\{fn_name}", args[1], budget) {
    Ok(bs) => bs
    Err(errs) => return Bottom(errs)
  }
  let combined : Array[Byte] = Array::make(16 + data.length(), b'\x00')
  for i in 0..<16 {
    combined[i] = space_bytes[i]
  }
  for i in 0..<data.length() {
    combined[16 + i] = data[i]
  }
  let digest = if is_sha1 {
    match crypto_sha1_digest(combined, budget) {
      Ok(d) => d
      Err(errs) => return Bottom(errs)
    }
  } else {
    match crypto_md5_digest(combined, budget) {
      Ok(d) => d
      Err(errs) => return Bottom(errs)
    }
  }
  let out : Array[Byte] = Array::make(16, b'\x00')
  for i in 0..<16 {
    out[i] = digest[i]
  }
  let ver_tag = if is_sha1 { 0x50 } else { 0x30 }
  out[6] = ((out[6].to_int() & 0x0F) | ver_tag).to_byte()
  out[8] = ((out[8].to_int() & 0x3F) | 0x80).to_byte()
  let formatted = uuid_format_canonical(out)
  match budget.check_output_bytes(36) {
    Err(e) => @eval.bottom_err(ResourceLimit, e.message())
    Ok(_) => String(formatted)
  }
}

///|
/// Evaluates a call to a CUE `uuid` standard library function.
fn eval_uuid_call(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match mth_scan_args_limit(args) {
    Some(rl) => return Some(rl)
    None => ()
  }
  match fn_name {
    "Parse" | "URN" | "Variant" | "Version" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "uuid.\{fn_name} expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let s = match enc_expect_string("uuid.\{fn_name}", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let bytes = match uuid_parse_bytes(s) {
        Ok(bs) => bs
        Err(msg) =>
          return Some(@eval.bottom_err(InvalidArg, "uuid.\{fn_name}: \{msg}"))
      }
      match fn_name {
        "Parse" => {
          let formatted = uuid_format_canonical(bytes)
          match budget.check_output_bytes(36) {
            Err(e) => Some(@eval.bottom_err(ResourceLimit, e.message()))
            Ok(_) => Some(String(formatted))
          }
        }
        "URN" => {
          let formatted = "urn:uuid:" + uuid_format_canonical(bytes)
          match budget.check_output_bytes(45) {
            Err(e) => Some(@eval.bottom_err(ResourceLimit, e.message()))
            Ok(_) => Some(String(formatted))
          }
        }
        "Variant" => {
          let b8 = bytes[8].to_int()
          let variant = if (b8 & 0xC0) == 0x80 {
            1
          } else if (b8 & 0x80) == 0x00 {
            2
          } else if (b8 & 0xE0) == 0xC0 {
            3
          } else {
            4
          }
          Some(@eval.Value::Int(BigInt::from_int(variant)))
        }
        _ => {
          let ver = (bytes[6].to_int() >> 4) & 0x0F
          Some(@eval.Value::Int(BigInt::from_int(ver)))
        }
      }
    }
    "ToInt" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "uuid.ToInt expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let s = match enc_expect_string("uuid.ToInt", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let utf8 = enc_string_to_utf8_bytes(s)
      match budget.check_source_bytes(utf8.length()) {
        Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      let out = BigInt::from_octets(Bytes::from_array(utf8))
      match mth_check_bigint_output_bytes(out, budget) {
        Some(err) => Some(err)
        None => Some(@eval.Value::Int(out))
      }
    }
    "FromInt" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "uuid.FromInt expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let n = match uuid_expect_int(args[0], "FromInt", budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let abs_n = n.abs()
      let bit_len = abs_n.bit_length()
      if bit_len > 128 {
        let byte_len = (bit_len + 7) / 8
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "uuid.FromInt: invalid UUID (got \{byte_len} bytes)",
          ),
        )
      }
      let octets = abs_n.to_octets(length=16)
      let bytes : Array[Byte] = Array::make(16, b'\x00')
      for i in 0..<16 {
        bytes[i] = octets[i]
      }
      match budget.check_output_bytes(36) {
        Err(e) => Some(@eval.bottom_err(ResourceLimit, e.message()))
        Ok(_) => Some(String(uuid_format_canonical(bytes)))
      }
    }
    "ToString" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "uuid.ToString expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let s = match enc_expect_string("uuid.ToString", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match budget.check_output_bytes(enc_utf8_string_byte_len(s)) {
        Err(e) => Some(@eval.bottom_err(ResourceLimit, e.message()))
        Ok(_) => Some(String(s))
      }
    }
    "SHA1" => Some(uuid_name_hash("SHA1", args, true, budget))
    "MD5" => Some(uuid_name_hash("MD5", args, false, budget))
    _ => None
  }
}

///|
fn uuid_struct_from_fields(pairs : Array[(String, @eval.Value)]) -> @eval.Value {
  let fields : Array[@eval.StructField] = []
  for pair in pairs {
    let (name, value) = pair
    fields.push({ name, kind: Regular, constraint: Normal, value, })
  }
  Struct(@eval.StructValue::normalized(fields, [], [], false))
}

///|
/// Resolves exported member values for `uuid` (`uuid.Valid`, `uuid.ns`, `uuid.variants`).
fn eval_uuid_value(
  member_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match member_name {
    "Valid" => Some(re_string_validator("uuid", "Valid", [], budget))
    "ns" =>
      Some(
        @eval.close_value(
          uuid_struct_from_fields([
            ("DNS", String("6ba7b810-9dad-11d1-80b4-00c04fd430c8")),
            ("URL", String("6ba7b811-9dad-11d1-80b4-00c04fd430c8")),
            ("OID", String("6ba7b812-9dad-11d1-80b4-00c04fd430c8")),
            ("X500", String("6ba7b814-9dad-11d1-80b4-00c04fd430c8")),
            ("Nil", String("00000000-0000-0000-0000-000000000000")),
          ]),
          budget,
        ),
      )
    "variants" =>
      Some(
        uuid_struct_from_fields([
          ("Future", @eval.Value::Int(BigInt::from_int(4))),
          ("Invalid", @eval.Value::Int(BigInt::from_int(0))),
          ("Microsoft", @eval.Value::Int(BigInt::from_int(3))),
          ("RFC4122", @eval.Value::Int(BigInt::from_int(1))),
          ("Reserved", @eval.Value::Int(BigInt::from_int(2))),
        ]),
      )
    _ => None
  }
}

///|
/// Validates a candidate value against `uuid.Valid`.
fn validate_uuid_builtin(
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  if fn_name != "Valid" || !args.is_empty() {
    return Unknown
  }
  match budget.consume_step() {
    Err(e) => return Fail([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  let resolved = match re_resolve_scalar(candidate, budget) {
    Ok(v) => v
    Err(errs) => return Fail(errs)
  }
  match resolved {
    String(s) =>
      match uuid_parse_bytes(s) {
        Ok(_) => Pass
        Err(msg) =>
          Fail([
            @eval.CueError::new(
              ValueConflict,
              "invalid value \"\{s}\" (does not satisfy uuid.Valid): \{msg}",
            ),
          ])
      }
    Top | StringKind(_, _) | Disjunction(_) => Pending
    _ =>
      Fail([
        @eval.CueError::new(
          TypeConflict,
          "uuid.Valid expects a string candidate",
        ),
      ])
  }
}
