///|
/// Pure-MoonBit Unicode 16.0.0 NFC, RFC 3492 Punycode, IDNA 2008 / UTS #46
/// (Non-Transitional), RFC 5893 Bidi, and RFC 6531 validators for JSON Schema
/// `hostname`, `idn-hostname`, and `idn-email` formats.

///|
const IDNA_MAX_INT : Int32 = 0x7FFFFFFF

///|
const IDNA_HANGUL_S_BASE : Int32 = 0xAC00

///|
const IDNA_HANGUL_L_BASE : Int32 = 0x1100

///|
const IDNA_HANGUL_V_BASE : Int32 = 0x1161

///|
const IDNA_HANGUL_T_BASE : Int32 = 0x11A7

///|
const IDNA_HANGUL_L_COUNT : Int32 = 19

///|
const IDNA_HANGUL_V_COUNT : Int32 = 21

///|
const IDNA_HANGUL_T_COUNT : Int32 = 28

///|
const IDNA_HANGUL_N_COUNT : Int32 = 588

///|
const IDNA_HANGUL_S_COUNT : Int32 = 11172

///|
fn idna_nfd_append_cp(
  cp : Int32,
  out : Array[Int32],
  budget : @eval.EvalBudget,
) -> Unit raise SchemaError {
  if cp >= IDNA_HANGUL_S_BASE && cp < IDNA_HANGUL_S_BASE + IDNA_HANGUL_S_COUNT {
    let s_idx = cp - IDNA_HANGUL_S_BASE
    let l = IDNA_HANGUL_L_BASE + s_idx / IDNA_HANGUL_N_COUNT
    let v = IDNA_HANGUL_V_BASE +
      s_idx % IDNA_HANGUL_N_COUNT / IDNA_HANGUL_T_COUNT
    let t = s_idx % IDNA_HANGUL_T_COUNT
    out.push(l)
    out.push(v)
    if t > 0 {
      out.push(IDNA_HANGUL_T_BASE + t)
    }
    return
  }
  let tmp : Array[Int32] = []
  if idna_decomp_append(cp, tmp) {
    fmt_charge_step(budget)
    for d in tmp {
      idna_nfd_append_cp(d, out, budget)
    }
  } else {
    out.push(cp)
  }
}

///|
fn idna_compose_any(a : Int32, b : Int32) -> Int32? {
  if a >= IDNA_HANGUL_L_BASE &&
    a < IDNA_HANGUL_L_BASE + IDNA_HANGUL_L_COUNT &&
    b >= IDNA_HANGUL_V_BASE &&
    b < IDNA_HANGUL_V_BASE + IDNA_HANGUL_V_COUNT {
    let l_idx = a - IDNA_HANGUL_L_BASE
    let v_idx = b - IDNA_HANGUL_V_BASE
    return Some(
      IDNA_HANGUL_S_BASE +
      l_idx * IDNA_HANGUL_N_COUNT +
      v_idx * IDNA_HANGUL_T_COUNT,
    )
  }
  if a >= IDNA_HANGUL_S_BASE &&
    a < IDNA_HANGUL_S_BASE + IDNA_HANGUL_S_COUNT &&
    (a - IDNA_HANGUL_S_BASE) % IDNA_HANGUL_T_COUNT == 0 &&
    b > IDNA_HANGUL_T_BASE &&
    b < IDNA_HANGUL_T_BASE + IDNA_HANGUL_T_COUNT {
    return Some(a + (b - IDNA_HANGUL_T_BASE))
  }
  idna_compose_pair(a, b)
}

///|
/// Normalizes codepoint sequence `cps` to Unicode 16.0.0 NFC under `budget`.
fn to_nfc(
  cps : Array[Int32],
  budget : @eval.EvalBudget,
) -> Array[Int32] raise SchemaError {
  let buf : Array[Int32] = []
  let mut ticks = 0
  for cp in cps {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      fmt_charge_step(budget)
    }
    idna_nfd_append_cp(cp, buf, budget)
  }
  let n = buf.length()
  if n == 0 {
    return buf
  }
  // Canonical ordering: stable insertion sort on non-zero Combining Class.
  ticks = 0
  for i in 1..<n {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      fmt_charge_step(budget)
    }
    let c = buf[i]
    let cc = idna_ccc(c)
    if cc > 0 {
      let mut j = i
      while j > 0 && idna_ccc(buf[j - 1]) > cc {
        ticks += 1
        if ticks >= JSON_SCAN_STEP_STRIDE {
          ticks = 0
          fmt_charge_step(budget)
        }
        buf[j] = buf[j - 1]
        j -= 1
      }
      buf[j] = c
    }
  }
  // Canonical composition.
  let out : Array[Int32] = [buf[0]]
  let mut last_cc = idna_ccc(buf[0])
  let mut has_starter = last_cc == 0
  let mut starter_pos = 0
  ticks = 0
  for i in 1..<n {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      fmt_charge_step(budget)
    }
    let ch = buf[i]
    let cc = idna_ccc(ch)
    if has_starter && (last_cc == 0 || last_cc < cc) {
      match idna_compose_any(out[starter_pos], ch) {
        Some(comp) => {
          out[starter_pos] = comp
          continue
        }
        None => ()
      }
    }
    out.push(ch)
    if cc == 0 {
      starter_pos = out.length() - 1
      has_starter = true
      last_cc = 0
    } else {
      last_cc = cc
    }
  }
  out
}

// Algorithm Provenance Note: `punycode_adapt`, `punycode_decode`, and
// `punycode_encode` below are independent MoonBit implementations of the
// RFC 3492 Section 6 (`§6.1` Bias adaptation, `§6.2` Decoding procedure,
// `§6.3` Encoding procedure) Bootstring algorithm with CueSmith `EvalBudget`
// accounting (not a translation of RFC 3492 Appendix C sample C code).

///|
fn punycode_adapt(
  delta_in : Int32,
  numpoints : Int32,
  firsttime : Bool,
) -> Int32 {
  let mut delta = if firsttime { delta_in / 700 } else { delta_in / 2 }
  delta += delta / numpoints
  let mut k = 0
  while delta > 455 {
    delta = delta / 35
    k += 36
  }
  k + 36 * delta / (delta + 38)
}

///|
fn punycode_decode_digit(cp : Int32) -> Int32? {
  if cp >= 0x61 && cp <= 0x7A {
    Some(cp - 0x61)
  } else if cp >= 0x41 && cp <= 0x5A {
    Some(cp - 0x41)
  } else if cp >= 0x30 && cp <= 0x39 {
    Some(cp - 0x30 + 26)
  } else {
    None
  }
}

///|
fn punycode_encode_digit(d : Int32) -> Int32 {
  if d < 26 {
    d + 0x61
  } else {
    d - 26 + 0x30
  }
}

///|
/// Decodes an RFC 3492 Punycode `body` (the portion after `xn--`).
fn punycode_decode(
  body : Array[Int32],
  budget : @eval.EvalBudget,
) -> Result[Array[Int32], String] raise SchemaError {
  fmt_charge_step(budget)
  let len = body.length()
  let mut delim = -1
  for idx in 0..<len {
    let cp = body[idx]
    if cp >= 0x80 {
      return Err("non-ASCII codepoint in Punycode input")
    }
    if cp == 0x2D {
      delim = idx
    }
  }
  let out : Array[Int32] = []
  if delim >= 0 {
    for idx in 0..<delim {
      out.push(body[idx])
    }
  }
  let mut in_idx = if delim >= 0 { delim + 1 } else { 0 }
  let mut n = 128
  let mut i = 0
  let mut bias = 72
  let mut ticks = 0
  while in_idx < len {
    let oldi = i
    let mut w = 1
    let mut k = 36
    while true {
      ticks += 1
      if ticks >= JSON_SCAN_STEP_STRIDE {
        ticks = 0
        fmt_charge_step(budget)
      }
      if in_idx >= len {
        return Err("truncated delta in Punycode")
      }
      let digit = match punycode_decode_digit(body[in_idx]) {
        Some(d) => d
        None => return Err("invalid Punycode digit")
      }
      in_idx += 1
      if digit > (IDNA_MAX_INT - i) / w {
        return Err("integer overflow in Punycode decode")
      }
      i += digit * w
      let t = if k <= bias { 1 } else if k >= bias + 26 { 26 } else { k - bias }
      if digit < t {
        break
      }
      if w > IDNA_MAX_INT / (36 - t) {
        return Err("weight overflow in Punycode decode")
      }
      w *= 36 - t
      k += 36
    }
    let out_len = out.length() + 1
    bias = punycode_adapt(i - oldi, out_len, oldi == 0)
    if i / out_len > IDNA_MAX_INT - n {
      return Err("codepoint overflow in Punycode decode")
    }
    n += i / out_len
    i = i % out_len
    if n > 0x10FFFF || (n >= 0xD800 && n <= 0xDFFF) {
      return Err("out-of-range codepoint in Punycode decode")
    }
    out.push(0)
    let mut j = out.length() - 1
    while j > i {
      out[j] = out[j - 1]
      j -= 1
    }
    out[i] = n
    i += 1
  }
  Ok(out)
}

///|
/// Encodes Unicode scalar sequence `cps` into RFC 3492 Punycode (without `xn--`).
fn punycode_encode(
  cps : Array[Int32],
  budget : @eval.EvalBudget,
) -> Result[Array[Int32], String] raise SchemaError {
  fmt_charge_step(budget)
  let out : Array[Int32] = []
  let len = cps.length()
  for cp in cps {
    if cp < 0 || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF) {
      return Err("invalid Unicode scalar for Punycode encode")
    }
    if cp < 0x80 {
      out.push(cp)
    }
  }
  let basic_count = out.length()
  let mut h = basic_count
  if basic_count > 0 {
    out.push(0x2D)
  }
  let mut n = 128
  let mut delta = 0
  let mut bias = 72
  let mut ticks = 0
  while h < len {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      fmt_charge_step(budget)
    }
    let mut m = IDNA_MAX_INT
    for cp in cps {
      if cp >= n && cp < m {
        m = cp
      }
    }
    if m - n > (IDNA_MAX_INT - delta) / (h + 1) {
      return Err("delta overflow in Punycode encode")
    }
    delta += (m - n) * (h + 1)
    n = m
    for cp in cps {
      ticks += 1
      if ticks >= JSON_SCAN_STEP_STRIDE {
        ticks = 0
        fmt_charge_step(budget)
      }
      if cp < n {
        if delta == IDNA_MAX_INT {
          return Err("delta increment overflow in Punycode encode")
        }
        delta += 1
      } else if cp == n {
        let mut q = delta
        let mut k = 36
        while true {
          let t = if k <= bias {
            1
          } else if k >= bias + 26 {
            26
          } else {
            k - bias
          }
          if q < t {
            break
          }
          out.push(punycode_encode_digit(t + (q - t) % (36 - t)))
          q = (q - t) / (36 - t)
          k += 36
        }
        out.push(punycode_encode_digit(q))
        bias = punycode_adapt(delta, h + 1, h == basic_count)
        delta = 0
        h += 1
      }
    }
    if delta == IDNA_MAX_INT {
      return Err("delta increment overflow in Punycode encode")
    }
    delta += 1
    n += 1
  }
  Ok(out)
}

///|
fn idna_cps_equal(a : Array[Int32], b : Array[Int32]) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i in 0..<a.length() {
    if a[i] != b[i] {
      return false
    }
  }
  true
}

///|
fn idna_has_non_ascii(cps : Array[Int32]) -> Bool {
  for cp in cps {
    if cp >= 0x80 {
      return true
    }
  }
  false
}

///|
fn idna_is_ascii_ldh_lower(cp : Int32) -> Bool {
  (cp >= 0x61 && cp <= 0x7A) || (cp >= 0x30 && cp <= 0x39) || cp == 0x2D
}

///|
fn idna_is_ascii_ldh_anycase(cp : Int32) -> Bool {
  idna_is_ascii_ldh_lower(cp) || (cp >= 0x41 && cp <= 0x5A)
}

///|
fn idna_starts_with_xn_dash_dash(cps : Array[Int32]) -> Bool {
  cps.length() >= 4 &&
  cps[0] == 0x78 &&
  cps[1] == 0x6E &&
  cps[2] == 0x2D &&
  cps[3] == 0x2D
}

///|
fn idna_slice_cps(
  cps : Array[Int32],
  start : Int32,
  end : Int32,
) -> Array[Int32] {
  let out : Array[Int32] = []
  for i in start..<end {
    out.push(cps[i])
  }
  out
}

///|
/// Validates RFC 5893 Bidi Rule across all decoded domain labels.
fn validate_bidi_domain(
  labels : Array[Array[Int32]],
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  let mut is_bidi = false
  let mut ticks = 0
  for lb in labels {
    for cp in lb {
      ticks += 1
      if ticks >= JSON_SCAN_STEP_STRIDE {
        ticks = 0
        fmt_charge_step(budget)
      }
      let bc = idna_bidi_class(cp)
      if bc == 1 || bc == 2 || bc == 3 {
        is_bidi = true
        break
      }
    }
    if is_bidi {
      break
    }
  }
  if !is_bidi {
    return Ok(())
  }
  for lb in labels {
    let len = lb.length()
    if len == 0 {
      return Err("empty label in Bidi domain")
    }
    let first_bc = idna_bidi_class(lb[0])
    if first_bc == 0 {
      let mut last_non_nsm = -1
      for cp in lb {
        ticks += 1
        if ticks >= JSON_SCAN_STEP_STRIDE {
          ticks = 0
          fmt_charge_step(budget)
        }
        let bc = idna_bidi_class(cp)
        match bc {
          0 | 4 | 5 | 6 | 7 | 8 | 9 => last_non_nsm = bc
          10 => ()
          _ => return Err("disallowed Bidi class in LTR label")
        }
      }
      if last_non_nsm != 0 && last_non_nsm != 4 {
        return Err("LTR Bidi label must end with L or EN")
      }
    } else if first_bc == 1 || first_bc == 2 {
      let mut has_en = false
      let mut has_an = false
      let mut last_non_nsm = -1
      for cp in lb {
        ticks += 1
        if ticks >= JSON_SCAN_STEP_STRIDE {
          ticks = 0
          fmt_charge_step(budget)
        }
        let bc = idna_bidi_class(cp)
        match bc {
          1 | 2 | 5 | 6 | 7 | 8 | 9 => last_non_nsm = bc
          3 => {
            has_an = true
            last_non_nsm = bc
          }
          4 => {
            has_en = true
            last_non_nsm = bc
          }
          10 => ()
          _ => return Err("disallowed Bidi class in RTL label")
        }
      }
      if has_en && has_an {
        return Err("RTL Bidi label cannot mix EN and AN digits")
      }
      if last_non_nsm != 1 &&
        last_non_nsm != 2 &&
        last_non_nsm != 3 &&
        last_non_nsm != 4 {
        return Err("RTL Bidi label must end with R, AL, EN, or AN")
      }
    } else {
      return Err("label in Bidi domain must begin with L, R, or AL")
    }
  }
  Ok(())
}

///|
/// Validates a U-label codepoint array against IDNA 2008 / RFC 5891 / RFC 5892.
fn validate_ulabel_cps(
  u : Array[Int32],
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  let len = u.length()
  if len == 0 {
    return Err("empty U-label")
  }
  if u[0] == 0x2D || u[len - 1] == 0x2D {
    return Err("U-label cannot begin or end with `-`")
  }
  if len >= 4 && u[2] == 0x2D && u[3] == 0x2D {
    return Err("U-label cannot contain `--` at positions 3 and 4")
  }
  if idna_is_combining_mark(u[0]) {
    return Err("U-label cannot begin with a combining mark")
  }
  let nfc = to_nfc(u, budget)
  if !idna_cps_equal(nfc, u) {
    return Err("U-label is not in NFC")
  }
  let mut has_cjk = false
  let mut has_arabic_indic = false
  let mut has_ext_arabic_indic = false
  let mut has_katakana_mid_dot = false
  let mut ticks = 0
  for i in 0..<len {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      fmt_charge_step(budget)
    }
    let cp = u[i]
    if cp == 0x2E || idna_lookup_status(cp) != 1 {
      return Err("disallowed codepoint in U-label")
    }
    let sg = idna_script_group(cp)
    if sg == 3 {
      has_cjk = true
    }
    if cp >= 0x0660 && cp <= 0x0669 {
      has_arabic_indic = true
    } else if cp >= 0x06F0 && cp <= 0x06F9 {
      has_ext_arabic_indic = true
    }
    match cp {
      0x00B7 =>
        if i == 0 || i + 1 >= len || u[i - 1] != 0x6C || u[i + 1] != 0x6C {
          return Err("MIDDLE DOT U+00B7 must be surrounded by `l`")
        }
      0x0375 =>
        if i + 1 >= len || idna_script_group(u[i + 1]) != 1 {
          return Err("Greek KERAIA U+0375 must be followed by Greek")
        }
      0x05F3 | 0x05F4 =>
        if i == 0 || idna_script_group(u[i - 1]) != 2 {
          return Err("Hebrew GERESH/GERSHAYIM must be preceded by Hebrew")
        }
      0x30FB => has_katakana_mid_dot = true
      0x200D =>
        if i == 0 || idna_ccc(u[i - 1]) != 9 {
          return Err("ZWJ U+200D must be preceded by Virama")
        }
      0x200C => {
        let virama_ok = i > 0 && idna_ccc(u[i - 1]) == 9
        if !virama_ok {
          let mut j = i - 1
          while j >= 0 && idna_joining_type(u[j]) == 4 {
            j -= 1
          }
          let left_ok = j >= 0 &&
            (idna_joining_type(u[j]) == 1 || idna_joining_type(u[j]) == 3)
          let mut k = i + 1
          while k < len && idna_joining_type(u[k]) == 4 {
            k += 1
          }
          let right_ok = k < len &&
            (idna_joining_type(u[k]) == 2 || idna_joining_type(u[k]) == 3)
          if !(left_ok && right_ok) {
            return Err("ZWNJ U+200C failed RFC 5892 Appendix A.1 context rule")
          }
        }
      }
      _ => ()
    }
  }
  if has_katakana_mid_dot && !has_cjk {
    return Err(
      "KATAKANA MIDDLE DOT requires Hiragana, Katakana, or Han in label",
    )
  }
  if has_arabic_indic && has_ext_arabic_indic {
    return Err("label cannot mix Arabic-Indic and Extended Arabic-Indic digits")
  }
  Ok(())
}

///|
/// Validates an A-label `lb` (`xn--...`, already lowercased) and returns its
/// decoded Unicode codepoints on success.
fn validate_alabel_cps(
  lb : Array[Int32],
  budget : @eval.EvalBudget,
) -> Result[Array[Int32], String] raise SchemaError {
  let body = idna_slice_cps(lb, 4, lb.length())
  let u = match punycode_decode(body, budget) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  if !idna_has_non_ascii(u) {
    return Err("A-label must decode to at least one non-ASCII character")
  }
  let re_enc = match punycode_encode(u, budget) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  if !idna_cps_equal(re_enc, body) {
    return Err("non-canonical Punycode in A-label")
  }
  match validate_ulabel_cps(u, budget) {
    Err(e) => Err(e)
    Ok(_) => Ok(u)
  }
}

///|
/// Validates RFC 1123 + RFC 5890/5891/5892/5893 `hostname` format.
fn validate_format_hostname(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  fmt_charge_step(budget)
  let chars = s.to_array()
  let len = chars.length()
  if len == 0 || len > 253 {
    return Err("hostname length must be 1..253 ASCII characters")
  }
  let decoded_labels : Array[Array[Int32]] = []
  let mut i = 0
  let mut ticks = 0
  while i < len {
    let lbl_start = i
    let lower_cps : Array[Int32] = []
    while i < len && chars[i] != '.' {
      ticks += 1
      if ticks >= JSON_SCAN_STEP_STRIDE {
        ticks = 0
        fmt_charge_step(budget)
      }
      let cp = chars[i].to_int()
      if cp >= 0x80 || !idna_is_ascii_ldh_anycase(cp) {
        return Err("invalid character in hostname label")
      }
      let lower_cp = if cp >= 0x41 && cp <= 0x5A { cp + 32 } else { cp }
      lower_cps.push(lower_cp)
      i += 1
    }
    let lbl_len = i - lbl_start
    if lbl_len < 1 || lbl_len > 63 {
      return Err("hostname label length must be 1..63")
    }
    if lower_cps[0] == 0x2D || lower_cps[lbl_len - 1] == 0x2D {
      return Err("hostname label cannot begin or end with `-`")
    }
    if idna_starts_with_xn_dash_dash(lower_cps) {
      match validate_alabel_cps(lower_cps, budget) {
        Ok(u) => decoded_labels.push(u)
        Err(e) => return Err(e)
      }
    } else {
      decoded_labels.push(lower_cps)
    }
    if i < len {
      i += 1
      if i == len {
        return Err("trailing `.` in hostname")
      }
    }
  }
  validate_bidi_domain(decoded_labels, budget)
}

///|
fn validate_format_idn_hostname_cps(
  input_cps : Array[Int32],
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  fmt_charge_step(budget)
  if input_cps.is_empty() {
    return Err("empty IDN hostname")
  }
  let mapped : Array[Int32] = []
  let mut ticks = 0
  for cp in input_cps {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      fmt_charge_step(budget)
    }
    match idna_lookup_status(cp) {
      1 => mapped.push(cp)
      2 => ()
      3 => mapped.push(idna_lookup_map1(cp))
      4 => idna_append_map_multi(cp, mapped)
      _ => return Err("disallowed codepoint in IDN hostname")
    }
  }
  let norm = to_nfc(mapped, budget)
  if norm.is_empty() {
    return Err("empty IDN hostname after mapping")
  }
  let labels : Array[Array[Int32]] = []
  let mut cur : Array[Int32] = []
  for cp in norm {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      fmt_charge_step(budget)
    }
    if cp == 0x2E {
      if cur.is_empty() {
        return Err("empty label in IDN hostname")
      }
      labels.push(cur)
      cur = []
    } else {
      cur.push(cp)
    }
  }
  if cur.is_empty() {
    return Err("empty trailing label in IDN hostname")
  }
  labels.push(cur)
  let decoded_labels : Array[Array[Int32]] = []
  let mut total_alabel_len = 0
  for idx in 0..<labels.length() {
    let lb = labels[idx]
    let len = lb.length()
    if !idna_has_non_ascii(lb) {
      if len < 1 || len > 63 {
        return Err("IDN ASCII label length must be 1..63")
      }
      if lb[0] == 0x2D || lb[len - 1] == 0x2D {
        return Err("IDN label cannot begin or end with `-`")
      }
      for cp in lb {
        if !idna_is_ascii_ldh_lower(cp) {
          return Err("invalid ASCII character in IDN label")
        }
      }
      if idna_starts_with_xn_dash_dash(lb) {
        match validate_alabel_cps(lb, budget) {
          Ok(u) => decoded_labels.push(u)
          Err(e) => return Err(e)
        }
      } else {
        if len >= 4 && lb[2] == 0x2D && lb[3] == 0x2D {
          return Err("IDN label cannot contain `--` at positions 3 and 4")
        }
        decoded_labels.push(lb)
      }
      total_alabel_len += len
    } else {
      match validate_ulabel_cps(lb, budget) {
        Err(e) => return Err(e)
        Ok(_) => ()
      }
      let enc = match punycode_encode(lb, budget) {
        Ok(v) => v
        Err(e) => return Err(e)
      }
      let alabel_len = 4 + enc.length()
      if alabel_len > 63 {
        return Err("A-label form of U-label exceeds 63 octets")
      }
      total_alabel_len += alabel_len
      decoded_labels.push(lb)
    }
    if idx > 0 {
      total_alabel_len += 1
    }
  }
  if total_alabel_len > 253 {
    return Err("IDN domain length exceeds 253 octets")
  }
  validate_bidi_domain(decoded_labels, budget)
}

///|
/// Validates UTS #46 Non-Transitional + IDNA 2008 + RFC 5893 `idn-hostname`.
fn validate_format_idn_hostname(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  fmt_charge_step(budget)
  let chars = s.to_array()
  let cps : Array[Int32] = []
  for ch in chars {
    cps.push(ch.to_int())
  }
  validate_format_idn_hostname_cps(cps, budget)
}

///|
fn idna_utf8_byte_len(cp : Int32) -> Int32 {
  if cp <= 0x7F {
    1
  } else if cp <= 0x7FF {
    2
  } else if cp <= 0xFFFF {
    3
  } else {
    4
  }
}

///|
/// Validates an RFC 6531 / RFC 5321 internationalized `idn-email` address.
fn validate_format_idn_email(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  fmt_charge_step(budget)
  let chars = s.to_array()
  let len = chars.length()
  if len < 3 {
    return Err("idn-email is too short")
  }
  let mut i = 0
  let mut local_utf8_bytes = 0
  let mut ticks = 0
  if chars[0] == '"' {
    local_utf8_bytes += 1
    i = 1
    let mut closed = false
    while i < len {
      ticks += 1
      if ticks >= JSON_SCAN_STEP_STRIDE {
        ticks = 0
        fmt_charge_step(budget)
      }
      let ch = chars[i]
      let cp = ch.to_int()
      if ch == '"' {
        local_utf8_bytes += 1
        closed = true
        i += 1
        break
      } else if ch == '\\' {
        if i + 1 >= len {
          return Err("dangling escape in quoted idn-email local-part")
        }
        let next_cp = chars[i + 1].to_int()
        if (next_cp < 0x20 || next_cp > 0x7E) && next_cp < 0x80 {
          return Err("invalid quoted-pair in idn-email local-part")
        }
        local_utf8_bytes += 1 + idna_utf8_byte_len(next_cp)
        i += 2
      } else if fmt_is_qtext_smtp(ch) || cp >= 0x80 {
        local_utf8_bytes += idna_utf8_byte_len(cp)
        i += 1
      } else {
        return Err("invalid character in quoted idn-email local-part")
      }
    }
    if !closed {
      return Err("unclosed quoted idn-email local-part")
    }
  } else {
    let mut prev_dot = true
    while i < len && chars[i] != '@' {
      ticks += 1
      if ticks >= JSON_SCAN_STEP_STRIDE {
        ticks = 0
        fmt_charge_step(budget)
      }
      let ch = chars[i]
      let cp = ch.to_int()
      if ch == '.' {
        if prev_dot {
          return Err("invalid `.` placement in idn-email local-part")
        }
        prev_dot = true
      } else if fmt_is_email_atext(ch) || cp >= 0x80 {
        prev_dot = false
      } else {
        return Err("invalid character in idn-email local-part")
      }
      local_utf8_bytes += idna_utf8_byte_len(cp)
      i += 1
    }
    if prev_dot {
      return Err("empty or trailing `.` in idn-email local-part")
    }
  }
  if local_utf8_bytes > 64 {
    return Err("idn-email local-part exceeds 64 UTF-8 octets")
  }
  if i >= len || chars[i] != '@' {
    return Err("expected `@` separating idn-email local-part and domain")
  }
  let dom_start = i + 1
  let dom_len = len - dom_start
  if dom_len < 1 {
    return Err("empty idn-email domain")
  }
  if chars[dom_start] == '[' {
    if dom_len < 2 || chars[len - 1] != ']' {
      return Err("unclosed address-literal in idn-email domain")
    }
    let lit_start = dom_start + 1
    let lit_end = len - 1
    let lit_len = lit_end - lit_start
    if lit_len >= 5 &&
      (chars[lit_start] == 'i' || chars[lit_start] == 'I') &&
      (chars[lit_start + 1] == 'p' || chars[lit_start + 1] == 'P') &&
      (chars[lit_start + 2] == 'v' || chars[lit_start + 2] == 'V') &&
      chars[lit_start + 3] == '6' &&
      chars[lit_start + 4] == ':' {
      validate_format_ipv6_chars(chars, lit_start + 5, lit_end, budget)
    } else {
      validate_format_ipv4_chars(chars, lit_start, lit_end)
    }
  } else {
    let dom_cps : Array[Int32] = []
    for j in dom_start..<len {
      dom_cps.push(chars[j].to_int())
    }
    validate_format_idn_hostname_cps(dom_cps, budget)
  }
}
