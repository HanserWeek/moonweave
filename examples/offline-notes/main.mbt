///|
fn main {
  let args = @env.args()
  let command = if args.length() > 1 { args[1] } else { "help" }
  match command {
    "new" => {
      let id = if args.length() > 2 { parse_id(args[2]) } else { 101 }
      let doc = @crdt.Doc::new(id)
      stamp(doc, id)
      println(@codec.to_hex(@codec.save(doc)))
    }
    "fork" => {
      if args.length() < 4 {
        usage()
        return
      }
      try {
        let source = open_note(args[2])
        let id = parse_id(args[3])
        let copy = @crdt.Doc::new(id)
        ignore(@codec.load_into(copy, @codec.save(source)))
        stamp(copy, id)
        println(@codec.to_hex(@codec.save(copy)))
      } catch {
        _ => println("not a MoonWeave note: the hex does not decode")
      }
    }
    "show" => {
      if args.length() < 3 {
        usage()
        return
      }
      try {
        let doc = open_note(args[2])
        println(doc.text())
        println("\{summary(doc)}")
      } catch {
        _ => println("not a MoonWeave note: the hex does not decode")
      }
    }
    "type" => {
      if args.length() < 4 {
        usage()
        return
      }
      try {
        let doc = open_note(args[2])
        ignore(doc.type_text(doc.len(), args[3]))
        println(@codec.to_hex(@codec.save(doc)))
      } catch {
        _ => println("not a MoonWeave note: the hex does not decode")
      }
    }
    "merge" => {
      if args.length() < 4 {
        usage()
        return
      }
      try {
        let a = open_note(args[2])
        let b = open_note(args[3])
        exchange(a, b)
        println("A  \{summary(a)}")
        println("B  \{summary(b)}")
        println(
          if a.fingerprint() == b.fingerprint() {
            "same text on both sides"
          } else {
            "the two sides disagree"
          },
        )
        println(@codec.to_hex(@codec.save(a)))
      } catch {
        _ => println("not a MoonWeave note: the hex does not decode")
      }
    }
    _ => usage()
  }
}
