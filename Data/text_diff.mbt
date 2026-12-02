/// - **Overlay**: builder-values — `TextDiff` edit scripts (linear-space Myers O(ND)) for arrays, lines and code points: apply, invert, hunks, unified diff.

///|
/// One run of an edit script. `Equal` runs carry items kept from `before`,
/// `Delete` runs items removed from `before`, and `Insert` runs items added from
/// `after`. Scripts computed by `TextDiff` never contain empty runs or two
/// adjacent runs of the same kind, and within each change the `Delete` run
/// comes before the `Insert` run.
#derive(Eq, @debug.Debug)
pub(all) enum TextDiffEdit[A] {
  Equal(Array[A])
  Insert(Array[A])
  Delete(Array[A])
}

///|
/// The items carried by this run.
pub fn[A] TextDiffEdit::items(self : TextDiffEdit[A]) -> Array[A] {
  match self {
    Equal(items) | Insert(items) | Delete(items) => items
  }
}

///|
/// The kind of this run (`Equal`, `Delete` or `Insert`).
pub fn[A] TextDiffEdit::tag(self : TextDiffEdit[A]) -> TextDiffTag {
  match self {
    Equal(_) => TextDiffTag::Equal
    Insert(_) => TextDiffTag::Insert
    Delete(_) => TextDiffTag::Delete
  }
}

///|
pub impl[A : Show] Show for TextDiffEdit[A] with fn output(self, logger) {
  logger.write_string(self.tag().to_string())
  logger.write_string("([")
  for i, item in self.items() {
    if i > 0 {
      logger.write_string(", ")
    }
    Show::output(item, logger)
  }
  logger.write_string("])")
}

///|
/// Kind of an edit run or hunk line.
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) enum TextDiffTag {
  Equal
  Delete
  Insert
}

///|
pub impl Show for TextDiffTag with fn output(self, logger) {
  logger.write_string(
    match self {
      Equal => "Equal"
      Delete => "Delete"
      Insert => "Insert"
    },
  )
}

///|
pub extend TextDiffTag with Show::{output, to_string}

///|
/// One line of a `TextDiffHunk`. `text` is the line as it appears in its
/// string, with its line break when it has one. With the `inline` option of
/// `TextDiff::hunks`, the deleted and inserted lines of a change are paired by
/// position when there are as many of each, and `ranges` holds the UTF-16
/// ranges `[start, end)` of `text` that differ from its counterpart (the final
/// `\n` is not compared). `ranges` is `None` when `inline` is off or the line is
/// not paired, and may be empty when a pair differs only in its final `\n`.
#derive(Eq, @debug.Debug)
pub struct TextDiffHunkLine {
  tag : TextDiffTag
  text : String
  ranges : Array[(Int32, Int32)]?
}

///|
/// A changed region of a line diff with the unchanged lines around it.
/// `before_start`/`after_start` are zero-based line indexes where the hunk
/// starts in each text, and `before_lines`/`after_lines` how many lines it spans.
#derive(Eq, @debug.Debug)
pub struct TextDiffHunk {
  before_start : Int32
  before_lines : Int32
  after_start : Int32
  after_lines : Int32
  lines : Array[TextDiffHunkLine]
}

///|
/// Error raised when an edit script does not fit the input it is applied to.
///
/// - `TooManyItems`: the script consumes more items than the input contains.
/// - `TooFewItems`: the script consumes fewer items (or less text) than the input contains.
/// - `Mismatch(index)`: a text run does not match the input at UTF-16 offset `index`.
#derive(Eq, @debug.Debug)
pub(all) suberror TextDiffError {
  TooManyItems
  TooFewItems
  Mismatch(Int32)
}

///|
/// Human-readable description of the error.
pub fn TextDiffError::message(self : TextDiffError) -> String {
  match self {
    TooManyItems => "Edit script consumes more items than the input contains"
    TooFewItems => "Edit script consumes fewer items than the input contains"
    Mismatch(index) => "Edit script does not match the input at index \{index}"
  }
}

///|
pub impl Show for TextDiffError with fn output(self, logger) {
  logger.write_string(self.message())
}

///|
pub extend TextDiffError with Show::{output, to_string}

///|
/// An edit script: the ordered runs that turn a `before` sequence into an
/// `after` sequence. `TextDiff[String]` scripts come from `TextDiff::lines`
/// (one line per item) or `TextDiff::code_points` (one code point per item).
#derive(Eq, @debug.Debug)
pub struct TextDiff[A] {
  priv edits : Array[TextDiffEdit[A]]
}

///|
pub impl[A : Show] Show for TextDiff[A] with fn output(self, logger) {
  logger.write_string("[")
  for i, edit in self.edits {
    if i > 0 {
      logger.write_string(", ")
    }
    Show::output(edit, logger)
  }
  logger.write_string("]")
}

///|
priv enum TextDiffTask {
  TextDiffRegion(Int32, Int32, Int32, Int32)
  TextDiffBlock(Int32, Int32, Int32)
}

///|
fn text_diff_push_block(
  blocks : Array[(Int32, Int32, Int32)],
  a : Int32,
  b : Int32,
  length : Int32,
) -> Unit {
  if length == 0 {
    return
  }
  if blocks.last() is Some((la, lb, ll)) && la + ll == a && lb + ll == b {
    blocks[blocks.length() - 1] = (la, lb, ll + length)
  } else {
    blocks.push((a, b, length))
  }
}

///|
// Returns the middle snake (x, y, u, v) of a minimal path in absolute
// coordinates, or an empty snake at the furthest point reached when the region
// needs more than the cap, or None when no point inside the region was reached.
fn text_diff_find_split(
  a_lo : Int32,
  a_hi : Int32,
  b_lo : Int32,
  b_hi : Int32,
  equals : (Int32, Int32) -> Bool,
  vf : FixedArray[Int32],
  vb : FixedArray[Int32],
  offset : Int32,
  max_d : Int32,
) -> (Int32, Int32, Int32, Int32)? {
  let n = a_hi - a_lo
  let m = b_hi - b_lo
  let delta = n - m
  let odd = (delta & 1) == 1
  let half = (n + m + 1) >> 1
  let limit = if half < max_d { half } else { max_d }
  vf[offset + 1] = 0
  vb[offset + 1] = 0
  for d in 0..<=limit {
    let mut k = -d
    while k <= d {
      let mut x = if k == -d ||
        (k != d && vf[offset + k - 1] < vf[offset + k + 1]) {
        vf[offset + k + 1]
      } else {
        vf[offset + k - 1] + 1
      }
      let mut y = x - k
      let x0 = x
      let y0 = y
      while x < n && y < m && equals(a_lo + x, b_lo + y) {
        x += 1
        y += 1
      }
      vf[offset + k] = x
      if odd &&
        k >= delta - (d - 1) &&
        k <= delta + (d - 1) &&
        x + vb[offset + delta - k] >= n {
        return Some((a_lo + x0, b_lo + y0, a_lo + x, b_lo + y))
      }
      k += 2
    }
    k = -d
    while k <= d {
      let mut x = if k == -d ||
        (k != d && vb[offset + k - 1] < vb[offset + k + 1]) {
        vb[offset + k + 1]
      } else {
        vb[offset + k - 1] + 1
      }
      let mut y = x - k
      let x0 = x
      let y0 = y
      while x < n && y < m && equals(a_hi - x - 1, b_hi - y - 1) {
        x += 1
        y += 1
      }
      vb[offset + k] = x
      if !odd &&
        k >= delta - d &&
        k <= delta + d &&
        x + vf[offset + delta - k] >= n {
        return Some((a_hi - x, b_hi - y, a_hi - x0, b_hi - y0))
      }
      k += 2
    }
  }
  // Over the cap: split at the reached point that covers the most items. It
  // must lie strictly inside the region so that both parts shrink.
  let mut best = 0
  let mut x = 0
  let mut y = 0
  let mut k = -limit
  while k <= limit {
    let xf = vf[offset + k]
    let yf = xf - k
    if xf <= n && yf >= 0 && yf <= m && xf + yf > best {
      best = xf + yf
      x = a_lo + xf
      y = b_lo + yf
    }
    let xb = vb[offset + k]
    let yb = xb - k
    if xb <= n && yb >= 0 && yb <= m && xb + yb > best {
      best = xb + yb
      x = a_hi - xb
      y = b_hi - yb
    }
    k += 2
  }
  if best > 0 && best < n + m {
    Some((x, y, x, y))
  } else {
    None
  }
}

///|
// Ordered, merged matching runs (a, b, length) for sequences of lengths n and
// m. Linear-space Myers search splits each region at the middle snake of a
// minimal path, or at the furthest point reached when the cap is exceeded.
fn text_diff_matching_blocks(
  n : Int32,
  m : Int32,
  equals : (Int32, Int32) -> Bool,
  max_edits : Int32?,
) -> Array[(Int32, Int32, Int32)] {
  let blocks : Array[(Int32, Int32, Int32)] = []
  let offset = n + m + 1
  let vf : FixedArray[Int32] = FixedArray::make(2 * offset + 1, 0)
  let vb : FixedArray[Int32] = FixedArray::make(2 * offset + 1, 0)
  // The searches meet after half the edits of a region.
  let max_d = match max_edits {
    None => offset
    Some(cap) => if cap <= 0 { 0 } else { cap / 2 + cap % 2 }
  }
  // Regions are processed in order from an explicit stack, since splits over
  // the cap can nest deeply.
  let stack : Array[TextDiffTask] = [TextDiffRegion(0, n, 0, m)]
  while stack.pop() is Some(task) {
    match task {
      TextDiffBlock(a, b, length) => text_diff_push_block(blocks, a, b, length)
      TextDiffRegion(a_lo0, a_hi0, b_lo0, b_hi0) => {
        let mut prefix = 0
        while a_lo0 + prefix < a_hi0 &&
              b_lo0 + prefix < b_hi0 &&
              equals(a_lo0 + prefix, b_lo0 + prefix) {
          prefix += 1
        }
        text_diff_push_block(blocks, a_lo0, b_lo0, prefix)
        let a_lo = a_lo0 + prefix
        let b_lo = b_lo0 + prefix
        let mut suffix = 0
        while a_lo < a_hi0 - suffix &&
              b_lo < b_hi0 - suffix &&
              equals(a_hi0 - suffix - 1, b_hi0 - suffix - 1) {
          suffix += 1
        }
        let a_hi = a_hi0 - suffix
        let b_hi = b_hi0 - suffix
        stack.push(TextDiffBlock(a_hi, b_hi, suffix))
        // With the common prefix and suffix removed, a non-empty side on both
        // ends means at least two edits, so both halves are strictly smaller.
        if a_lo < a_hi && b_lo < b_hi {
          if text_diff_find_split(
              a_lo, a_hi, b_lo, b_hi, equals, vf, vb, offset, max_d,
            )
            is Some((x, y, u, v)) {
            stack.push(TextDiffRegion(u, a_hi, v, b_hi))
            stack.push(TextDiffBlock(x, y, u - x))
            stack.push(TextDiffRegion(a_lo, x, b_lo, y))
          }
        }
      }
    }
  }
  blocks
}

///|
fn[A] text_diff_edit_script(
  a : ArrayView[A],
  b : ArrayView[A],
  equals : (Int32, Int32) -> Bool,
  max_edits : Int32?,
) -> TextDiff[A] {
  let blocks = text_diff_matching_blocks(
    a.length(),
    b.length(),
    equals,
    max_edits,
  )
  // A final empty block flushes the trailing changes.
  blocks.push((a.length(), b.length(), 0))
  let out : Array[TextDiffEdit[A]] = []
  let mut i = 0
  let mut j = 0
  for block in blocks {
    let (ba, bb, length) = block
    if ba > i {
      out.push(TextDiffEdit::Delete(a[i:ba].to_owned()))
    }
    if bb > j {
      out.push(TextDiffEdit::Insert(b[j:bb].to_owned()))
    }
    if length > 0 {
      out.push(TextDiffEdit::Equal(a[ba:ba + length].to_owned()))
    }
    i = ba + length
    j = bb + length
  }
  { edits: out, }
}

///|
// Interns the tokens so the search compares integers instead of strings.
fn text_diff_strings(
  a : Array[String],
  b : Array[String],
  max_edits : Int32?,
) -> TextDiff[String] {
  let ids : Map[String, Int32] = Map([])
  let intern = fn(token : String) -> Int32 {
    match ids.get(token) {
      Some(id) => id
      None => {
        let id = ids.length()
        ids[token] = id
        id
      }
    }
  }
  let ai = a.map(intern)
  let bi = b.map(intern)
  text_diff_edit_script(a, b, (i, j) => ai[i] == bi[j], max_edits)
}

///|
// Lines with their `\n` terminator; a final line without one is kept as is.
fn text_diff_split_lines(text : StringView) -> Array[String] {
  let out : Array[String] = []
  let sb = StringBuilder()
  for c in text {
    sb.write_char(c)
    if c == '\n' {
      out.push(sb.to_string())
      sb.reset()
    }
  }
  if !sb.is_empty() {
    out.push(sb.to_string())
  }
  out
}

///|
/// Compute a minimal edit script between two arrays using a custom
/// equivalence (Effect's `diffWith`). `Equal` runs carry the items of `before`.
///
/// `max_edits` caps the number of inserted plus deleted items searched for in
/// each changed region (common prefixes, suffixes and matching runs are free).
/// When a region needs more, the search splits it at the furthest point
/// reached and continues on the rest; a part that still cannot be matched
/// becomes a deletion followed by an insertion. The script is always valid and
/// is minimal whenever the whole diff needs at most `max_edits` edits. Without
/// it, work is quadratic for unrelated inputs.
pub fn[A] TextDiff::diff_with(
  before : ArrayView[A],
  after : ArrayView[A],
  is_equivalent : (A, A) -> Bool,
  max_edits? : Int32,
) -> TextDiff[A] {
  text_diff_edit_script(
    before,
    after,
    (i, j) => is_equivalent(before[i], after[j]),
    max_edits,
  )
}

///|
/// Compute a minimal edit script between two arrays, comparing items with
/// `Eq`. The choice is deterministic and each change lists its deletions
/// before its insertions. See `diff_with` for `max_edits`.
pub fn[A : Eq] TextDiff::diff(
  before : ArrayView[A],
  after : ArrayView[A],
  max_edits? : Int32,
) -> TextDiff[A] {
  text_diff_edit_script(
    before,
    after,
    (i, j) => before[i] == after[j],
    max_edits,
  )
}

///|
/// Compute a minimal line-level edit script between two strings. Each line
/// keeps its `\n` terminator, so `\n` versus `\r\n` endings and a missing final
/// newline are reported as changes; joining the items of a run gives the exact
/// text it covers. See `diff_with` for `max_edits`.
pub fn TextDiff::lines(
  before : StringView,
  after : StringView,
  max_edits? : Int32,
) -> TextDiff[String] {
  text_diff_strings(
    text_diff_split_lines(before),
    text_diff_split_lines(after),
    max_edits,
  )
}

///|
/// Compute a minimal code point edit script between two strings. Every item
/// is one Unicode code point (as a `String`), so a surrogate pair is never
/// split between runs. See `diff_with` for `max_edits`.
pub fn TextDiff::code_points(
  before : StringView,
  after : StringView,
  max_edits? : Int32,
) -> TextDiff[String] {
  let a : Array[String] = []
  for c in before {
    a.push(c.to_string())
  }
  let b : Array[String] = []
  for c in after {
    b.push(c.to_string())
  }
  text_diff_strings(a, b, max_edits)
}

///|
/// Build an edit script from explicit runs (copied; not normalised).
#alias(make)
pub fn[A] TextDiff::from_edits(
  edits : ArrayView[TextDiffEdit[A]],
) -> TextDiff[A] {
  { edits: edits.to_owned(), }
}

///|
/// Return a copy of the runs of this script, in order.
pub fn[A] TextDiff::edits(self : TextDiff[A]) -> Array[TextDiffEdit[A]] {
  self.edits.copy()
}

///|
/// Return `true` when the script contains at least one non-empty `Insert` or `Delete` run.
pub fn[A] TextDiff::has_changes(self : TextDiff[A]) -> Bool {
  for edit in self.edits {
    if !(edit is Equal(_)) && !edit.items().is_empty() {
      return true
    }
  }
  false
}

///|
/// Apply the script to an array. `Equal` and `Delete` runs consume items from
/// `before` by count (their contents are not compared, since under a custom
/// equivalence `Equal` items can differ from the input), `Equal` runs copy the
/// consumed items to the result, and `Insert` runs add their items. Raises when
/// the runs do not consume exactly `before.length()` items.
pub fn[A] TextDiff::apply(
  self : TextDiff[A],
  before : ArrayView[A],
) -> Array[A] raise TextDiffError {
  let out : Array[A] = []
  let mut index = 0
  for edit in self.edits {
    match edit {
      Insert(items) =>
        for item in items {
          out.push(item)
        }
      Equal(items) => {
        let end = index + items.length()
        if end > before.length() {
          raise TooManyItems
        }
        for i in index..<end {
          out.push(before[i])
        }
        index = end
      }
      Delete(items) => {
        let end = index + items.length()
        if end > before.length() {
          raise TooManyItems
        }
        index = end
      }
    }
  }
  if index != before.length() {
    raise TooFewItems
  }
  out
}

///|
fn text_diff_join(items : Array[String]) -> String {
  let sb = StringBuilder()
  for item in items {
    sb.write_string(item)
  }
  sb.to_string()
}

///|
fn text_diff_starts_with(text : String, part : String, index : Int32) -> Bool {
  if index + part.length() > text.length() {
    return false
  }
  for i in 0..<part.length() {
    if text.unsafe_get(index + i) != part.unsafe_get(i) {
      return false
    }
  }
  true
}

///|
/// Apply a text script (from `lines` or `code_points`) to a string. The joined
/// items of each `Equal` and `Delete` run must match `before` at the current
/// position, so a script made for different text is rejected (`Mismatch`)
/// rather than applied; the runs must cover all of `before` (`TooFewItems`).
pub fn TextDiff::apply_text(
  self : TextDiff[String],
  before : StringView,
) -> String raise TextDiffError {
  let before = before.to_owned()
  let out = StringBuilder()
  let mut index = 0
  for edit in self.edits {
    let text = text_diff_join(edit.items())
    if edit is Insert(_) {
      out.write_string(text)
      continue
    }
    if !text_diff_starts_with(before, text, index) {
      raise Mismatch(index)
    }
    if edit is Equal(_) {
      out.write_string(text)
    }
    index += text.length()
  }
  if index != before.length() {
    raise TooFewItems
  }
  out.to_string()
}

///|
/// Invert the script so that it turns `after` back into `before`: the items of
/// each change's `Delete` and `Insert` runs are swapped (deletions still come
/// first) and `Equal` runs are unchanged.
pub fn[A] TextDiff::invert(self : TextDiff[A]) -> TextDiff[A] {
  let out : Array[TextDiffEdit[A]] = []
  let mut deleted : Array[A] = []
  let mut inserted : Array[A] = []
  for edit in self.edits {
    match edit {
      Delete(items) => deleted = deleted + items
      Insert(items) => inserted = inserted + items
      Equal(_) => {
        if inserted.length() > 0 {
          out.push(TextDiffEdit::Delete(inserted))
        }
        if deleted.length() > 0 {
          out.push(TextDiffEdit::Insert(deleted))
        }
        deleted = []
        inserted = []
        out.push(edit)
      }
    }
  }
  if inserted.length() > 0 {
    out.push(TextDiffEdit::Delete(inserted))
  }
  if deleted.length() > 0 {
    out.push(TextDiffEdit::Insert(deleted))
  }
  { edits: out, }
}

///|
fn text_diff_without_break(line : String) -> String {
  if line.has_suffix("\n") {
    line.unsafe_substring(start=0, end=line.length() - 1)
  } else {
    line
  }
}

///|
// The UTF-16 ranges of each line that differ from the other, ignoring a final `\n`.
fn text_diff_inline_ranges(
  before : String,
  after : String,
  max_edits : Int32?,
) -> (Array[(Int32, Int32)], Array[(Int32, Int32)]) {
  let in_before : Array[(Int32, Int32)] = []
  let in_after : Array[(Int32, Int32)] = []
  let mut i = 0
  let mut j = 0
  let a : Array[String] = []
  for c in text_diff_without_break(before) {
    a.push(c.to_string())
  }
  let b : Array[String] = []
  for c in text_diff_without_break(after) {
    b.push(c.to_string())
  }
  for edit in text_diff_strings(a, b, max_edits).edits {
    let mut length = 0
    for item in edit.items() {
      length += item.length()
    }
    match edit {
      Equal(_) => {
        i += length
        j += length
      }
      Delete(_) => {
        in_before.push((i, i + length))
        i += length
      }
      Insert(_) => {
        in_after.push((j, j + length))
        j += length
      }
    }
  }
  (in_before, in_after)
}

///|
fn text_diff_line(tag : TextDiffTag, text : String) -> TextDiffHunkLine {
  { tag, text, ranges: None, }
}

///|
/// Group a line script into hunks: its changes with `context` unchanged lines
/// (default 3, negative values count as 0) around them. The script must hold
/// one line per item (as produced by `lines`). Hunks are grouped as by
/// `diff -u`: changes whose context would touch or overlap share a hunk, and a
/// script without changes has no hunks.
///
/// With `inline=true`, when a change deletes and inserts the same number of
/// lines they are paired by position and each gets the `ranges` that differ
/// from its counterpart, computed by a code point diff capped by
/// `inline_max_edits` (unbounded when omitted).
pub fn TextDiff::hunks(
  self : TextDiff[String],
  context~ : Int32 = 3,
  inline~ : Bool = false,
  inline_max_edits? : Int32,
) -> Array[TextDiffHunk] {
  let a : Array[String] = []
  let b : Array[String] = []
  // Consecutive deletions and insertions between Equal runs: [a0, a1, b0, b1].
  let changes : Array[FixedArray[Int32]] = []
  let mut open = false
  for edit in self.edits {
    match edit {
      Equal(items) => {
        open = false
        for line in items {
          a.push(line)
          b.push(line)
        }
      }
      Delete(items) | Insert(items) => {
        if items.is_empty() {
          continue
        }
        if !open {
          changes.push([a.length(), a.length(), b.length(), b.length()])
          open = true
        }
        let change = changes[changes.length() - 1]
        if edit is Delete(_) {
          for line in items {
            a.push(line)
          }
          change[1] = a.length()
        } else {
          for line in items {
            b.push(line)
          }
          change[3] = b.length()
        }
      }
    }
  }
  let context = if context < 0 { 0 } else { context }
  let out : Array[TextDiffHunk] = []
  let mut start = 0
  while start < changes.length() {
    let mut end = start + 1
    while end < changes.length() &&
          changes[end][0] - changes[end - 1][1] <= 2 * context {
      end += 1
    }
    let first = changes[start]
    let last = changes[end - 1]
    let a0 = if first[0] - context < 0 { 0 } else { first[0] - context }
    let b0 = first[2] - (first[0] - a0)
    let a1 = if last[1] + context > a.length() {
      a.length()
    } else {
      last[1] + context
    }
    let b1 = last[3] + (a1 - last[1])
    let lines : Array[TextDiffHunkLine] = []
    let mut line = a0
    for c in start..<end {
      let change = changes[c]
      while line < change[0] {
        lines.push(text_diff_line(TextDiffTag::Equal, a[line]))
        line += 1
      }
      if inline && change[1] - change[0] == change[3] - change[2] {
        let inserts : Array[TextDiffHunkLine] = []
        for n in 0..<(change[1] - change[0]) {
          let k = change[0] + n
          let l = change[2] + n
          let (deleted, inserted) = text_diff_inline_ranges(
            a[k],
            b[l],
            inline_max_edits,
          )
          lines.push({
            tag: TextDiffTag::Delete,
            text: a[k],
            ranges: Some(deleted),
          })
          inserts.push({
            tag: TextDiffTag::Insert,
            text: b[l],
            ranges: Some(inserted),
          })
        }
        for insert in inserts {
          lines.push(insert)
        }
      } else {
        for k in change[0]..<change[1] {
          lines.push(text_diff_line(TextDiffTag::Delete, a[k]))
        }
        for k in change[2]..<change[3] {
          lines.push(text_diff_line(TextDiffTag::Insert, b[k]))
        }
      }
      line = change[1]
    }
    while line < a1 {
      lines.push(text_diff_line(TextDiffTag::Equal, a[line]))
      line += 1
    }
    out.push({
      before_start: a0,
      before_lines: a1 - a0,
      after_start: b0,
      after_lines: b1 - b0,
      lines,
    })
    start = end
  }
  out
}

///|
fn text_diff_range(start : Int32, count : Int32) -> String {
  if count == 0 {
    "\{start},0"
  } else if count == 1 {
    "\{start + 1}"
  } else {
    "\{start + 1},\{count}"
  }
}

///|
/// Format a line script as a unified diff, following `diff -u`: hunks whose
/// `context` (default 3) would touch or overlap are merged, and a final line
/// without a newline is followed by `\ No newline at end of file`. When
/// `from_file` or `to_file` is given, both `---`/`+++` header lines are emitted
/// and an omitted name falls back to the other. A script without changes
/// produces the empty string.
pub fn TextDiff::unified(
  self : TextDiff[String],
  context~ : Int32 = 3,
  from_file? : String,
  to_file? : String,
) -> String {
  let found = self.hunks(context~)
  if found.is_empty() {
    return ""
  }
  let out = StringBuilder()
  match (from_file, to_file) {
    (None, None) => ()
    (from, to) => {
      let from_name = from.unwrap_or(to.unwrap_or(""))
      let to_name = to.unwrap_or(from_name)
      out.write_string("--- \{from_name}\n+++ \{to_name}\n")
    }
  }
  for hunk in found {
    let before = text_diff_range(hunk.before_start, hunk.before_lines)
    let after = text_diff_range(hunk.after_start, hunk.after_lines)
    out.write_string("@@ -\{before} +\{after} @@\n")
    for line in hunk.lines {
      out.write_char(
        match line.tag {
          Equal => ' '
          Delete => '-'
          Insert => '+'
        },
      )
      out.write_string(line.text)
      if !line.text.has_suffix("\n") {
        out.write_string("\n\\ No newline at end of file\n")
      }
    }
  }
  out.to_string()
}
