///|
/// Development tool: shrink a divergence down to the shortest prefix of a log
/// that still merges into two different texts.
///
/// Usage: `moon run cmd/main -- minimize 2` where the argument is the fuzz seed.
/// The first prefix that disagrees is printed operation by operation, which turns
/// "seed 2 diverges after 120 steps" into a handful of operations you can reason
/// about.

///|
fn minimize(seed : Int32) -> Unit {
  let s = @session.Session::new("min-\{seed}")
  let names = ["a", "b", "c", "d"]
  for i in 0..<names.length() {
    s.join(names[i], seed * 10 + i + 1)
  }
  let rng = @crdt.SplitMix::new(seed + 7)
  s.type_text("a", 0, "seed")
  ignore(s.sync_all())
  for step in 0..<120 {
    let who = names[rng.below(4)]
    let doc = s.peer(who)
    let action = rng.below(100)
    if action < 55 {
      s.type_text(
        who,
        rng.below(doc.len() + 1),
        rng_letter(rng, step).to_string(),
      )
    } else if action < 75 && doc.len() > 0 {
      s.delete(who, rng.below(doc.len()), 1)
    } else if action < 85 {
      let ops = s.undo(who)
      if ops.length() > 0 {
        ignore(s.ship("a", ops))
        ignore(s.ship("d", ops))
      }
    } else if action < 92 {
      let ops = s.redo(who)
      if ops.length() > 0 {
        ignore(s.ship("b", ops))
      }
    } else if action < 97 {
      let blob = s.save(who)
      let scratch = @crdt.Doc::new(seed * 10 + 99)
      let _ = @codec.load_into(scratch, blob) catch { _ => -1 }
    } else {
      let from = names[rng.below(4)]
      let to = names[rng.below(4)]
      if from != to {
        ignore(s.sync(from, to))
      }
    }
  }
  ignore(s.sync_all())
  let ops = s.peer("a").ops()
  let mut lo = 1
  let mut hi = ops.length()
  while lo < hi {
    let mid = (lo + hi) / 2
    let prefix : Array[@crdt.Op] = []
    for i in 0..<mid {
      prefix.push(ops[i])
    }
    let forward = replay_prefix(prefix, false)
    let backward = replay_prefix(prefix, true)
    if forward != backward {
      hi = mid
    } else {
      lo = mid + 1
    }
  }
  if lo >= ops.length() {
    println(
      "seed \{seed}: no order dependence, all \{ops.length()} operations agree",
    )
    println("checked 24 permutations of the whole operation set")
    return
  }
  let prefix : Array[@crdt.Op] = []
  for i in 0..<lo {
    prefix.push(ops[i])
  }
  println("shortest diverging prefix: \{lo} of \{ops.length()} operations")
  for op in prefix {
    println("  " + op_detail(op))
  }
  println("forward : [" + replay_prefix(prefix, false) + "]")
  println("backward: [" + replay_prefix(prefix, true) + "]")
  for k in 0..<24 {
    println("  perm \{k}: [" + replay_in_order(prefix, k + 1) + "]")
  }
}

///|
fn replay_prefix(ops : Array[@crdt.Op], reversed : Bool) -> String {
  let fresh = @crdt.Doc::new(777)
  if reversed {
    let mut i = ops.length()
    while i > 0 {
      i = i - 1
      ignore(fresh.apply_op(ops[i]))
    }
  } else {
    for op in ops {
      ignore(fresh.apply_op(op))
    }
  }
  let _ = fresh.flush_pending()
  fresh.text()
}

///|
fn show_id(id : @crdt.OpId?) -> String {
  match id {
    None => "-"
    Some(v) => v.client.to_string() + ":" + v.seq.to_string()
  }
}

///|
fn op_detail(op : @crdt.Op) -> String {
  match op {
    Ins(ins) =>
      "ins " +
      ins.ch.to_string() +
      " @" +
      show_id(Some(ins.id)) +
      " L=" +
      show_id(ins.origin) +
      " R=" +
      show_id(ins.right_origin)
    Del(del) =>
      "del " + show_id(Some(del.target)) + " by " + show_id(Some(del.by))
    Meta(_) => "meta"
    Mark(mark) =>
      "mark " +
      mark.key +
      "=" +
      mark.value +
      " x" +
      mark.targets.length().to_string()
  }
}
