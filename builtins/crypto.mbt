///|
fn crypto_rotl32(x : UInt32, n : Int32) -> UInt32 {
  if n == 0 {
    x
  } else {
    (x << n) | (x >> (32 - n))
  }
}

///|
fn crypto_rotr32(x : UInt32, n : Int32) -> UInt32 {
  if n == 0 {
    x
  } else {
    (x >> n) | (x << (32 - n))
  }
}

///|
fn crypto_rotr64(x : UInt64, n : Int32) -> UInt64 {
  if n == 0 {
    x
  } else {
    (x >> n) | (x << (64 - n))
  }
}

///|
fn crypto_read_u32_le(buf : Array[Byte], off : Int32) -> UInt32 {
  buf[off].to_uint() |
  (buf[off + 1].to_uint() << 8) |
  (buf[off + 2].to_uint() << 16) |
  (buf[off + 3].to_uint() << 24)
}

///|
fn crypto_read_u32_be(buf : Array[Byte], off : Int32) -> UInt32 {
  (buf[off].to_uint() << 24) |
  (buf[off + 1].to_uint() << 16) |
  (buf[off + 2].to_uint() << 8) |
  buf[off + 3].to_uint()
}

///|
fn crypto_read_u64_be(buf : Array[Byte], off : Int32) -> UInt64 {
  let hi = crypto_read_u32_be(buf, off).to_uint64()
  let lo = crypto_read_u32_be(buf, off + 4).to_uint64()
  (hi << 32) | lo
}

///|
fn crypto_push_u32_le(out : Array[Byte], v : UInt32) -> Unit {
  out.push((v & 0xFFU).reinterpret_as_int().to_byte())
  out.push(((v >> 8) & 0xFFU).reinterpret_as_int().to_byte())
  out.push(((v >> 16) & 0xFFU).reinterpret_as_int().to_byte())
  out.push(((v >> 24) & 0xFFU).reinterpret_as_int().to_byte())
}

///|
fn crypto_push_u32_be(out : Array[Byte], v : UInt32) -> Unit {
  out.push(((v >> 24) & 0xFFU).reinterpret_as_int().to_byte())
  out.push(((v >> 16) & 0xFFU).reinterpret_as_int().to_byte())
  out.push(((v >> 8) & 0xFFU).reinterpret_as_int().to_byte())
  out.push((v & 0xFFU).reinterpret_as_int().to_byte())
}

///|
fn crypto_push_u64_be(out : Array[Byte], v : UInt64) -> Unit {
  crypto_push_u32_be(out, (v >> 32).to_uint())
  crypto_push_u32_be(out, v.to_uint())
}

///|
fn crypto_pad_64(data : Array[Byte], little_endian_len : Bool) -> Array[Byte] {
  let len = data.length()
  let rem = len % 64
  let pad_zeros = if rem < 56 { 55 - rem } else { 119 - rem }
  let total = len + 1 + pad_zeros + 8
  let buf : Array[Byte] = Array::make(total, b'\x00')
  for i in 0..<len {
    buf[i] = data[i]
  }
  buf[len] = b'\x80'
  let bit_len = len.to_uint64() * 8UL
  let lo = bit_len.to_uint()
  let hi = (bit_len >> 32).to_uint()
  let len_off = total - 8
  if little_endian_len {
    buf[len_off] = (lo & 0xFFU).reinterpret_as_int().to_byte()
    buf[len_off + 1] = ((lo >> 8) & 0xFFU).reinterpret_as_int().to_byte()
    buf[len_off + 2] = ((lo >> 16) & 0xFFU).reinterpret_as_int().to_byte()
    buf[len_off + 3] = ((lo >> 24) & 0xFFU).reinterpret_as_int().to_byte()
    buf[len_off + 4] = (hi & 0xFFU).reinterpret_as_int().to_byte()
    buf[len_off + 5] = ((hi >> 8) & 0xFFU).reinterpret_as_int().to_byte()
    buf[len_off + 6] = ((hi >> 16) & 0xFFU).reinterpret_as_int().to_byte()
    buf[len_off + 7] = ((hi >> 24) & 0xFFU).reinterpret_as_int().to_byte()
  } else {
    buf[len_off] = ((hi >> 24) & 0xFFU).reinterpret_as_int().to_byte()
    buf[len_off + 1] = ((hi >> 16) & 0xFFU).reinterpret_as_int().to_byte()
    buf[len_off + 2] = ((hi >> 8) & 0xFFU).reinterpret_as_int().to_byte()
    buf[len_off + 3] = (hi & 0xFFU).reinterpret_as_int().to_byte()
    buf[len_off + 4] = ((lo >> 24) & 0xFFU).reinterpret_as_int().to_byte()
    buf[len_off + 5] = ((lo >> 16) & 0xFFU).reinterpret_as_int().to_byte()
    buf[len_off + 6] = ((lo >> 8) & 0xFFU).reinterpret_as_int().to_byte()
    buf[len_off + 7] = (lo & 0xFFU).reinterpret_as_int().to_byte()
  }
  buf
}

///|
fn crypto_pad_128(data : Array[Byte]) -> Array[Byte] {
  let len = data.length()
  let rem = len % 128
  let pad_zeros = if rem < 112 { 111 - rem } else { 239 - rem }
  let total = len + 1 + pad_zeros + 16
  let buf : Array[Byte] = Array::make(total, b'\x00')
  for i in 0..<len {
    buf[i] = data[i]
  }
  buf[len] = b'\x80'
  let bit_lo = len.to_uint64() * 8UL
  let bit_hi = len.to_uint64() >> 61
  let lo_off = total - 8
  let hi_off = total - 16
  for i in 0..<8 {
    let shift = (7 - i) * 8
    buf[hi_off + i] = ((bit_hi >> shift) & 0xFFUL).to_int().to_byte()
    buf[lo_off + i] = ((bit_lo >> shift) & 0xFFUL).to_int().to_byte()
  }
  buf
}

///|
let md5_shifts : FixedArray[Int32] = [
  7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 5, 9, 14, 20, 5, 9,
  14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
  4, 11, 16, 23, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
]

///|
let md5_k : FixedArray[UInt32] = [
  0xd76aa478U, 0xe8c7b756U, 0x242070dbU, 0xc1bdceeeU, 0xf57c0fafU, 0x4787c62aU, 0xa8304613U,
  0xfd469501U, 0x698098d8U, 0x8b44f7afU, 0xffff5bb1U, 0x895cd7beU, 0x6b901122U, 0xfd987193U,
  0xa679438eU, 0x49b40821U, 0xf61e2562U, 0xc040b340U, 0x265e5a51U, 0xe9b6c7aaU, 0xd62f105dU,
  0x02441453U, 0xd8a1e681U, 0xe7d3fbc8U, 0x21e1cde6U, 0xc33707d6U, 0xf4d50d87U, 0x455a14edU,
  0xa9e3e905U, 0xfcefa3f8U, 0x676f02d9U, 0x8d2a4c8aU, 0xfffa3942U, 0x8771f681U, 0x6d9d6122U,
  0xfde5380cU, 0xa4beea44U, 0x4bdecfa9U, 0xf6bb4b60U, 0xbebfbc70U, 0x289b7ec6U, 0xeaa127faU,
  0xd4ef3085U, 0x04881d05U, 0xd9d4d039U, 0xe6db99e5U, 0x1fa27cf8U, 0xc4ac5665U, 0xf4292244U,
  0x432aff97U, 0xab9423a7U, 0xfc93a039U, 0x655b59c3U, 0x8f0ccc92U, 0xffeff47dU, 0x85845dd1U,
  0x6fa87e4fU, 0xfe2ce6e0U, 0xa3014314U, 0x4e0811a1U, 0xf7537e82U, 0xbd3af235U, 0x2ad7d2bbU,
  0xeb86d391U,
]

///|
fn crypto_md5_digest(
  data : Array[Byte],
  budget : @eval.EvalBudget,
) -> Result[Array[Byte], Array[@eval.CueError]] {
  let padded = crypto_pad_64(data, true)
  let mut a0 = 0x67452301U
  let mut b0 = 0xefcdab89U
  let mut c0 = 0x98badcfeU
  let mut d0 = 0x10325476U
  let m : Array[UInt32] = Array::make(16, 0U)
  let mut off = 0
  while off < padded.length() {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    for j in 0..<16 {
      m[j] = crypto_read_u32_le(padded, off + j * 4)
    }
    let mut a = a0
    let mut b = b0
    let mut c = c0
    let mut d = d0
    for i in 0..<64 {
      let mut f = 0U
      let mut g = 0
      if i < 16 {
        f = (b & c) | ((b ^ 0xFFFFFFFFU) & d)
        g = i
      } else if i < 32 {
        f = (d & b) | ((d ^ 0xFFFFFFFFU) & c)
        g = (5 * i + 1) % 16
      } else if i < 48 {
        f = b ^ c ^ d
        g = (3 * i + 5) % 16
      } else {
        f = c ^ (b | (d ^ 0xFFFFFFFFU))
        g = 7 * i % 16
      }
      f = f + a + md5_k[i] + m[g]
      a = d
      d = c
      c = b
      b = b + crypto_rotl32(f, md5_shifts[i])
    }
    a0 = a0 + a
    b0 = b0 + b
    c0 = c0 + c
    d0 = d0 + d
    off += 64
  }
  let out : Array[Byte] = []
  crypto_push_u32_le(out, a0)
  crypto_push_u32_le(out, b0)
  crypto_push_u32_le(out, c0)
  crypto_push_u32_le(out, d0)
  Ok(out)
}

///|
fn crypto_sha1_digest(
  data : Array[Byte],
  budget : @eval.EvalBudget,
) -> Result[Array[Byte], Array[@eval.CueError]] {
  let padded = crypto_pad_64(data, false)
  let mut h0 = 0x67452301U
  let mut h1 = 0xEFCDAB89U
  let mut h2 = 0x98BADCFEU
  let mut h3 = 0x10325476U
  let mut h4 = 0xC3D2E1F0U
  let w : Array[UInt32] = Array::make(80, 0U)
  let mut off = 0
  while off < padded.length() {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    for t in 0..<16 {
      w[t] = crypto_read_u32_be(padded, off + t * 4)
    }
    for t in 16..<80 {
      w[t] = crypto_rotl32(w[t - 3] ^ w[t - 8] ^ w[t - 14] ^ w[t - 16], 1)
    }
    let mut a = h0
    let mut b = h1
    let mut c = h2
    let mut d = h3
    let mut e = h4
    for t in 0..<80 {
      let mut f = 0U
      let mut k = 0U
      if t < 20 {
        f = (b & c) | ((b ^ 0xFFFFFFFFU) & d)
        k = 0x5A827999U
      } else if t < 40 {
        f = b ^ c ^ d
        k = 0x6ED9EBA1U
      } else if t < 60 {
        f = (b & c) | (b & d) | (c & d)
        k = 0x8F1BBCDCU
      } else {
        f = b ^ c ^ d
        k = 0xCA62C1D6U
      }
      let temp = crypto_rotl32(a, 5) + f + e + k + w[t]
      e = d
      d = c
      c = crypto_rotl32(b, 30)
      b = a
      a = temp
    }
    h0 = h0 + a
    h1 = h1 + b
    h2 = h2 + c
    h3 = h3 + d
    h4 = h4 + e
    off += 64
  }
  let out : Array[Byte] = []
  crypto_push_u32_be(out, h0)
  crypto_push_u32_be(out, h1)
  crypto_push_u32_be(out, h2)
  crypto_push_u32_be(out, h3)
  crypto_push_u32_be(out, h4)
  Ok(out)
}

///|
let sha256_k : FixedArray[UInt32] = [
  0x428a2f98U, 0x71374491U, 0xb5c0fbcfU, 0xe9b5dba5U, 0x3956c25bU, 0x59f111f1U, 0x923f82a4U,
  0xab1c5ed5U, 0xd807aa98U, 0x12835b01U, 0x243185beU, 0x550c7dc3U, 0x72be5d74U, 0x80deb1feU,
  0x9bdc06a7U, 0xc19bf174U, 0xe49b69c1U, 0xefbe4786U, 0x0fc19dc6U, 0x240ca1ccU, 0x2de92c6fU,
  0x4a7484aaU, 0x5cb0a9dcU, 0x76f988daU, 0x983e5152U, 0xa831c66dU, 0xb00327c8U, 0xbf597fc7U,
  0xc6e00bf3U, 0xd5a79147U, 0x06ca6351U, 0x14292967U, 0x27b70a85U, 0x2e1b2138U, 0x4d2c6dfcU,
  0x53380d13U, 0x650a7354U, 0x766a0abbU, 0x81c2c92eU, 0x92722c85U, 0xa2bfe8a1U, 0xa81a664bU,
  0xc24b8b70U, 0xc76c51a3U, 0xd192e819U, 0xd6990624U, 0xf40e3585U, 0x106aa070U, 0x19a4c116U,
  0x1e376c08U, 0x2748774cU, 0x34b0bcb5U, 0x391c0cb3U, 0x4ed8aa4aU, 0x5b9cca4fU, 0x682e6ff3U,
  0x748f82eeU, 0x78a5636fU, 0x84c87814U, 0x8cc70208U, 0x90befffaU, 0xa4506cebU, 0xbef9a3f7U,
  0xc67178f2U,
]

///|
fn crypto_sha256_family(
  data : Array[Byte],
  is_224 : Bool,
  budget : @eval.EvalBudget,
) -> Result[Array[Byte], Array[@eval.CueError]] {
  let padded = crypto_pad_64(data, false)
  let h : Array[UInt32] = if is_224 {
    [
      0xc1059ed8U, 0x367cd507U, 0x3070dd17U, 0xf70e5939U, 0xffc00b31U, 0x68581511U,
      0x64f98fa7U, 0xbefa4fa4U,
    ]
  } else {
    [
      0x6a09e667U, 0xbb67ae85U, 0x3c6ef372U, 0xa54ff53aU, 0x510e527fU, 0x9b05688cU,
      0x1f83d9abU, 0x5be0cd19U,
    ]
  }
  let w : Array[UInt32] = Array::make(64, 0U)
  let mut off = 0
  while off < padded.length() {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    for t in 0..<16 {
      w[t] = crypto_read_u32_be(padded, off + t * 4)
    }
    for t in 16..<64 {
      let s0 = crypto_rotr32(w[t - 15], 7) ^
        crypto_rotr32(w[t - 15], 18) ^
        (w[t - 15] >> 3)
      let s1 = crypto_rotr32(w[t - 2], 17) ^
        crypto_rotr32(w[t - 2], 19) ^
        (w[t - 2] >> 10)
      w[t] = w[t - 16] + s0 + w[t - 7] + s1
    }
    let mut a = h[0]
    let mut b = h[1]
    let mut c = h[2]
    let mut d = h[3]
    let mut e = h[4]
    let mut f = h[5]
    let mut g = h[6]
    let mut hh = h[7]
    for t in 0..<64 {
      let s1 = crypto_rotr32(e, 6) ^ crypto_rotr32(e, 11) ^ crypto_rotr32(e, 25)
      let ch = (e & f) ^ ((e ^ 0xFFFFFFFFU) & g)
      let temp1 = hh + s1 + ch + sha256_k[t] + w[t]
      let s0 = crypto_rotr32(a, 2) ^ crypto_rotr32(a, 13) ^ crypto_rotr32(a, 22)
      let maj = (a & b) ^ (a & c) ^ (b & c)
      let temp2 = s0 + maj
      hh = g
      g = f
      f = e
      e = d + temp1
      d = c
      c = b
      b = a
      a = temp1 + temp2
    }
    h[0] = h[0] + a
    h[1] = h[1] + b
    h[2] = h[2] + c
    h[3] = h[3] + d
    h[4] = h[4] + e
    h[5] = h[5] + f
    h[6] = h[6] + g
    h[7] = h[7] + hh
    off += 64
  }
  let words = if is_224 { 7 } else { 8 }
  let out : Array[Byte] = []
  for i in 0..<words {
    crypto_push_u32_be(out, h[i])
  }
  Ok(out)
}

///|
let sha512_k : FixedArray[UInt64] = [
  0x428a2f98d728ae22UL, 0x7137449123ef65cdUL, 0xb5c0fbcfec4d3b2fUL, 0xe9b5dba58189dbbcUL,
  0x3956c25bf348b538UL, 0x59f111f1b605d019UL, 0x923f82a4af194f9bUL, 0xab1c5ed5da6d8118UL,
  0xd807aa98a3030242UL, 0x12835b0145706fbeUL, 0x243185be4ee4b28cUL, 0x550c7dc3d5ffb4e2UL,
  0x72be5d74f27b896fUL, 0x80deb1fe3b1696b1UL, 0x9bdc06a725c71235UL, 0xc19bf174cf692694UL,
  0xe49b69c19ef14ad2UL, 0xefbe4786384f25e3UL, 0x0fc19dc68b8cd5b5UL, 0x240ca1cc77ac9c65UL,
  0x2de92c6f592b0275UL, 0x4a7484aa6ea6e483UL, 0x5cb0a9dcbd41fbd4UL, 0x76f988da831153b5UL,
  0x983e5152ee66dfabUL, 0xa831c66d2db43210UL, 0xb00327c898fb213fUL, 0xbf597fc7beef0ee4UL,
  0xc6e00bf33da88fc2UL, 0xd5a79147930aa725UL, 0x06ca6351e003826fUL, 0x142929670a0e6e70UL,
  0x27b70a8546d22ffcUL, 0x2e1b21385c26c926UL, 0x4d2c6dfc5ac42aedUL, 0x53380d139d95b3dfUL,
  0x650a73548baf63deUL, 0x766a0abb3c77b2a8UL, 0x81c2c92e47edaee6UL, 0x92722c851482353bUL,
  0xa2bfe8a14cf10364UL, 0xa81a664bbc423001UL, 0xc24b8b70d0f89791UL, 0xc76c51a30654be30UL,
  0xd192e819d6ef5218UL, 0xd69906245565a910UL, 0xf40e35855771202aUL, 0x106aa07032bbd1b8UL,
  0x19a4c116b8d2d0c8UL, 0x1e376c085141ab53UL, 0x2748774cdf8eeb99UL, 0x34b0bcb5e19b48a8UL,
  0x391c0cb3c5c95a63UL, 0x4ed8aa4ae3418acbUL, 0x5b9cca4f7763e373UL, 0x682e6ff3d6b2b8a3UL,
  0x748f82ee5defb2fcUL, 0x78a5636f43172f60UL, 0x84c87814a1f0ab72UL, 0x8cc702081a6439ecUL,
  0x90befffa23631e28UL, 0xa4506cebde82bde9UL, 0xbef9a3f7b2c67915UL, 0xc67178f2e372532bUL,
  0xca273eceea26619cUL, 0xd186b8c721c0c207UL, 0xeada7dd6cde0eb1eUL, 0xf57d4f7fee6ed178UL,
  0x06f067aa72176fbaUL, 0x0a637dc5a2c898a6UL, 0x113f9804bef90daeUL, 0x1b710b35131c471bUL,
  0x28db77f523047d84UL, 0x32caab7b40c72493UL, 0x3c9ebe0a15c9bebcUL, 0x431d67c49c100d4cUL,
  0x4cc5d4becb3e42b6UL, 0x597f299cfc657e2aUL, 0x5fcb6fab3ad6faecUL, 0x6c44198c4a475817UL,
]

///|
priv enum Sha512Variant {
  V512
  V384
  V512_224
  V512_256
}

///|
fn crypto_sha512_family(
  data : Array[Byte],
  variant : Sha512Variant,
  budget : @eval.EvalBudget,
) -> Result[Array[Byte], Array[@eval.CueError]] {
  let padded = crypto_pad_128(data)
  let h : Array[UInt64] = match variant {
    V512 =>
      [
        0x6a09e667f3bcc908UL, 0xbb67ae8584caa73bUL, 0x3c6ef372fe94f82bUL, 0xa54ff53a5f1d36f1UL,
        0x510e527fade682d1UL, 0x9b05688c2b3e6c1fUL, 0x1f83d9abfb41bd6bUL, 0x5be0cd19137e2179UL,
      ]
    V384 =>
      [
        0xcbbb9d5dc1059ed8UL, 0x629a292a367cd507UL, 0x9159015a3070dd17UL, 0x152fecd8f70e5939UL,
        0x67332667ffc00b31UL, 0x8eb44a8768581511UL, 0xdb0c2e0d64f98fa7UL, 0x47b5481dbefa4fa4UL,
      ]
    V512_224 =>
      [
        0x8c3d37c819544da2UL, 0x73e1996689dcd4d6UL, 0x1dfab7ae32ff9c82UL, 0x679dd514582f9fcfUL,
        0x0f6d2b697bd44da8UL, 0x77e36f7304c48942UL, 0x3f9d85a86a1d36c8UL, 0x1112e6ad91d692a1UL,
      ]
    V512_256 =>
      [
        0x22312194fc2bf72cUL, 0x9f555fa3c84c64c2UL, 0x2393b86b6f53b151UL, 0x963877195940eabdUL,
        0x96283ee2a88effe3UL, 0xbe5e1e2553863992UL, 0x2b0199fc2c85b8aaUL, 0x0eb72ddc81c52ca2UL,
      ]
  }
  let w : Array[UInt64] = Array::make(80, 0UL)
  let mut off = 0
  while off < padded.length() {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    for t in 0..<16 {
      w[t] = crypto_read_u64_be(padded, off + t * 8)
    }
    for t in 16..<80 {
      let s0 = crypto_rotr64(w[t - 15], 1) ^
        crypto_rotr64(w[t - 15], 8) ^
        (w[t - 15] >> 7)
      let s1 = crypto_rotr64(w[t - 2], 19) ^
        crypto_rotr64(w[t - 2], 61) ^
        (w[t - 2] >> 6)
      w[t] = w[t - 16] + s0 + w[t - 7] + s1
    }
    let mut a = h[0]
    let mut b = h[1]
    let mut c = h[2]
    let mut d = h[3]
    let mut e = h[4]
    let mut f = h[5]
    let mut g = h[6]
    let mut hh = h[7]
    for t in 0..<80 {
      let s1 = crypto_rotr64(e, 14) ^
        crypto_rotr64(e, 18) ^
        crypto_rotr64(e, 41)
      let ch = (e & f) ^ ((e ^ 0xFFFFFFFFFFFFFFFFUL) & g)
      let temp1 = hh + s1 + ch + sha512_k[t] + w[t]
      let s0 = crypto_rotr64(a, 28) ^
        crypto_rotr64(a, 34) ^
        crypto_rotr64(a, 39)
      let maj = (a & b) ^ (a & c) ^ (b & c)
      let temp2 = s0 + maj
      hh = g
      g = f
      f = e
      e = d + temp1
      d = c
      c = b
      b = a
      a = temp1 + temp2
    }
    h[0] = h[0] + a
    h[1] = h[1] + b
    h[2] = h[2] + c
    h[3] = h[3] + d
    h[4] = h[4] + e
    h[5] = h[5] + f
    h[6] = h[6] + g
    h[7] = h[7] + hh
    off += 128
  }
  let full : Array[Byte] = []
  for i in 0..<8 {
    crypto_push_u64_be(full, h[i])
  }
  let out_len = match variant {
    V512 => 64
    V384 => 48
    V512_224 => 28
    V512_256 => 32
  }
  let out : Array[Byte] = []
  for i in 0..<out_len {
    out.push(full[i])
  }
  Ok(out)
}

///|
fn crypto_expect_bytes(
  fn_label : String,
  arg : @eval.Value,
  budget : @eval.EvalBudget,
) -> Result[Array[Byte], Array[@eval.CueError]] {
  let (resolved, byte_len) = match
    enc_expect_bytes_input_len(fn_label, arg, budget) {
    Ok(pair) => pair
    Err(errs) => return Err(errs)
  }
  match budget.check_source_bytes(byte_len) {
    Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  Ok(enc_resolved_to_bytes(resolved))
}

///|
fn crypto_digest_by_name(
  hash_name : String,
  data : Array[Byte],
  budget : @eval.EvalBudget,
) -> Result[(Int32, Array[Byte]), Array[@eval.CueError]] {
  match hash_name {
    "MD5" =>
      match crypto_md5_digest(data, budget) {
        Ok(d) => Ok((64, d))
        Err(errs) => Err(errs)
      }
    "SHA1" =>
      match crypto_sha1_digest(data, budget) {
        Ok(d) => Ok((64, d))
        Err(errs) => Err(errs)
      }
    "SHA224" =>
      match crypto_sha256_family(data, true, budget) {
        Ok(d) => Ok((64, d))
        Err(errs) => Err(errs)
      }
    "SHA256" =>
      match crypto_sha256_family(data, false, budget) {
        Ok(d) => Ok((64, d))
        Err(errs) => Err(errs)
      }
    "SHA384" =>
      match crypto_sha512_family(data, V384, budget) {
        Ok(d) => Ok((128, d))
        Err(errs) => Err(errs)
      }
    "SHA512" =>
      match crypto_sha512_family(data, V512, budget) {
        Ok(d) => Ok((128, d))
        Err(errs) => Err(errs)
      }
    "SHA512_224" =>
      match crypto_sha512_family(data, V512_224, budget) {
        Ok(d) => Ok((128, d))
        Err(errs) => Err(errs)
      }
    "SHA512_256" =>
      match crypto_sha512_family(data, V512_256, budget) {
        Ok(d) => Ok((128, d))
        Err(errs) => Err(errs)
      }
    _ =>
      Err([
        @eval.CueError::new(
          InvalidArg,
          "crypto/hmac.Sign: unsupported hash function",
        ),
      ])
  }
}

///|
fn crypto_hash_block_size(hash_name : String) -> Int32? {
  match hash_name {
    "MD5" | "SHA1" | "SHA224" | "SHA256" => Some(64)
    "SHA384" | "SHA512" | "SHA512_224" | "SHA512_256" => Some(128)
    _ => None
  }
}

///|
fn crypto_hmac_sign(
  hash_name : String,
  data : Array[Byte],
  key : Array[Byte],
  budget : @eval.EvalBudget,
) -> Result[Bytes, Array[@eval.CueError]] {
  let block_size = match crypto_hash_block_size(hash_name) {
    Some(bs) => bs
    None =>
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "crypto/hmac.Sign: unsupported hash function",
        ),
      ])
  }
  let k0 = if key.length() > block_size {
    match crypto_digest_by_name(hash_name, key, budget) {
      Ok((_, d)) => d
      Err(errs) => return Err(errs)
    }
  } else {
    key
  }
  let ipad_plus_data : Array[Byte] = Array::make(
    block_size + data.length(),
    b'\x36',
  )
  for i in 0..<k0.length() {
    ipad_plus_data[i] = (k0[i].to_int() ^ 0x36).to_byte()
  }
  for i in 0..<data.length() {
    ipad_plus_data[block_size + i] = data[i]
  }
  let inner = match crypto_digest_by_name(hash_name, ipad_plus_data, budget) {
    Ok((_, d)) => d
    Err(errs) => return Err(errs)
  }
  let opad_plus_inner : Array[Byte] = Array::make(
    block_size + inner.length(),
    b'\x5c',
  )
  for i in 0..<k0.length() {
    opad_plus_inner[i] = (k0[i].to_int() ^ 0x5c).to_byte()
  }
  for i in 0..<inner.length() {
    opad_plus_inner[block_size + i] = inner[i]
  }
  let outer = match crypto_digest_by_name(hash_name, opad_plus_inner, budget) {
    Ok((_, d)) => d
    Err(errs) => return Err(errs)
  }
  match budget.check_output_bytes(outer.length()) {
    Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  Ok(Bytes::from_array(outer))
}

///|
fn eval_crypto_digest_call(
  pkg : String,
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
  hash_fn : (Array[Byte], @eval.EvalBudget) -> Result[
    Array[Byte],
    Array[@eval.CueError],
  ],
) -> @eval.Value {
  if args.length() != 1 {
    return @eval.bottom_err(
      InvalidArg,
      "\{pkg}.\{fn_name} expects 1 argument, got \{args.length()}",
    )
  }
  let data = match crypto_expect_bytes("\{pkg}.\{fn_name}", args[0], budget) {
    Ok(bs) => bs
    Err(errs) => return Bottom(errs)
  }
  let digest = match hash_fn(data, budget) {
    Ok(d) => d
    Err(errs) => return Bottom(errs)
  }
  match budget.check_output_bytes(digest.length()) {
    Err(e) => @eval.bottom_err(ResourceLimit, e.message())
    Ok(_) => Bytes(Bytes::from_array(digest))
  }
}

///|
/// Evaluates a call to a builtin function in `crypto/md5`, `crypto/sha1`,
/// `crypto/sha256`, `crypto/sha512`, or `crypto/hmac`.
fn eval_crypto_call(
  pkg : String,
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
  match pkg {
    "crypto/md5" =>
      match fn_name {
        "Sum" =>
          Some(
            eval_crypto_digest_call(
              pkg, fn_name, args, budget, crypto_md5_digest,
            ),
          )
        _ => None
      }
    "crypto/sha1" =>
      match fn_name {
        "Sum" =>
          Some(
            eval_crypto_digest_call(
              pkg, fn_name, args, budget, crypto_sha1_digest,
            ),
          )
        _ => None
      }
    "crypto/sha256" =>
      match fn_name {
        "Sum256" =>
          Some(
            eval_crypto_digest_call(pkg, fn_name, args, budget, fn(d, b) {
              crypto_sha256_family(d, false, b)
            }),
          )
        "Sum224" =>
          Some(
            eval_crypto_digest_call(pkg, fn_name, args, budget, fn(d, b) {
              crypto_sha256_family(d, true, b)
            }),
          )
        _ => None
      }
    "crypto/sha512" =>
      match fn_name {
        "Sum512" =>
          Some(
            eval_crypto_digest_call(pkg, fn_name, args, budget, fn(d, b) {
              crypto_sha512_family(d, V512, b)
            }),
          )
        "Sum384" =>
          Some(
            eval_crypto_digest_call(pkg, fn_name, args, budget, fn(d, b) {
              crypto_sha512_family(d, V384, b)
            }),
          )
        "Sum512_224" =>
          Some(
            eval_crypto_digest_call(pkg, fn_name, args, budget, fn(d, b) {
              crypto_sha512_family(d, V512_224, b)
            }),
          )
        "Sum512_256" =>
          Some(
            eval_crypto_digest_call(pkg, fn_name, args, budget, fn(d, b) {
              crypto_sha512_family(d, V512_256, b)
            }),
          )
        _ => None
      }
    "crypto/hmac" =>
      match fn_name {
        "Sign" => {
          if args.length() != 3 {
            return Some(
              @eval.bottom_err(
                InvalidArg,
                "crypto/hmac.Sign expects 3 arguments, got \{args.length()}",
              ),
            )
          }
          let hash_name = match
            enc_expect_string("crypto/hmac.Sign", args[0], budget) {
            Ok(s) => s
            Err(errs) => return Some(Bottom(errs))
          }
          if crypto_hash_block_size(hash_name) is None {
            return Some(
              @eval.bottom_err(
                InvalidArg,
                "crypto/hmac.Sign: unsupported hash function",
              ),
            )
          }
          let key = match
            crypto_expect_bytes("crypto/hmac.Sign", args[1], budget) {
            Ok(bs) => bs
            Err(errs) => return Some(Bottom(errs))
          }
          let data = match
            crypto_expect_bytes("crypto/hmac.Sign", args[2], budget) {
            Ok(bs) => bs
            Err(errs) => return Some(Bottom(errs))
          }
          match crypto_hmac_sign(hash_name, data, key, budget) {
            Ok(sig) => Some(Bytes(sig))
            Err(errs) => Some(Bottom(errs))
          }
        }
        _ => None
      }
    _ => None
  }
}

///|
/// Resolves exported constants for `crypto/md5`, `crypto/sha1`,
/// `crypto/sha256`, `crypto/sha512`, and `crypto/hmac`.
fn eval_crypto_value(
  pkg : String,
  member_name : String,
  _budget : @eval.EvalBudget,
) -> @eval.Value? {
  match (pkg, member_name) {
    ("crypto/md5", "Size") => Some(@eval.Value::Int(BigInt::from_int(16)))
    ("crypto/md5", "BlockSize") => Some(@eval.Value::Int(BigInt::from_int(64)))
    ("crypto/sha1", "Size") => Some(@eval.Value::Int(BigInt::from_int(20)))
    ("crypto/sha1", "BlockSize") => Some(@eval.Value::Int(BigInt::from_int(64)))
    ("crypto/sha256", "Size") => Some(@eval.Value::Int(BigInt::from_int(32)))
    ("crypto/sha256", "Size224") => Some(@eval.Value::Int(BigInt::from_int(28)))
    ("crypto/sha256", "BlockSize") =>
      Some(@eval.Value::Int(BigInt::from_int(64)))
    ("crypto/sha512", "Size") => Some(@eval.Value::Int(BigInt::from_int(64)))
    ("crypto/sha512", "Size224") => Some(@eval.Value::Int(BigInt::from_int(28)))
    ("crypto/sha512", "Size256") => Some(@eval.Value::Int(BigInt::from_int(32)))
    ("crypto/sha512", "Size384") => Some(@eval.Value::Int(BigInt::from_int(48)))
    ("crypto/sha512", "BlockSize") =>
      Some(@eval.Value::Int(BigInt::from_int(128)))
    ("crypto/hmac", "MD5") => Some(String("MD5"))
    ("crypto/hmac", "SHA1") => Some(String("SHA1"))
    ("crypto/hmac", "SHA224") => Some(String("SHA224"))
    ("crypto/hmac", "SHA256") => Some(String("SHA256"))
    ("crypto/hmac", "SHA384") => Some(String("SHA384"))
    ("crypto/hmac", "SHA512") => Some(String("SHA512"))
    ("crypto/hmac", "SHA512_224") => Some(String("SHA512_224"))
    ("crypto/hmac", "SHA512_256") => Some(String("SHA512_256"))
    _ => None
  }
}
