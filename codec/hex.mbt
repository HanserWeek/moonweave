///|
/// Hex helpers used to move a whole document through a text channel: a share
/// link, a clipboard, a chat message, a log line.

///|
fn hex_value(ch : Char) -> Int32 {
  let code = ch.to_int()
  if code >= 48 && code <= 57 {
    code - 48
  } else if code >= 97 && code <= 102 {
    code - 87
  } else if code >= 65 && code <= 70 {
    code - 55
  } else {
    -1
  }
}

///|
/// Parse a hex string back into bytes.
///
/// Non-hex characters are skipped (so pasted text with spaces, newlines or
/// quotes still works) and a trailing half byte is ignored.
pub fn from_hex(text : String) -> Array[Byte] {
  let out : Array[Byte] = []
  let mut high = -1
  for ch in text {
    let value = hex_value(ch)
    if value < 0 {
      continue
    }
    if high < 0 {
      high = value
    } else {
      out.push((high * 16 + value).to_byte())
      high = -1
    }
  }
  out
}
