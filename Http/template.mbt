/// - **Overlay**: higher-order — Safe HTML/text template rendering and streaming (Effect Template).

///|
/// A segment of an HTTP text/HTML template (Effect Template).
pub(all) enum TemplatePart[E] {
  /// Trusted markup emitted verbatim even when `escape_html` is true.
  Raw(String)
  /// Interpolated text (HTML-escaped when `escape_html` is true).
  Text(String)
  /// Optional interpolated text (None renders as empty string).
  Opt(String?)
  /// Asynchronous interpolated text evaluated on demand.
  Async(async () -> @Concurrent.Outcome[String, E])
  /// Streaming interpolated text flattened into the rendered output.
  Stream(@Stream.Stream[String, E])
}

///|
/// Safe HTML/text template rendering namespace (Effect Template).
pub(all) struct Template {}

///|
/// Escape HTML special characters (`&`, `<`, `>`, `"`, `'`) to prevent XSS.
pub fn Template::escape_html(input : String) -> String {
  let sb = StringBuilder()
  for c in input {
    match c {
      '&' => sb.write_string("&amp;")
      '<' => sb.write_string("&lt;")
      '>' => sb.write_string("&gt;")
      '"' => sb.write_string("&quot;")
      '\'' => sb.write_string("&#39;")
      _ => sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn render_text(s : String, escape : Bool) -> String {
  if escape {
    Template::escape_html(s)
  } else {
    s
  }
}

///|
/// Render template parts into a single string (Effect Template.make).
/// When `escape_html` is true, `Text`, `Opt`, `Async`, and `Stream` outputs are
/// HTML-escaped while `Raw` chunks are emitted verbatim.
pub async fn[E] Template::make(
  parts : ArrayView[TemplatePart[E]],
  escape_html~ : Bool = false,
) -> @Concurrent.Outcome[String, E] noraise {
  let sb = StringBuilder()
  for part in parts {
    match part {
      Raw(s) => sb.write_string(s)
      Text(s) => sb.write_string(render_text(s, escape_html))
      Opt(Some(s)) => sb.write_string(render_text(s, escape_html))
      Opt(None) => ()
      Async(f) =>
        match guarded("Template::make", f) {
          Success(s) => sb.write_string(render_text(s, escape_html))
          Failure(e) => return Failure(e)
          FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
          Defect(d) => return Defect(d)
        }
      Stream(s) =>
        match s.run_collect() {
          Success(chunks) =>
            for chunk in chunks {
              sb.write_string(render_text(chunk, escape_html))
            }
          Failure(e) => return Failure(e)
          FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
          Defect(d) => return Defect(d)
        }
    }
  }
  Success(sb.to_string())
}

///|
/// Render template parts lazily as a stream of string chunks (Effect Template.stream).
/// Adjacent static segments are coalesced; async and stream parts are evaluated
/// as downstream pulls them.
pub fn[E] Template::stream(
  parts : ArrayView[TemplatePart[E]],
  escape_html~ : Bool = false,
) -> @Stream.Stream[String, E] {
  let streams : Array[@Stream.Stream[String, E]] = []
  let buf = StringBuilder()
  let mut has_buf = false
  let flush_buf = () => {
    if has_buf {
      streams.push(@Stream.Stream::succeed(buf.to_string()))
      buf.reset()
      has_buf = false
    }
  }
  for part in parts {
    match part {
      Raw(s) =>
        if s != "" {
          buf.write_string(s)
          has_buf = true
        }
      Text(s) =>
        if s != "" {
          buf.write_string(render_text(s, escape_html))
          has_buf = true
        }
      Opt(Some(s)) =>
        if s != "" {
          buf.write_string(render_text(s, escape_html))
          has_buf = true
        }
      Opt(None) => ()
      Async(f) => {
        flush_buf()
        streams.push(
          @Stream.Stream::from_async(() => {
            guarded("Template::stream", f).map(s => render_text(s, escape_html))
          }),
        )
      }
      Stream(s) => {
        flush_buf()
        let mapped = if escape_html {
          s.map(chunk => Template::escape_html(chunk))
        } else {
          s
        }
        streams.push(mapped)
      }
    }
  }
  flush_buf()
  let mut result : @Stream.Stream[String, E] = @Stream.Stream::empty()
  for st in streams {
    result = result.concat(st)
  }
  result
}
