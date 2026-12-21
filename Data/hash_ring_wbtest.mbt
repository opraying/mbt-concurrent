///|
test "HashRing::nearest_index with exclude compares both predecessor and successor distances" {
  let ring : HashRing[String] = {
    default_replicas: 1,
    index_by_node: Some(Map([("n0", 0), ("n1", 1), ("n2", 2)])),
    entries: [
      { node: "n0", label: "n0", weight: 1, },
      { node: "n1", label: "n1", weight: 1, },
      { node: "n2", label: "n2", weight: 1, },
    ],
    ring: [(100UL, 0), (500UL, 1), (505UL, 2)],
  }
  // Case 1: successor (500UL) is NOT excluded, but predecessor (100UL) is much closer to 105UL.
  let (idx1, d1) = ring.nearest_index(105UL, Some([false, false, false]))
  assert_eq(idx1, 0)
  assert_eq(d1, 5UL)

  // Case 2: lo=1 (500UL) is excluded; above=2 (505UL, dist 5) is closer than below=0 (100UL, dist 400).
  let (idx2, d2) = ring.nearest_index(500UL, Some([false, true, false]))
  assert_eq(idx2, 2)
  assert_eq(d2, 5UL)

  // Case 3: lo=1 (500UL) is excluded; below=0 (100UL, dist 10) vs above=2 (505UL, dist 395) for hash=110UL.
  let (idx3, d3) = ring.nearest_index(110UL, Some([false, true, false]))
  assert_eq(idx3, 0)
  assert_eq(d3, 10UL)

  // Case 4: hash above all ring entries (lo == len) skips excluded tail and finds nearest predecessor.
  let (idx4, d4) = ring.nearest_index(600UL, Some([false, false, true]))
  assert_eq(idx4, 1)
  assert_eq(d4, 100UL)
}
