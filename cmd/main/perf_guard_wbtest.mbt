///|
/// Performance guards, written as tests so they run in CI on every push.
///
/// The README makes a numeric promise: typing one character into a 20,000
/// character document puts twenty-one bytes on the wire. That promise is the
/// product. A refactor that grows a per-op header by six bytes would still
/// converge, still pass every correctness test, and still be wrong for anybody
/// syncing on a phone tether.
///
/// This is a whitebox test on purpose: it reuses the very helpers `bench`
/// prints from, so the numbers guarded here and the numbers in the README table
/// cannot drift apart without `moon test` going red.

///|
test "golden: one keystroke on a 20,000 character document" {
  let big = bench_typed_doc(11, 20000)
  // Snapshot first: it must describe the document as it was before the
  // keystroke, which is the comparison a reader cares about.
  let full = @codec.encode_snapshot(big)
  let one = @codec.encode_delta(big.insert_char(10000, 'x'))
  // 21 bytes for one keystroke; the snapshot of the same document is 20,022.
  // If either number moves, the encoder changed shape and the README table is
  // now wrong -- update both, or revert.
  assert_eq(one.length(), 21)
  assert_eq(full.length(), 20022)
}

///|
test "golden: a 200 op burst is one run, not 200 headers" {
  let big = bench_typed_doc(11, 20000)
  let many : Array[@crdt.Op] = []
  for i in 0..<200 {
    for op in big.insert_char(15000 + i, 'y') {
      many.push(op)
    }
  }
  let burst = @codec.encode_delta(many)
  // 223 bytes for 200 insertions is 1.1 bytes each: consecutive runs collapse,
  // so the id delta, the origin chain and the repeated character each cost one
  // run-length byte instead of a record.
  assert_eq(burst.length(), 223)
}

///|
test "a full document snapshot stays under 1.01 bytes per character" {
  let big = bench_typed_doc(7, 20000)
  let full = @codec.encode_snapshot(big)
  assert_true(full.length() * 100 < big.len() * 101)
}
