///|
/// Temporary diagnostic: regenerate one chaos history and compare the item
/// order produced by two different delivery permutations.

///|
fn trace_print_order(label : String, doc : @crdt.Doc) -> Unit {
  let joined = doc.order().join(",")
  println(label + ": " + joined)
}

///|
fn trace_permute(ops : Array[@crdt.Op], r : @crdt.SplitMix) -> Array[@crdt.Op] {
  let out = ops.copy()
  let mut i = out.length() - 1
  while i > 0 {
    let j = r.below(i + 1)
    let tmp = out[i]
    out[i] = out[j]
    out[j] = tmp
    i -= 1
  }
  out
}

///|
fn trace(seed : Int32) -> Unit {
  let docs : Array[@crdt.Doc] = [
    @crdt.Doc::new(1),
    @crdt.Doc::new(2),
    @crdt.Doc::new(3),
  ]
  let r = @crdt.SplitMix::new(seed * 104729 + 17)
  for _ in 0..<40 {
    let who = r.below(3)
    let doc = docs[who]
    if r.chance(65) || doc.len() == 0 {
      let pos = r.between(0, doc.len())
      ignore(doc.insert_char(pos, (97 + r.below(4)).unsafe_to_char()))
    } else {
      ignore(doc.delete(r.below(doc.len()), 1))
    }
    if r.chance(40) {
      let from = r.below(3)
      let to = r.below(3)
      if from != to {
        ignore(
          docs[to].apply_batch(docs[from].ops_since(docs[to].state_vector())),
        )
      }
    }
  }
  let seen : Map[String, Unit] = Map([])
  let ops : Array[@crdt.Op] = []
  for doc in docs {
    for op in doc.ops() {
      let key = op.describe()
      if !seen.contains(key) {
        seen[key] = ()
        ops.push(op)
      }
    }
  }
  println("seed \{seed}: \{ops.length()} operations")
  for op in ops {
    println("  " + op.describe())
  }
  let base = @crdt.Doc::new(99)
  ignore(base.apply_batch(ops))
  trace_print_order("canonical", base)
  for trial in 0..<4 {
    let fresh = @crdt.Doc::new(50 + trial)
    let order = trace_permute(ops, r)
    ignore(fresh.apply_batch(order))
    trace_print_order("trial \{trial}", fresh)
  }
}
