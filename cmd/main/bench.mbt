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
  per_unit : String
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
    per_unit: "per keystroke",
  })
  let source_ops = bench_typed_doc(2, 1000).ops()
  rows.push(BenchRow::{
    label: "apply 1000 remote ops",
    us: measure_us(20, fn() {
      let peer = @crdt.Doc::new(3)
      ignore(peer.apply_batch(source_ops))
    }),
    per_unit: "per operation",
  })
  let typed = bench_typed_doc(4, 1000)
  let typed_ops = typed.ops()
  rows.push(BenchRow::{
    label: "encode 1000 char delta",
    us: measure_us(50, fn() { ignore(@codec.encode_delta(typed_ops)) }),
    per_unit: "per character",
  })
  let wire = @codec.encode_delta(typed_ops)
  rows.push(BenchRow::{
    label: "decode 1000 char delta",
    us: measure_us(50, fn() { ignore(@codec.decode_lenient(wire)) }),
    per_unit: "per character",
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
    per_unit: "per merge",
  })
  println("moonweave hot paths (wasm release build, mean of repeated runs)")
  println("")
  println(pad_end("benchmark", 30) + pad_start_s("mean", 12) + "   throughput")
  for row in rows {
    let per_second = round1(1000000.0 / row.us)
    println(
      pad_end(row.label, 30) +
      pad_start_s(format_us(row.us), 12) +
      "   \{per_second} \{row.per_unit}/s",
    )
  }
  println("")
  println("wire size for the 1000 character paragraph: \{wire.length()} bytes")
}
