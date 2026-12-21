///|
test "RequestEntry::of creates untagged entry constructor with independent settlement" {
  let make_user_entry : (Int32) -> @Resilience.RequestEntry[
    Int32,
    String,
    String,
  ] = @Resilience.RequestEntry::of()
  let e1 = make_user_entry(101)
  let e2 = make_user_entry(102)
  assert_eq(e1.key(), 101)
  assert_eq(e2.key(), 102)
  assert_false(e1.is_done())
  assert_true(e1.succeed("Alice"))
  assert_true(e1.is_done())
  assert_false(e2.is_done())
  assert_true(e2.fail("not-found"))
  assert_true(e2.is_done())
}

///|
test "RequestEntry::tagged attaches discriminator tag with structural equality and hashing" {
  let get_user : (Int32) -> @Resilience.TaggedRequest[Int32] = @Resilience.RequestEntry::tagged(
    "GetUser",
  )
  let get_post : (Int32) -> @Resilience.TaggedRequest[Int32] = @Resilience.RequestEntry::tagged(
    "GetPost",
  )

  let u1 = get_user(1)
  let u1_dup = get_user(1)
  let p1 = get_post(1)

  assert_eq(u1.tag, "GetUser")
  assert_eq(u1.payload, 1)
  assert_eq(p1.tag, "GetPost")
  assert_eq(u1, u1_dup)
  assert_not_eq(u1, p1)

  let seen : Map[@Resilience.TaggedRequest[Int32], String] = Map([])
  seen[u1] = "user-1"
  seen[p1] = "post-1"
  assert_eq(seen.get(u1_dup), Some("user-1"))
  assert_eq(seen.get(p1), Some("post-1"))
}

///|
async test "RequestResolver::from_effect_tagged batches and dispatches per tag concurrently" {
  let get_user : (Int32) -> @Resilience.TaggedRequest[Int32] = @Resilience.RequestEntry::tagged(
    "GetUser",
  )
  let get_post : (Int32) -> @Resilience.TaggedRequest[Int32] = @Resilience.RequestEntry::tagged(
    "GetPost",
  )

  let user_batches : Array[Int32] = []
  let post_batches : Array[Int32] = []
  let handlers : Map[
    String,
    async (
      ArrayView[
        @Resilience.RequestEntry[
          @Resilience.TaggedRequest[Int32],
          String,
          String,
        ],
      ],
    ) -> @Concurrent.Outcome[Array[String], String],
  ] = Map([
    (
      "GetUser",
      fn(entries) {
        user_batches.push(entries.length())
        let out : Array[String] = []
        for e in entries {
          out.push("User(\{e.key().payload})")
        }
        @Concurrent.Outcome::Success(out)
      },
    ),
    (
      "GetPost",
      fn(entries) {
        post_batches.push(entries.length())
        let out : Array[String] = []
        for e in entries {
          out.push("Post(\{e.key().payload})")
        }
        @Concurrent.Outcome::Success(out)
      },
    ),
  ])

  let resolver = @Resilience.RequestResolver::from_effect_tagged(handlers)
  let exits = resolver.request_all(
    [get_user(1), get_post(10), get_user(2), get_post(20)][:],
  )

  assert_eq(exits, [
    @Concurrent.Exit::succeed("User(1)"),
    @Concurrent.Exit::succeed("Post(10)"),
    @Concurrent.Exit::succeed("User(2)"),
    @Concurrent.Exit::succeed("Post(20)"),
  ])
  assert_eq(user_batches, [2])
  assert_eq(post_batches, [2])
}

///|
async test "RequestResolver::from_effect_tagged isolates failing tag group from sibling tag groups" {
  let ok_req : (Int32) -> @Resilience.TaggedRequest[Int32] = @Resilience.RequestEntry::tagged(
    "Ok",
  )
  let fail_req : (Int32) -> @Resilience.TaggedRequest[Int32] = @Resilience.RequestEntry::tagged(
    "Fail",
  )
  let handlers : Map[
    String,
    async (
      ArrayView[
        @Resilience.RequestEntry[
          @Resilience.TaggedRequest[Int32],
          String,
          String,
        ],
      ],
    ) -> @Concurrent.Outcome[Array[String], String],
  ] = Map([
    (
      "Ok",
      fn(entries) {
        let out : Array[String] = []
        for e in entries {
          out.push("ok:\{e.key().payload}")
        }
        @Concurrent.Outcome::Success(out)
      },
    ),
    ("Fail", fn(_entries) { @Concurrent.Outcome::Failure("tag-boom") }),
  ])

  let resolver = @Resilience.RequestResolver::from_effect_tagged(handlers)
  let exits = resolver.request_all([ok_req(1), fail_req(2), ok_req(3)][:])
  assert_eq(exits[0], @Concurrent.Exit::succeed("ok:1"))
  assert_eq(exits[1], @Concurrent.Exit::fail("tag-boom"))
  assert_eq(exits[2], @Concurrent.Exit::succeed("ok:3"))
}

///|
async test "RequestResolver::from_effect_tagged settles missing tag and short result arrays with Defect" {
  let known : (Int32) -> @Resilience.TaggedRequest[Int32] = @Resilience.RequestEntry::tagged(
    "Short",
  )
  let unknown : (Int32) -> @Resilience.TaggedRequest[Int32] = @Resilience.RequestEntry::tagged(
    "Missing",
  )
  let handlers : Map[
    String,
    async (
      ArrayView[
        @Resilience.RequestEntry[
          @Resilience.TaggedRequest[Int32],
          String,
          String,
        ],
      ],
    ) -> @Concurrent.Outcome[Array[String], String],
  ] = Map([
    ("Short", fn(_entries) { @Concurrent.Outcome::Success(["only-first"]) }),
  ])

  let resolver = @Resilience.RequestResolver::from_effect_tagged(handlers)
  let exits = resolver.request_all([known(1), known(2), unknown(3)][:])
  assert_eq(exits[0], @Concurrent.Exit::succeed("only-first"))
  assert_true(exits[1].has_dies())
  assert_true(exits[2].has_dies())
}

///|
async test "RequestResolver::from_effect_tagged batches identical tagged keys as separate entries" {
  let get_item : (Int32) -> @Resilience.TaggedRequest[Int32] = @Resilience.RequestEntry::tagged(
    "GetItem",
  )
  let dispatched_ids : Array[Int32] = []
  let handlers : Map[
    String,
    async (
      ArrayView[
        @Resilience.RequestEntry[
          @Resilience.TaggedRequest[Int32],
          Int32,
          String,
        ],
      ],
    ) -> @Concurrent.Outcome[Array[Int32], String],
  ] = Map([
    (
      "GetItem",
      fn(entries) {
        let out : Array[Int32] = []
        for e in entries {
          let id = e.key().payload
          dispatched_ids.push(id)
          out.push(id * 100)
        }
        @Concurrent.Outcome::Success(out)
      },
    ),
  ])
  let resolver = @Resilience.RequestResolver::from_effect_tagged(handlers)
  let exits = resolver.request_all(
    [get_item(1), get_item(1), get_item(2), get_item(1)][:],
  )
  assert_eq(exits, [
    @Concurrent.Exit::succeed(100),
    @Concurrent.Exit::succeed(100),
    @Concurrent.Exit::succeed(200),
    @Concurrent.Exit::succeed(100),
  ])
  // Effect passes every request entry to the resolver, duplicates included.
  assert_eq(dispatched_ids, [1, 1, 2, 1])
}
