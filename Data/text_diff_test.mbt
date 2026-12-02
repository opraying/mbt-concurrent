///|
fn[A] td_must_pass(report : @Testing.CheckReport[A]) -> Unit raise {
  if !report.is_passed() {
    fail("property falsified")
  }
}

///|
test "TextDiff: array diff, diff_with, apply, invert, and errors" {
  // Identical arrays have no changes.
  let same = @Data.TextDiff::diff([1, 2, 3][:], [1, 2, 3][:])
  assert_false(same.has_changes())
  assert_eq(same.apply([1, 2, 3][:]), [1, 2, 3])
  assert_eq(same.invert().apply([1, 2, 3][:]), [1, 2, 3])

  // Empty arrays.
  let empty : @Data.TextDiff[Int32] = @Data.TextDiff::diff([][:], [][:])
  assert_false(empty.has_changes())
  assert_eq(empty.edits(), [])
  assert_eq(empty.apply([][:]), [])

  // Mixed edits: delete before insert within each change.
  let d = @Data.TextDiff::diff(["a", "b", "c", "d"][:], ["a", "x", "y", "d"][:])
  assert_true(d.has_changes())
  assert_eq(d.apply(["a", "b", "c", "d"][:]), ["a", "x", "y", "d"])
  assert_eq(d.invert().apply(["a", "x", "y", "d"][:]), ["a", "b", "c", "d"])
  let tags = d.edits().map(e => e.tag())
  assert_eq(tags, [Equal, Delete, Insert, Equal])

  // Custom equivalence (case-insensitive): Equal preserves input items.
  let ci = @Data.TextDiff::diff_with(
    ["Hello", "World"][:],
    ["hello", "moon"][:],
    (a, b) => a.to_lower() == b.to_lower(),
  )
  assert_eq(ci.apply(["HELLO", "World"][:]), ["HELLO", "moon"])

  // Apply error cases: TooManyItems and TooFewItems.
  let too_many = try {
    ignore(d.apply(["a", "b"][:]))
    None
  } catch {
    e => Some(e)
  }
  assert_eq(too_many, Some(@Data.TextDiffError::TooManyItems))

  let too_few = try {
    ignore(d.apply(["a", "b", "c", "d", "extra"][:]))
    None
  } catch {
    e => Some(e)
  }
  assert_eq(too_few, Some(@Data.TextDiffError::TooFewItems))

  // from_edits / make constructor.
  let manual : @Data.TextDiff[Int32] = @Data.TextDiff::from_edits(
    [
      @Data.TextDiffEdit::Equal([1]),
      @Data.TextDiffEdit::Delete([2]),
      @Data.TextDiffEdit::Insert([20, 30]),
    ][:],
  )
  assert_eq(manual.apply([1, 2][:]), [1, 20, 30])
}

///|
test "TextDiff: lines, code_points, apply_text, hunks, and unified" {
  let before = "line1\nline2\nline3\nline4\nline5\n"
  let after = "line1\nLINE2\nline3\nline4\nline5\nline6\n"
  let diff = @Data.TextDiff::lines(before, after)
  assert_true(diff.has_changes())
  assert_eq(diff.apply_text(before), after)
  assert_eq(diff.invert().apply_text(after), before)

  // apply_text rejects mismatched input and trailing extra text.
  let mismatch = try {
    ignore(diff.apply_text("wrong\nline2\nline3\nline4\nline5\n"))
    None
  } catch {
    e => Some(e)
  }
  assert_eq(mismatch, Some(@Data.TextDiffError::Mismatch(0)))
  let too_few = try {
    ignore(diff.apply_text(before + "extra\n"))
    None
  } catch {
    e => Some(e)
  }
  assert_eq(too_few, Some(@Data.TextDiffError::TooFewItems))

  // Hunks with context=0 separate the two changes; context=3 merges them.
  let sep = diff.hunks(context=0)
  assert_eq(sep.length(), 2)
  assert_eq(sep[0].before_start, 1)
  assert_eq(sep[0].before_lines, 1)
  assert_eq(sep[1].after_start, 5)
  assert_eq(sep[1].after_lines, 1)
  let merged = diff.hunks(context=3)
  assert_eq(merged.length(), 1)

  // Inline diff ranges on paired 1-for-1 changed lines.
  let inline_hunks = @Data.TextDiff::lines("hello world\n", "hello moon!\n").hunks(
    inline=true,
  )
  assert_eq(inline_hunks.length(), 1)
  assert_eq(inline_hunks[0].lines.length(), 2)
  assert_eq(inline_hunks[0].lines[0].tag, Delete)
  assert_eq(inline_hunks[0].lines[0].ranges, Some([(6, 7), (8, 11)]))
  assert_eq(inline_hunks[0].lines[1].tag, Insert)
  assert_eq(inline_hunks[0].lines[1].ranges, Some([(6, 7), (8, 11)]))

  // Unified diff format with file headers and missing trailing newline marker.
  let no_nl = @Data.TextDiff::lines("a\nb", "a\nc")
  let u = no_nl.unified(from_file="a.txt", to_file="b.txt")
  inspect(
    u,
    content=(
      #|--- a.txt
      #|+++ b.txt
      #|@@ -1,2 +1,2 @@
      #| a
      #|-b
      #|\ No newline at end of file
      #|+c
      #|\ No newline at end of file
      #|
    ),
  )
  assert_eq(@Data.TextDiff::lines("same\n", "same\n").unified(), "")

  // Code points preserve multi-byte Unicode / emoji without splitting surrogate pairs.
  let cp = @Data.TextDiff::code_points("café 😀!", "cafe 🚀!")
  assert_eq(cp.apply_text("café 😀!"), "cafe 🚀!")
  assert_eq(cp.invert().apply_text("cafe 🚀!"), "café 😀!")
}

///|
test "TextDiff (property): Myers diff + apply + invert round-trip (arrays, lines, code_points, max_edits)" {
  let arr_gen = @Testing.Gen::array_of(
    @Testing.Gen::int_between(0, 5),
    max_len=24,
  )
  td_must_pass(
    @Testing.check_result(
      arr_gen.zip(arr_gen),
      (pair : (Array[Int32], Array[Int32])) => {
        let (a, b) = pair
        let d : @Data.TextDiff[Int32] = @Data.TextDiff::diff(a[:], b[:])
        let applied = d.apply(a[:]) catch {
          err => return Err("apply failed: " + err.to_string())
        }
        if applied != b {
          return Err("apply(a) != b")
        }
        let inv = d.invert().apply(b[:]) catch {
            err => return Err("invert apply failed: " + err.to_string())
          }
        if inv != a {
          return Err("invert.apply(b) != a")
        }
        if d.has_changes() != (a != b) {
          return Err("has_changes disagrees with equality")
        }
        // Capped max_edits still produces a valid round-tripping script.
        let capped = @Data.TextDiff::diff(a[:], b[:], max_edits=4)
        let cap_applied = capped.apply(a[:]) catch {
          err => return Err("capped apply failed: " + err.to_string())
        }
        if cap_applied != b {
          return Err("capped apply(a) != b")
        }
        Ok(())
      },
      runs=400,
      seed=81UL,
    ),
  )

  let line_words : Array[String] = ["alpha", "beta", "gamma", "delta", ""]
  let line_gen : @Testing.Gen[String] = @Testing.Gen::array_of(
    @Testing.Gen::one_of(line_words[:]),
    max_len=14,
  ).map(ls => ls.join("\n"))
  td_must_pass(
    @Testing.check_result(
      line_gen.zip(line_gen),
      (pair : (String, String)) => {
        let (a, b) = pair
        let dl = @Data.TextDiff::lines(a, b)
        let got = dl.apply_text(a) catch {
          err => return Err("lines apply_text failed: " + err.to_string())
        }
        if got != b {
          return Err("lines apply_text != b")
        }
        let back = dl.invert().apply_text(b) catch {
            err => return Err("lines invert failed: " + err.to_string())
          }
        if back != a {
          return Err("lines invert != a")
        }
        let dc = @Data.TextDiff::code_points(a, b)
        let got_cp = dc.apply_text(a) catch {
          err => return Err("code_points apply_text failed: " + err.to_string())
        }
        if got_cp != b {
          return Err("code_points apply_text != b")
        }
        Ok(())
      },
      runs=300,
      seed=83UL,
    ),
  )
}
