///|
/// Frozen wire format.
///
/// These two snapshots exist so that a change to the encoder cannot quietly
/// change the bytes on the wire: the version byte in every frame is a promise,
/// and a promise needs a test that fails when it is broken. If an intentional
/// format change lands, `docs/WIRE.md` must bump `VERSION` and this test must be
/// updated in the same commit.
///
/// Regenerate with `moon test --update` only after reading the diff.
test "golden: snapshot of a three operation document stays byte-identical" {
  let doc = @crdt.Doc::new(1)
  let ops : Array[@crdt.Op] = []
  for op in doc.insert(0, ['h', 'i', '!']) {
    ops.push(op)
  }
  for op in doc.delete(1, 1) {
    ops.push(op)
  }
  ignore(ops)
  inspect(
    @codec.to_hex(@codec.save(doc)),
    content=(
      #|4d5701010101010003040400000000036869210200000001
    ),
  )
}

///|
test "golden: delta frame of one burst stays byte-identical" {
  let doc = @crdt.Doc::new(2)
  let ops = doc.insert(0, "moonweave")
  inspect(
    @codec.to_hex(@codec.encode_delta(ops)),
    content=(
      #|4d5701000102090400000000096d6f6f6e7765617665
    ),
  )
}
