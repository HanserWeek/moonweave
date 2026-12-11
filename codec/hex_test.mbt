///|
test "hex round trip" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.type_text(0, "hex round trip"))
  let text = @codec.to_hex(@codec.encode_snapshot(doc))
  let bytes = @codec.from_hex(text)
  let frame = @codec.decode(bytes)
  let copy = @crdt.Doc::new(2)
  ignore(copy.apply_batch(frame.ops))
  assert_eq(copy.text(), doc.text())
}

///|
test "from_hex skips separators and a dangling nibble" {
  let bytes = @codec.from_hex("4d 57 01\n0")
  assert_eq(bytes.length(), 3)
  assert_eq(bytes[0].to_int(), 0x4D)
  assert_eq(bytes[2].to_int(), 0x01)
}
