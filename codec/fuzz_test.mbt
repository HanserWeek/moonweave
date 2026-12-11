///|
/// Fuzz-style robustness tests: the decoder must never trap, no matter what
/// bytes it is handed. Every case either produces a frame or raises a
/// `CodecError`.

///|
test "random garbage is rejected without trapping" {
  let rng = @crdt.SplitMix::new(777)
  let mut decoded = 0
  let mut rejected = 0
  for _ in 0..<400 {
    let len = rng.below(96)
    let bytes : Array[Byte] = []
    for _ in 0..<len {
      bytes.push(rng.below(256).to_byte())
    }
    let ok = try {
      ignore(@codec.decode(bytes))
      true
    } catch {
      _ => false
    }
    if ok {
      decoded = decoded + 1
    } else {
      rejected = rejected + 1
    }
  }
  assert_eq(decoded + rejected, 400)
  assert_true(rejected > 380)
}

///|
test "every single byte corruption of a valid frame is survivable" {
  let doc = @crdt.Doc::new(3)
  let text = "moonweave".to_array()
  for i in 0..<text.length() {
    ignore(doc.insert_char(i, text[i]))
  }
  let wire = @codec.encode_snapshot(doc)
  for pos in 0..<wire.length() {
    let copy : Array[Byte] = []
    for i in 0..<wire.length() {
      if i == pos {
        copy.push((wire[i].to_int() ^ 0x5A).to_byte())
      } else {
        copy.push(wire[i])
      }
    }
    let _ = try {
      ignore(@codec.decode(copy))
      true
    } catch {
      _ => false
    }
  }
  assert_true(true)
}

///|
test "truncation at every prefix is rejected or completes" {
  let doc = @crdt.Doc::new(4)
  let text = "frame".to_array()
  for i in 0..<text.length() {
    ignore(doc.insert_char(i, text[i]))
  }
  let wire = @codec.encode_snapshot(doc)
  for cut in 0..<wire.length() {
    let head : Array[Byte] = []
    for i in 0..<cut {
      head.push(wire[i])
    }
    let _ = try {
      ignore(@codec.decode(head))
      true
    } catch {
      _ => false
    }
  }
  assert_true(true)
}
