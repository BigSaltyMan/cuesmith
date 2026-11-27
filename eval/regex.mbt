///|
/// Maximum allowed regex pattern length in Unicode scalar values.
const MAX_PATTERN_CHARS : Int = 4096

///|
/// Maximum number of NFA states permitted for a compiled regex.
const MAX_NFA_STATES : Int = 4096

///|
/// Maximum explicit repetition count allowed in `{m}`, `{m,}`, or `{m,n}`.
const MAX_REPEAT_COUNT : Int = 1000

///|
/// Maximum group nesting depth permitted during regex parsing.
const MAX_GROUP_DEPTH : Int = 64

///|
/// Maximum compilation work units (guards against nested zero-width repeats).
const MAX_COMPILE_OPS : Int = 16384

///|
priv enum ShorthandKind {
  Digit
  NotDigit
  Word
  NotWord
  Space
  NotSpace
} derive(Eq, Debug)

///|
priv struct CompiledClass {
  negated : Bool
  case_insensitive : Bool
  ranges : Array[(Int, Int)]
} derive(Eq, Debug)

///|
priv enum ClassItem {
  Single(Char)
  Range(Char, Char)
  Shorthand(ShorthandKind)
  RangeSet(Array[(Int, Int)], Bool)
}

///|
priv enum Matcher {
  Literal(Char, Bool)
  AnyChar(Bool)
  Shorthand(ShorthandKind)
  CharClass(Int)
} derive(Eq, Debug)

///|
priv enum AnchorKind {
  BeginText
  EndText
  BeginLine
  EndLine
  WordBoundary
  NotWordBoundary
} derive(Eq, Debug)

///|
priv enum NfaState {
  Match(Matcher, Int)
  Assert(AnchorKind, Int)
  Split(Int, Int)
  Accept
} derive(Eq, Debug)

///|
priv struct Flags {
  mut case_insensitive : Bool
  mut multiline : Bool
  mut dotall : Bool
}

///|
fn Flags::default() -> Flags {
  { case_insensitive: false, multiline: false, dotall: false, }
}

///|
fn Flags::copy(self : Flags) -> Flags {
  {
    case_insensitive: self.case_insensitive,
    multiline: self.multiline,
    dotall: self.dotall,
  }
}

///|
priv enum Ast {
  Empty
  AtomMatch(Matcher)
  AtomClass(CompiledClass)
  AtomAssert(AnchorKind)
  Concat(Array[Ast])
  Alt(Array[Ast])
  Repeat(Ast, Int, Int?, Bool)
}

///|
priv enum PieceResult {
  Node(Ast)
  FlagOnly
}

///|
priv enum ClassAtom {
  Char(Char)
  Shorthand(ShorthandKind)
  RangeSet(Array[(Int, Int)], Bool)
}

///|
/// A compiled ReDoS-safe Thompson NFA regular expression.
///
/// Matching executes in linear `O(states * chars)` time with zero backtracking.
pub struct CompiledRegex {
  priv pattern : String
  priv start : Int
  priv states : Array[NfaState]
  priv classes : Array[CompiledClass]
} derive(Eq, Debug)

///|
/// Returns the original pattern string used to compile this regex.
pub fn CompiledRegex::pattern(self : CompiledRegex) -> String {
  self.pattern
}

///|
fn is_ascii_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn is_ascii_word(ch : Char) -> Bool {
  (ch >= '0' && ch <= '9') ||
  (ch >= 'a' && ch <= 'z') ||
  (ch >= 'A' && ch <= 'Z') ||
  ch == '_'
}

///|
fn is_ascii_space(ch : Char) -> Bool {
  ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == '\u{0c}'
}

///|
fn is_ascii_punct(ch : Char) -> Bool {
  let code = ch.to_int()
  (code >= 0x21 && code <= 0x2F) ||
  (code >= 0x3A && code <= 0x40) ||
  (code >= 0x5B && code <= 0x60) ||
  (code >= 0x7B && code <= 0x7E)
}

///|
/// Unicode Simple Case Folding (status C + S) on scalar codepoints.
fn unicode_fold_code(code : Int) -> Int {
  // Fast path: ASCII
  if code < 0x80 {
    return if code >= 0x41 && code <= 0x5A { code + 32 } else { code }
  }
  // Latin-1 Supplement
  if code <= 0xFF {
    if code == 0xB5 {
      return 0x03BC
    }
    if (code >= 0xC0 && code <= 0xD6) || (code >= 0xD8 && code <= 0xDE) {
      return code + 32
    }
    return code
  }
  // Latin Extended-A
  if code <= 0x017F {
    if code == 0x017F {
      return 0x73 // 'ſ' -> 's'
    }
    if code == 0x0178 {
      return 0x00FF // 'Ÿ' -> 'ÿ'
    }
    if (code >= 0x0100 && code <= 0x012E && (code & 1) == 0) ||
      (code >= 0x0132 && code <= 0x0136 && (code & 1) == 0) ||
      (code >= 0x0139 && code <= 0x0147 && (code & 1) == 1) ||
      (code >= 0x014A && code <= 0x0176 && (code & 1) == 0) ||
      (code >= 0x0179 && code <= 0x017D && (code & 1) == 1) {
      return code + 1
    }
    return code
  }
  // Latin Extended-B
  if code <= 0x024F {
    if (code >= 0x01CD && code <= 0x01DB && (code & 1) == 1) ||
      (code >= 0x01DE && code <= 0x01EE && (code & 1) == 0) ||
      (code >= 0x01F8 && code <= 0x021E && (code & 1) == 0) ||
      (code >= 0x0222 && code <= 0x0232 && (code & 1) == 0) ||
      (code >= 0x0246 && code <= 0x024E && (code & 1) == 0) {
      return code + 1
    }
    return match code {
      0x0181 => 0x0253
      0x0182 | 0x0184 | 0x0187 | 0x018B | 0x0191 | 0x0198 => code + 1
      0x0186 => 0x0254
      0x0189 => 0x0256
      0x018A => 0x0257
      0x018E => 0x01DD
      0x018F => 0x0259
      0x0190 => 0x025B
      0x0193 => 0x0260
      0x0194 => 0x0263
      0x0196 => 0x0269
      0x0197 => 0x0268
      0x019C => 0x026F
      0x019D => 0x0272
      0x019F => 0x0275
      0x01A0 | 0x01A2 | 0x01A4 | 0x01A7 | 0x01AC | 0x01AF => code + 1
      0x01A6 => 0x0280
      0x01A9 => 0x0283
      0x01AE => 0x0288
      0x01B1 => 0x028A
      0x01B2 => 0x028B
      0x01B3 | 0x01B5 | 0x01B8 | 0x01BC => code + 1
      0x01B7 => 0x0292
      0x01C4 | 0x01C5 => 0x01C6
      0x01C7 | 0x01C8 => 0x01C9
      0x01CA | 0x01CB => 0x01CC
      0x01F1 | 0x01F2 => 0x01F3
      0x01F4 => 0x01F5
      0x01F6 => 0x0195
      0x01F7 => 0x01BF
      0x0220 => 0x019E
      0x023A => 0x2C65
      0x023B | 0x0241 => code + 1
      0x023D => 0x019A
      0x023E => 0x2C66
      0x0243 => 0x0180
      0x0244 => 0x0289
      0x0245 => 0x028C
      _ => code
    }
  }
  // Greek and Coptic
  if code >= 0x0370 && code <= 0x03FF {
    if code >= 0x0391 && code <= 0x03A1 {
      return code + 32
    }
    if code >= 0x03A3 && code <= 0x03AB {
      return code + 32
    }
    if code >= 0x03D8 && code <= 0x03EE && (code & 1) == 0 {
      return code + 1
    }
    if code >= 0x0388 && code <= 0x038A {
      return code + 0x25
    }
    if code >= 0x038E && code <= 0x038F {
      return code + 0x3F
    }
    if code >= 0x03FD && code <= 0x03FF {
      return code - 0x82
    }
    return match code {
      0x0370 | 0x0372 | 0x0376 | 0x03F7 | 0x03FA => code + 1
      0x037F => 0x03F3
      0x0386 => 0x03AC
      0x038C => 0x03CC
      0x03C2 => 0x03C3 // final sigma 'ς' -> 'σ'
      0x03CF => 0x03D7
      0x03D0 => 0x03B2
      0x03D1 | 0x03F4 => 0x03B8
      0x03D5 => 0x03C6
      0x03D6 => 0x03C0
      0x03F0 => 0x03BA
      0x03F1 => 0x03C1
      0x03F5 => 0x03B5
      0x03F9 => 0x03F2
      _ => code
    }
  }
  // Cyrillic
  if code >= 0x0400 && code <= 0x052F {
    if code <= 0x040F {
      return code + 0x50
    }
    if code <= 0x042F {
      return code + 32
    }
    if code == 0x04C0 {
      return 0x04CF
    }
    if (code >= 0x0460 && code <= 0x0480 && (code & 1) == 0) ||
      (code >= 0x048A && code <= 0x04BE && (code & 1) == 0) ||
      (code >= 0x04C1 && code <= 0x04CD && (code & 1) == 1) ||
      (code >= 0x04D0 && code <= 0x052E && (code & 1) == 0) {
      return code + 1
    }
    return code
  }
  // Latin Extended Additional
  if code >= 0x1E00 && code <= 0x1EFF {
    if code == 0x1E9B {
      return 0x1E61
    }
    if code == 0x1E9E {
      return 0x00DF
    }
    if (code <= 0x1E94 && (code & 1) == 0) ||
      (code >= 0x1EA0 && code <= 0x1EFE && (code & 1) == 0) {
      return code + 1
    }
    return code
  }
  // Letterlike symbols & Fullwidth Latin
  match code {
    0x2126 => 0x03C9 // Ohm sign 'Ω' -> 'ω'
    0x212A => 0x006B // Kelvin sign 'K' -> 'k'
    0x212B => 0x00E5 // Angstrom sign 'Å' -> 'å'
    _ => if code >= 0xFF21 && code <= 0xFF3A { code + 32 } else { code }
  }
}

///|
fn posix_class_ranges(name : String) -> Array[(Int, Int)]? {
  match name {
    "alnum" => Some([(0x30, 0x39), (0x41, 0x5A), (0x61, 0x7A)])
    "alpha" => Some([(0x41, 0x5A), (0x61, 0x7A)])
    "ascii" => Some([(0x00, 0x7F)])
    "blank" => Some([(0x09, 0x09), (0x20, 0x20)])
    "cntrl" => Some([(0x00, 0x1F), (0x7F, 0x7F)])
    "digit" => Some([(0x30, 0x39)])
    "graph" => Some([(0x21, 0x7E)])
    "lower" => Some([(0x61, 0x7A)])
    "print" => Some([(0x20, 0x7E)])
    "punct" => Some([(0x21, 0x2F), (0x3A, 0x40), (0x5B, 0x60), (0x7B, 0x7E)])
    "space" => Some([(0x09, 0x0D), (0x20, 0x20)])
    "upper" => Some([(0x41, 0x5A)])
    "word" => Some([(0x30, 0x39), (0x41, 0x5A), (0x5F, 0x5F), (0x61, 0x7A)])
    "xdigit" => Some([(0x30, 0x39), (0x41, 0x46), (0x61, 0x66)])
    _ => None
  }
}

///|
fn unicode_property_ranges(name : String) -> Array[(Int, Int)]? {
  match name {
    "ASCII" => Some([(0x00, 0x7F)])
    "Nd" =>
      Some([
        (0x0030, 0x0039),
        (0x0660, 0x0669),
        (0x06F0, 0x06F9),
        (0x0966, 0x096F),
        (0x09E6, 0x09EF),
        (0x0E50, 0x0E59),
        (0xFF10, 0xFF19),
      ])
    "N" =>
      Some([
        (0x0030, 0x0039),
        (0x00B2, 0x00B3),
        (0x00B9, 0x00B9),
        (0x00BC, 0x00BE),
        (0x0660, 0x0669),
        (0x06F0, 0x06F9),
        (0x0966, 0x096F),
        (0x09E6, 0x09EF),
        (0x0E50, 0x0E59),
        (0x2150, 0x2188),
        (0x2460, 0x249B),
        (0xFF10, 0xFF19),
      ])
    "Lu" => {
      let out : Array[(Int, Int)] = [
        (0x0041, 0x005A),
        (0x00C0, 0x00D6),
        (0x00D8, 0x00DE),
        (0x0130, 0x0130),
        (0x0178, 0x0178),
        (0x0370, 0x0370),
        (0x0372, 0x0372),
        (0x0376, 0x0376),
        (0x037F, 0x037F),
        (0x0386, 0x0386),
        (0x0388, 0x038A),
        (0x038C, 0x038C),
        (0x038E, 0x038F),
        (0x0391, 0x03A1),
        (0x03A3, 0x03AB),
        (0x03CF, 0x03CF),
        (0x03D2, 0x03D4),
        (0x03F4, 0x03F4),
        (0x03F7, 0x03F7),
        (0x03F9, 0x03FA),
        (0x03FD, 0x03FF),
        (0x0400, 0x042F),
        (0x1E9E, 0x1E9E),
        (0x2126, 0x2126),
        (0x212A, 0x212B),
        (0xFF21, 0xFF3A),
      ]
      for c in 0x0100..<=0x024E {
        if unicode_fold_code(c) != c && c != 0x017F {
          out.push((c, c))
        }
      }
      for c in 0x1E00..<=0x1EFE {
        if (c <= 0x1E94 || c >= 0x1EA0) && (c & 1) == 0 {
          out.push((c, c))
        }
      }
      Some(normalize_ranges(out))
    }
    "Ll" => {
      let out : Array[(Int, Int)] = [
        (0x0061, 0x007A),
        (0x00B5, 0x00B5),
        (0x00DF, 0x00F6),
        (0x00F8, 0x00FF),
        (0x0131, 0x0131),
        (0x017F, 0x017F),
        (0x0371, 0x0371),
        (0x0373, 0x0373),
        (0x0377, 0x0377),
        (0x037B, 0x037D),
        (0x0390, 0x0390),
        (0x03AC, 0x03CE),
        (0x03D0, 0x03D1),
        (0x03D5, 0x03D7),
        (0x03F0, 0x03F3),
        (0x03F5, 0x03F5),
        (0x03F8, 0x03F8),
        (0x03FB, 0x03FC),
        (0x0430, 0x045F),
        (0x1E9B, 0x1E9B),
        (0xFF41, 0xFF5A),
      ]
      for c in 0x0100..<=0x024F {
        if unicode_fold_code(c) == c && c != 0x0130 {
          out.push((c, c))
        }
      }
      for c in 0x1E01..<=0x1EFF {
        if (c <= 0x1E95 || c >= 0x1EA1) && (c & 1) == 1 {
          out.push((c, c))
        }
      }
      Some(normalize_ranges(out))
    }
    "L" =>
      Some([
        (0x0041, 0x005A),
        (0x0061, 0x007A),
        (0x00AA, 0x00AA),
        (0x00B5, 0x00B5),
        (0x00BA, 0x00BA),
        (0x00C0, 0x00D6),
        (0x00D8, 0x00F6),
        (0x00F8, 0x02C1),
        (0x02C6, 0x02D1),
        (0x02E0, 0x02E4),
        (0x02EC, 0x02EC),
        (0x02EE, 0x02EE),
        (0x0370, 0x0374),
        (0x0376, 0x0377),
        (0x037A, 0x037D),
        (0x037F, 0x037F),
        (0x0386, 0x0386),
        (0x0388, 0x038A),
        (0x038C, 0x038C),
        (0x038E, 0x03A1),
        (0x03A3, 0x03F5),
        (0x03F7, 0x0481),
        (0x048A, 0x052F),
        (0x0531, 0x0556),
        (0x0560, 0x0588),
        (0x05D0, 0x05EA),
        (0x0620, 0x064A),
        (0x0904, 0x0939),
        (0x1E00, 0x1EFF),
        (0x1F00, 0x1FFF),
        (0x2126, 0x2126),
        (0x212A, 0x212B),
        (0x3041, 0x3096),
        (0x30A1, 0x30FA),
        (0x3400, 0x4DBF),
        (0x4E00, 0x9FFF),
        (0xAC00, 0xD7A3),
        (0xFF21, 0xFF3A),
        (0xFF41, 0xFF5A),
        (0x20000, 0x2A6DF),
      ])
    "P" =>
      Some([
        (0x0021, 0x0023),
        (0x0025, 0x002A),
        (0x002C, 0x002F),
        (0x003A, 0x003B),
        (0x003F, 0x0040),
        (0x005B, 0x005D),
        (0x005F, 0x005F),
        (0x007B, 0x007B),
        (0x007D, 0x007D),
        (0x00A1, 0x00A1),
        (0x00A7, 0x00A7),
        (0x00AB, 0x00AB),
        (0x00B6, 0x00B7),
        (0x00BB, 0x00BB),
        (0x00BF, 0x00BF),
        (0x2010, 0x2027),
        (0x2030, 0x205E),
        (0x3001, 0x3003),
        (0x3008, 0x3011),
        (0x3014, 0x301F),
        (0x3030, 0x3030),
        (0xFF01, 0xFF03),
        (0xFF05, 0xFF0A),
        (0xFF0C, 0xFF0F),
        (0xFF1A, 0xFF1B),
        (0xFF1F, 0xFF20),
        (0xFF3B, 0xFF3D),
        (0xFF3F, 0xFF3F),
        (0xFF5B, 0xFF5B),
        (0xFF5D, 0xFF5D),
      ])
    "S" =>
      Some([
        (0x0024, 0x0024),
        (0x002B, 0x002B),
        (0x003C, 0x003E),
        (0x005E, 0x005E),
        (0x0060, 0x0060),
        (0x007C, 0x007C),
        (0x007E, 0x007E),
        (0x00A2, 0x00A6),
        (0x00A8, 0x00A9),
        (0x00AC, 0x00AC),
        (0x00AE, 0x00B1),
        (0x00B4, 0x00B4),
        (0x00B8, 0x00B8),
        (0x00D7, 0x00D7),
        (0x00F7, 0x00F7),
        (0x20A0, 0x20CF),
        (0x2190, 0x2BFF),
        (0x1F300, 0x1FAFF),
      ])
    "Z" =>
      Some([
        (0x0020, 0x0020),
        (0x00A0, 0x00A0),
        (0x1680, 0x1680),
        (0x2000, 0x200A),
        (0x2028, 0x2029),
        (0x202F, 0x202F),
        (0x205F, 0x205F),
        (0x3000, 0x3000),
      ])
    "C" =>
      Some([
        (0x0000, 0x001F),
        (0x007F, 0x009F),
        (0x00AD, 0x00AD),
        (0x200B, 0x200F),
        (0x202A, 0x202E),
        (0xFEFF, 0xFEFF),
      ])
    "Latin" =>
      Some([
        (0x0041, 0x005A),
        (0x0061, 0x007A),
        (0x00AA, 0x00AA),
        (0x00BA, 0x00BA),
        (0x00C0, 0x00D6),
        (0x00D8, 0x00F6),
        (0x00F8, 0x02B8),
        (0x02E0, 0x02E4),
        (0x1D00, 0x1D25),
        (0x1D2C, 0x1D5C),
        (0x1D62, 0x1D65),
        (0x1D6B, 0x1D77),
        (0x1D79, 0x1DBE),
        (0x1E00, 0x1EFF),
        (0x2071, 0x2071),
        (0x207F, 0x207F),
        (0x2090, 0x209C),
        (0x212A, 0x212B),
        (0x2C60, 0x2C7F),
        (0xA722, 0xA7FF),
        (0xFF21, 0xFF3A),
        (0xFF41, 0xFF5A),
      ])
    "Greek" =>
      Some([
        (0x0370, 0x0373),
        (0x0375, 0x0377),
        (0x037A, 0x037D),
        (0x037F, 0x037F),
        (0x0384, 0x0384),
        (0x0386, 0x0386),
        (0x0388, 0x038A),
        (0x038C, 0x038C),
        (0x038E, 0x03A1),
        (0x03A3, 0x03E1),
        (0x03F0, 0x03FF),
        (0x1D26, 0x1D2A),
        (0x1D5D, 0x1D61),
        (0x1D66, 0x1D6A),
        (0x1F00, 0x1FFF),
        (0x2126, 0x2126),
      ])
    "Cyrillic" =>
      Some([
        (0x0400, 0x0484),
        (0x0487, 0x052F),
        (0x1C80, 0x1C88),
        (0x1D2B, 0x1D2B),
        (0x1D78, 0x1D78),
        (0x2DE0, 0x2DFF),
        (0xA640, 0xA69F),
      ])
    "Han" =>
      Some([
        (0x2E80, 0x2E99),
        (0x2E9B, 0x2EF3),
        (0x2F00, 0x2FD5),
        (0x3005, 0x3005),
        (0x3007, 0x3007),
        (0x3021, 0x3029),
        (0x3038, 0x303B),
        (0x3400, 0x4DBF),
        (0x4E00, 0x9FFF),
        (0xF900, 0xFA6D),
        (0xFA70, 0xFAD9),
        (0x20000, 0x2A6DF),
        (0x2A700, 0x2EE5D),
        (0x30000, 0x323AF),
      ])
    _ => None
  }
}

///|
fn hex_value(ch : Char) -> Int? {
  if ch >= '0' && ch <= '9' {
    Some(ch.to_int() - '0'.to_int())
  } else if ch >= 'a' && ch <= 'f' {
    Some(ch.to_int() - 'a'.to_int() + 10)
  } else if ch >= 'A' && ch <= 'F' {
    Some(ch.to_int() - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
fn shorthand_matches(kind : ShorthandKind, ch : Char) -> Bool {
  match kind {
    Digit => is_ascii_digit(ch)
    NotDigit => !is_ascii_digit(ch)
    Word => is_ascii_word(ch)
    NotWord => !is_ascii_word(ch)
    Space => is_ascii_space(ch)
    NotSpace => !is_ascii_space(ch)
  }
}

///|
fn normalize_ranges(raw : Array[(Int, Int)]) -> Array[(Int, Int)] {
  if raw.is_empty() {
    return []
  }
  let sorted = raw.copy()
  sorted.sort_by(fn(a, b) { if a.0 != b.0 { a.0 - b.0 } else { a.1 - b.1 } })
  let merged : Array[(Int, Int)] = []
  let mut cur_lo = sorted[0].0
  let mut cur_hi = sorted[0].1
  for i in 1..<sorted.length() {
    let (lo, hi) = sorted[i]
    if lo <= cur_hi + 1 {
      if hi > cur_hi {
        cur_hi = hi
      }
    } else {
      merged.push((cur_lo, cur_hi))
      cur_lo = lo
      cur_hi = hi
    }
  }
  merged.push((cur_lo, cur_hi))
  merged
}

///|
fn complement_ranges(ranges : Array[(Int, Int)]) -> Array[(Int, Int)] {
  let norm = normalize_ranges(ranges)
  let out : Array[(Int, Int)] = []
  let mut cur = 0
  for pair in norm {
    let (lo, hi) = pair
    if cur < lo {
      out.push((cur, lo - 1))
    }
    if hi >= 0x10FFFF {
      return out
    }
    cur = hi + 1
  }
  if cur <= 0x10FFFF {
    out.push((cur, 0x10FFFF))
  }
  out
}

///|
/// Active codepoint blocks where `unicode_fold_code(c)` may differ from `c`.
let fold_active_blocks : Array[(Int, Int)] = [
  (0x0041, 0x005A),
  (0x00B5, 0x024F),
  (0x0370, 0x052F),
  (0x1E00, 0x1EFF),
  (0x2126, 0x212B),
  (0xFF21, 0xFF3A),
]

///|
/// Appends the image of `[lo, hi]` under `unicode_fold_code` into `out`.
/// Segments outside `fold_active_blocks` are emitted in O(1).
fn fold_range_into(lo : Int, hi : Int, out : Array[(Int, Int)]) -> Unit {
  let mut cur = lo
  for blk in fold_active_blocks {
    let (blo, bhi) = blk
    if cur > hi {
      break
    }
    if bhi < cur {
      continue
    }
    if blo > hi {
      break
    }
    if cur < blo {
      out.push((cur, blo - 1))
      cur = blo
    }
    let seg_hi = if hi < bhi { hi } else { bhi }
    if blo == 0x0041 && bhi == 0x005A {
      out.push((cur + 32, seg_hi + 32))
    } else if blo == 0xFF21 && bhi == 0xFF3A {
      out.push((cur + 32, seg_hi + 32))
    } else {
      for c in cur..<=seg_hi {
        let f = unicode_fold_code(c)
        out.push((f, f))
      }
    }
    cur = seg_hi + 1
  }
  if cur <= hi {
    out.push((cur, hi))
  }
}

///|
fn fold_ranges(ranges : Array[(Int, Int)]) -> Array[(Int, Int)] {
  let norm = normalize_ranges(ranges)
  let folded : Array[(Int, Int)] = []
  for r in norm {
    fold_range_into(r.0, r.1, folded)
  }
  normalize_ranges(folded)
}

///|
fn shorthand_positive_ranges(kind : ShorthandKind) -> (Array[(Int, Int)], Bool) {
  match kind {
    Digit => ([(0x30, 0x39)], false)
    NotDigit => ([(0x30, 0x39)], true)
    Word => ([(0x30, 0x39), (0x41, 0x5A), (0x5F, 0x5F), (0x61, 0x7A)], false)
    NotWord => ([(0x30, 0x39), (0x41, 0x5A), (0x5F, 0x5F), (0x61, 0x7A)], true)
    Space => ([(0x09, 0x0A), (0x0C, 0x0D), (0x20, 0x20)], false)
    NotSpace => ([(0x09, 0x0A), (0x0C, 0x0D), (0x20, 0x20)], true)
  }
}

///|
fn compile_range_set_item(
  pos : Array[(Int, Int)],
  is_neg : Bool,
  case_insensitive : Bool,
) -> Array[(Int, Int)] {
  if case_insensitive {
    let folded = fold_ranges(pos)
    if is_neg {
      complement_ranges(folded)
    } else {
      folded
    }
  } else if is_neg {
    complement_ranges(pos)
  } else {
    pos
  }
}

///|
fn compile_char_class(
  negated : Bool,
  items : Array[ClassItem],
  case_insensitive : Bool,
) -> CompiledClass {
  let compiled : Array[(Int, Int)] = []
  for item in items {
    match item {
      Single(c) => {
        let code = c.to_int()
        if case_insensitive {
          let f = unicode_fold_code(code)
          compiled.push((f, f))
        } else {
          compiled.push((code, code))
        }
      }
      Range(lo, hi) =>
        if case_insensitive {
          fold_range_into(lo.to_int(), hi.to_int(), compiled)
        } else {
          compiled.push((lo.to_int(), hi.to_int()))
        }
      Shorthand(kind) => {
        let (pos, is_neg) = shorthand_positive_ranges(kind)
        for r in compile_range_set_item(pos, is_neg, case_insensitive) {
          compiled.push(r)
        }
      }
      RangeSet(pos, is_neg) =>
        for r in compile_range_set_item(pos, is_neg, case_insensitive) {
          compiled.push(r)
        }
    }
  }
  { negated, case_insensitive, ranges: normalize_ranges(compiled), }
}

///|
fn ranges_contain(ranges : Array[(Int, Int)], code : Int) -> Bool {
  let mut lo = 0
  let mut hi = ranges.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    let (rlo, rhi) = ranges[mid]
    if code < rlo {
      hi = mid
    } else if code > rhi {
      lo = mid + 1
    } else {
      return true
    }
  }
  false
}

///|
fn CompiledClass::matches(self : CompiledClass, ch : Char) -> Bool {
  let key = if self.case_insensitive {
    unicode_fold_code(ch.to_int())
  } else {
    ch.to_int()
  }
  let matched = ranges_contain(self.ranges, key)
  if self.negated {
    !matched
  } else {
    matched
  }
}

///|
fn Matcher::matches(
  self : Matcher,
  ch : Char,
  classes : Array[CompiledClass],
  class_cache_gen : Array[Int],
  class_cache_val : Array[Bool],
  gen : Int,
) -> Bool {
  match self {
    Literal(target, case_insensitive) =>
      if case_insensitive {
        unicode_fold_code(ch.to_int()) == unicode_fold_code(target.to_int())
      } else {
        ch == target
      }
    AnyChar(dotall) => dotall || ch != '\n'
    Shorthand(kind) => shorthand_matches(kind, ch)
    CharClass(cid) => {
      if class_cache_gen[cid] != gen {
        class_cache_gen[cid] = gen
        class_cache_val[cid] = classes[cid].matches(ch)
      }
      class_cache_val[cid]
    }
  }
}

///|
fn is_word_at(chars : Array[Char], idx : Int) -> Bool {
  if idx < 0 || idx >= chars.length() {
    false
  } else {
    is_ascii_word(chars[idx])
  }
}

///|
fn AnchorKind::matches(
  self : AnchorKind,
  chars : Array[Char],
  pos : Int,
) -> Bool {
  let len = chars.length()
  match self {
    BeginText => pos == 0
    EndText => pos == len
    BeginLine => pos == 0 || chars[pos - 1] == '\n'
    EndLine => pos == len || chars[pos] == '\n'
    WordBoundary => is_word_at(chars, pos - 1) != is_word_at(chars, pos)
    NotWordBoundary => is_word_at(chars, pos - 1) == is_word_at(chars, pos)
  }
}

///|
priv struct Parser {
  chars : Array[Char]
  mut index : Int
  mut flags : Flags
  mut depth : Int
  budget : EvalBudget?
  mut limit_err : LimitError?
}

///|
fn Parser::new(chars : Array[Char], budget? : EvalBudget) -> Parser {
  {
    chars,
    index: 0,
    flags: Flags::default(),
    depth: 0,
    budget,
    limit_err: None,
  }
}

///|
fn Parser::peek(self : Parser) -> Char? {
  if self.limit_err is Some(_) {
    return None
  }
  if self.index < self.chars.length() {
    Some(self.chars[self.index])
  } else {
    None
  }
}

///|
fn Parser::peek_at(self : Parser, delta : Int) -> Char? {
  if self.limit_err is Some(_) {
    return None
  }
  let target = self.index + delta
  if target >= 0 && target < self.chars.length() {
    Some(self.chars[target])
  } else {
    None
  }
}

///|
fn Parser::advance(self : Parser) -> Char? {
  if self.limit_err is Some(_) {
    return None
  }
  match self.budget {
    Some(b) =>
      match b.consume_step() {
        Ok(_) => ()
        Err(e) => {
          self.limit_err = Some(e)
          return None
        }
      }
    None => ()
  }
  if self.index < self.chars.length() {
    let ch = self.chars[self.index]
    self.index += 1
    Some(ch)
  } else {
    None
  }
}

///|
fn Parser::parse_hex_fixed(self : Parser, count : Int) -> Result[Char, String] {
  let mut code = 0
  for _ in 0..<count {
    match self.advance() {
      Some(ch) =>
        match hex_value(ch) {
          Some(d) => code = (code << 4) | d
          None => return Err("invalid hex escape sequence in regex")
        }
      None => return Err("truncated hex escape sequence in regex")
    }
  }
  match code.to_char() {
    Some(ch) => Ok(ch)
    None => Err("invalid Unicode codepoint in regex escape")
  }
}

///|
fn Parser::parse_hex_braced(self : Parser) -> Result[Char, String] {
  let mut code = 0
  let mut digits = 0
  let mut overflow = false
  while true {
    match self.advance() {
      None => return Err("unclosed braced hex escape in regex")
      Some('}') => {
        if digits == 0 {
          return Err("empty braced hex escape in regex")
        }
        if overflow {
          return Err("Unicode codepoint out of range in regex escape")
        }
        match code.to_char() {
          Some(ch) => return Ok(ch)
          None => return Err("invalid Unicode codepoint in regex escape")
        }
      }
      Some(ch) =>
        match hex_value(ch) {
          Some(d) => {
            digits += 1
            if code > 0x10FFFF {
              overflow = true
            } else {
              code = (code << 4) | d
              if code > 0x10FFFF {
                overflow = true
              }
            }
          }
          None => return Err("invalid hex digit in braced regex escape")
        }
    }
  }
  Err("unclosed braced hex escape in regex")
}

///|
fn Parser::parse_unicode_property(
  self : Parser,
  is_upper_p : Bool,
) -> Result[Array[(Int, Int)], String] {
  let prefix = if is_upper_p { "P" } else { "p" }
  let name = match self.peek() {
    None => return Err("truncated Unicode property escape in regex")
    Some('{') => {
      ignore(self.advance())
      let buf = StringBuilder()
      let mut closed = false
      while true {
        match self.advance() {
          None => break
          Some('}') => {
            closed = true
            break
          }
          Some(ch) => buf.write_char(ch)
        }
      }
      if !closed {
        return Err("unclosed Unicode property escape in regex")
      }
      let s = buf.to_string()
      if s.is_empty() {
        return Err("empty Unicode property escape in regex")
      }
      s
    }
    Some(ch) =>
      if (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') {
        ignore(self.advance())
        ch.to_string()
      } else {
        return Err(
          "invalid Unicode property escape '\\" +
          prefix +
          ch.to_string() +
          "' in regex",
        )
      }
  }
  match unicode_property_ranges(name) {
    Some(ranges) => Ok(ranges)
    None =>
      Err(
        "unsupported Unicode property '\\" + prefix + "{" + name + "}' in regex",
      )
  }
}

///|
fn Parser::parse_posix_class(
  self : Parser,
) -> Result[(Array[(Int, Int)], Bool), String] {
  // Opening "[: " has been peeked: consume '[' and ':'.
  ignore(self.advance())
  ignore(self.advance())
  let negated = if self.peek() == Some('^') {
    ignore(self.advance())
    true
  } else {
    false
  }
  let buf = StringBuilder()
  while true {
    match self.peek() {
      None => return Err("unclosed POSIX character class in regex")
      Some(':') if self.peek_at(1) == Some(']') => {
        ignore(self.advance())
        ignore(self.advance())
        break
      }
      Some(']') => return Err("unclosed POSIX character class in regex")
      Some(ch) => {
        ignore(self.advance())
        buf.write_char(ch)
      }
    }
  }
  let name = buf.to_string()
  match posix_class_ranges(name) {
    Some(ranges) => Ok((ranges, negated))
    None =>
      Err(
        "unknown POSIX character class '[:" +
        (if negated { "^" } else { "" }) +
        name +
        ":]' in regex",
      )
  }
}

///|
fn Parser::parse_escape_char_or_shorthand(
  self : Parser,
  in_class : Bool,
) -> Result[ClassAtom, String] {
  match self.advance() {
    None => Err("trailing backslash in regex")
    Some('d') => Ok(Shorthand(Digit))
    Some('D') => Ok(Shorthand(NotDigit))
    Some('w') => Ok(Shorthand(Word))
    Some('W') => Ok(Shorthand(NotWord))
    Some('s') => Ok(Shorthand(Space))
    Some('S') => Ok(Shorthand(NotSpace))
    Some('p') =>
      match self.parse_unicode_property(false) {
        Ok(rs) => Ok(RangeSet(rs, false))
        Err(e) => Err(e)
      }
    Some('P') =>
      match self.parse_unicode_property(true) {
        Ok(rs) => Ok(RangeSet(rs, true))
        Err(e) => Err(e)
      }
    Some('n') => Ok(Char('\n'))
    Some('r') => Ok(Char('\r'))
    Some('t') => Ok(Char('\t'))
    Some('f') => Ok(Char('\u{0c}'))
    Some('v') => Ok(Char('\u{0b}'))
    Some('a') => Ok(Char('\u{07}'))
    Some('x') =>
      if self.peek() == Some('{') {
        ignore(self.advance())
        match self.parse_hex_braced() {
          Ok(ch) => Ok(Char(ch))
          Err(e) => Err(e)
        }
      } else {
        match self.parse_hex_fixed(2) {
          Ok(ch) => Ok(Char(ch))
          Err(e) => Err(e)
        }
      }
    Some('u') =>
      if self.peek() == Some('{') {
        ignore(self.advance())
        match self.parse_hex_braced() {
          Ok(ch) => Ok(Char(ch))
          Err(e) => Err(e)
        }
      } else {
        match self.parse_hex_fixed(4) {
          Ok(ch) => Ok(Char(ch))
          Err(e) => Err(e)
        }
      }
    Some(ch) =>
      if is_ascii_punct(ch) {
        Ok(Char(ch))
      } else if in_class {
        Err(
          "invalid escape sequence '\\" +
          ch.to_string() +
          "' in character class",
        )
      } else {
        Err("invalid escape sequence '\\" + ch.to_string() + "' in regex")
      }
  }
}

///|
fn Parser::parse_escape_atom(self : Parser) -> Result[Ast, String] {
  match self.peek() {
    None => Err("trailing backslash in regex")
    Some('A') => {
      ignore(self.advance())
      Ok(AtomAssert(BeginText))
    }
    Some('z') => {
      ignore(self.advance())
      Ok(AtomAssert(EndText))
    }
    Some('b') => {
      ignore(self.advance())
      Ok(AtomAssert(WordBoundary))
    }
    Some('B') => {
      ignore(self.advance())
      Ok(AtomAssert(NotWordBoundary))
    }
    Some('p') | Some('P') => {
      let negated = self.advance() == Some('P')
      match self.parse_unicode_property(negated) {
        Ok(rs) =>
          Ok(
            AtomClass(
              compile_char_class(
                negated,
                [RangeSet(rs, false)],
                self.flags.case_insensitive,
              ),
            ),
          )
        Err(e) => Err(e)
      }
    }
    _ =>
      match self.parse_escape_char_or_shorthand(false) {
        Ok(Char(ch)) => Ok(AtomMatch(Literal(ch, self.flags.case_insensitive)))
        Ok(Shorthand(kind)) =>
          if self.flags.case_insensitive {
            Ok(AtomClass(compile_char_class(false, [Shorthand(kind)], true)))
          } else {
            Ok(AtomMatch(Shorthand(kind)))
          }
        Ok(RangeSet(rs, is_neg)) =>
          Ok(
            AtomClass(
              compile_char_class(
                false,
                [RangeSet(rs, is_neg)],
                self.flags.case_insensitive,
              ),
            ),
          )
        Err(e) => Err(e)
      }
  }
}

///|
fn Parser::parse_class_atom(self : Parser) -> Result[ClassAtom, String] {
  match self.peek() {
    None => Err("unclosed character class in regex")
    Some('[') if self.peek_at(1) == Some(':') =>
      match self.parse_posix_class() {
        Ok((rs, neg)) => Ok(RangeSet(rs, neg))
        Err(e) => Err(e)
      }
    Some('\\') => {
      ignore(self.advance())
      self.parse_escape_char_or_shorthand(true)
    }
    Some(_) =>
      match self.advance() {
        Some(ch) => Ok(Char(ch))
        None => Err("unclosed character class in regex")
      }
  }
}

///|
fn Parser::parse_char_class(self : Parser) -> Result[Ast, String] {
  // Opening '[' has already been consumed.
  let negated = if self.peek() == Some('^') {
    ignore(self.advance())
    true
  } else {
    false
  }
  let items : Array[ClassItem] = []
  let mut first = true
  while true {
    match self.peek() {
      None => return Err("unclosed character class in regex")
      Some(']') if !first => {
        ignore(self.advance())
        return Ok(
          AtomClass(
            compile_char_class(negated, items, self.flags.case_insensitive),
          ),
        )
      }
      _ => {
        let atom = match self.parse_class_atom() {
          Ok(a) => a
          Err(e) => return Err(e)
        }
        first = false
        match atom {
          Char(lo) =>
            if self.peek() == Some('-') &&
              self.peek_at(1) != Some(']') &&
              self.peek_at(1) != None {
              ignore(self.advance()) // consume '-'
              let end_atom = match self.parse_class_atom() {
                Ok(a) => a
                Err(e) => return Err(e)
              }
              match end_atom {
                Char(hi) => {
                  if lo.to_int() > hi.to_int() {
                    return Err(
                      "invalid character class range '" +
                      lo.to_string() +
                      "-" +
                      hi.to_string() +
                      "' in regex",
                    )
                  }
                  items.push(Range(lo, hi))
                }
                Shorthand(_) | RangeSet(_, _) =>
                  return Err(
                    "invalid character class range: shorthand class cannot be range endpoint",
                  )
              }
            } else {
              items.push(Single(lo))
            }
          Shorthand(kind) => items.push(Shorthand(kind))
          RangeSet(rs, neg) => items.push(RangeSet(rs, neg))
        }
      }
    }
  }
  Err("unclosed character class in regex")
}

///|
fn Parser::parse_uint_bounded(self : Parser) -> (Int, Bool) {
  let mut val = 0
  let mut overflow = false
  while true {
    match self.peek() {
      Some(ch) if is_ascii_digit(ch) => {
        ignore(self.advance())
        let d = ch.to_int() - '0'.to_int()
        if val > MAX_REPEAT_COUNT {
          overflow = true
        } else {
          val = val * 10 + d
          if val > MAX_REPEAT_COUNT {
            overflow = true
          }
        }
      }
      _ => break
    }
  }
  (val, overflow)
}

///|
/// Attempts to parse `{m}`, `{m,}`, or `{m,n}` at the current `{`.
/// Returns:
/// - `Ok(Some((min, max)))` if a valid counted quantifier was parsed.
/// - `Ok(None)` if `{` does not form quantifier syntax (caller treats `{` as literal).
/// - `Err(msg)` if `{m,n}` syntax was recognized but violates bounds or `min > max`.
fn Parser::try_parse_counted_quantifier(
  self : Parser,
) -> Result[(Int, Int?)?, String] {
  if self.peek() != Some('{') {
    return Ok(None)
  }
  let saved = self.index
  ignore(self.advance()) // consume '{'
  match self.peek() {
    Some(ch) if is_ascii_digit(ch) => ()
    _ => {
      self.index = saved
      return Ok(None)
    }
  }
  let (min_val, min_overflow) = self.parse_uint_bounded()
  match self.peek() {
    Some('}') => {
      ignore(self.advance())
      if min_overflow {
        return Err(
          "regex too complex: repeat count exceeds limit (" +
          MAX_REPEAT_COUNT.to_string() +
          ")",
        )
      }
      Ok(Some((min_val, Some(min_val))))
    }
    Some(',') => {
      ignore(self.advance())
      match self.peek() {
        Some('}') => {
          ignore(self.advance())
          if min_overflow {
            return Err(
              "regex too complex: repeat count exceeds limit (" +
              MAX_REPEAT_COUNT.to_string() +
              ")",
            )
          }
          Ok(Some((min_val, None)))
        }
        Some(ch) if is_ascii_digit(ch) => {
          let (max_val, max_overflow) = self.parse_uint_bounded()
          if self.peek() == Some('}') {
            ignore(self.advance())
            if min_overflow || max_overflow {
              return Err(
                "regex too complex: repeat count exceeds limit (" +
                MAX_REPEAT_COUNT.to_string() +
                ")",
              )
            }
            if max_val < min_val {
              return Err(
                "invalid quantifier range {" +
                min_val.to_string() +
                "," +
                max_val.to_string() +
                "} in regex",
              )
            }
            Ok(Some((min_val, Some(max_val))))
          } else {
            self.index = saved
            Ok(None)
          }
        }
        _ => {
          self.index = saved
          Ok(None)
        }
      }
    }
    _ => {
      self.index = saved
      Ok(None)
    }
  }
}

///|
fn Parser::parse_group(self : Parser) -> Result[PieceResult, String] {
  // Opening '(' has already been consumed.
  if self.depth >= MAX_GROUP_DEPTH {
    return Err(
      "regex too complex: exceeds maximum group nesting depth (" +
      MAX_GROUP_DEPTH.to_string() +
      ")",
    )
  }
  if self.peek() == Some('?') {
    ignore(self.advance()) // consume '?'
    match self.peek() {
      None => return Err("unclosed group in regex")
      Some(':') => {
        ignore(self.advance())
        let saved_flags = self.flags.copy()
        self.depth += 1
        let body = self.parse_alt()
        self.depth -= 1
        self.flags = saved_flags
        match body {
          Err(e) => return Err(e)
          Ok(ast) => {
            if self.peek() != Some(')') {
              return Err("unclosed group in regex")
            }
            ignore(self.advance())
            return Ok(Node(ast))
          }
        }
      }
      _ => {
        let new_flags = self.flags.copy()
        let mut negating = false
        let mut saw_flag = false
        let mut saw_flag_after_minus = false
        while true {
          match self.peek() {
            None => return Err("unclosed flag group in regex")
            Some(')') => {
              if !saw_flag || (negating && !saw_flag_after_minus) {
                return Err("invalid empty flag specification in regex")
              }
              ignore(self.advance())
              self.flags = new_flags
              return Ok(FlagOnly)
            }
            Some(':') => {
              if !saw_flag || (negating && !saw_flag_after_minus) {
                return Err("invalid empty flag specification in regex")
              }
              ignore(self.advance())
              let saved_flags = self.flags.copy()
              self.flags = new_flags
              self.depth += 1
              let body = self.parse_alt()
              self.depth -= 1
              self.flags = saved_flags
              match body {
                Err(e) => return Err(e)
                Ok(ast) => {
                  if self.peek() != Some(')') {
                    return Err("unclosed group in regex")
                  }
                  ignore(self.advance())
                  return Ok(Node(ast))
                }
              }
            }
            Some('-') => {
              if negating {
                return Err("duplicate '-' in regex flag specification")
              }
              ignore(self.advance())
              negating = true
            }
            Some('i') => {
              ignore(self.advance())
              new_flags.case_insensitive = !negating
              saw_flag = true
              if negating {
                saw_flag_after_minus = true
              }
            }
            Some('m') => {
              ignore(self.advance())
              new_flags.multiline = !negating
              saw_flag = true
              if negating {
                saw_flag_after_minus = true
              }
            }
            Some('s') => {
              ignore(self.advance())
              new_flags.dotall = !negating
              saw_flag = true
              if negating {
                saw_flag_after_minus = true
              }
            }
            Some(ch) =>
              return Err("invalid regex flag '" + ch.to_string() + "'")
          }
        }
        return Err("unclosed flag group in regex")
      }
    }
  } else {
    let saved_flags = self.flags.copy()
    self.depth += 1
    let body = self.parse_alt()
    self.depth -= 1
    self.flags = saved_flags
    match body {
      Err(e) => Err(e)
      Ok(ast) => {
        if self.peek() != Some(')') {
          return Err("unclosed group in regex")
        }
        ignore(self.advance())
        Ok(Node(ast))
      }
    }
  }
}

///|
fn Parser::parse_piece(self : Parser) -> Result[PieceResult, String] {
  let atom : Ast = match self.peek() {
    None => return Err("unexpected end of regex")
    Some('(') => {
      ignore(self.advance())
      match self.parse_group() {
        Ok(FlagOnly) => return Ok(FlagOnly)
        Ok(Node(ast)) => ast
        Err(e) => return Err(e)
      }
    }
    Some('[') => {
      ignore(self.advance())
      match self.parse_char_class() {
        Ok(ast) => ast
        Err(e) => return Err(e)
      }
    }
    Some('.') => {
      ignore(self.advance())
      AtomMatch(AnyChar(self.flags.dotall))
    }
    Some('^') => {
      ignore(self.advance())
      if self.flags.multiline {
        AtomAssert(BeginLine)
      } else {
        AtomAssert(BeginText)
      }
    }
    Some('$') => {
      ignore(self.advance())
      if self.flags.multiline {
        AtomAssert(EndLine)
      } else {
        AtomAssert(EndText)
      }
    }
    Some('\\') => {
      ignore(self.advance())
      match self.parse_escape_atom() {
        Ok(ast) => ast
        Err(e) => return Err(e)
      }
    }
    Some(ch) if ch == '*' || ch == '+' || ch == '?' =>
      return Err("missing argument to quantifier '" + ch.to_string() + "'")
    Some('{') =>
      match self.try_parse_counted_quantifier() {
        Ok(Some(_)) => return Err("missing argument to counted quantifier")
        Err(e) => return Err(e)
        Ok(None) => {
          ignore(self.advance())
          AtomMatch(Literal('{', self.flags.case_insensitive))
        }
      }
    Some(ch) => {
      ignore(self.advance())
      AtomMatch(Literal(ch, self.flags.case_insensitive))
    }
  }
  // Parse at most one optional quantifier (with optional lazy '?').
  match self.peek() {
    Some('*') => {
      ignore(self.advance())
      let greedy = if self.peek() == Some('?') {
        ignore(self.advance())
        false
      } else {
        true
      }
      Ok(Node(Repeat(atom, 0, None, greedy)))
    }
    Some('+') => {
      ignore(self.advance())
      let greedy = if self.peek() == Some('?') {
        ignore(self.advance())
        false
      } else {
        true
      }
      Ok(Node(Repeat(atom, 1, None, greedy)))
    }
    Some('?') => {
      ignore(self.advance())
      let greedy = if self.peek() == Some('?') {
        ignore(self.advance())
        false
      } else {
        true
      }
      Ok(Node(Repeat(atom, 0, Some(1), greedy)))
    }
    Some('{') =>
      match self.try_parse_counted_quantifier() {
        Ok(Some((min_val, max_val))) => {
          let greedy = if self.peek() == Some('?') {
            ignore(self.advance())
            false
          } else {
            true
          }
          Ok(Node(Repeat(atom, min_val, max_val, greedy)))
        }
        Ok(None) => Ok(Node(atom))
        Err(e) => Err(e)
      }
    _ => Ok(Node(atom))
  }
}

///|
fn Parser::parse_concat(self : Parser) -> Result[Ast, String] {
  let parts : Array[Ast] = []
  while true {
    match self.peek() {
      None | Some('|') | Some(')') => break
      _ =>
        match self.parse_piece() {
          Ok(FlagOnly) => ()
          Ok(Node(node)) => parts.push(node)
          Err(e) => return Err(e)
        }
    }
  }
  if parts.is_empty() {
    Ok(Empty)
  } else if parts.length() == 1 {
    Ok(parts[0])
  } else {
    Ok(Concat(parts))
  }
}

///|
fn Parser::parse_alt(self : Parser) -> Result[Ast, String] {
  let first = match self.parse_concat() {
    Ok(node) => node
    Err(e) => return Err(e)
  }
  if self.peek() != Some('|') {
    return Ok(first)
  }
  let branches : Array[Ast] = [first]
  while self.peek() == Some('|') {
    ignore(self.advance())
    match self.parse_concat() {
      Ok(node) => branches.push(node)
      Err(e) => return Err(e)
    }
  }
  Ok(Alt(branches))
}

///|
priv struct Compiler {
  states : Array[NfaState]
  class_pool : Array[CompiledClass]
  mut ops : Int
  budget : EvalBudget?
  mut limit_err : LimitError?
}

///|
fn Compiler::new(budget? : EvalBudget) -> Compiler {
  { states: [Accept], class_pool: [], ops: 0, budget, limit_err: None, }
}

///|
fn Compiler::intern_class(self : Compiler, cls : CompiledClass) -> Int {
  for i in 0..<self.class_pool.length() {
    if self.class_pool[i] == cls {
      return i
    }
  }
  let id = self.class_pool.length()
  self.class_pool.push(cls)
  id
}

///|
fn Compiler::consume_op(self : Compiler) -> Result[Unit, String] {
  match self.budget {
    Some(b) =>
      match b.consume_step() {
        Ok(_) => ()
        Err(e) => {
          self.limit_err = Some(e)
          return Err(e.message())
        }
      }
    None => ()
  }
  self.ops += 1
  if self.ops > MAX_COMPILE_OPS {
    Err("regex too complex: exceeds compilation budget")
  } else {
    Ok(())
  }
}

///|
fn Compiler::emit(self : Compiler, state : NfaState) -> Result[Int, String] {
  if self.states.length() >= MAX_NFA_STATES {
    return Err(
      "regex too complex: exceeds state limit (" +
      MAX_NFA_STATES.to_string() +
      ")",
    )
  }
  let id = self.states.length()
  self.states.push(state)
  Ok(id)
}

///|
fn Compiler::compile_plus(
  self : Compiler,
  inner : Ast,
  next : Int,
  greedy : Bool,
) -> Result[Int, String] {
  let split_id = match self.emit(Accept) {
    Ok(id) => id
    Err(e) => return Err(e)
  }
  let body = match self.compile(inner, split_id) {
    Ok(id) => id
    Err(e) => return Err(e)
  }
  self.states[split_id] = if greedy {
    Split(body, next)
  } else {
    Split(next, body)
  }
  Ok(body)
}

///|
fn ast_can_match_empty(node : Ast) -> Bool {
  match node {
    Empty | AtomAssert(_) => true
    AtomMatch(_) | AtomClass(_) => false
    Concat(parts) => {
      for part in parts {
        if !ast_can_match_empty(part) {
          return false
        }
      }
      true
    }
    Alt(branches) => {
      for branch in branches {
        if ast_can_match_empty(branch) {
          return true
        }
      }
      false
    }
    Repeat(inner, min_val, _, _) => min_val == 0 || ast_can_match_empty(inner)
  }
}

///|
fn Compiler::compile(
  self : Compiler,
  node : Ast,
  next : Int,
) -> Result[Int, String] {
  match self.consume_op() {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  match node {
    Empty => Ok(next)
    AtomMatch(matcher) => self.emit(Match(matcher, next))
    AtomClass(cls) => {
      let cid = self.intern_class(cls)
      self.emit(Match(CharClass(cid), next))
    }
    AtomAssert(anchor) => self.emit(Assert(anchor, next))
    Concat(parts) => {
      let mut cur = next
      let mut i = parts.length() - 1
      while i >= 0 {
        cur = match self.compile(parts[i], cur) {
          Ok(id) => id
          Err(e) => return Err(e)
        }
        i -= 1
      }
      Ok(cur)
    }
    Alt(branches) => {
      if branches.is_empty() {
        return Ok(next)
      }
      let mut cur = match self.compile(branches[branches.length() - 1], next) {
        Ok(id) => id
        Err(e) => return Err(e)
      }
      let mut i = branches.length() - 2
      while i >= 0 {
        let lhs = match self.compile(branches[i], next) {
          Ok(id) => id
          Err(e) => return Err(e)
        }
        cur = match self.emit(Split(lhs, cur)) {
          Ok(id) => id
          Err(e) => return Err(e)
        }
        i -= 1
      }
      Ok(cur)
    }
    Repeat(inner, min_val, max_opt, greedy) =>
      match max_opt {
        None =>
          if min_val == 0 {
            if ast_can_match_empty(inner) {
              let plus_entry = match self.compile_plus(inner, next, greedy) {
                Ok(id) => id
                Err(e) => return Err(e)
              }
              let entry_split = if greedy {
                Split(plus_entry, next)
              } else {
                Split(next, plus_entry)
              }
              self.emit(entry_split)
            } else {
              let split_id = match self.emit(Accept) {
                Ok(id) => id
                Err(e) => return Err(e)
              }
              let body = match self.compile(inner, split_id) {
                Ok(id) => id
                Err(e) => return Err(e)
              }
              self.states[split_id] = if greedy {
                Split(body, next)
              } else {
                Split(next, body)
              }
              Ok(split_id)
            }
          } else {
            let mut cur = match self.compile_plus(inner, next, greedy) {
              Ok(id) => id
              Err(e) => return Err(e)
            }
            for _ in 0..<(min_val - 1) {
              match self.consume_op() {
                Ok(_) => ()
                Err(e) => return Err(e)
              }
              cur = match self.compile(inner, cur) {
                Ok(id) => id
                Err(e) => return Err(e)
              }
            }
            Ok(cur)
          }
        Some(max_val) => {
          let mut cur = next
          let opt_count = max_val - min_val
          for _ in 0..<opt_count {
            match self.consume_op() {
              Ok(_) => ()
              Err(e) => return Err(e)
            }
            let copy = match self.compile(inner, cur) {
              Ok(id) => id
              Err(e) => return Err(e)
            }
            let split_state = if greedy {
              Split(copy, next)
            } else {
              Split(next, copy)
            }
            cur = match self.emit(split_state) {
              Ok(id) => id
              Err(e) => return Err(e)
            }
          }
          for _ in 0..<min_val {
            match self.consume_op() {
              Ok(_) => ()
              Err(e) => return Err(e)
            }
            cur = match self.compile(inner, cur) {
              Ok(id) => id
              Err(e) => return Err(e)
            }
          }
          Ok(cur)
        }
      }
  }
}

///|
/// Compiles a regular expression pattern into a linear-time Thompson NFA.
///
/// Rejects invalid syntax and patterns that exceed bounded compilation limits.
pub fn compile_regex(pattern : String) -> Result[CompiledRegex, String] {
  let chars : Array[Char] = []
  for ch in pattern {
    if chars.length() >= MAX_PATTERN_CHARS {
      return Err(
        "regex too complex: pattern length exceeds limit (" +
        MAX_PATTERN_CHARS.to_string() +
        ")",
      )
    }
    chars.push(ch)
  }
  let parser = Parser::new(chars)
  let ast = match parser.parse_alt() {
    Ok(a) => a
    Err(e) => return Err(e)
  }
  if parser.peek() != None {
    return Err("unmatched ')' in regex")
  }
  let compiler = Compiler::new()
  let start = match compiler.compile(ast, 0) {
    Ok(id) => id
    Err(e) => return Err(e)
  }
  Ok({ pattern, start, states: compiler.states, classes: compiler.class_pool, })
}

///|
fn add_epsilon_closure(
  states : Array[NfaState],
  chars : Array[Char],
  pos : Int,
  initial : Int,
  out : Array[Int],
  visited : Array[Int],
  gen : Int,
  stack : Array[Int],
) -> Bool {
  stack.clear()
  stack.push(initial)
  while true {
    match stack.pop() {
      None => break
      Some(s) => {
        if visited[s] == gen {
          continue
        }
        visited[s] = gen
        match states[s] {
          Accept => return true
          Match(_, _) => out.push(s)
          Assert(anchor, next) =>
            if anchor.matches(chars, pos) {
              stack.push(next)
            }
          Split(out1, out2) => {
            stack.push(out2)
            stack.push(out1)
          }
        }
      }
    }
  }
  false
}

///|
/// Returns `true` if `input` matches this compiled regular expression
/// (unanchored RE2 / CUE `=~` substring semantics by default).
pub fn CompiledRegex::is_match(self : CompiledRegex, input : String) -> Bool {
  let chars = input.to_array()
  let n_states = self.states.length()
  let n_classes = self.classes.length()
  let visited = Array::make(n_states, 0)
  let class_cache_gen = Array::make(n_classes, 0)
  let class_cache_val = Array::make(n_classes, false)
  let stack : Array[Int] = []
  let mut curr : Array[Int] = []
  let mut next : Array[Int] = []
  let mut gen = 1
  if add_epsilon_closure(
      self.states,
      chars,
      0,
      self.start,
      curr,
      visited,
      gen,
      stack,
    ) {
    return true
  }
  for pos in 0..<chars.length() {
    let ch = chars[pos]
    gen += 1
    if gen == 0x7FFFFFFF {
      for i in 0..<n_states {
        visited[i] = 0
      }
      for i in 0..<n_classes {
        class_cache_gen[i] = 0
      }
      gen = 1
    }
    next.clear()
    for s in curr {
      match self.states[s] {
        Match(matcher, target) =>
          if matcher.matches(
              ch,
              self.classes,
              class_cache_gen,
              class_cache_val,
              gen,
            ) {
            if add_epsilon_closure(
                self.states,
                chars,
                pos + 1,
                target,
                next,
                visited,
                gen,
                stack,
              ) {
              return true
            }
          }
        _ => ()
      }
    }
    if add_epsilon_closure(
        self.states,
        chars,
        pos + 1,
        self.start,
        next,
        visited,
        gen,
        stack,
      ) {
      return true
    }
    let tmp = curr
    curr = next
    next = tmp
  }
  false
}

///|
fn add_find_epsilon_closure(
  states : Array[NfaState],
  chars : Array[Char],
  pos : Int,
  initial : Int,
  start_pos : Int,
  out_states : Array[Int],
  out_starts : Array[Int],
  visited : Array[Int],
  gen : Int,
  stack : Array[Int],
) -> Bool {
  stack.clear()
  stack.push(initial)
  while true {
    match stack.pop() {
      None => break
      Some(s) => {
        if visited[s] == gen {
          continue
        }
        visited[s] = gen
        match states[s] {
          Accept => return true
          Match(_, _) => {
            out_states.push(s)
            out_starts.push(start_pos)
          }
          Assert(anchor, next) =>
            if anchor.matches(chars, pos) {
              stack.push(next)
            }
          Split(out1, out2) => {
            stack.push(out2)
            stack.push(out1)
          }
        }
      }
    }
  }
  false
}

///|
/// Finds the leftmost-first RE2 match of this compiled regex in `input`,
/// executing in linear `O(states * chars)` time with zero backtracking.
///
/// Explicitly distinguishes `None` (no match) from `Some("")` (empty match).
pub fn CompiledRegex::find(self : CompiledRegex, input : String) -> String? {
  let chars = input.to_array()
  let n_states = self.states.length()
  let n_classes = self.classes.length()
  let visited = Array::make(n_states, 0)
  let class_cache_gen = Array::make(n_classes, 0)
  let class_cache_val = Array::make(n_classes, false)
  let stack : Array[Int] = []
  let mut curr_states : Array[Int] = []
  let mut curr_starts : Array[Int] = []
  let mut next_states : Array[Int] = []
  let mut next_starts : Array[Int] = []
  let mut best_match : (Int, Int)? = None
  let mut gen = 1
  if add_find_epsilon_closure(
      self.states,
      chars,
      0,
      self.start,
      0,
      curr_states,
      curr_starts,
      visited,
      gen,
      stack,
    ) {
    best_match = Some((0, 0))
  }
  for pos in 0..<chars.length() {
    if curr_states.is_empty() && best_match is Some(_) {
      break
    }
    let ch = chars[pos]
    gen += 1
    if gen == 0x7FFFFFFF {
      for i in 0..<n_states {
        visited[i] = 0
      }
      for i in 0..<n_classes {
        class_cache_gen[i] = 0
      }
      gen = 1
    }
    next_states.clear()
    next_starts.clear()
    for i in 0..<curr_states.length() {
      let s = curr_states[i]
      let sp = curr_starts[i]
      match self.states[s] {
        Match(matcher, target) =>
          if matcher.matches(
              ch,
              self.classes,
              class_cache_gen,
              class_cache_val,
              gen,
            ) {
            if add_find_epsilon_closure(
                self.states,
                chars,
                pos + 1,
                target,
                sp,
                next_states,
                next_starts,
                visited,
                gen,
                stack,
              ) {
              best_match = Some((sp, pos + 1))
              break
            }
          }
        _ => ()
      }
    }
    if best_match is None {
      if add_find_epsilon_closure(
          self.states,
          chars,
          pos + 1,
          self.start,
          pos + 1,
          next_states,
          next_starts,
          visited,
          gen,
          stack,
        ) {
        best_match = Some((pos + 1, pos + 1))
      }
    }
    let tmp_s = curr_states
    curr_states = next_states
    next_states = tmp_s
    let tmp_p = curr_starts
    curr_starts = next_starts
    next_starts = tmp_p
  }
  match best_match {
    None => None
    Some((start_idx, end_idx)) => {
      let buf = StringBuilder()
      for i in start_idx..<end_idx {
        buf.write_char(chars[i])
      }
      Some(buf.to_string())
    }
  }
}

///|
/// Compiles `pattern` and tests whether it matches `input`.
pub fn regex_match(pattern : String, input : String) -> Result[Bool, String] {
  match compile_regex(pattern) {
    Ok(re) => Ok(re.is_match(input))
    Err(e) => Err(e)
  }
}

///|
/// Compiles `pattern` and finds the leftmost-first match in `input`.
pub fn regex_find(pattern : String, input : String) -> Result[String?, String] {
  match compile_regex(pattern) {
    Ok(re) => Ok(re.find(input))
    Err(e) => Err(e)
  }
}

///|
fn scan_chars_with_budget(
  s : String,
  max_chars : Int?,
  budget : EvalBudget,
) -> Result[Array[Char], CueError] {
  let out : Array[Char] = []
  for ch in s {
    match budget.consume_step() {
      Ok(_) => ()
      Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    }
    match max_chars {
      Some(limit) =>
        if out.length() >= limit {
          return Err(
            CueError::new(
              RegexConflict,
              "regex pattern exceeds maximum length of \{limit} characters",
            ),
          )
        }
      None => ()
    }
    out.push(ch)
  }
  Ok(out)
}

///|
/// Compiles a regular expression pattern into a linear-time Thompson NFA while
/// accounting parsing and compilation steps against `budget`.
pub fn compile_regex_with_budget(
  pattern : String,
  budget : EvalBudget,
) -> Result[CompiledRegex, CueError] {
  match budget.consume_step() {
    Ok(_) => ()
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
  }
  let chars = match
    scan_chars_with_budget(pattern, Some(MAX_PATTERN_CHARS), budget) {
    Ok(cs) => cs
    Err(e) => return Err(e)
  }
  let parser = Parser::new(chars, budget~)
  let ast_res = parser.parse_alt()
  match parser.limit_err {
    Some(e) => return Err(CueError::new(ResourceLimit, e.message()))
    None => ()
  }
  let ast = match ast_res {
    Ok(a) => a
    Err(e) => return Err(CueError::new(RegexConflict, e))
  }
  if parser.peek() != None {
    return Err(CueError::new(RegexConflict, "unmatched ')' in regex"))
  }
  let compiler = Compiler::new(budget~)
  let start_res = compiler.compile(ast, 0)
  match compiler.limit_err {
    Some(e) => return Err(CueError::new(ResourceLimit, e.message()))
    None => ()
  }
  let start = match start_res {
    Ok(id) => id
    Err(e) => return Err(CueError::new(RegexConflict, e))
  }
  Ok({ pattern, start, states: compiler.states, classes: compiler.class_pool, })
}

///|
fn add_epsilon_closure_with_budget(
  states : Array[NfaState],
  chars : Array[Char],
  pos : Int,
  initial : Int,
  out : Array[Int],
  visited : Array[Int],
  gen : Int,
  stack : Array[Int],
  budget : EvalBudget,
) -> Result[Bool, CueError] {
  stack.clear()
  stack.push(initial)
  while true {
    match stack.pop() {
      None => break
      Some(s) => {
        match budget.consume_step() {
          Ok(_) => ()
          Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
        }
        if visited[s] == gen {
          continue
        }
        visited[s] = gen
        match states[s] {
          Accept => return Ok(true)
          Match(_, _) => out.push(s)
          Assert(anchor, next) =>
            if anchor.matches(chars, pos) {
              stack.push(next)
            }
          Split(out1, out2) => {
            stack.push(out2)
            stack.push(out1)
          }
        }
      }
    }
  }
  Ok(false)
}

///|
/// Returns `true` if `input` matches this compiled regular expression while
/// charging NFA execution steps against `budget`.
pub fn CompiledRegex::is_match_with_budget(
  self : CompiledRegex,
  input : String,
  budget : EvalBudget,
) -> Result[Bool, CueError] {
  match budget.consume_step() {
    Ok(_) => ()
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
  }
  let chars = match scan_chars_with_budget(input, None, budget) {
    Ok(cs) => cs
    Err(e) => return Err(e)
  }
  let n_states = self.states.length()
  let n_classes = self.classes.length()
  let visited = Array::make(n_states, 0)
  let class_cache_gen = Array::make(n_classes, 0)
  let class_cache_val = Array::make(n_classes, false)
  let stack : Array[Int] = []
  let mut curr : Array[Int] = []
  let mut next : Array[Int] = []
  let mut gen = 1
  match
    add_epsilon_closure_with_budget(
      self.states,
      chars,
      0,
      self.start,
      curr,
      visited,
      gen,
      stack,
      budget,
    ) {
    Ok(true) => return Ok(true)
    Ok(false) => ()
    Err(e) => return Err(e)
  }
  for pos in 0..<chars.length() {
    match budget.consume_step() {
      Ok(_) => ()
      Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    }
    let ch = chars[pos]
    gen += 1
    if gen == 0x7FFFFFFF {
      for i in 0..<n_states {
        visited[i] = 0
      }
      for i in 0..<n_classes {
        class_cache_gen[i] = 0
      }
      gen = 1
    }
    next.clear()
    for s in curr {
      match budget.consume_step() {
        Ok(_) => ()
        Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
      }
      match self.states[s] {
        Match(matcher, target) =>
          if matcher.matches(
              ch,
              self.classes,
              class_cache_gen,
              class_cache_val,
              gen,
            ) {
            match
              add_epsilon_closure_with_budget(
                self.states,
                chars,
                pos + 1,
                target,
                next,
                visited,
                gen,
                stack,
                budget,
              ) {
              Ok(true) => return Ok(true)
              Ok(false) => ()
              Err(e) => return Err(e)
            }
          }
        _ => ()
      }
    }
    match
      add_epsilon_closure_with_budget(
        self.states,
        chars,
        pos + 1,
        self.start,
        next,
        visited,
        gen,
        stack,
        budget,
      ) {
      Ok(true) => return Ok(true)
      Ok(false) => ()
      Err(e) => return Err(e)
    }
    let tmp = curr
    curr = next
    next = tmp
  }
  Ok(false)
}

///|
fn add_find_epsilon_closure_with_budget(
  states : Array[NfaState],
  chars : Array[Char],
  pos : Int,
  initial : Int,
  start_pos : Int,
  out_states : Array[Int],
  out_starts : Array[Int],
  visited : Array[Int],
  gen : Int,
  stack : Array[Int],
  budget : EvalBudget,
) -> Result[Bool, CueError] {
  stack.clear()
  stack.push(initial)
  while true {
    match stack.pop() {
      None => break
      Some(s) => {
        match budget.consume_step() {
          Ok(_) => ()
          Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
        }
        if visited[s] == gen {
          continue
        }
        visited[s] = gen
        match states[s] {
          Accept => return Ok(true)
          Match(_, _) => {
            out_states.push(s)
            out_starts.push(start_pos)
          }
          Assert(anchor, next) =>
            if anchor.matches(chars, pos) {
              stack.push(next)
            }
          Split(out1, out2) => {
            stack.push(out2)
            stack.push(out1)
          }
        }
      }
    }
  }
  Ok(false)
}

///|
/// Finds the leftmost-first RE2 match of this compiled regex in `input` while
/// charging NFA steps and output UTF-8 byte length against `budget`.
pub fn CompiledRegex::find_with_budget(
  self : CompiledRegex,
  input : String,
  budget : EvalBudget,
) -> Result[String?, CueError] {
  match budget.consume_step() {
    Ok(_) => ()
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
  }
  let chars = match scan_chars_with_budget(input, None, budget) {
    Ok(cs) => cs
    Err(e) => return Err(e)
  }
  let n_states = self.states.length()
  let n_classes = self.classes.length()
  let visited = Array::make(n_states, 0)
  let class_cache_gen = Array::make(n_classes, 0)
  let class_cache_val = Array::make(n_classes, false)
  let stack : Array[Int] = []
  let mut curr_states : Array[Int] = []
  let mut curr_starts : Array[Int] = []
  let mut next_states : Array[Int] = []
  let mut next_starts : Array[Int] = []
  let mut best_match : (Int, Int)? = None
  let mut gen = 1
  match
    add_find_epsilon_closure_with_budget(
      self.states,
      chars,
      0,
      self.start,
      0,
      curr_states,
      curr_starts,
      visited,
      gen,
      stack,
      budget,
    ) {
    Ok(true) => best_match = Some((0, 0))
    Ok(false) => ()
    Err(e) => return Err(e)
  }
  for pos in 0..<chars.length() {
    if curr_states.is_empty() && best_match is Some(_) {
      break
    }
    match budget.consume_step() {
      Ok(_) => ()
      Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    }
    let ch = chars[pos]
    gen += 1
    if gen == 0x7FFFFFFF {
      for i in 0..<n_states {
        visited[i] = 0
      }
      for i in 0..<n_classes {
        class_cache_gen[i] = 0
      }
      gen = 1
    }
    next_states.clear()
    next_starts.clear()
    for i in 0..<curr_states.length() {
      match budget.consume_step() {
        Ok(_) => ()
        Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
      }
      let s = curr_states[i]
      let sp = curr_starts[i]
      match self.states[s] {
        Match(matcher, target) =>
          if matcher.matches(
              ch,
              self.classes,
              class_cache_gen,
              class_cache_val,
              gen,
            ) {
            match
              add_find_epsilon_closure_with_budget(
                self.states,
                chars,
                pos + 1,
                target,
                sp,
                next_states,
                next_starts,
                visited,
                gen,
                stack,
                budget,
              ) {
              Ok(true) => {
                best_match = Some((sp, pos + 1))
                break
              }
              Ok(false) => ()
              Err(e) => return Err(e)
            }
          }
        _ => ()
      }
    }
    if best_match is None {
      match
        add_find_epsilon_closure_with_budget(
          self.states,
          chars,
          pos + 1,
          self.start,
          pos + 1,
          next_states,
          next_starts,
          visited,
          gen,
          stack,
          budget,
        ) {
        Ok(true) => best_match = Some((pos + 1, pos + 1))
        Ok(false) => ()
        Err(e) => return Err(e)
      }
    }
    let tmp_s = curr_states
    curr_states = next_states
    next_states = tmp_s
    let tmp_p = curr_starts
    curr_starts = next_starts
    next_starts = tmp_p
  }
  match best_match {
    None => Ok(None)
    Some((start_idx, end_idx)) => {
      let mut utf8_len = 0
      for i in start_idx..<end_idx {
        let code = chars[i].to_int()
        let clen = if code <= 0x7F {
          1
        } else if code <= 0x7FF {
          2
        } else if code <= 0xFFFF {
          3
        } else {
          4
        }
        utf8_len += clen
      }
      match budget.check_output_bytes(utf8_len) {
        Ok(_) => ()
        Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
      }
      let buf = StringBuilder()
      for i in start_idx..<end_idx {
        buf.write_char(chars[i])
      }
      Ok(Some(buf.to_string()))
    }
  }
}

///|
/// Compiles `pattern` and tests whether it matches `input`, enforcing `budget`.
pub fn regex_match_with_budget(
  pattern : String,
  input : String,
  budget : EvalBudget,
) -> Result[Bool, CueError] {
  match compile_regex_with_budget(pattern, budget) {
    Ok(re) => re.is_match_with_budget(input, budget)
    Err(e) => Err(e)
  }
}

///|
/// Compiles `pattern` and finds the leftmost-first match in `input`, enforcing
/// `budget`.
pub fn regex_find_with_budget(
  pattern : String,
  input : String,
  budget : EvalBudget,
) -> Result[String?, CueError] {
  match compile_regex_with_budget(pattern, budget) {
    Ok(re) => re.find_with_budget(input, budget)
    Err(e) => Err(e)
  }
}

///|
/// Normalized conjunction of CUE regex match (`=~`) and non-match (`!~`)
/// constraints.
///
/// Both `positive` and `negative` are stored in sorted, deduplicated order so
/// structural equality satisfies lattice commutativity, associativity, and
/// idempotence.
pub(all) struct RegexConstraints {
  positive : Array[String]
  negative : Array[String]
} derive(Eq, Debug)

///|
/// Returns an empty `RegexConstraints` with no match or non-match restrictions.
pub fn RegexConstraints::empty() -> RegexConstraints {
  { positive: [], negative: [], }
}

///|
/// Returns `true` if there are no positive or negative regex constraints.
pub fn RegexConstraints::is_empty(self : RegexConstraints) -> Bool {
  self.positive.is_empty() && self.negative.is_empty()
}

///|
/// Creates a `RegexConstraints` requiring `=~ pattern`, validating that
/// `pattern` compiles.
pub fn RegexConstraints::from_match(
  pattern : String,
) -> Result[RegexConstraints, String] {
  match compile_regex(pattern) {
    Ok(_) => Ok({ positive: [pattern], negative: [], })
    Err(e) => Err(e)
  }
}

///|
/// Creates a `RegexConstraints` requiring `!~ pattern`, validating that
/// `pattern` compiles.
pub fn RegexConstraints::from_not_match(
  pattern : String,
) -> Result[RegexConstraints, String] {
  match compile_regex(pattern) {
    Ok(_) => Ok({ positive: [], negative: [pattern], })
    Err(e) => Err(e)
  }
}

///|
fn merge_sorted_unique(a : Array[String], b : Array[String]) -> Array[String] {
  let combined : Array[String] = []
  for item in a {
    combined.push(item)
  }
  for item in b {
    combined.push(item)
  }
  combined.sort()
  let out : Array[String] = []
  for item in combined {
    if out.is_empty() || out[out.length() - 1] != item {
      out.push(item)
    }
  }
  out
}

///|
fn find_first_common(a : Array[String], b : Array[String]) -> String? {
  let mut i = 0
  let mut j = 0
  while i < a.length() && j < b.length() {
    let cmp = a[i].compare(b[j])
    if cmp == 0 {
      return Some(a[i])
    } else if cmp < 0 {
      i += 1
    } else {
      j += 1
    }
  }
  None
}

///|
fn format_cue_string(text : String) -> String {
  let zero : @syntax.Position = { offset: 0, line: 0, column: 0, }
  let span : @syntax.Span = { start: zero, end: zero, }
  @syntax.format_expr(@syntax.Expr::String(text, span))
}

///|
/// Unifies two `RegexConstraints` by merging their normalized positive and
/// negative pattern sets, failing if any exact pattern appears in both.
pub fn RegexConstraints::unify(
  self : RegexConstraints,
  other : RegexConstraints,
) -> Result[RegexConstraints, String] {
  let positive = merge_sorted_unique(self.positive, other.positive)
  let negative = merge_sorted_unique(self.negative, other.negative)
  match find_first_common(positive, negative) {
    Some(conflict) =>
      Err(
        "conflicting regex constraints: =~" +
        format_cue_string(conflict) +
        " & !~" +
        format_cue_string(conflict),
      )
    None => Ok({ positive, negative, })
  }
}

///|
/// Checks that `input` matches every `positive` pattern and does not match any
/// `negative` pattern.
pub fn RegexConstraints::matches(
  self : RegexConstraints,
  input : String,
) -> Result[Unit, String] {
  for pat in self.positive {
    match compile_regex(pat) {
      Err(e) => return Err("invalid regex " + format_cue_string(pat) + ": " + e)
      Ok(re) =>
        if !re.is_match(input) {
          return Err(
            "string " +
            format_cue_string(input) +
            " does not match =~" +
            format_cue_string(pat),
          )
        }
    }
  }
  for pat in self.negative {
    match compile_regex(pat) {
      Err(e) => return Err("invalid regex " + format_cue_string(pat) + ": " + e)
      Ok(re) =>
        if re.is_match(input) {
          return Err(
            "string " +
            format_cue_string(input) +
            " matches forbidden !~" +
            format_cue_string(pat),
          )
        }
    }
  }
  Ok(())
}

///|
/// Formats these regex constraints in canonical CUE syntax, e.g.
/// `=~"^a" & !~"bad"`. Returns `""` when empty.
pub fn RegexConstraints::format(self : RegexConstraints) -> String {
  let buf = StringBuilder()
  let mut first = true
  for pat in self.positive {
    if !first {
      buf.write_string(" & ")
    }
    first = false
    buf.write_string("=~")
    buf.write_string(format_cue_string(pat))
  }
  for pat in self.negative {
    if !first {
      buf.write_string(" & ")
    }
    first = false
    buf.write_string("!~")
    buf.write_string(format_cue_string(pat))
  }
  buf.to_string()
}
