///|
/// Why sync sends a delta and not the document: at scale the two diverge fast.
/// Every number here comes out of the real encoder, so the ratio is checkable.
fn bench_incremental() -> Unit {
  let big = bench_typed_doc(11, 20000)
  let full = @codec.encode_snapshot(big)
  let one = @codec.encode_delta(big.insert_char(10000, 'x'))
  let many : Array[@crdt.Op] = []
  for i in 0..<200 {
    for op in big.insert_char(15000 + i, 'y') {
      many.push(op)
    }
  }
  let burst = @codec.encode_delta(many)
  println("")
  println("what one sync frame costs on a 20,000 character document")
  println("")
  println(pad_end("frame", 30) + pad_start_s("bytes", 10) + "   vs snapshot")
  for
    row in [
      ("full snapshot", full.length()),
      ("1 keystroke delta", one.length()),
      ("200 op burst delta", burst.length()),
    ] {
    let (label, size) = row
    let ratio = round1(full.length().to_double() / size.to_double())
    println(
      pad_end(label, 30) +
      pad_start_s(size.to_string(), 10) +
      "   " +
      pad_start_s("\{ratio}x", 8),
    )
  }
}
