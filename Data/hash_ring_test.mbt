///|
test "HashRing: empty behavior, add_many, has/contains, remove, and get_n" {
  let empty : @Data.HashRing[String] = @Data.HashRing::make()
  assert_true(empty.is_empty())
  assert_eq(empty.node_count(), 0)
  assert_eq(empty.ring_size(), 0)
  assert_false(empty.has("n1"))
  assert_false(empty.remove("n1"))
  assert_eq(empty.get("key"), None)
  assert_eq(empty.get_n("key", 3), [])
  assert_eq(empty.get_shards(10), None)

  let ring : @Data.HashRing[String] = @Data.HashRing::make(replicas=64)
  ring.add_many(
    [("n1", "node-1"), ("n2", "node-2"), ("n3", "node-3")][:],
    weight=2,
  )
  assert_false(ring.is_empty())
  assert_eq(ring.node_count(), 3)
  assert_eq(ring.ring_size(), 3 * 64 * 2)
  assert_true(ring.has("n1"))
  assert_true(ring.contains("n2"))
  assert_false(ring.has("n4"))
  assert_eq(ring.nodes(), ["n1", "n2", "n3"])

  // Updating an existing node via add_many replaces its weight/label cleanly.
  ring.add_many([("n2", "node-2-v2"), ("n4", "node-4")][:], weight=1)
  assert_eq(ring.node_count(), 4)
  // n1: 2*64, n2: 1*64, n3: 2*64, n4: 1*64 => 6*64
  assert_eq(ring.ring_size(), 6 * 64)

  // get_n returns distinct nodes capped at node_count; n <= 0 returns [].
  assert_eq(ring.get_n("user:42", 0), [])
  assert_eq(ring.get_n("user:42", -1), [])
  let top3 = ring.get_n("user:42", 3)
  assert_eq(top3.length(), 3)
  assert_eq(Some(top3[0]), ring.get("user:42"))
  assert_true(top3[0] != top3[1] && top3[1] != top3[2] && top3[0] != top3[2])
  assert_eq(ring.get_n("user:42", 10).length(), 4)

  // remove shrinks node_count and ring_size cleanly.
  assert_true(ring.remove("n2"))
  assert_false(ring.has("n2"))
  assert_false(ring.remove("n2"))
  assert_eq(ring.node_count(), 3)
  assert_eq(ring.ring_size(), 5 * 64)
}

///|
test "HashRing: get_shards balance, weights, and determinism" {
  let ring : @Data.HashRing[String] = @Data.HashRing::make(replicas=128)
  ring.add_many(
    [("a", "shard-a"), ("b", "shard-b"), ("c", "shard-c"), ("d", "shard-d")][:],
  )
  assert_eq(ring.get_shards(0), Some([]))
  assert_eq(ring.get_shards(-5), Some([]))

  // Equal weights: 100 shards across 4 nodes should give exactly 25 each.
  let shards = ring.get_shards(100).unwrap()
  assert_eq(shards.length(), 100)
  let counts : Map[String, Int32] = Map([])
  for owner in shards {
    counts[owner] = counts.get(owner).unwrap_or(0) + 1
  }
  assert_eq(counts.get("a"), Some(25))
  assert_eq(counts.get("b"), Some(25))
  assert_eq(counts.get("c"), Some(25))
  assert_eq(counts.get("d"), Some(25))

  // Determinism: identical nodes added in a different order produce the same get & get_shards.
  let other : @Data.HashRing[String] = @Data.HashRing::make(replicas=128)
  other.add("d", label="shard-d")
  other.add("b", label="shard-b")
  other.add("a", label="shard-a")
  other.add("c", label="shard-c")
  assert_eq(other.get_shards(100), Some(shards))
  for i in 0..<50 {
    let k = "order-test-\{i}"
    assert_eq(ring.get(k), other.get(k))
  }

  // Weighted shards: weights 1:3 over 100 shards -> 25 and 75.
  let weighted : @Data.HashRing[String] = @Data.HashRing::make(replicas=128)
  weighted.add_weighted("small", label="small", weight=1)
  weighted.add_weighted("big", label="big", weight=3)
  let w_shards = weighted.get_shards(100).unwrap()
  let mut small_n = 0
  let mut big_n = 0
  for owner in w_shards {
    if owner == "small" {
      small_n += 1
    } else if owner == "big" {
      big_n += 1
    }
  }
  assert_eq(small_n, 25)
  assert_eq(big_n, 75)
}

///|
test "HashRing: consistent-hashing minimal disruption and balanced key distribution" {
  let ring : @Data.HashRing[Int32] = @Data.HashRing::make(replicas=128)
  ring.add_many([(0, "srv-0"), (1, "srv-1"), (2, "srv-2"), (3, "srv-3")][:])

  // Distribution across 2000 keys should be reasonably balanced around 500 per node.
  let counts = [0, 0, 0, 0]
  let before : Array[Int32] = []
  for i in 0..<2000 {
    let owner = ring.get("entity:\{i}").unwrap()
    counts[owner] += 1
    before.push(owner)
  }
  for c in counts {
    assert_true(c > 300 && c < 700)
  }

  // Adding a 5th node should only move keys TO node 4 (~20% of keys, never between 0..3).
  ring.add(4, label="srv-4")
  let mut moved = 0
  for i in 0..<2000 {
    let after = ring.get("entity:\{i}").unwrap()
    if after != before[i] {
      assert_eq(after, 4)
      moved += 1
    }
  }
  assert_true(moved > 200 && moved < 650)

  // Removing node 4 restores the exact original assignment for every key.
  assert_true(ring.remove(4))
  for i in 0..<2000 {
    assert_eq(ring.get("entity:\{i}"), Some(before[i]))
  }
}
