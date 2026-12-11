///|
/// MoonWeave command line: a set of runnable demos and measurements.
///
/// ```
/// moon run cmd/main -- demo     # three peers, offline edits, merge report
/// moon run cmd/main -- wire     # wire format size and round-trip proof
/// moon run cmd/main -- chaos    # 50 randomised partitions and reorderings
/// ```

///|
fn usage() -> Unit {
  println("MoonWeave — a conflict-free text engine for MoonBit")
  println("")
  println("usage: moon run cmd/main -- <command>")
  println("")
  println("  demo    three peers edit offline, then merge; prints the reports")
  println("  wire    wire format size report and round-trip proof")
  println(
    "  bench   latency and size measurements with the commands used to take them",
  )
  println("  chaos   50 randomised partitions, reorderings and merges")
  println(
    "  fuzz    property fuzzing: undo, snapshots, partial delivery  [count]",
  )
  println(
    "  minimize  shortest order-diverging prefix of one fuzz seed      [seed]",
  )
  println("  trace   replay one seed of the convergence test            [seed]")
  println("  frames  hex frames of the conformance scenario        [count]")
  println("  dump    what a decoder recovers from those frames   [count]")
  println("  collab  presence cursors, a mergeable undo, and a peer leaving")
  println("  format  concurrent formatting offline, then one merged document")
  println("  persist save a snapshot, edit elsewhere, reload and merge")
  println("  compact fold edit history into a base, before and after")
}

///|
fn demo() -> Unit {
  let s = @session.Session::new("pair-programming")
  s.join("alice", 101)
  s.join("bob", 102)
  s.join("carol", 103)
  s.type_text("alice", 0, "The quick brown fox jumps over the lazy dog")
  ignore(s.sync_all())
  println("--- after the shared paragraph ---")
  println(s.report())
  println("")
  println("--- everyone goes offline ---")
  s.type_text("alice", 45, " twice")
  s.delete("bob", 4, 6)
  s.type_text("carol", 0, "# note ")
  s.set_meta("alice", "cursor", "45")
  s.set_meta("bob", "cursor", "4")
  for line in s.history() {
    if line.contains("type") || line.contains("delete") || line.contains("meta") {
      println("  " + line)
    }
  }
  println("")
  println("--- reconnecting ---")
  let rounds = s.sync_all()
  println("sync rounds: \{rounds}")
  for line in s.history() {
    if line.contains("sync") {
      println("  " + line)
    }
  }
  println("")
  println(s.report())
  println("")
  println("merged text:")
  println("  " + s.peer("alice").text())
}

///|
fn wire() -> Unit {
  let doc = @crdt.Doc::new(1)
  let paragraph = "MoonWeave keeps every keystroke as a small operation, so two people can type into the same paragraph on a plane and still end up with the same text."
  let chars = paragraph.to_array()
  for i in 0..<chars.length() {
    ignore(doc.insert_char(i, chars[i]))
  }
  let wire_bytes = @codec.encode_delta(doc.ops())
  println("paragraph: \{chars.length()} characters")
  println("operations: \{doc.ops().length()}")
  println("wire bytes: \{wire_bytes.length()}")
  println(
    "bytes per character: \{(wire_bytes.length() * 100) / chars.length() / 100}.\{((wire_bytes.length() * 100) / chars.length()) % 100}",
  )
  let head = if wire_bytes.length() < 48 { wire_bytes.length() } else { 48 }
  let preview : Array[Byte] = []
  for i in 0..<head {
    preview.push(wire_bytes[i])
  }
  println("frame prefix: \{@codec.to_hex(preview)}...")
  let frame = @codec.decode_lenient(wire_bytes)
  let peer = @crdt.Doc::new(2)
  ignore(peer.apply_batch(frame.ops))
  println("round trip text equal: \{peer.text() == doc.text()}")
  println(
    "round trip fingerprint: \{peer.fingerprint()} == \{doc.fingerprint()}",
  )
  let snapshot = @codec.encode_snapshot(doc)
  println("snapshot bytes: \{snapshot.length()}")
  println(
    "a naive fixed record of 17 bytes per op would need \{doc.ops().length() * 17} bytes",
  )
}

///|
fn chaos() -> Unit {
  let mut seeds_ok = 0
  let mut total_bytes = 0
  let mut worst_pending = 0
  for seed in 0..<50 {
    let s = @session.Session::new("chaos-\{seed}")
    s.join("a", seed * 3 + 1)
    s.join("b", seed * 3 + 2)
    s.join("c", seed * 3 + 3)
    let rng = @crdt.SplitMix::new(seed + 1)
    let names = ["a", "b", "c"]
    s.type_text("a", 0, "start")
    ignore(s.sync_all())
    for step in 0..<40 {
      let who = names[rng.below(3)]
      let doc = s.peer(who)
      let pos = rng.below(doc.len() + 1)
      if rng.chance(70) || doc.len() == 0 {
        s.type_text(who, pos, rng_letter(rng, step).to_string())
      } else {
        s.delete(who, pos, 1)
      }
      if rng.chance(35) {
        let from = names[rng.below(3)]
        let to = names[rng.below(3)]
        if from != to {
          ignore(s.sync(from, to))
        }
      }
    }
    ignore(s.sync_all())
    let (frames, bytes) = s.stats()
    total_bytes = total_bytes + bytes
    if s.converged() {
      seeds_ok = seeds_ok + 1
    } else {
      println("--- seed \{seed} diverged ---")
      for name in s.peers() {
        let d = s.peer(name)
        let stats = "  " +
          name +
          ": len=" +
          d.len().to_string() +
          " tomb=" +
          d.tombstones().to_string() +
          " pending=" +
          d.pending().to_string() +
          " fp=" +
          d.fingerprint()
        println(stats)
        println("     text=[\{d.text()}]")
      }
    }
    for name in s.peers() {
      let pending = s.peer(name).pending()
      if pending > worst_pending {
        worst_pending = pending
      }
    }
    let _ = frames
  }
  println("seeds converged: \{seeds_ok}/50")
  println("total bytes on the wire: \{total_bytes}")
  println("worst unresolved backlog: \{worst_pending} operations")
  if seeds_ok == 50 {
    println("verdict: every seed converged")
  } else {
    println("verdict: divergence detected")
    abort(
      "chaos: divergence detected, only " +
      seeds_ok.to_string() +
      "/50 seeds converged",
    )
  }
}

///|
fn rng_letter(r : @crdt.SplitMix, salt : Int32) -> Char {
  (97 + (r.below(26) + salt) % 26).unsafe_to_char()
}

///|
fn main {
  let args = @env.args()
  let command = if args.length() > 1 { args[1] } else { "demo" }
  if command == "demo" {
    demo()
  } else if command == "wire" {
    wire()
  } else if command == "trace" {
    let mut seed = 0
    for i in 2..<args.length() {
      for ch in args[i] {
        let digit = ch.to_int() - 48
        if digit >= 0 && digit <= 9 {
          seed = seed * 10 + digit
        }
      }
    }
    trace(if seed == 0 { 4 } else { seed })
  } else if command == "frames" {
    frames_command(count_arg(args, 2))
  } else if command == "dump" {
    dump_command(count_arg(args, 2))
  } else if command == "bench" {
    bench()
  } else if command == "chaos" {
    chaos()
  } else if command == "collab" {
    collab()
  } else if command == "persist" {
    persist()
  } else if command == "format" {
    format_demo()
  } else if command == "compact" {
    compact()
  } else if command == "minimize" {
    let mut seed = 0
    for i in 2..<args.length() {
      for ch in args[i] {
        let digit = ch.to_int() - 48
        if digit >= 0 && digit <= 9 {
          seed = seed * 10 + digit
        }
      }
    }
    minimize(if seed == 0 { 2 } else { seed })
  } else if command == "fuzz" {
    let mut count = 0
    for i in 2..<args.length() {
      for ch in args[i] {
        let digit = ch.to_int() - 48
        if digit >= 0 && digit <= 9 {
          count = count * 10 + digit
        }
      }
    }
    fuzz(if count == 0 { 24 } else { count })
  } else {
    usage()
  }
}

///|
/// The optional integer argument after a command name, defaulting to 1.
fn count_arg(args : Array[String], index : Int32) -> Int32 {
  if args.length() <= index {
    return 1
  }
  let mut value = 0
  for ch in args[index] {
    let digit = ch.to_int() - 48
    if digit >= 0 && digit <= 9 {
      value = value * 10 + digit
    }
  }
  if value == 0 {
    1
  } else {
    value
  }
}
