// The example's merge path, tested: two copies with their own replica ids, edited
// apart, must end up with one text on both sides.

///|
fn must_open(hex : String) -> @crdt.Doc {
  open_note(hex) catch {
    _ => abort("the note hex did not decode")
  }
}

///|
fn note_hex(text : String, id : Int32) -> String {
  let doc = @crdt.Doc::new(id)
  stamp(doc, id)
  ignore(doc.type_text(0, text))
  @codec.to_hex(@codec.save(doc))
}

///|
fn fork_text(hex : String, id : Int32) -> String {
  let source = must_open(hex)
  let copy = @crdt.Doc::new(id)
  ignore(@codec.load_into(copy, @codec.save(source))) catch {
    _ => abort("the copy did not load")
  }
  stamp(copy, id)
  @codec.to_hex(@codec.save(copy))
}

///|
fn append_text(hex : String, text : String) -> String {
  let doc = must_open(hex)
  ignore(doc.type_text(doc.len(), text))
  @codec.to_hex(@codec.save(doc))
}

///|
test "open keeps the replica id stored in the note" {
  let hex = note_hex("abc", 101)
  let doc = must_open(hex)
  assert_eq(doc.text(), "abc")
  assert_eq(doc.replica(), 101)
  assert_eq(doc.meta(replica_key()), Some("101"))
}

///|
test "without a fork, two copies of one note collide and cannot merge" {
  // This is the failure mode `fork` exists to prevent: same replica id on both
  // machines means both sides hand out the same character ids, and the merge keeps
  // only one branch.
  let base = note_hex("base:", 101)
  let left = append_text(base, "L")
  let right = append_text(base, "R")
  let a = must_open(left)
  let b = must_open(right)
  exchange(a, b)
  assert_true(a.len() < 7)
}

///|
test "two forked copies merge into one text" {
  let base = note_hex("购物清单：", 101)
  let phone = fork_text(base, 102)
  let laptop = append_text(base, "鸡蛋")
  let phone = append_text(phone, "咖啡")
  let a = must_open(laptop)
  let b = must_open(phone)
  exchange(a, b)
  assert_eq(a.fingerprint(), b.fingerprint())
  assert_eq(a.text(), "购物清单：鸡蛋咖啡")
  assert_eq(b.text(), a.text())
}
