///|
/// Black-box tests for the MoonWeave core engine.
///
/// The suite is organised in three layers:
///
/// 1. *deterministic* — single-editing stories with hand-checked expectations;
/// 2. *ordering* — the same operations delivered in different orders must give
///    the same document (commutativity) and the same document again when
///    delivered twice (idempotence);
/// 3. *randomised* — multi-replica fuzzing with a fixed seed, asserting the
///    convergence contract on every trial.

///|
fn reversed(ops : Array[@crdt.Op]) -> Array[@crdt.Op] {
  let out : Array[@crdt.Op] = []
  let mut i = ops.length() - 1
  while i >= 0 {
    out.push(ops[i])
    i -= 1
  }
  out
}

///|
fn shuffled(ops : Array[@crdt.Op], seed : Int32) -> Array[@crdt.Op] {
  let r = @crdt.SplitMix::new(seed)
  let out : Array[@crdt.Op] = []
  for op in ops {
    out.push(op)
  }
  let n = out.length()
  for i in 0..<n {
    let j = r.between(i, n - 1)
    let tmp = out[i]
    out[i] = out[j]
    out[j] = tmp
  }
  out
}

///|
fn letters(r : @crdt.SplitMix, n : Int32) -> String {
  let alphabet = "abcdefghijklmnopqrstuvwxyz"
  let chars = alphabet.to_array()
  let out : Array[Char] = []
  for _ in 0..<n {
    out.push(chars[r.below(26)])
  }
  String::from_array(out)
}

///|
fn nops(ops : Array[@crdt.Op]) -> Int32 {
  ops.length()
}

///|
test "typing produces the obvious text" {
  let doc = @crdt.Doc::new(1)
  let ops = doc.insert(0, "hello")
  assert_eq(nops(ops), 5)
  assert_eq(doc.text(), "hello")
  assert_eq(doc.len(), 5)
  let _ = doc.insert(5, " world")
  assert_eq(doc.text(), "hello world")
  assert_eq(doc.char_at(0), Some('h'))
  assert_eq(doc.char_at(11), None)
  assert_true(doc.check_invariants())
}

///|
test "insertion in the middle keeps the order" {
  let doc = @crdt.Doc::new(1)
  let _ = doc.insert(0, "ad")
  let _ = doc.insert(1, "bc")
  assert_eq(doc.text(), "abcd")
  assert_true(doc.check_invariants())
}

///|
test "deletion tombstones characters but keeps anchors alive" {
  let doc = @crdt.Doc::new(1)
  let _ = doc.insert(0, "abcdef")
  let ops = doc.delete(1, 2)
  assert_eq(nops(ops), 2)
  assert_eq(doc.text(), "adef")
  assert_eq(doc.tombstones(), 2)
  let again = doc.delete(0, 1)
  assert_eq(doc.text(), "def")
  assert_eq(nops(again), 1)
  assert_true(doc.check_invariants())
}

///|
test "no-op edits are safe" {
  let doc = @crdt.Doc::new(7)
  assert_eq(nops(doc.delete(100, 3)), 0)
  let _ = doc.insert(-5, "x")
  assert_eq(doc.text(), "x")
  let _ = doc.insert(99, "y")
  assert_eq(doc.text(), "xy")
  assert_true(doc.check_invariants())
}

///|
test "concurrent inserts at the same offset converge" {
  let a = @crdt.Doc::new(1)
  let b = @crdt.Doc::new(2)
  let base = a.insert(0, "ab")
  let _ = b.apply_batch(base)
  // Both replicas type at offset 1 without knowing about each other.
  let ops_a = a.insert(1, "A")
  let ops_b = b.insert(1, "B")
  let _ = a.apply_batch(ops_b)
  let _ = b.apply_batch(ops_a)
  assert_eq(a.text(), b.text())
  assert_eq(a.fingerprint(), b.fingerprint())
  // Both operations hang off the same anchor and the same right neighbour, so
  // the tie is broken by replica id: the lower id stays left.
  assert_eq(a.text(), "aABb")
  assert_true(a.check_invariants())
  assert_true(b.check_invariants())
}

///|
test "concurrent inserts after the same character converge" {
  let a = @crdt.Doc::new(10)
  let b = @crdt.Doc::new(20)
  let _ = a.insert(0, "xy")
  let _ = b.apply_batch(a.ops())
  let oa = a.insert(0, "1")
  let ob = b.insert(0, "2")
  let _ = a.apply_batch(ob)
  let _ = b.apply_batch(oa)
  assert_eq(a.text(), b.text())
  assert_eq(a.text(), "12xy")
}

///|
test "concurrent delete and insert converge" {
  let a = @crdt.Doc::new(3)
  let b = @crdt.Doc::new(4)
  let _ = a.insert(0, "abcdef")
  let _ = b.apply_batch(a.ops())
  let del = a.delete(2, 2)
  let ins = b.insert(3, "Z")
  let _ = a.apply_batch(ins)
  let _ = b.apply_batch(del)
  assert_eq(a.text(), b.text())
  assert_eq(a.len(), 5)
  assert_true(a.check_invariants())
}

///|
test "reversed delivery self-heals inside a single apply_batch" {
  let a = @crdt.Doc::new(1)
  let _ = a.insert(0, "moonbit")
  let ops = a.ops()
  let b = @crdt.Doc::new(2)
  // Only the anchor-free first operation can land immediately; the rest is
  // parked, then drained by the cascade inside `apply_batch`.
  let applied = b.apply_batch(reversed(ops))
  assert_eq(applied, 1)
  assert_eq(b.pending(), 0)
  assert_eq(b.text(), "moonbit")
  assert_eq(b.fingerprint(), a.fingerprint())
  assert_true(b.check_invariants())
}

///|
test "a truncated delta parks its operations until the gap arrives" {
  let a = @crdt.Doc::new(1)
  let _ = a.insert(0, "moonbit")
  let ops = a.ops()
  let n = nops(ops)
  let b = @crdt.Doc::new(2)
  let tail : Array[@crdt.Op] = []
  for i in 3..<n {
    tail.push(ops[i])
  }
  assert_eq(b.apply_batch(tail), 0)
  assert_eq(b.pending(), n - 3)
  assert_eq(b.text(), "")
  let head : Array[@crdt.Op] = []
  for i in 0..<3 {
    head.push(ops[i])
  }
  let _ = b.apply_batch(head)
  assert_eq(b.pending(), 0)
  assert_eq(b.text(), "moonbit")
  assert_eq(b.fingerprint(), a.fingerprint())
  assert_true(b.check_invariants())
}

///|
test "re-delivery is idempotent" {
  let a = @crdt.Doc::new(1)
  let _ = a.insert(0, "idempotent")
  let ops = a.ops()
  let b = @crdt.Doc::new(2)
  let _ = b.apply_batch(ops)
  let _ = b.apply_batch(ops)
  let _ = b.apply_batch(shuffled(ops, 9))
  assert_eq(b.text(), a.text())
  assert_eq(nops(b.ops()), nops(ops))
  assert_true(b.check_invariants())
}

///|
test "state vectors describe exactly what a replica already has" {
  let a = @crdt.Doc::new(1)
  let _ = a.insert(0, "abc")
  let b = @crdt.Doc::new(2)
  let _ = b.apply_batch(a.ops_since([]))
  let sv = b.state_vector()
  assert_eq(sv.length(), 1)
  assert_eq(sv[0], (1, 2))
  assert_eq(nops(a.ops_since(sv)), 0)
  let _ = a.insert(3, "d")
  assert_eq(nops(a.ops_since(sv)), 1)
}

///|
test "metadata is last-writer-wins and ordered by lamport clock" {
  let a = @crdt.Doc::new(1)
  let b = @crdt.Doc::new(2)
  let m1 = a.set_meta("title", "from a")
  let _ = b.apply_batch([m1])
  assert_eq(b.meta("title"), Some("from a"))
  let m2 = b.set_meta("title", "from b")
  let m3 = a.set_meta("title", "from a again")
  // A later Lamport timestamp wins; equal timestamps are broken by replica id.
  let _ = a.apply_batch([m2])
  let _ = b.apply_batch([m3])
  let _ = a.apply_batch([m3])
  assert_eq(a.meta("title"), b.meta("title"))
  assert_eq(a.meta("title"), Some("from b"))
  assert_eq(a.meta_keys(), ["title"])
  assert_eq(a.meta("missing"), None)
}

///|
fn random_edit(doc : @crdt.Doc, r : @crdt.SplitMix, roll : Int32) -> Unit {
  if roll < 60 {
    let pos = r.between(0, doc.len())
    let _ = doc.insert(pos, letters(r, 1 + r.below(3)))
  } else if roll < 90 {
    if doc.len() > 0 {
      let pos = r.below(doc.len())
      let _ = doc.delete(pos, 1 + r.below(2))
    }
  } else {
    let _ = doc.set_meta("cursor", doc.replica().to_string())
  }
}

///|
test "randomised three-replica sessions always converge" {
  let mut seed = 0
  while seed < 40 {
    let a = @crdt.Doc::new(11)
    let b = @crdt.Doc::new(22)
    let c = @crdt.Doc::new(33)
    let r = @crdt.SplitMix::new(seed * 7919 + 1)
    let mut step = 0
    while step < 60 {
      let target = r.below(3)
      let roll = r.below(100)
      if target == 0 {
        random_edit(a, r, roll)
      } else if target == 1 {
        random_edit(b, r, roll)
      } else {
        random_edit(c, r, roll)
      }
      // Opportunistic partial sync: peers see some traffic but never all of it.
      if roll % 4 == 0 {
        if target == 0 {
          let _ = a.apply_batch(b.ops_since(a.state_vector()))
        } else if target == 1 {
          let _ = b.apply_batch(a.ops_since(b.state_vector()))
        } else {
          let _ = c.apply_batch(a.ops_since(c.state_vector()))
        }
      }
      assert_true(a.check_invariants())
      assert_true(b.check_invariants())
      assert_true(c.check_invariants())
      step += 1
    }
    // Full anti-entropy round: everyone gets everyone's operations, in a
    // different order per replica.
    let all : Array[@crdt.Op] = []
    for op in a.ops() {
      all.push(op)
    }
    for op in b.ops() {
      all.push(op)
    }
    for op in c.ops() {
      all.push(op)
    }
    let _ = a.apply_batch(shuffled(all, seed + 1))
    let _ = b.apply_batch(shuffled(all, seed + 2))
    let _ = c.apply_batch(shuffled(all, seed + 3))
    assert_eq(a.pending(), 0)
    assert_eq(b.pending(), 0)
    assert_eq(c.pending(), 0)
    assert_eq(a.text(), b.text())
    assert_eq(a.text(), c.text())
    assert_eq(a.fingerprint(), b.fingerprint())
    assert_eq(a.fingerprint(), c.fingerprint())
    assert_true(a.check_invariants())
    assert_true(b.check_invariants())
    assert_true(c.check_invariants())
    seed += 1
  }
}
