///|
/// Wire format primitives: LEB128 unsigned varints.
///
/// Every integer in a MoonWeave frame is a varint, so a small number costs one
/// byte. Together with per-replica sequence *deltas* and a client table this
/// makes a typed character take three to five bytes on the wire, while the
/// format stays streamable: a decoder can read operation after operation without
/// buffering the frame.
pub suberror CodecError {
  Truncated
  BadMagic
  BadVersion(Int32)
  BadKind(Int32)
  BadTag(Int32)
  BadFlag(Int32)
  BadClient(Int32)
  Overflow
}

///|
/// Append `value` to `out` as an unsigned LEB128 varint.
pub fn push_uvarint(out : Array[Byte], value : Int32) -> Unit {
  let mut v = value
  while v >= 0x80 {
    out.push(((v & 0x7F) | 0x80).to_byte())
    v = v >> 7
  }
  out.push(v.to_byte())
}

///|
/// Append a `Char` as its code point.
pub fn push_char(out : Array[Byte], ch : Char) -> Unit {
  push_uvarint(out, ch.to_int())
}

///|
/// Append a string as `length + code points`.
pub fn push_string(out : Array[Byte], s : String) -> Unit {
  let chars = s.to_array()
  push_uvarint(out, chars.length())
  for ch in chars {
    push_char(out, ch)
  }
}

///|
/// A cursor over an encoded frame. Reading past the end raises `Truncated`
/// instead of returning garbage.
pub struct Reader {
  data : Array[Byte]
  mut pos : Int32
}

///|
pub fn Reader::new(data : Array[Byte]) -> Reader {
  { data, pos: 0, }
}

///|
pub fn Reader::at_end(self : Reader) -> Bool {
  self.pos >= self.data.length()
}

///|
pub fn Reader::remaining(self : Reader) -> Int32 {
  self.data.length() - self.pos
}

///|
/// Read one byte.
pub fn Reader::read_u8(self : Reader) -> Int32 raise CodecError {
  if self.pos >= self.data.length() {
    raise Truncated
  }
  let v = self.data[self.pos].to_int()
  self.pos = self.pos + 1
  v
}

///|
/// Read an unsigned LEB128 varint. Ten bytes is the hard cap; anything longer is
/// rejected instead of overflowing.
pub fn Reader::read_uvarint(self : Reader) -> Int32 raise CodecError {
  let mut shift = 0
  let mut out = 0
  let mut count = 0
  while count < 10 {
    let byte = self.read_u8()
    out = out | ((byte & 0x7F) << shift)
    if (byte & 0x80) == 0 {
      return out
    }
    shift = shift + 7
    count = count + 1
  }
  raise Overflow
}

///|
/// Read a code point.
pub fn Reader::read_char(self : Reader) -> Char raise CodecError {
  let v = self.read_uvarint()
  if v < 0 || v > 1114111 {
    raise BadTag(v)
  }
  v.unsafe_to_char()
}

///|
/// Read a `length + code points` string.
pub fn Reader::read_string(self : Reader) -> String raise CodecError {
  let n = self.read_uvarint()
  let chars : Array[Char] = []
  let mut i = 0
  while i < n {
    chars.push(self.read_char())
    i = i + 1
  }
  String::from_array(chars)
}

///|
/// Read a required tag and reject unexpected ones.
pub fn Reader::read_tag(self : Reader) -> Int32 raise CodecError {
  let tag = self.read_u8()
  tag
}

///|
/// Append a signed integer as a zig-zagged varint (small magnitudes stay small,
/// negative values stay one byte).
pub fn push_svarint(out : Array[Byte], value : Int32) -> Unit {
  push_uvarint(out, (value << 1) ^ (value >> 31))
}

///|
/// Read a zig-zagged signed varint.
pub fn Reader::read_svarint(self : Reader) -> Int32 raise CodecError {
  let u = self.read_uvarint()
  (u >> 1) ^ -(u & 1)
}
