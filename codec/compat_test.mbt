///|
/// Backwards compatibility of the wire format.
///
/// Version 2 added formatting marks (`TAG_MARK`). A version 1 frame has none of
/// them, so the reader must still accept it: an old snapshot on a user's disk is
/// not a corrupted file, and refusing it would lose their document.
test "compat: a version 1 frame still decodes" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, ['h', 'i', '!']))
  ignore(doc.delete(1, 1))
  let bytes = @codec.save(doc)
  // rewrite the version byte back to 1, as an older writer would have produced
  bytes[2] = b'\x01'
  let frame = @codec.decode(bytes)
  assert_eq(frame.kind, Snapshot)
  assert_eq(frame.ops.length(), 4)
  let restored = @crdt.Doc::new(0)
  ignore(@codec.load_into(restored, bytes))
  assert_eq(restored.text(), "h!")
}

///|
test "compat: an unknown version is rejected, not guessed" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, "x"))
  let bytes = @codec.save(doc)
  bytes[2] = b'\x09'
  let failed = try {
    let _ = @codec.decode(bytes)
    false
  } catch {
    _ => true
  }
  assert_true(failed)
}
