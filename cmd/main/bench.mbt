///|
/// A paragraph of exactly `n` characters, cycling a fixed sentence so the
/// benchmarks always measure the same workload.
fn bench_paragraph(n : Int32) -> String {
  let base = "moonweave keeps every keystroke as a small operation "
  let chars = base.to_array()
  let out : Array[Char] = []
  for i in 0..<n {
    out.push(chars[i % chars.length()])
  }
  String::from_array(out)
}

///|
fn bench_typed_doc(client : Int32, n : Int32) -> @crdt.Doc {
  let doc = @crdt.Doc::new(client)
  let chars = bench_paragraph(n).to_array()
  for i in 0..<chars.length() {
    ignore(doc.insert_char(i, chars[i]))
  }
  doc
}

///|
fn pad_end(s : String, width : Int32) -> String {
  if s.length() >= width {
    return s
  }
  s + " ".repeat(width - s.length())
}

///|
fn pad_start_s(value : String, width : Int32) -> String {
  if value.length() >= width {
    return value
  }
  " ".repeat(width - value.length()) + value
}

///|
/// Runs `f` `reps` times and returns the mean duration in microseconds.
fn measure_us(reps : Int32, f : () -> Unit) -> Double {
  let start = @benchmark.monotonic_clock_start()
  for _ in 0..<reps {
    f()
  }
  let total = @benchmark.monotonic_clock_end(start)
  total / reps.to_double()
}

///|
fn round1(x : Double) -> Double {
  (x * 10.0).round() / 10.0
}

///|
fn format_us(us : Double) -> String {
  let text = if us >= 1000.0 {
    let ms = round1(us / 1000.0)
    "\{ms} ms"
  } else {
    let short = round1(us)
    "\{short} us"
  }
  text
}

///|
struct BenchRow {
  label : String
  us : Double
  /// Work done per measurement, so the rate can be stated per second.
  count : Int32
  unit : String
}

///|
/// Times the five hot paths of the library and prints a table.
fn bench() -> Unit {
  let rows : Array[BenchRow] = []
  let chars = bench_paragraph(1000).to_array()
  rows.push(BenchRow::{
    label: "type 1000 chars (local)",
    us: measure_us(20, fn() {
      let doc = @crdt.Doc::new(1)
      for i in 0..<chars.length() {
        ignore(doc.insert_char(i, chars[i]))
      }
    }),
    count: chars.length(),
    unit: "字符",
  })
  let source_ops = bench_typed_doc(2, 1000).ops()
  rows.push(BenchRow::{
    label: "apply 1000 remote ops",
    us: measure_us(20, fn() {
      let peer = @crdt.Doc::new(3)
      ignore(peer.apply_batch(source_ops))
    }),
    count: source_ops.length(),
    unit: "操作",
  })
  let typed = bench_typed_doc(4, 1000)
  let typed_ops = typed.ops()
  rows.push(BenchRow::{
    label: "encode 1000 char delta",
    us: measure_us(50, fn() { ignore(@codec.encode_delta(typed_ops)) }),
    count: typed_ops.length(),
    unit: "字符",
  })
  let wire = @codec.encode_delta(typed_ops)
  rows.push(BenchRow::{
    label: "decode 1000 char delta",
    us: measure_us(50, fn() { ignore(@codec.decode_lenient(wire)) }),
    count: typed_ops.length(),
    unit: "字符",
  })
  let left_ops = bench_typed_doc(6, 500).ops()
  let right_ops = bench_typed_doc(7, 500).ops()
  rows.push(BenchRow::{
    label: "merge 2 x 500 char replicas",
    us: measure_us(20, fn() {
      let merged = @crdt.Doc::new(8)
      ignore(merged.apply_batch(left_ops))
      ignore(merged.apply_batch(right_ops))
    }),
    count: 1,
    unit: "次合并",
  })
  println("moonweave hot paths (wasm release build, mean of repeated runs)")
  println("")
  println(pad_end("benchmark", 30) + pad_start_s("mean", 12) + "   throughput")
  for row in rows {
    let rate = 1000000.0 * row.count.to_double() / row.us
    println(
      pad_end(row.label, 30) +
      pad_start_s(format_us(row.us), 12) +
      "   " +
      pad_start_s(format_rate(rate, row.unit), 16),
    )
  }
  println("")
  println("wire size for the 1000 character paragraph: \{wire.length()} bytes")
  println("")
  bench_wire_baselines(typed_ops, wire, typed)
  bench_incremental()
  bench_compaction()
}

///|
/// What the same operations would cost as JSON, which is what a browser client
/// sends when nobody thought about the wire format. Printed next to the binary
/// encoding so the ratio is checkable instead of claimed.
fn bench_wire_baselines(
  ops : Array[@crdt.Op],
  wire : Array[Byte],
  doc : @crdt.Doc,
) -> Unit {
  let json_ops = naive_json_ops(ops)
  let snapshot = @codec.encode_snapshot(doc)
  let json_state = naive_json_state(doc)
  println("encoding the same 1000 operations (bytes)")
  println("")
  println(pad_end("encoding", 30) + pad_start_s("bytes", 10) + "   ratio")
  let base = wire.length().to_double()
  for
    row in [
      ("binary delta (this library)", wire.length()),
      ("naive JSON of the ops", json_ops.length()),
      ("binary snapshot of the doc", snapshot.length()),
      ("naive JSON snapshot", json_state.length()),
    ] {
    let (label, size) = row
    let ratio = if label.has_prefix("binary") {
      "1.0x"
    } else {
      "\{round1(size.to_double() / base)}x"
    }
    println(
      pad_end(label, 30) +
      pad_start_s(size.to_string(), 10) +
      "   " +
      pad_start_s(ratio, 6),
    )
  }
}

///|
/// A compact but honest JSON rendering of the operations, the shape a JS client
/// would post: `{"t":"i","id":[c,s],"l":[c,s],"r":[c,s],"ch":"x"}`.
fn naive_json_ops(ops : Array[@crdt.Op]) -> String {
  let out = StringBuilder()
  out.write_string("[")
  let mut first = true
  for op in ops {
    if !first {
      out.write_string(",")
    }
    first = false
    match op {
      @crdt.Op::Ins(ins) =>
        out.write_string(
          "{\"t\":\"i\",\"id\":" +
          json_opid(ins.id) +
          ",\"l\":" +
          json_opid_opt(ins.origin) +
          ",\"r\":" +
          json_opid_opt(ins.right_origin) +
          ",\"ch\":\"" +
          ins.ch.to_string() +
          "\"}",
        )
      @crdt.Op::Del(del) =>
        out.write_string(
          "{\"t\":\"d\",\"id\":" +
          json_opid(del.by) +
          ",\"at\":" +
          json_opid(del.target) +
          "}",
        )
      @crdt.Op::Meta(meta) =>
        out.write_string(
          "{\"t\":\"m\",\"k\":\"" +
          meta.key +
          "\",\"v\":\"" +
          meta.value +
          "\"}",
        )
      @crdt.Op::Mark(mark) =>
        out.write_string(
          "{\"t\":\"f\",\"id\":" +
          json_opid(mark.id) +
          ",\"k\":\"" +
          mark.key +
          "\",\"v\":\"" +
          mark.value +
          "\",\"n\":" +
          mark.targets.length().to_string() +
          "}",
        )
    }
  }
  out.write_string("]")
  out.to_string()
}

///|
fn json_opid(id : @crdt.OpId) -> String {
  "[" + id.client.to_string() + "," + id.seq.to_string() + "]"
}

///|
fn json_opid_opt(id : @crdt.OpId?) -> String {
  match id {
    Some(v) => json_opid(v)
    None => "null"
  }
}

///|
fn naive_json_state(doc : @crdt.Doc) -> String {
  "{\"text\":\"" + doc.text() + "\",\"ops\":" + naive_json_ops(doc.ops()) + "}"
}

///|
/// Internal: a rate with an SI-ish prefix, e.g. `1.14 M字符/秒`.
fn format_rate(rate : Double, unit : String) -> String {
  if rate >= 1000000.0 {
    let scaled = round1(rate / 1000000.0)
    "\{scaled} M\{unit}/s"
  } else if rate >= 1000.0 {
    let scaled = round1(rate / 1000.0)
    "\{scaled} k\{unit}/s"
  } else {
    "\{round1(rate)} \{unit}/s"
  }
}

///|
/// What folding the history costs and what it buys, on a document that has been
/// edited the way real documents are: a lot of typing, then a lot of deleting.
fn bench_compaction() -> Unit {
  let reps = 20
  let docs : Array[@crdt.Doc] = []
  for i in 0..<reps {
    let doc = bench_typed_doc(200 + i, 4000)
    ignore(doc.delete(200, 1500))
    docs.push(doc)
  }
  let before_snapshot = @codec.encode_snapshot(docs[0]).length()
  let before_tombs = docs[0].tombstones()
  // Time the rewrite itself, not the typing that filled the document.
  let start = @benchmark.monotonic_clock_start()
  for doc in docs {
    ignore(doc.compact())
  }
  let us = @benchmark.monotonic_clock_end(start) / reps.to_double()
  let after_snapshot = @codec.encode_snapshot(docs[0]).length()
  println("")
  println("compaction of a 4000 character document with 1500 deleted:")
  println(
    "  tombstone reclaim: \{before_tombs} -> \{docs[0].tombstones()}   slab \{4000} -> \{docs[0].slab_size()}",
  )
  println(
    "  snapshot: \{before_snapshot} B -> \{after_snapshot} B   mean time \{round1(us / 1000.0)} ms",
  )
  println("  throughput: \{format_rate(4000.0 / (us / 1000000.0), "char")}")
}
