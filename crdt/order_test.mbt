///|
/// Order independence stress test.
///
/// Every replica must reach the same text no matter in which order the same set
/// of operations reaches it. These tests replay one generated history in many
/// delivery orders and compare the results, which is the property the whole
/// library rests on.

///|
fn permute(ops : Array[@crdt.Op], r : @crdt.SplitMix) -> Array[@crdt.Op] {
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
/// Mutable multi replica session used by the order tests: edits, partial
/// deliveries, and a way to collect the full operation history.
struct Chaos {
  docs : Array[@crdt.Doc]
  r : @crdt.SplitMix
}

///|
fn Chaos::new(seed : Int32) -> Chaos {
  {
    docs: [@crdt.Doc::new(1), @crdt.Doc::new(2), @crdt.Doc::new(3)],
    r: @crdt.SplitMix::new(seed),
  }
}

///|
fn Chaos::random_edit(self : Chaos, who : Int32) -> Unit {
  let doc = self.docs[who]
  if self.r.chance(65) || doc.len() == 0 {
    let pos = self.r.between(0, doc.len())
    ignore(doc.insert_char(pos, (97 + self.r.below(4)).unsafe_to_char()))
  } else {
    ignore(doc.delete(self.r.below(doc.len()), 1))
  }
}

///|
fn Chaos::partial_sync(self : Chaos) -> Unit {
  let from = self.r.below(3)
  let to = self.r.below(3)
  if from != to {
    ignore(
      self.docs[to].apply_batch(
        self.docs[from].ops_since(self.docs[to].state_vector()),
      ),
    )
  }
}

///|
fn Chaos::all_ops(self : Chaos) -> Array[@crdt.Op] {
  let seen : Map[String, Unit] = Map([])
  let out : Array[@crdt.Op] = []
  for doc in self.docs {
    for op in doc.ops() {
      let key = op.describe()
      if !seen.contains(key) {
        seen[key] = ()
        out.push(op)
      }
    }
  }
  out
}

///|
test "the same history replayes in any order gives the same text" {
  let mut seed = 0
  while seed < 60 {
    let chaos = Chaos::new(seed * 104729 + 17)
    for _ in 0..<40 {
      chaos.random_edit(chaos.r.below(3))
      if chaos.r.chance(40) {
        chaos.partial_sync()
      }
    }
    let ops = chaos.all_ops()
    for replica in chaos.docs {
      ignore(replica.apply_batch(ops))
    }
    let expected = chaos.docs[0].text()
    let mut trial = 0
    while trial < 16 {
      let fresh = @crdt.Doc::new(10 + trial)
      let order = permute(ops, chaos.r)
      ignore(fresh.apply_batch(order))
      if fresh.text() != expected {
        let message = "seed=\{seed} trial=\{trial} expected=[\{expected}] got=[\{fresh.text()}]"
        abort(message)
      }
      trial += 1
    }
    seed += 1
  }
}
