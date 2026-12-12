///|
fn str_utf8_byte_len(s : String) -> Int32 {
  let mut total = 0
  for ch in s {
    let code = ch.to_int()
    if code <= 0x7F {
      total += 1
    } else if code <= 0x7FF {
      total += 2
    } else if code <= 0xFFFF {
      total += 3
    } else {
      total += 4
    }
  }
  total
}

///|
fn str_encode_utf8(s : String) -> Bytes {
  let out : Array[Byte] = []
  for ch in s {
    let code = ch.to_int()
    if code <= 0x7F {
      out.push(code.to_byte())
    } else if code <= 0x7FF {
      out.push((0xC0 | (code >> 6)).to_byte())
      out.push((0x80 | (code & 0x3F)).to_byte())
    } else if code <= 0xFFFF {
      out.push((0xE0 | (code >> 12)).to_byte())
      out.push((0x80 | ((code >> 6) & 0x3F)).to_byte())
      out.push((0x80 | (code & 0x3F)).to_byte())
    } else {
      out.push((0xF0 | (code >> 18)).to_byte())
      out.push((0x80 | ((code >> 12) & 0x3F)).to_byte())
      out.push((0x80 | ((code >> 6) & 0x3F)).to_byte())
      out.push((0x80 | (code & 0x3F)).to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
fn str_unwrap_constrained(val : @eval.Value) -> @eval.Value {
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
fn str_resolve_arg(arg : @eval.Value, budget : @eval.EvalBudget) -> @eval.Value {
  let resolved = @eval.resolve_default(arg, budget, validator=validate_builtin)
  match resolved {
    Bottom(errs) =>
      match @eval.first_resource_limit_error(errs) {
        Some(rl) => Bottom([rl])
        None => Bottom(errs)
      }
    _ => str_unwrap_constrained(resolved)
  }
}

///|
fn str_expect_arity(
  fn_name : String,
  args : Array[@eval.Value],
  expected : Int32,
) -> @eval.Value? {
  if args.length() != expected {
    Some(
      @eval.bottom_err(
        InvalidArg,
        "strings.\{fn_name}: expected \{expected} argument(s), got \{args.length()}",
      ),
    )
  } else {
    None
  }
}

///|
fn str_expect_string(
  val : @eval.Value,
  fn_name : String,
  arg_label : String,
) -> Result[String, @eval.Value] {
  match val {
    String(s) => Ok(s)
    Bottom(errs) => Err(Bottom(errs))
    Top | StringKind(_, _) | Disjunction(_) =>
      Err(
        @eval.bottom_err(
          Incomplete,
          "strings.\{fn_name}: incomplete \{arg_label} argument",
        ),
      )
    _ =>
      Err(
        @eval.bottom_err(
          InvalidArg,
          "strings.\{fn_name}: \{arg_label} must be a string",
        ),
      )
  }
}

///|
fn str_expect_int(
  val : @eval.Value,
  fn_name : String,
  arg_label : String,
) -> Result[BigInt, @eval.Value] {
  match val {
    Int(n) => Ok(n)
    Bottom(errs) => Err(Bottom(errs))
    Top | Disjunction(_) =>
      Err(
        @eval.bottom_err(
          Incomplete,
          "strings.\{fn_name}: incomplete \{arg_label} argument",
        ),
      )
    NumKind(nb) =>
      match nb.kind {
        Float =>
          Err(
            @eval.bottom_err(
              InvalidArg,
              "strings.\{fn_name}: \{arg_label} must be an integer",
            ),
          )
        Int | Number =>
          Err(
            @eval.bottom_err(
              Incomplete,
              "strings.\{fn_name}: incomplete \{arg_label} argument",
            ),
          )
      }
    _ =>
      Err(
        @eval.bottom_err(
          InvalidArg,
          "strings.\{fn_name}: \{arg_label} must be an integer",
        ),
      )
  }
}

///|
/// `str_is_space` implements Unicode 16.0.0 `White_Space` (25 code points from UCD
/// 16.0.0 `PropList.txt`, Copyright © 1991-2026 Unicode, Inc.,
/// `SPDX-License-Identifier: Unicode-3.0`; see `NOTICE` and
/// `LICENSES/Unicode-3.0.txt`).
fn str_is_space(ch : Char) -> Bool {
  let code = ch.to_int()
  code == 0x20 ||
  code == 0x09 ||
  code == 0x0A ||
  code == 0x0D ||
  code == 0x0B ||
  code == 0x0C ||
  code == 0x85 ||
  code == 0xA0 ||
  code == 0x1680 ||
  (code >= 0x2000 && code <= 0x200A) ||
  code == 0x2028 ||
  code == 0x2029 ||
  code == 0x202F ||
  code == 0x205F ||
  code == 0x3000
}

///|
/// Unicode 16.0.0 simple 1-to-1 lowercase mapping ranges `(start, end, step, delta)`,
/// matching Go's `unicode.ToLower` / `strings.ToLower` simple case conversion.
///
/// Third-Party Data Notice (`Unicode-3.0`): ONLY the `str_lower_ranges` lookup table
/// below is derived from Unicode Character Database (UCD) 16.0.0 (`UnicodeData.txt`,
/// Copyright © 1991-2026 Unicode, Inc., `SPDX-License-Identifier: Unicode-3.0`).
/// See `NOTICE` and `LICENSES/Unicode-3.0.txt` for the full verbatim Unicode License v3 text.
/// The surrounding MoonBit code in `builtins/strings.mbt` remains under Apache-2.0.
let str_lower_ranges : FixedArray[(Int32, Int32, Int32, Int32)] = [
  (0x41, 0x5A, 1, 32),
  (0xC0, 0xD6, 1, 32),
  (0xD8, 0xDE, 1, 32),
  (0x100, 0x12E, 2, 1),
  (0x130, 0x130, 1, -199),
  (0x132, 0x136, 2, 1),
  (0x139, 0x147, 2, 1),
  (0x14A, 0x176, 2, 1),
  (0x178, 0x178, 1, -121),
  (0x179, 0x17D, 2, 1),
  (0x181, 0x181, 1, 210),
  (0x182, 0x184, 2, 1),
  (0x186, 0x186, 1, 206),
  (0x187, 0x187, 1, 1),
  (0x189, 0x18A, 1, 205),
  (0x18B, 0x18B, 1, 1),
  (0x18E, 0x18E, 1, 79),
  (0x18F, 0x18F, 1, 202),
  (0x190, 0x190, 1, 203),
  (0x191, 0x191, 1, 1),
  (0x193, 0x193, 1, 205),
  (0x194, 0x194, 1, 207),
  (0x196, 0x196, 1, 211),
  (0x197, 0x197, 1, 209),
  (0x198, 0x198, 1, 1),
  (0x19C, 0x19C, 1, 211),
  (0x19D, 0x19D, 1, 213),
  (0x19F, 0x19F, 1, 214),
  (0x1A0, 0x1A4, 2, 1),
  (0x1A6, 0x1A6, 1, 218),
  (0x1A7, 0x1A7, 1, 1),
  (0x1A9, 0x1A9, 1, 218),
  (0x1AC, 0x1AC, 1, 1),
  (0x1AE, 0x1AE, 1, 218),
  (0x1AF, 0x1AF, 1, 1),
  (0x1B1, 0x1B2, 1, 217),
  (0x1B3, 0x1B5, 2, 1),
  (0x1B7, 0x1B7, 1, 219),
  (0x1B8, 0x1BC, 4, 1),
  (0x1C4, 0x1C4, 1, 2),
  (0x1C5, 0x1C5, 1, 1),
  (0x1C7, 0x1C7, 1, 2),
  (0x1C8, 0x1C8, 1, 1),
  (0x1CA, 0x1CA, 1, 2),
  (0x1CB, 0x1DB, 2, 1),
  (0x1DE, 0x1EE, 2, 1),
  (0x1F1, 0x1F1, 1, 2),
  (0x1F2, 0x1F4, 2, 1),
  (0x1F6, 0x1F6, 1, -97),
  (0x1F7, 0x1F7, 1, -56),
  (0x1F8, 0x21E, 2, 1),
  (0x220, 0x220, 1, -130),
  (0x222, 0x232, 2, 1),
  (0x23A, 0x23A, 1, 10795),
  (0x23B, 0x23B, 1, 1),
  (0x23D, 0x23D, 1, -163),
  (0x23E, 0x23E, 1, 10792),
  (0x241, 0x241, 1, 1),
  (0x243, 0x243, 1, -195),
  (0x244, 0x244, 1, 69),
  (0x245, 0x245, 1, 71),
  (0x246, 0x24E, 2, 1),
  (0x370, 0x372, 2, 1),
  (0x376, 0x376, 1, 1),
  (0x37F, 0x37F, 1, 116),
  (0x386, 0x386, 1, 38),
  (0x388, 0x38A, 1, 37),
  (0x38C, 0x38C, 1, 64),
  (0x38E, 0x38F, 1, 63),
  (0x391, 0x3A1, 1, 32),
  (0x3A3, 0x3AB, 1, 32),
  (0x3CF, 0x3CF, 1, 8),
  (0x3D8, 0x3EE, 2, 1),
  (0x3F4, 0x3F4, 1, -60),
  (0x3F7, 0x3F7, 1, 1),
  (0x3F9, 0x3F9, 1, -7),
  (0x3FA, 0x3FA, 1, 1),
  (0x3FD, 0x3FF, 1, -130),
  (0x400, 0x40F, 1, 80),
  (0x410, 0x42F, 1, 32),
  (0x460, 0x480, 2, 1),
  (0x48A, 0x4BE, 2, 1),
  (0x4C0, 0x4C0, 1, 15),
  (0x4C1, 0x4CD, 2, 1),
  (0x4D0, 0x52E, 2, 1),
  (0x531, 0x556, 1, 48),
  (0x10A0, 0x10C5, 1, 7264),
  (0x10C7, 0x10CD, 6, 7264),
  (0x13A0, 0x13EF, 1, 38864),
  (0x13F0, 0x13F5, 1, 8),
  (0x1C89, 0x1C89, 1, 1),
  (0x1C90, 0x1CBA, 1, -3008),
  (0x1CBD, 0x1CBF, 1, -3008),
  (0x1E00, 0x1E94, 2, 1),
  (0x1E9E, 0x1E9E, 1, -7615),
  (0x1EA0, 0x1EFE, 2, 1),
  (0x1F08, 0x1F0F, 1, -8),
  (0x1F18, 0x1F1D, 1, -8),
  (0x1F28, 0x1F2F, 1, -8),
  (0x1F38, 0x1F3F, 1, -8),
  (0x1F48, 0x1F4D, 1, -8),
  (0x1F59, 0x1F5F, 2, -8),
  (0x1F68, 0x1F6F, 1, -8),
  (0x1F88, 0x1F8F, 1, -8),
  (0x1F98, 0x1F9F, 1, -8),
  (0x1FA8, 0x1FAF, 1, -8),
  (0x1FB8, 0x1FB9, 1, -8),
  (0x1FBA, 0x1FBB, 1, -74),
  (0x1FBC, 0x1FBC, 1, -9),
  (0x1FC8, 0x1FCB, 1, -86),
  (0x1FCC, 0x1FCC, 1, -9),
  (0x1FD8, 0x1FD9, 1, -8),
  (0x1FDA, 0x1FDB, 1, -100),
  (0x1FE8, 0x1FE9, 1, -8),
  (0x1FEA, 0x1FEB, 1, -112),
  (0x1FEC, 0x1FEC, 1, -7),
  (0x1FF8, 0x1FF9, 1, -128),
  (0x1FFA, 0x1FFB, 1, -126),
  (0x1FFC, 0x1FFC, 1, -9),
  (0x2126, 0x2126, 1, -7517),
  (0x212A, 0x212A, 1, -8383),
  (0x212B, 0x212B, 1, -8262),
  (0x2132, 0x2132, 1, 28),
  (0x2160, 0x216F, 1, 16),
  (0x2183, 0x2183, 1, 1),
  (0x24B6, 0x24CF, 1, 26),
  (0x2C00, 0x2C2F, 1, 48),
  (0x2C60, 0x2C60, 1, 1),
  (0x2C62, 0x2C62, 1, -10743),
  (0x2C63, 0x2C63, 1, -3814),
  (0x2C64, 0x2C64, 1, -10727),
  (0x2C67, 0x2C6B, 2, 1),
  (0x2C6D, 0x2C6D, 1, -10780),
  (0x2C6E, 0x2C6E, 1, -10749),
  (0x2C6F, 0x2C6F, 1, -10783),
  (0x2C70, 0x2C70, 1, -10782),
  (0x2C72, 0x2C75, 3, 1),
  (0x2C7E, 0x2C7F, 1, -10815),
  (0x2C80, 0x2CE2, 2, 1),
  (0x2CEB, 0x2CED, 2, 1),
  (0x2CF2, 0x2CF2, 1, 1),
  (0xA640, 0xA66C, 2, 1),
  (0xA680, 0xA69A, 2, 1),
  (0xA722, 0xA72E, 2, 1),
  (0xA732, 0xA76E, 2, 1),
  (0xA779, 0xA77B, 2, 1),
  (0xA77D, 0xA77D, 1, -35332),
  (0xA77E, 0xA786, 2, 1),
  (0xA78B, 0xA78B, 1, 1),
  (0xA78D, 0xA78D, 1, -42280),
  (0xA790, 0xA792, 2, 1),
  (0xA796, 0xA7A8, 2, 1),
  (0xA7AA, 0xA7AA, 1, -42308),
  (0xA7AB, 0xA7AB, 1, -42319),
  (0xA7AC, 0xA7AC, 1, -42315),
  (0xA7AD, 0xA7AD, 1, -42305),
  (0xA7AE, 0xA7AE, 1, -42308),
  (0xA7B0, 0xA7B0, 1, -42258),
  (0xA7B1, 0xA7B1, 1, -42282),
  (0xA7B2, 0xA7B2, 1, -42261),
  (0xA7B3, 0xA7B3, 1, 928),
  (0xA7B4, 0xA7C2, 2, 1),
  (0xA7C4, 0xA7C4, 1, -48),
  (0xA7C5, 0xA7C5, 1, -42307),
  (0xA7C6, 0xA7C6, 1, -35384),
  (0xA7C7, 0xA7C9, 2, 1),
  (0xA7CB, 0xA7CB, 1, -42343),
  (0xA7CC, 0xA7D0, 4, 1),
  (0xA7D6, 0xA7DA, 2, 1),
  (0xA7DC, 0xA7DC, 1, -42561),
  (0xA7F5, 0xA7F5, 1, 1),
  (0xFF21, 0xFF3A, 1, 32),
  (0x10400, 0x10427, 1, 40),
  (0x104B0, 0x104D3, 1, 40),
  (0x10570, 0x1057A, 1, 39),
  (0x1057C, 0x1058A, 1, 39),
  (0x1058C, 0x10592, 1, 39),
  (0x10594, 0x10595, 1, 39),
  (0x10C80, 0x10CB2, 1, 64),
  (0x10D50, 0x10D65, 1, 32),
  (0x118A0, 0x118BF, 1, 32),
  (0x16E40, 0x16E5F, 1, 32),
  (0x1E900, 0x1E921, 1, 34),
]

///|
/// Unicode 16.0.0 simple 1-to-1 uppercase mapping ranges `(start, end, step, delta)`,
/// matching Go's `unicode.ToUpper` / `strings.ToUpper` simple case conversion.
///
/// Third-Party Data Notice (`Unicode-3.0`): ONLY the `str_upper_ranges` lookup table
/// below is derived from Unicode Character Database (UCD) 16.0.0 (`UnicodeData.txt`,
/// Copyright © 1991-2026 Unicode, Inc., `SPDX-License-Identifier: Unicode-3.0`).
/// See `NOTICE` and `LICENSES/Unicode-3.0.txt` for the full verbatim Unicode License v3 text.
/// The surrounding MoonBit code in `builtins/strings.mbt` remains under Apache-2.0.
let str_upper_ranges : FixedArray[(Int32, Int32, Int32, Int32)] = [
  (0x61, 0x7A, 1, -32),
  (0xB5, 0xB5, 1, 743),
  (0xE0, 0xF6, 1, -32),
  (0xF8, 0xFE, 1, -32),
  (0xFF, 0xFF, 1, 121),
  (0x101, 0x12F, 2, -1),
  (0x131, 0x131, 1, -232),
  (0x133, 0x137, 2, -1),
  (0x13A, 0x148, 2, -1),
  (0x14B, 0x177, 2, -1),
  (0x17A, 0x17E, 2, -1),
  (0x17F, 0x17F, 1, -300),
  (0x180, 0x180, 1, 195),
  (0x183, 0x185, 2, -1),
  (0x188, 0x18C, 4, -1),
  (0x192, 0x192, 1, -1),
  (0x195, 0x195, 1, 97),
  (0x199, 0x199, 1, -1),
  (0x19A, 0x19A, 1, 163),
  (0x19B, 0x19B, 1, 42561),
  (0x19E, 0x19E, 1, 130),
  (0x1A1, 0x1A5, 2, -1),
  (0x1A8, 0x1AD, 5, -1),
  (0x1B0, 0x1B4, 4, -1),
  (0x1B6, 0x1B9, 3, -1),
  (0x1BD, 0x1BD, 1, -1),
  (0x1BF, 0x1BF, 1, 56),
  (0x1C5, 0x1C5, 1, -1),
  (0x1C6, 0x1C6, 1, -2),
  (0x1C8, 0x1C8, 1, -1),
  (0x1C9, 0x1C9, 1, -2),
  (0x1CB, 0x1CB, 1, -1),
  (0x1CC, 0x1CC, 1, -2),
  (0x1CE, 0x1DC, 2, -1),
  (0x1DD, 0x1DD, 1, -79),
  (0x1DF, 0x1EF, 2, -1),
  (0x1F2, 0x1F2, 1, -1),
  (0x1F3, 0x1F3, 1, -2),
  (0x1F5, 0x1F9, 4, -1),
  (0x1FB, 0x21F, 2, -1),
  (0x223, 0x233, 2, -1),
  (0x23C, 0x23C, 1, -1),
  (0x23F, 0x240, 1, 10815),
  (0x242, 0x247, 5, -1),
  (0x249, 0x24F, 2, -1),
  (0x250, 0x250, 1, 10783),
  (0x251, 0x251, 1, 10780),
  (0x252, 0x252, 1, 10782),
  (0x253, 0x253, 1, -210),
  (0x254, 0x254, 1, -206),
  (0x256, 0x257, 1, -205),
  (0x259, 0x259, 1, -202),
  (0x25B, 0x25B, 1, -203),
  (0x25C, 0x25C, 1, 42319),
  (0x260, 0x260, 1, -205),
  (0x261, 0x261, 1, 42315),
  (0x263, 0x263, 1, -207),
  (0x264, 0x264, 1, 42343),
  (0x265, 0x265, 1, 42280),
  (0x266, 0x266, 1, 42308),
  (0x268, 0x268, 1, -209),
  (0x269, 0x269, 1, -211),
  (0x26A, 0x26A, 1, 42308),
  (0x26B, 0x26B, 1, 10743),
  (0x26C, 0x26C, 1, 42305),
  (0x26F, 0x26F, 1, -211),
  (0x271, 0x271, 1, 10749),
  (0x272, 0x272, 1, -213),
  (0x275, 0x275, 1, -214),
  (0x27D, 0x27D, 1, 10727),
  (0x280, 0x280, 1, -218),
  (0x282, 0x282, 1, 42307),
  (0x283, 0x283, 1, -218),
  (0x287, 0x287, 1, 42282),
  (0x288, 0x288, 1, -218),
  (0x289, 0x289, 1, -69),
  (0x28A, 0x28B, 1, -217),
  (0x28C, 0x28C, 1, -71),
  (0x292, 0x292, 1, -219),
  (0x29D, 0x29D, 1, 42261),
  (0x29E, 0x29E, 1, 42258),
  (0x345, 0x345, 1, 84),
  (0x371, 0x373, 2, -1),
  (0x377, 0x377, 1, -1),
  (0x37B, 0x37D, 1, 130),
  (0x3AC, 0x3AC, 1, -38),
  (0x3AD, 0x3AF, 1, -37),
  (0x3B1, 0x3C1, 1, -32),
  (0x3C2, 0x3C2, 1, -31),
  (0x3C3, 0x3CB, 1, -32),
  (0x3CC, 0x3CC, 1, -64),
  (0x3CD, 0x3CE, 1, -63),
  (0x3D0, 0x3D0, 1, -62),
  (0x3D1, 0x3D1, 1, -57),
  (0x3D5, 0x3D5, 1, -47),
  (0x3D6, 0x3D6, 1, -54),
  (0x3D7, 0x3D7, 1, -8),
  (0x3D9, 0x3EF, 2, -1),
  (0x3F0, 0x3F0, 1, -86),
  (0x3F1, 0x3F1, 1, -80),
  (0x3F2, 0x3F2, 1, 7),
  (0x3F3, 0x3F3, 1, -116),
  (0x3F5, 0x3F5, 1, -96),
  (0x3F8, 0x3FB, 3, -1),
  (0x430, 0x44F, 1, -32),
  (0x450, 0x45F, 1, -80),
  (0x461, 0x481, 2, -1),
  (0x48B, 0x4BF, 2, -1),
  (0x4C2, 0x4CE, 2, -1),
  (0x4CF, 0x4CF, 1, -15),
  (0x4D1, 0x52F, 2, -1),
  (0x561, 0x586, 1, -48),
  (0x10D0, 0x10FA, 1, 3008),
  (0x10FD, 0x10FF, 1, 3008),
  (0x13F8, 0x13FD, 1, -8),
  (0x1C80, 0x1C80, 1, -6254),
  (0x1C81, 0x1C81, 1, -6253),
  (0x1C82, 0x1C82, 1, -6244),
  (0x1C83, 0x1C84, 1, -6242),
  (0x1C85, 0x1C85, 1, -6243),
  (0x1C86, 0x1C86, 1, -6236),
  (0x1C87, 0x1C87, 1, -6181),
  (0x1C88, 0x1C88, 1, 35266),
  (0x1C8A, 0x1C8A, 1, -1),
  (0x1D79, 0x1D79, 1, 35332),
  (0x1D7D, 0x1D7D, 1, 3814),
  (0x1D8E, 0x1D8E, 1, 35384),
  (0x1E01, 0x1E95, 2, -1),
  (0x1E9B, 0x1E9B, 1, -59),
  (0x1EA1, 0x1EFF, 2, -1),
  (0x1F00, 0x1F07, 1, 8),
  (0x1F10, 0x1F15, 1, 8),
  (0x1F20, 0x1F27, 1, 8),
  (0x1F30, 0x1F37, 1, 8),
  (0x1F40, 0x1F45, 1, 8),
  (0x1F51, 0x1F57, 2, 8),
  (0x1F60, 0x1F67, 1, 8),
  (0x1F70, 0x1F71, 1, 74),
  (0x1F72, 0x1F75, 1, 86),
  (0x1F76, 0x1F77, 1, 100),
  (0x1F78, 0x1F79, 1, 128),
  (0x1F7A, 0x1F7B, 1, 112),
  (0x1F7C, 0x1F7D, 1, 126),
  (0x1FB0, 0x1FB1, 1, 8),
  (0x1FBE, 0x1FBE, 1, -7205),
  (0x1FD0, 0x1FD1, 1, 8),
  (0x1FE0, 0x1FE1, 1, 8),
  (0x1FE5, 0x1FE5, 1, 7),
  (0x214E, 0x214E, 1, -28),
  (0x2170, 0x217F, 1, -16),
  (0x2184, 0x2184, 1, -1),
  (0x24D0, 0x24E9, 1, -26),
  (0x2C30, 0x2C5F, 1, -48),
  (0x2C61, 0x2C61, 1, -1),
  (0x2C65, 0x2C65, 1, -10795),
  (0x2C66, 0x2C66, 1, -10792),
  (0x2C68, 0x2C6C, 2, -1),
  (0x2C73, 0x2C76, 3, -1),
  (0x2C81, 0x2CE3, 2, -1),
  (0x2CEC, 0x2CEE, 2, -1),
  (0x2CF3, 0x2CF3, 1, -1),
  (0x2D00, 0x2D25, 1, -7264),
  (0x2D27, 0x2D2D, 6, -7264),
  (0xA641, 0xA66D, 2, -1),
  (0xA681, 0xA69B, 2, -1),
  (0xA723, 0xA72F, 2, -1),
  (0xA733, 0xA76F, 2, -1),
  (0xA77A, 0xA77C, 2, -1),
  (0xA77F, 0xA787, 2, -1),
  (0xA78C, 0xA791, 5, -1),
  (0xA793, 0xA793, 1, -1),
  (0xA794, 0xA794, 1, 48),
  (0xA797, 0xA7A9, 2, -1),
  (0xA7B5, 0xA7C3, 2, -1),
  (0xA7C8, 0xA7CA, 2, -1),
  (0xA7CD, 0xA7D1, 4, -1),
  (0xA7D7, 0xA7DB, 2, -1),
  (0xA7F6, 0xA7F6, 1, -1),
  (0xAB53, 0xAB53, 1, -928),
  (0xAB70, 0xABBF, 1, -38864),
  (0xFF41, 0xFF5A, 1, -32),
  (0x10428, 0x1044F, 1, -40),
  (0x104D8, 0x104FB, 1, -40),
  (0x10597, 0x105A1, 1, -39),
  (0x105A3, 0x105B1, 1, -39),
  (0x105B3, 0x105B9, 1, -39),
  (0x105BB, 0x105BC, 1, -39),
  (0x10CC0, 0x10CF2, 1, -64),
  (0x10D70, 0x10D85, 1, -32),
  (0x118C0, 0x118DF, 1, -32),
  (0x16E60, 0x16E7F, 1, -32),
  (0x1E922, 0x1E943, 1, -34),
]

///|
fn str_lookup_case_range(
  code : Int32,
  ranges : FixedArray[(Int32, Int32, Int32, Int32)],
) -> Int32 {
  let mut lo = 0
  let mut hi = ranges.length() - 1
  while lo <= hi {
    let mid = lo + (hi - lo) / 2
    let (start, end, step, delta) = ranges[mid]
    if code < start {
      hi = mid - 1
    } else if code > end {
      lo = mid + 1
    } else {
      return if (code - start) % step == 0 { code + delta } else { code }
    }
  }
  code
}

///|
fn str_char_to_lower(ch : Char) -> Char {
  let c = ch.to_int()
  if c < 0x80 {
    if c >= 0x41 && c <= 0x5A {
      Int32::unsafe_to_char(c + 32)
    } else {
      ch
    }
  } else {
    Int32::unsafe_to_char(str_lookup_case_range(c, str_lower_ranges))
  }
}

///|
fn str_char_to_upper(ch : Char) -> Char {
  let c = ch.to_int()
  if c < 0x80 {
    if c >= 0x61 && c <= 0x7A {
      Int32::unsafe_to_char(c - 32)
    } else {
      ch
    }
  } else {
    Int32::unsafe_to_char(str_lookup_case_range(c, str_upper_ranges))
  }
}

///|
/// `str_char_to_title` applies uppercase mapping with overrides for the four
/// Latin digraph `Simple_Titlecase_Mapping` groups from UCD 16.0.0
/// `UnicodeData.txt` (`U+01C4..U+01CC`, `U+01F1..U+01F3`;
/// `SPDX-License-Identifier: Unicode-3.0`; see `NOTICE` and
/// `LICENSES/Unicode-3.0.txt`).
fn str_char_to_title(ch : Char) -> Char {
  match ch.to_int() {
    0x01C4 | 0x01C5 | 0x01C6 => Int32::unsafe_to_char(0x01C5)
    0x01C7 | 0x01C8 | 0x01C9 => Int32::unsafe_to_char(0x01C8)
    0x01CA | 0x01CB | 0x01CC => Int32::unsafe_to_char(0x01CB)
    0x01F1 | 0x01F2 | 0x01F3 => Int32::unsafe_to_char(0x01F2)
    _ => str_char_to_upper(ch)
  }
}

///|
fn str_rune_utf8_len(ch : Char) -> Int32 {
  let code = ch.to_int()
  if code <= 0x7F {
    1
  } else if code <= 0x7FF {
    2
  } else if code <= 0xFFFF {
    3
  } else {
    4
  }
}

///|
fn str_utf8_len_until_unit(s : String, target_unit : Int32) -> Int32 {
  let mut bytes = 0
  let mut unit = 0
  while unit < target_unit {
    match s.get_char(unit) {
      Some(ch) => {
        bytes += str_rune_utf8_len(ch)
        unit += if ch.to_int() > 0xFFFF { 2 } else { 1 }
      }
      None => {
        bytes += 1
        unit += 1
      }
    }
  }
  bytes
}

///|
fn str_slice_units(s : String, start : Int32, end : Int32) -> String {
  let buf = StringBuilder()
  let mut i = start
  while i < end {
    match s.get_char(i) {
      Some(ch) => {
        buf.write_char(ch)
        let code = ch.to_int()
        i += if code > 0xFFFF { 2 } else { 1 }
      }
      None => {
        buf.write_char(Int32::unsafe_to_char(s.code_unit_at(i).to_int()))
        i += 1
      }
    }
  }
  buf.to_string()
}

///|
fn str_matches_at(s : String, offset : Int32, pat : String) -> Bool {
  let plen = pat.length()
  if offset < 0 || offset + plen > s.length() {
    return false
  }
  for i in 0..<plen {
    if s.code_unit_at(offset + i) != pat.code_unit_at(i) {
      return false
    }
  }
  true
}

///|
fn str_has_prefix(s : String, prefix : String) -> Bool {
  str_matches_at(s, 0, prefix)
}

///|
fn str_has_suffix(s : String, suffix : String) -> Bool {
  str_matches_at(s, s.length() - suffix.length(), suffix)
}

///|
fn str_kmp_build_lps(
  pat : String,
  budget : @eval.EvalBudget,
) -> Result[Array[Int32], @eval.Value] {
  let plen = pat.length()
  if plen == 0 {
    return Ok([])
  }
  let lps : Array[Int32] = []
  match budget.consume_step() {
    Err(e) => return Err(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  lps.push(0)
  let mut len = 0
  let mut i = 1
  while i < plen {
    match budget.consume_step() {
      Err(e) => return Err(@eval.bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    if pat.code_unit_at(i) == pat.code_unit_at(len) {
      len += 1
      lps.push(len)
      i += 1
    } else if len > 0 {
      len = lps[len - 1]
    } else {
      lps.push(0)
      i += 1
    }
  }
  Ok(lps)
}

///|
fn str_kmp_find_from(
  s : String,
  pat : String,
  lps : Array[Int32],
  start : Int32,
  budget : @eval.EvalBudget,
) -> Result[Int32?, @eval.Value] {
  let slen = s.length()
  let plen = pat.length()
  if plen == 0 {
    return Ok(if start <= slen { Some(start) } else { None })
  }
  if plen > slen || start > slen - plen {
    return Ok(None)
  }
  let mut i = start
  let mut j = 0
  while i < slen {
    match budget.consume_step() {
      Err(e) => return Err(@eval.bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    if s.code_unit_at(i) == pat.code_unit_at(j) {
      i += 1
      j += 1
      if j == plen {
        return Ok(Some(i - j))
      }
    } else if j > 0 {
      j = lps[j - 1]
    } else {
      i += 1
    }
  }
  Ok(None)
}

///|
fn str_gen_split(
  s : String,
  sep : String,
  sep_save : Int32,
  n_bi : BigInt,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let zero = BigInt::from_int(0)
  if n_bi == zero {
    return @eval.Value::List({ elems: [], tail: None, })
  }
  let unlimited = n_bi < zero
  let max_bound = BigInt::from_int(s.length() + 1)
  let max_pieces = if unlimited || n_bi > max_bound {
    s.length() + 1
  } else {
    n_bi.to_int()
  }
  let elems : Array[@eval.Value] = []
  let mut total_bytes = 0
  if sep.length() == 0 {
    if s.length() == 0 {
      return @eval.Value::List({ elems: [], tail: None, })
    }
    let mut unit = 0
    while unit < s.length() {
      match budget.consume_step() {
        Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
        Ok(_) => ()
      }
      if !unlimited && elems.length() == max_pieces - 1 {
        let rest = str_slice_units(s, unit, s.length())
        match
          str_add_output_bytes(total_bytes, str_utf8_byte_len(rest) + 1, budget) {
          Err(b) => return b
          Ok(nb) => total_bytes = nb
        }
        elems.push(@eval.Value::String(rest))
        break
      }
      let ch = match s.get_char(unit) {
        Some(c) => {
          unit += if c.to_int() > 0xFFFF { 2 } else { 1 }
          c
        }
        None => {
          let c = Int32::unsafe_to_char(s.code_unit_at(unit).to_int())
          unit += 1
          c
        }
      }
      match
        str_add_output_bytes(total_bytes, str_rune_utf8_len(ch) + 1, budget) {
        Err(b) => return b
        Ok(nb) => total_bytes = nb
      }
      let buf = StringBuilder()
      buf.write_char(ch)
      elems.push(@eval.Value::String(buf.to_string()))
    }
    return @eval.Value::List({ elems, tail: None, })
  }
  if sep.length() > s.length() || (!unlimited && max_pieces == 1) {
    match budget.check_output_bytes(str_utf8_byte_len(s) + 1) {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) =>
        return @eval.Value::List({
          elems: [@eval.Value::String(s)],
          tail: None,
        })
    }
  }
  let lps = match str_kmp_build_lps(sep, budget) {
    Ok(v) => v
    Err(b) => return b
  }
  let mut start = 0
  let sep_len = sep.length()
  while unlimited || elems.length() < max_pieces - 1 {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    let found = match str_kmp_find_from(s, sep, lps, start, budget) {
      Ok(v) => v
      Err(b) => return b
    }
    match found {
      Some(idx) => {
        let piece = str_slice_units(s, start, idx + sep_save)
        match
          str_add_output_bytes(
            total_bytes,
            str_utf8_byte_len(piece) + 1,
            budget,
          ) {
          Err(b) => return b
          Ok(nb) => total_bytes = nb
        }
        elems.push(@eval.Value::String(piece))
        start = idx + sep_len
      }
      None => break
    }
  }
  let tail_piece = str_slice_units(s, start, s.length())
  match
    str_add_output_bytes(total_bytes, str_utf8_byte_len(tail_piece) + 1, budget) {
    Err(b) => return b
    Ok(_) => ()
  }
  elems.push(@eval.Value::String(tail_piece))
  @eval.Value::List({ elems, tail: None, })
}

///|
fn str_split(
  s : String,
  sep : String,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  str_gen_split(s, sep, 0, BigInt::from_int(-1), budget)
}

///|
fn str_join(
  list_arg : @eval.Value,
  sep : String,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let list_val = match list_arg {
    List(l) =>
      match l.tail {
        Some(_) =>
          return @eval.bottom_err(
            Incomplete,
            "strings.Join: list argument must be closed",
          )
        None => l
      }
    Bottom(errs) => return Bottom(errs)
    Top | Disjunction(_) =>
      return @eval.bottom_err(
        Incomplete,
        "strings.Join: incomplete list argument",
      )
    _ =>
      return @eval.bottom_err(
        InvalidArg,
        "strings.Join: first argument must be a list of strings",
      )
  }
  let parts : Array[String] = []
  let sep_bytes = str_utf8_byte_len(sep)
  let mut total_bytes = 0
  for i, raw in list_val.elems {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    let resolved = str_resolve_arg(raw, budget)
    let item = match str_expect_string(resolved, "Join", "element") {
      Ok(s) => s
      Err(b) => return b
    }
    let add_bytes = str_utf8_byte_len(item) +
      (if i > 0 { sep_bytes } else { 0 })
    let next_total = total_bytes.to_int64() + add_bytes.to_int64()
    if next_total > budget.limits().max_output_bytes.to_int64() {
      return @eval.bottom_err(
        ResourceLimit,
        "output size exceeds limit (\{budget.limits().max_output_bytes} bytes)",
      )
    }
    total_bytes = next_total.to_int()
    match budget.check_output_bytes(total_bytes) {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    parts.push(item)
  }
  let buf = StringBuilder()
  for i, p in parts {
    if i > 0 {
      buf.write_string(sep)
    }
    buf.write_string(p)
  }
  @eval.Value::String(buf.to_string())
}

///|
fn str_map_case(
  s : String,
  to_upper : Bool,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let buf = StringBuilder()
  let mut out_bytes = 0
  for ch in s {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    let mapped = if to_upper {
      str_char_to_upper(ch)
    } else {
      str_char_to_lower(ch)
    }
    let code = mapped.to_int()
    out_bytes += if code <= 0x7F {
      1
    } else if code <= 0x7FF {
      2
    } else if code <= 0xFFFF {
      3
    } else {
      4
    }
    match budget.check_output_bytes(out_bytes) {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    buf.write_char(mapped)
  }
  @eval.Value::String(buf.to_string())
}

///|
fn str_trim_space(s : String, budget : @eval.EvalBudget) -> @eval.Value {
  let chars : Array[Char] = []
  for ch in s {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    chars.push(ch)
  }
  let mut left = 0
  let mut right = chars.length()
  while left < right && str_is_space(chars[left]) {
    left += 1
  }
  while right > left && str_is_space(chars[right - 1]) {
    right -= 1
  }
  let mut utf8_len = 0
  for i in left..<right {
    let code = chars[i].to_int()
    utf8_len += if code <= 0x7F {
      1
    } else if code <= 0x7FF {
      2
    } else if code <= 0xFFFF {
      3
    } else {
      4
    }
  }
  match budget.check_output_bytes(utf8_len) {
    Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let buf = StringBuilder()
  for i in left..<right {
    buf.write_char(chars[i])
  }
  @eval.Value::String(buf.to_string())
}

///|
fn str_add_output_bytes(
  cur : Int32,
  add : Int32,
  budget : @eval.EvalBudget,
) -> Result[Int32, @eval.Value] {
  let limit = budget.limits().max_output_bytes
  let next = cur.to_int64() + add.to_int64()
  if next > limit.to_int64() {
    return Err(
      @eval.bottom_err(
        ResourceLimit,
        "output size exceeds limit (\{limit} bytes)",
      ),
    )
  }
  let next_int = next.to_int()
  match budget.check_output_bytes(next_int) {
    Err(e) => Err(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => Ok(next_int)
  }
}

///|
fn str_replace(
  s : String,
  old : String,
  new_str : String,
  n : BigInt,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let zero = BigInt::from_int(0)
  if n == zero || (old.length() > 0 && old == new_str) {
    match budget.check_output_bytes(str_utf8_byte_len(s)) {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => return @eval.Value::String(s)
    }
  }
  let max_possible = BigInt::from_int(s.length() + 1)
  let mut remaining = if n < zero || n > max_possible {
    s.length() + 1
  } else {
    n.to_int()
  }
  let new_bytes = str_utf8_byte_len(new_str)
  let buf = StringBuilder()
  let mut out_bytes = 0
  if old.length() == 0 {
    for ch in s {
      match budget.consume_step() {
        Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
        Ok(_) => ()
      }
      if remaining > 0 {
        match str_add_output_bytes(out_bytes, new_bytes, budget) {
          Err(b) => return b
          Ok(nb) => out_bytes = nb
        }
        buf.write_string(new_str)
        remaining -= 1
      }
      let code = ch.to_int()
      let clen = if code <= 0x7F {
        1
      } else if code <= 0x7FF {
        2
      } else if code <= 0xFFFF {
        3
      } else {
        4
      }
      match str_add_output_bytes(out_bytes, clen, budget) {
        Err(b) => return b
        Ok(nb) => out_bytes = nb
      }
      buf.write_char(ch)
    }
    if remaining > 0 {
      match str_add_output_bytes(out_bytes, new_bytes, budget) {
        Err(b) => return b
        Ok(nb) => out_bytes = nb
      }
      buf.write_string(new_str)
    }
    return @eval.Value::String(buf.to_string())
  }
  if old.length() > s.length() {
    match budget.check_output_bytes(str_utf8_byte_len(s)) {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => return @eval.Value::String(s)
    }
  }
  let lps = match str_kmp_build_lps(old, budget) {
    Ok(v) => v
    Err(b) => return b
  }
  let mut start = 0
  let old_len = old.length()
  while remaining > 0 {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    let found = match str_kmp_find_from(s, old, lps, start, budget) {
      Ok(v) => v
      Err(b) => return b
    }
    match found {
      Some(idx) => {
        let prefix = str_slice_units(s, start, idx)
        match
          str_add_output_bytes(
            out_bytes,
            str_utf8_byte_len(prefix) + new_bytes,
            budget,
          ) {
          Err(b) => return b
          Ok(nb) => out_bytes = nb
        }
        buf.write_string(prefix)
        buf.write_string(new_str)
        start = idx + old_len
        remaining -= 1
      }
      None => break
    }
  }
  if start < s.length() {
    let tail = str_slice_units(s, start, s.length())
    match str_add_output_bytes(out_bytes, str_utf8_byte_len(tail), budget) {
      Err(b) => return b
      Ok(nb) => out_bytes = nb
    }
    buf.write_string(tail)
  }
  @eval.Value::String(buf.to_string())
}

///|
fn str_byte_at(
  s : String,
  idx_bi : BigInt,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let zero = BigInt::from_int(0)
  let total_len = str_utf8_byte_len(s)
  if idx_bi < zero || idx_bi >= BigInt::from_int(total_len) {
    return @eval.bottom_err(InvalidArg, "strings.ByteAt: index out of range")
  }
  let target = idx_bi.to_int()
  let mut pos = 0
  for ch in s {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    let code = ch.to_int()
    if code <= 0x7F {
      if pos == target {
        return @eval.Value::Int(BigInt::from_int(code))
      }
      pos += 1
    } else if code <= 0x7FF {
      if target >= pos && target < pos + 2 {
        let b = if target == pos {
          0xC0 | (code >> 6)
        } else {
          0x80 | (code & 0x3F)
        }
        return @eval.Value::Int(BigInt::from_int(b))
      }
      pos += 2
    } else if code <= 0xFFFF {
      if target >= pos && target < pos + 3 {
        let b = match target - pos {
          0 => 0xE0 | (code >> 12)
          1 => 0x80 | ((code >> 6) & 0x3F)
          _ => 0x80 | (code & 0x3F)
        }
        return @eval.Value::Int(BigInt::from_int(b))
      }
      pos += 3
    } else {
      if target >= pos && target < pos + 4 {
        let b = match target - pos {
          0 => 0xF0 | (code >> 18)
          1 => 0x80 | ((code >> 12) & 0x3F)
          2 => 0x80 | ((code >> 6) & 0x3F)
          _ => 0x80 | (code & 0x3F)
        }
        return @eval.Value::Int(BigInt::from_int(b))
      }
      pos += 4
    }
  }
  @eval.bottom_err(InvalidArg, "strings.ByteAt: index out of range")
}

///|
fn str_runes(s : String, budget : @eval.EvalBudget) -> @eval.Value {
  let elems : Array[@eval.Value] = []
  for ch in s {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    elems.push(@eval.Value::Int(BigInt::from_int(ch.to_int())))
    match budget.check_output_bytes(elems.length()) {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
  }
  @eval.Value::List({ elems, tail: None, })
}

///|
fn str_to_title(s : String, budget : @eval.EvalBudget) -> @eval.Value {
  let buf = StringBuilder()
  let mut out_bytes = 0
  let mut prev = ' '
  for ch in s {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    let out_ch = if str_is_space(prev) { str_char_to_title(ch) } else { ch }
    prev = ch
    match str_add_output_bytes(out_bytes, str_rune_utf8_len(out_ch), budget) {
      Err(b) => return b
      Ok(nb) => out_bytes = nb
    }
    buf.write_char(out_ch)
  }
  @eval.Value::String(buf.to_string())
}

///|
fn str_to_camel(s : String, budget : @eval.EvalBudget) -> @eval.Value {
  if s.is_empty() {
    return @eval.Value::String("")
  }
  match s.get_char(0) {
    Some(ch) => {
      let lower = str_char_to_lower(ch)
      let rest_unit = if ch.to_int() > 0xFFFF { 2 } else { 1 }
      let rest = str_slice_units(s, rest_unit, s.length())
      let out_bytes = str_rune_utf8_len(lower) + str_utf8_byte_len(rest)
      match budget.check_output_bytes(out_bytes) {
        Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
        Ok(_) => ()
      }
      let buf = StringBuilder()
      buf.write_char(lower)
      buf.write_string(rest)
      @eval.Value::String(buf.to_string())
    }
    None => @eval.Value::String(s)
  }
}

///|
fn str_slice_runes(
  s : String,
  start_bi : BigInt,
  end_bi : BigInt,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let runes : Array[Char] = []
  for ch in s {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    runes.push(ch)
  }
  let zero = BigInt::from_int(0)
  let total_bi = BigInt::from_int(runes.length())
  if start_bi < zero || end_bi < start_bi || end_bi > total_bi {
    return @eval.bottom_err(
      InvalidArg,
      "strings.SliceRunes: index out of range",
    )
  }
  let start = start_bi.to_int()
  let end = end_bi.to_int()
  let buf = StringBuilder()
  let mut out_bytes = 0
  for i in start..<end {
    let ch = runes[i]
    match str_add_output_bytes(out_bytes, str_rune_utf8_len(ch), budget) {
      Err(b) => return b
      Ok(nb) => out_bytes = nb
    }
    buf.write_char(ch)
  }
  @eval.Value::String(buf.to_string())
}

///|
fn str_count(
  s : String,
  substr : String,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  if substr.is_empty() {
    let mut n = 1
    for _ in s {
      match budget.consume_step() {
        Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
        Ok(_) => ()
      }
      n += 1
    }
    return @eval.Value::Int(BigInt::from_int(n))
  }
  if substr.length() > s.length() {
    return @eval.Value::Int(BigInt::from_int(0))
  }
  let lps = match str_kmp_build_lps(substr, budget) {
    Ok(v) => v
    Err(b) => return b
  }
  let mut count = 0
  let mut start = 0
  let plen = substr.length()
  while start <= s.length() - plen {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    match str_kmp_find_from(s, substr, lps, start, budget) {
      Ok(Some(idx)) => {
        count += 1
        start = idx + plen
      }
      Ok(None) => break
      Err(b) => return b
    }
  }
  @eval.Value::Int(BigInt::from_int(count))
}

///|
fn str_char_set(
  chars : String,
  budget : @eval.EvalBudget,
) -> Result[Map[Char, Unit], @eval.Value] {
  let set : Map[Char, Unit] = Map([])
  for ch in chars {
    match budget.consume_step() {
      Err(e) => return Err(@eval.bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    set.set(ch, ())
  }
  Ok(set)
}

///|
fn str_contains_any(
  s : String,
  chars : String,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  if chars.is_empty() || s.is_empty() {
    return @eval.Value::Bool(false)
  }
  let set = match str_char_set(chars, budget) {
    Ok(v) => v
    Err(b) => return b
  }
  for ch in s {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    if set.contains(ch) {
      return @eval.Value::Bool(true)
    }
  }
  @eval.Value::Bool(false)
}

///|
fn str_index(
  s : String,
  substr : String,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  if substr.is_empty() {
    return @eval.Value::Int(BigInt::from_int(0))
  }
  if substr.length() > s.length() {
    return @eval.Value::Int(BigInt::from_int(-1))
  }
  let lps = match str_kmp_build_lps(substr, budget) {
    Ok(v) => v
    Err(b) => return b
  }
  match str_kmp_find_from(s, substr, lps, 0, budget) {
    Ok(Some(u_idx)) =>
      @eval.Value::Int(BigInt::from_int(str_utf8_len_until_unit(s, u_idx)))
    Ok(None) => @eval.Value::Int(BigInt::from_int(-1))
    Err(b) => b
  }
}

///|
fn str_last_index(
  s : String,
  substr : String,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  if substr.is_empty() {
    return @eval.Value::Int(BigInt::from_int(str_utf8_byte_len(s)))
  }
  let slen = s.length()
  let plen = substr.length()
  if plen > slen {
    return @eval.Value::Int(BigInt::from_int(-1))
  }
  // Build KMP LPS over reversed UTF-16 code units of `substr`.
  let lps : Array[Int32] = []
  match budget.consume_step() {
    Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  lps.push(0)
  let mut len = 0
  let mut i = 1
  while i < plen {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    if substr.code_unit_at(plen - 1 - i) == substr.code_unit_at(plen - 1 - len) {
      len += 1
      lps.push(len)
      i += 1
    } else if len > 0 {
      len = lps[len - 1]
    } else {
      lps.push(0)
      i += 1
    }
  }
  let mut si = 0
  let mut j = 0
  while si < slen {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    if s.code_unit_at(slen - 1 - si) == substr.code_unit_at(plen - 1 - j) {
      si += 1
      j += 1
      if j == plen {
        let u_idx = slen - si
        return @eval.Value::Int(
          BigInt::from_int(str_utf8_len_until_unit(s, u_idx)),
        )
      }
    } else if j > 0 {
      j = lps[j - 1]
    } else {
      si += 1
    }
  }
  @eval.Value::Int(BigInt::from_int(-1))
}

///|
fn str_index_any(
  s : String,
  chars : String,
  last : Bool,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  if chars.is_empty() || s.is_empty() {
    return @eval.Value::Int(BigInt::from_int(-1))
  }
  let set = match str_char_set(chars, budget) {
    Ok(v) => v
    Err(b) => return b
  }
  let mut byte_pos = 0
  let mut found : Int32? = None
  for ch in s {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    if set.contains(ch) {
      if !last {
        return @eval.Value::Int(BigInt::from_int(byte_pos))
      }
      found = Some(byte_pos)
    }
    byte_pos += str_rune_utf8_len(ch)
  }
  match found {
    Some(p) => @eval.Value::Int(BigInt::from_int(p))
    None => @eval.Value::Int(BigInt::from_int(-1))
  }
}

///|
fn str_fields(s : String, budget : @eval.EvalBudget) -> @eval.Value {
  let elems : Array[@eval.Value] = []
  let mut total_bytes = 0
  let mut in_field = false
  let mut buf = StringBuilder()
  let mut field_bytes = 0
  for ch in s {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    if str_is_space(ch) {
      if in_field {
        match str_add_output_bytes(total_bytes, field_bytes + 1, budget) {
          Err(b) => return b
          Ok(nb) => total_bytes = nb
        }
        elems.push(@eval.Value::String(buf.to_string()))
        buf = StringBuilder()
        field_bytes = 0
        in_field = false
      }
    } else {
      in_field = true
      field_bytes += str_rune_utf8_len(ch)
      buf.write_char(ch)
    }
  }
  if in_field {
    match str_add_output_bytes(total_bytes, field_bytes + 1, budget) {
      Err(b) => return b
      Ok(_) => ()
    }
    elems.push(@eval.Value::String(buf.to_string()))
  }
  @eval.Value::List({ elems, tail: None, })
}

///|
fn str_repeat(
  s : String,
  count_bi : BigInt,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let zero = BigInt::from_int(0)
  if count_bi < zero {
    return @eval.bottom_err(InvalidArg, "strings.Repeat: negative Repeat count")
  }
  if count_bi == zero || s.is_empty() {
    return @eval.Value::String("")
  }
  let s_bytes = str_utf8_byte_len(s)
  let limit = budget.limits().max_output_bytes
  let total_bi = BigInt::from_int(s_bytes) * count_bi
  if total_bi > BigInt::from_int(limit) {
    return @eval.bottom_err(
      ResourceLimit,
      "output size exceeds limit (\{limit} bytes)",
    )
  }
  match budget.check_output_bytes(total_bi.to_int()) {
    Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let count = count_bi.to_int()
  let buf = StringBuilder()
  for _ in 0..<count {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    buf.write_string(s)
  }
  @eval.Value::String(buf.to_string())
}

///|
fn str_trim_cutset(
  s : String,
  cutset : String,
  trim_left : Bool,
  trim_right : Bool,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  if s.is_empty() || cutset.is_empty() {
    match budget.check_output_bytes(str_utf8_byte_len(s)) {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => return @eval.Value::String(s)
    }
  }
  let set = match str_char_set(cutset, budget) {
    Ok(v) => v
    Err(b) => return b
  }
  let chars : Array[Char] = []
  for ch in s {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    chars.push(ch)
  }
  let mut left = 0
  let mut right = chars.length()
  if trim_left {
    while left < right && set.contains(chars[left]) {
      left += 1
    }
  }
  if trim_right {
    while right > left && set.contains(chars[right - 1]) {
      right -= 1
    }
  }
  let mut out_bytes = 0
  let buf = StringBuilder()
  for i in left..<right {
    let ch = chars[i]
    match str_add_output_bytes(out_bytes, str_rune_utf8_len(ch), budget) {
      Err(b) => return b
      Ok(nb) => out_bytes = nb
    }
    buf.write_char(ch)
  }
  @eval.Value::String(buf.to_string())
}

///|
fn str_byte_slice(
  src : @eval.Value,
  start_arg : @eval.Value,
  end_arg : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let raw_bytes : Bytes = match src {
    String(s) => str_encode_utf8(s)
    Bytes(bs) => bs
    Bottom(errs) => return Bottom(errs)
    Top | StringKind(_, _) | BytesKind(_) | Disjunction(_) =>
      return @eval.bottom_err(
        Incomplete,
        "strings.ByteSlice: incomplete first argument",
      )
    _ =>
      return @eval.bottom_err(
        InvalidArg,
        "strings.ByteSlice: first argument must be string or bytes",
      )
  }
  let start_bi = match str_expect_int(start_arg, "ByteSlice", "start") {
    Ok(n) => n
    Err(b) => return b
  }
  let end_bi = match str_expect_int(end_arg, "ByteSlice", "end") {
    Ok(n) => n
    Err(b) => return b
  }
  let zero = BigInt::from_int(0)
  let total_bi = BigInt::from_int(raw_bytes.length())
  if start_bi < zero || end_bi < start_bi || end_bi > total_bi {
    return @eval.bottom_err(
      InvalidArg,
      "strings.ByteSlice: slice bounds [\{start_bi}:\{end_bi}] out of range (length \{raw_bytes.length()})",
    )
  }
  let start = start_bi.to_int()
  let end = end_bi.to_int()
  let out_len = end - start
  match budget.check_output_bytes(out_len) {
    Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let out : Array[Byte] = []
  for i in start..<end {
    out.push(raw_bytes[i])
  }
  @eval.Value::Bytes(Bytes::from_array(out))
}

///|
fn str_runes_validator(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value {
  match str_expect_arity(fn_name, args, 1) {
    Some(err) => return err
    None => ()
  }
  let n_val = str_resolve_arg(args[0], budget)
  let n = match str_expect_int(n_val, fn_name, "limit") {
    Ok(v) => v
    Err(b) => return b
  }
  if n < BigInt::from_int(0) {
    return @eval.bottom_err(
      InvalidArg,
      "strings.\{fn_name}: negative rune limit \{n}",
    )
  }
  @eval.make_constrained(
    @eval.Value::StringKind(
      @eval.StringBounds::any(),
      @eval.RegexConstraints::empty(),
    ),
    [
      @eval.ValidatorConstraint::Builtin("strings", fn_name, [
        @eval.Value::Int(n),
      ]),
    ],
    budget,
  )
}

///|
fn str_scan_args_limit(args : Array[@eval.Value]) -> @eval.Value? {
  for arg in args {
    match arg {
      Bottom(errs) =>
        match @eval.first_resource_limit_error(errs) {
          Some(rl) => return Some(Bottom([rl]))
          None => ()
        }
      _ => ()
    }
  }
  None
}

///|
/// Evaluates a call to a CUE `strings` standard library function.
pub fn eval_strings_call(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match str_scan_args_limit(args) {
    Some(rl) => return Some(rl)
    None => ()
  }
  match fn_name {
    "HasPrefix" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let prefix = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "prefix") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(@eval.Value::Bool(str_has_prefix(s, prefix)))
    }
    "HasSuffix" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let suffix = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "suffix") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(@eval.Value::Bool(str_has_suffix(s, suffix)))
    }
    "Contains" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let sub = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "substr") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      if sub.length() == 0 {
        return Some(@eval.Value::Bool(true))
      }
      if sub.length() > s.length() {
        return Some(@eval.Value::Bool(false))
      }
      let lps = match str_kmp_build_lps(sub, budget) {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      match str_kmp_find_from(s, sub, lps, 0, budget) {
        Ok(found) => Some(@eval.Value::Bool(found is Some(_)))
        Err(b) => Some(b)
      }
    }
    "Split" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let sep = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "sep") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_split(s, sep, budget))
    }
    "Join" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let elems = str_resolve_arg(args[0], budget)
      let sep = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "sep") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_join(elems, sep, budget))
    }
    "ToLower" => {
      match str_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_map_case(s, false, budget))
    }
    "ToUpper" => {
      match str_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_map_case(s, true, budget))
    }
    "TrimSpace" => {
      match str_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_trim_space(s, budget))
    }
    "Replace" => {
      match str_expect_arity(fn_name, args, 4) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let old = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "old") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let new_str = match
        str_expect_string(str_resolve_arg(args[2], budget), fn_name, "new") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let n = match
        str_expect_int(str_resolve_arg(args[3], budget), fn_name, "n") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_replace(s, old, new_str, n, budget))
    }
    "MinRunes" | "MaxRunes" => Some(str_runes_validator(fn_name, args, budget))
    "ByteSlice" => {
      match str_expect_arity(fn_name, args, 3) {
        Some(err) => return Some(err)
        None => ()
      }
      let src = str_resolve_arg(args[0], budget)
      let start_v = str_resolve_arg(args[1], budget)
      let end_v = str_resolve_arg(args[2], budget)
      Some(str_byte_slice(src, start_v, end_v, budget))
    }
    "ByteAt" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let idx = match
        str_expect_int(str_resolve_arg(args[1], budget), fn_name, "i") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_byte_at(s, idx, budget))
    }
    "Runes" => {
      match str_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_runes(s, budget))
    }
    "ToTitle" => {
      match str_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_to_title(s, budget))
    }
    "ToCamel" => {
      match str_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_to_camel(s, budget))
    }
    "SliceRunes" => {
      match str_expect_arity(fn_name, args, 3) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let start = match
        str_expect_int(str_resolve_arg(args[1], budget), fn_name, "start") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let end = match
        str_expect_int(str_resolve_arg(args[2], budget), fn_name, "end") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_slice_runes(s, start, end, budget))
    }
    "Compare" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let a = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "a") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let b = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "b") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(@eval.Value::Int(BigInt::from_int(@eval.compare_cue_string(a, b))))
    }
    "Count" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let substr = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "substr") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_count(s, substr, budget))
    }
    "ContainsAny" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let chars = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "chars") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_contains_any(s, chars, budget))
    }
    "Index" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let substr = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "substr") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_index(s, substr, budget))
    }
    "LastIndex" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let substr = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "substr") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_last_index(s, substr, budget))
    }
    "IndexAny" | "LastIndexAny" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let chars = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "chars") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_index_any(s, chars, fn_name == "LastIndexAny", budget))
    }
    "SplitN" => {
      match str_expect_arity(fn_name, args, 3) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let sep = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "sep") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let n = match
        str_expect_int(str_resolve_arg(args[2], budget), fn_name, "n") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_gen_split(s, sep, 0, n, budget))
    }
    "SplitAfter" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let sep = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "sep") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_gen_split(s, sep, sep.length(), BigInt::from_int(-1), budget))
    }
    "SplitAfterN" => {
      match str_expect_arity(fn_name, args, 3) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let sep = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "sep") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let n = match
        str_expect_int(str_resolve_arg(args[2], budget), fn_name, "n") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_gen_split(s, sep, sep.length(), n, budget))
    }
    "Fields" => {
      match str_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_fields(s, budget))
    }
    "Repeat" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let count = match
        str_expect_int(str_resolve_arg(args[1], budget), fn_name, "count") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(str_repeat(s, count, budget))
    }
    "Trim" | "TrimLeft" | "TrimRight" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let cutset = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "cutset") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(
        str_trim_cutset(
          s,
          cutset,
          fn_name != "TrimRight",
          fn_name != "TrimLeft",
          budget,
        ),
      )
    }
    "TrimPrefix" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let prefix = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "prefix") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let out = if str_has_prefix(s, prefix) {
        str_slice_units(s, prefix.length(), s.length())
      } else {
        s
      }
      match budget.check_output_bytes(str_utf8_byte_len(out)) {
        Err(e) => Some(@eval.bottom_err(ResourceLimit, e.message()))
        Ok(_) => Some(@eval.Value::String(out))
      }
    }
    "TrimSuffix" => {
      match str_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        str_expect_string(str_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let suffix = match
        str_expect_string(str_resolve_arg(args[1], budget), fn_name, "suffix") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let out = if str_has_suffix(s, suffix) {
        str_slice_units(s, 0, s.length() - suffix.length())
      } else {
        s
      }
      match budget.check_output_bytes(str_utf8_byte_len(out)) {
        Err(e) => Some(@eval.bottom_err(ResourceLimit, e.message()))
        Ok(_) => Some(@eval.Value::String(out))
      }
    }
    _ => None
  }
}

///|
/// Validates a `strings` standard library validator constraint against `candidate`.
pub fn validate_strings_builtin(
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  match budget.consume_step() {
    Err(e) => return Fail([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  match fn_name {
    "MinRunes" | "MaxRunes" => {
      if args.length() != 1 {
        return Fail([
          @eval.CueError::new(
            InvalidArg,
            "strings.\{fn_name}: expected 1 argument, got \{args.length()}",
          ),
        ])
      }
      let limit = match str_unwrap_constrained(args[0]) {
        Int(n) =>
          if n < BigInt::from_int(0) {
            return Fail([
              @eval.CueError::new(
                InvalidArg,
                "strings.\{fn_name}: negative rune limit \{n}",
              ),
            ])
          } else {
            n
          }
        _ =>
          return Fail([
            @eval.CueError::new(
              InvalidArg,
              "strings.\{fn_name}: limit must be a non-negative integer",
            ),
          ])
      }
      let cand = str_unwrap_constrained(candidate)
      match cand {
        String(s) => {
          let mut rune_count = 0
          for _ in s {
            rune_count += 1
          }
          let count_bi = BigInt::from_int(rune_count)
          let ok = if fn_name == "MinRunes" {
            count_bi >= limit
          } else {
            count_bi <= limit
          }
          if ok {
            Pass
          } else {
            let rel = if fn_name == "MinRunes" {
              "fewer than minimum \{limit}"
            } else {
              "more than maximum \{limit}"
            }
            Fail([
              @eval.CueError::new(
                ValueConflict,
                "strings.\{fn_name}(\{limit}): string has \{rune_count} rune(s), \{rel}",
              ),
            ])
          }
        }
        Top | StringKind(_, _) | Disjunction(_) => Pending
        Bottom(errs) => Fail(errs)
        _ =>
          Fail([
            @eval.CueError::new(
              TypeConflict,
              "strings.\{fn_name}: candidate must be a string",
            ),
          ])
      }
    }
    _ => Unknown
  }
}
