///|
/// Cross-implementation conformance harness.
///
/// `docs/WIRE.md` claims the byte format is documented well enough for someone
/// else to write a decoder from it. That claim is only worth anything if it is
/// tested, so this module emits a fixed scenario twice:
///
///   moon run cmd/main -- frames   # hex, one frame per line
///   moon run cmd/main -- dump     # what a decoder recovered, canonically
///
/// `tools/wire_peek.mjs` is a decoder written from `WIRE.md` alone, sharing no
/// code with this repository. It reads the same hex and prints the same
/// canonical lines; CI diffs the two outputs. If the spec and the encoder ever
/// disagree, that diff fails.

///|
/// A scenario with everything the format can carry: a run of typing, a delete,
/// a second replica writing concurrently, a snapshot, and a metadata write.
fn scenario_frames() -> Array[Array[Byte]] {
  let a : @crdt.Doc = @crdt.Doc::new(1)
  let frames : Array[Array[Byte]] = []
  // 1. One replica types two characters: a single run record.
  frames.push(@codec.encode_delta(a.insert(0, "hi")))
  // 2. A delete of the first character.
  frames.push(@codec.encode_delta(a.delete(0, 1)))
  // 3. A snapshot: state vector makes it importable on its own.
  frames.push(@codec.encode_snapshot(a))
  // 4. A metadata write (a cursor position, the demo's LWW slot).
  frames.push(@codec.encode_delta([a.set_meta("cursor", "1")]))
  // 5. A second replica writes where replica 1 is looking: cross-replica
  //    anchors, which is where a client table can go wrong.
  let b : @crdt.Doc = @crdt.Doc::new(2)
  ignore(b.apply_batch(a.ops()))
  ignore(b.insert(1, "中"))
  frames.push(@codec.encode_delta(b.ops_since(a.state_vector())))
  // 6. A mark: bold over both characters, whose ids come from *different*
  //    replicas - the case a range-based encoder could not express.
  frames.push(@codec.encode_delta(b.mark(0, 2, "b", "1")))
  // 7. A clear of that key (empty value). It has to be on the wire too, because
  //    "no attribute" and "an attribute that says off" are different states.
  frames.push(@codec.encode_delta(b.mark(0, 1, "b", "")))
  frames
}

///|
fn hex_of(data : Array[Byte]) -> String {
  @codec.to_hex(data)
}

///|
fn id_text(id : @crdt.OpId?) -> String {
  match id {
    Some(v) => "\{v.client}:\{v.seq}"
    None => "none"
  }
}

///|
/// The canonical dump of one decoded frame. `tools/wire_peek.mjs` must produce
/// byte-identical text for the same input, so every field that matters is
/// spelled out and nothing is abbreviated differently on the two sides.
fn dump_frame(frame : @codec.Frame) -> Unit {
  println(
    "FRAME kind=\{if frame.kind == @codec.FrameKind::Delta { "delta" } else { "snapshot" }} ops=\{frame.ops.length()}",
  )
  if frame.kind == @codec.FrameKind::Snapshot {
    let parts : Array[String] = []
    for pair in frame.state_vector {
      let (client, seq) = pair
      parts.push("\{client}:\{seq}")
    }
    println("SV \{parts.join(",")}")
  }
  for op in frame.ops {
    match op {
      @crdt.Op::Ins(ins) =>
        println(
          "INS client=\{ins.id.client} seq=\{ins.id.seq} left=\{id_text(ins.origin)} right=\{id_text(ins.right_origin)} char=U+\{hex4(ins.ch)}",
        )
      @crdt.Op::Del(del) =>
        println(
          "DEL client=\{del.by.client} seq=\{del.by.seq} target=\{del.target.client}:\{del.target.seq}",
        )
      @crdt.Op::Meta(meta) =>
        println(
          "META ts=\{meta.ts} client=\{meta.client} key=\{meta.key} value=\{meta.value}",
        )
      @crdt.Op::Mark(mark) =>
        println(
          "MARK client=\{mark.id.client} seq=\{mark.id.seq} key=\{mark.key} value=\{mark.value} targets=\{mark.targets.length()}",
        )
    }
  }
}

///|
fn hex4(ch : Char) -> String {
  let code = ch.to_int()
  let out : Array[Char] = []
  for i in 0..<4 {
    let shift = (3 - i) * 4
    let nibble = (code >> shift) & 0xF
    out.push(b"0123456789ABCDEF"[nibble].to_int().unsafe_to_char())
  }
  String::from_array(out)
}

///|
fn frames_command(count : Int32) -> Unit {
  for seed in 1..<=count {
    for
      data in (if count == 1 { scenario_frames() } else { seeded_frames(seed) }) {
      println(hex_of(data))
    }
  }
}

///|
fn dump_command(count : Int32) -> Unit {
  for seed in 1..<=count {
    for
      data in (if count == 1 { scenario_frames() } else { seeded_frames(seed) }) {
      let frame = @codec.decode(data) catch {
        _ => abort("frames: the scenario does not round-trip")
      }
      dump_frame(frame)
    }
  }
}

///|
/// A randomised scenario for one seed: two replicas take turns editing and
/// syncing, so frames contain cross-replica anchors, deletes of characters the
/// other replica inserted, and runs that start mid-word. Encoders are easy to
/// write and easy to get subtly wrong; a fixed example catches one mistake, a
/// seed sweep catches most of them. `tools/wire_peek.mjs` decodes every frame.
fn seeded_frames(seed : Int32) -> Array[Array[Byte]] {
  let rng : @crdt.SplitMix = @crdt.SplitMix::new(seed)
  let a : @crdt.Doc = @crdt.Doc::new(1)
  let b : @crdt.Doc = @crdt.Doc::new(2)
  let docs = [a, b]
  let frames : Array[Array[Byte]] = []

  // Replica 1 opens the document; the frame is the initial run.
  frames.push(@codec.encode_delta(a.insert(0, "seed")))
  ignore(b.apply_batch(a.ops_since(b.state_vector())))

  for round in 0..<6 {
    let which = rng.below(2)
    let doc = docs[which]
    if rng.below(4) == 0 && doc.len() > 0 {
      let at = rng.below(doc.len())
      frames.push(@codec.encode_delta(doc.delete(at, 1)))
    } else {
      let at = rng.below(doc.len() + 1)
      let ch = (97 + round % 26).unsafe_to_char()
      frames.push(@codec.encode_delta(doc.insert_char(at, ch)))
    }
    // Deliver to the other replica so later frames anchor across clients.
    let other = docs[1 - which]
    ignore(other.apply_batch(doc.ops_since(other.state_vector())))
  }
  // A snapshot closes the run: it must carry a state vector good enough to
  // rebuild the whole document on a third replica.
  frames.push(@codec.encode_snapshot(a))
  ignore(b.apply_batch(a.ops_since(b.state_vector())))
  // And one mark, so every seed's stream exercises the newest tag too.
  if a.len() > 0 {
    let span = if rng.below(2) == 0 { 1 } else { a.len() }
    frames.push(@codec.encode_delta(a.mark(0, span, "b", "1")))
  }
  frames
}
