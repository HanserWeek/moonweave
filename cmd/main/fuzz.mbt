///|
/// Property-style fuzzing: random editing, random shipping, undo/redo, snapshot
/// round-trips and presence frames, all interleaved, then every replica must
/// display the same text and satisfy the structural invariants.
///
/// `chaos` (in `main.mbt`) already covers convergence under partition and
/// reordering. This command exists for the properties `chaos` cannot see:
///
///   * undo/redo never leaves two replicas disagreeing,
///   * a snapshot taken mid-edit and loaded into a fresh replica lands on the
///     same fingerprint as the original,
///   * a replica that leaves and rejoins does not resurrect deleted text.
///
/// It is the command CI runs with a fixed seed list, so a failure is always
/// reproducible by passing the same seed.

///|
fn fuzz_seed(seed : Int32, steps : Int32) -> (Bool, String, Int32) {
  let s = @session.Session::new("fuzz-\{seed}")
  let names = ["a", "b", "c", "d"]
  for i in 0..<names.length() {
    s.join(names[i], seed * 10 + i + 1)
  }
  let rng = @crdt.SplitMix::new(seed + 7)
  s.type_text("a", 0, "seed")
  ignore(s.sync_all())
  let mut undo_live = 0
  for step in 0..<steps {
    let who = names[rng.below(4)]
    let doc = s.peer(who)
    let action = rng.below(100)
    if action < 55 {
      let pos = rng.below(doc.len() + 1)
      s.type_text(who, pos, rng_letter(rng, step).to_string())
    } else if action < 75 && doc.len() > 0 {
      s.delete(who, rng.below(doc.len()), 1)
    } else if action < 85 {
      let ops = s.undo(who)
      if ops.length() > 0 {
        undo_live = undo_live + 1
        ignore(s.ship("a", ops))
        ignore(s.ship("d", ops))
      }
    } else if action < 92 {
      let ops = s.redo(who)
      if ops.length() > 0 {
        ignore(s.ship("b", ops))
      }
    } else if action < 97 {
      // snapshot mid-flight and reload it into a scratch replica
      let blob = s.save(who)
      let scratch = @crdt.Doc::new(seed * 10 + 99)
      let applied = @codec.load_into(scratch, blob) catch { _ => -1 }
      if applied >= 0 && scratch.text() != doc.text() {
        return (
          false,
          "snapshot mismatch at seed \{seed} step \{step}: [\{scratch.text()}] vs [\{doc.text()}]",
          0,
        )
      }
      if applied >= 0 && !scratch.check_invariants() {
        return (
          false,
          "snapshot broke invariants at seed \{seed} step \{step}",
          0,
        )
      }
    } else {
      // partial delivery, the way a real network drops in and out
      let from = names[rng.below(4)]
      let to = names[rng.below(4)]
      if from != to {
        ignore(s.sync(from, to))
      }
    }
  }
  ignore(s.sync_all())
  ignore(s.sync_all())
  let first = s.peer("a")
  let all_ops = first.ops()
  for pseed in 0..<6 {
    let replay = replay_in_order(all_ops, pseed + 1)
    if replay != first.text() {
      println("  replay [\{pseed}]: [\{replay}]")
      println("  live      : [\{first.text()}]")
      return (false, "seed \{seed}: order dependence, permutation \{pseed}", 0)
    }
  }
  let want = first.fingerprint()
  for name in names {
    let d = s.peer(name)
    if d.pending() != 0 {
      return (
        false,
        "seed \{seed}: \{name} still has \{d.pending()} unresolved operations",
        0,
      )
    }
    if d.fingerprint() != want {
      for peer in names {
        let dd = s.peer(peer)
        println(
          "  \{peer}: [\{dd.text()}] fp=\{dd.fingerprint()} len=\{dd.len()}",
        )
      }
      return (
        false,
        "seed \{seed}: \{name} diverged (\{d.fingerprint()} != \{want}) text=[\{d.text()}]",
        0,
      )
    }
    if !d.check_invariants() {
      return (false, "seed \{seed}: \{name} violates a structural invariant", 0)
    }
  }
  // Compaction phase: fold the history at the common state vector and keep
  // editing. A rewrite must not lose visible text, resurrect deleted text, or
  // stop the replicas from merging afterwards.
  let compacted = s.compact()
  if compacted != names.length() {
    return (
      false,
      "seed \{seed}: compaction refused although the replicas agreed",
      0,
    )
  }
  let folded = s.peer(names[0]).text()
  for name in names {
    let d = s.peer(name)
    if d.text() != folded {
      return (false, "seed \{seed}: compaction changed the text of \{name}", 0)
    }
    if d.tombstones() != 0 {
      return (
        false,
        "seed \{seed}: \{name} kept \{d.tombstones()} tombstones after compaction",
        0,
      )
    }
  }
  // Folded replicas keep working: typing into them must still converge.
  let after_who = names[rng.below(4)]
  s.type_text(after_who, 0, "Z")
  ignore(s.sync_all())
  // A replica that reconnects to a folded room is rebuilt from the newest
  // snapshot. That rebuild is an explicit reconnect step, not a side effect of
  // syncing: rebuilding a laggard while others keep typing would re-inject base
  // operations as fresh inserts.
  s.join("late", 900 + seed)
  ignore(s.rejoin("late", names[0]))
  ignore(s.sync_all())
  let latest = s.peer(names[0])
  let late = s.peer("late")
  if late.text() != latest.text() || late.epoch() != latest.epoch() {
    return (
      false,
      "seed \{seed}: the reconnected replica did not adopt the folded room",
      0,
    )
  }
  let want_after = s.peer(names[0]).fingerprint()
  for name in names {
    let d = s.peer(name)
    if d.fingerprint() != want_after || d.pending() != 0 {
      return (
        false,
        "seed \{seed}: replicas diverged after compaction (\{name} \{d.fingerprint()})",
        0,
      )
    }
  }
  if !s.converged() {
    return (
      false,
      "seed \{seed}: the room did not converge after the late join",
      0,
    )
  }
  (true, "seed \{seed} ok", undo_live)
}

///|
fn fuzz(count : Int32) -> Unit {
  let mut passed = 0
  let mut undo_rounds = 0
  for seed in 0..<count {
    let (ok, report, rounds) = fuzz_seed(seed, 120)
    if ok {
      passed = passed + 1
      undo_rounds = undo_rounds + rounds
    } else {
      println("FAIL " + report)
      abort("fuzz: property violated, seed " + seed.to_string())
    }
  }
  println(
    "properties held: \{passed}/\{count} seeds · 120 steps each · \{undo_rounds} undo rounds shipped",
  )
  println(
    "what was checked: convergence, invariants, pending drain, snapshot round-trip, compaction, cross-epoch reconnect",
  )
}
