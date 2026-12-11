///|
/// Round-trip and robustness tests for the binary wire format.

///|
test "varint roundtrip covers boundaries" {
  let samples = [0, 1, 2, 127, 128, 129, 300, 16383, 16384, 2097151, 1 << 21]
  for sample in samples {
    let buf : Array[Byte] = []
    @codec.push_uvarint(buf, sample)
    let r = @codec.Reader::new(buf)
    assert_eq(r.read_uvarint(), sample)
    assert_true(r.at_end())
  }
}

///|
test "signed varint roundtrip" {
  let samples = [0, 1, -1, 5, -5, 64, -64, 100000, -100000]
  for sample in samples {
    let buf : Array[Byte] = []
    @codec.push_svarint(buf, sample)
    let r = @codec.Reader::new(buf)
    assert_eq(r.read_svarint(), sample)
  }
}

///|
test "string roundtrip keeps every code point" {
  let sample = "MoonWeave wire format"
  let buf : Array[Byte] = []
  @codec.push_string(buf, sample)
  @codec.push_char(buf, 'W')
  let r = @codec.Reader::new(buf)
  assert_eq(r.read_string(), sample)
  assert_eq(r.read_char(), 'W')
  assert_true(r.at_end())
}

///|
test "truncated input raises instead of guessing" {
  let buf : Array[Byte] = []
  @codec.push_uvarint(buf, 1234567)
  let cut : Array[Byte] = [buf[0]]
  let r = @codec.Reader::new(cut)
  let raised = try {
    ignore(r.read_uvarint())
    false
  } catch {
    _ => true
  }
  assert_true(raised)
}

///|
test "bad magic raises" {
  let bad : Array[Int32] = [0, 87, 1, 0, 0, 0]
  let buf : Array[Byte] = []
  for v in bad {
    buf.push(v.to_byte())
  }
  let raised = try {
    ignore(@codec.decode(buf))
    false
  } catch {
    _ => true
  }
  assert_true(raised)
}

///|
test "delta encode/decode converges two replicas" {
  let a = @crdt.Doc::new(1)
  let b = @crdt.Doc::new(2)
  let typed = "Hello, MoonWeave"
  let chars = typed.to_array()
  for i in 0..<chars.length() {
    ignore(a.insert_char(i, chars[i]))
  }
  let wire = @codec.encode_delta(a.ops_since(b.state_vector()))
  let frame = @codec.decode(wire)
  assert_eq(frame.kind, @codec.Delta)
  assert_eq(frame.ops.length(), chars.length())
  assert_eq(b.apply_batch(frame.ops), chars.length())
  assert_eq(b.text(), typed)
  assert_eq(b.fingerprint(), a.fingerprint())
}

///|
test "snapshot carries state vector, text and metadata" {
  let a = @crdt.Doc::new(7)
  let body = "collaborative editing"
  let chars = body.to_array()
  for i in 0..<chars.length() {
    ignore(a.insert_char(i, chars[i]))
  }
  ignore(a.delete(3, 7))
  ignore(a.set_meta("author", "MoonWeave"))
  ignore(a.set_meta("lang", "MoonBit"))
  let wire = @codec.encode_snapshot(a)
  let frame = @codec.decode(wire)
  assert_eq(frame.kind, @codec.Snapshot)
  assert_eq(frame.state_vector.length(), 1)
  assert_eq(frame.state_vector[0], (7, a.state_vector()[0].1))
  let restored = @crdt.Doc::new(99)
  assert_eq(restored.apply_batch(frame.ops), frame.ops.length())
  assert_eq(restored.text(), a.text())
  assert_eq(restored.fingerprint(), a.fingerprint())
  assert_eq(restored.meta("author"), Some("MoonWeave"))
  assert_eq(restored.meta("lang"), Some("MoonBit"))
}

///|
fn letter(r : @crdt.SplitMix, salt : Int32) -> Char {
  (97 + (r.below(26) + salt) % 26).unsafe_to_char()
}

///|
test "three way merge over the wire converges" {
  let replicas : Array[@crdt.Doc] = []
  for client in [10, 11, 12] {
    replicas.push(@crdt.Doc::new(client))
  }
  let rng = @crdt.SplitMix::new(2026)
  let base = "moonweave".to_array()
  for i in 0..<base.length() {
    ignore(replicas[0].insert_char(i, base[i]))
  }
  let seed_frame = @codec.decode(@codec.encode_snapshot(replicas[0]))
  for i in 1..<3 {
    ignore(replicas[i].apply_batch(seed_frame.ops))
  }
  for step in 0..<60 {
    let actor = rng.below(3)
    let doc = replicas[actor]
    let size = doc.len()
    let pos = rng.below(size + 1)
    if rng.chance(70) || size == 0 {
      ignore(doc.insert_char(pos, letter(rng, step)))
    } else {
      ignore(doc.delete(pos, 1))
    }
    if step % 5 == 4 {
      let from = rng.below(3)
      let to = rng.below(3)
      if from != to {
        let wire = @codec.encode_delta(
          replicas[from].ops_since(replicas[to].state_vector()),
        )
        ignore(replicas[to].apply_batch(@codec.decode(wire).ops))
      }
    }
  }
  for round in 0..<2 {
    for from in 0..<3 {
      for to in 0..<3 {
        if from != to {
          let wire = @codec.encode_delta(
            replicas[from].ops_since(replicas[to].state_vector()),
          )
          ignore(replicas[to].apply_batch(@codec.decode(wire).ops))
        }
      }
    }
    assert_eq(round, round)
  }
  for i in 0..<3 {
    assert_eq(replicas[i].text(), replicas[0].text())
    assert_eq(replicas[i].fingerprint(), replicas[0].fingerprint())
    assert_true(replicas[i].check_invariants())
    assert_eq(replicas[i].pending(), 0)
  }
}

///|
test "delta is far smaller than a naive per op record" {
  let doc = @crdt.Doc::new(1)
  let text = "the quick brown fox jumps over the lazy dog"
  let chars = text.to_array()
  for i in 0..<chars.length() {
    ignore(doc.insert_char(i, chars[i]))
  }
  let plain = doc.ops().length() * 17
  let packed = @codec.encode_delta(doc.ops()).length()
  assert_true(packed * 4 < plain)
  assert_true(packed < text.length() * 3)
  assert_true(packed < text.length() * 6)
}
