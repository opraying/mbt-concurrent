/// - **Overlay**: raii-async — Effect-v4-aligned `Layer[E]` constructors, combinators, error recovery, and build helpers.

///|
/// Construct an unmemoized `Layer[E]` directly from a low-level build function
/// receiving `(input_context, scope, memo)`.
pub fn[E] Layer::from_build(
  build : async (Context, @Async.AsyncScope, MemoMap) -> @Concurrent.Exit[
    Context,
    E,
  ],
) -> Layer[E] {
  make_layer(memoize=false, build)
}

///|
/// Construct a memoized `Layer[E]` directly from a low-level build function
/// receiving `(input_context, scope, memo)`.
pub fn[E] Layer::from_build_memo(
  build : async (Context, @Async.AsyncScope, MemoMap) -> @Concurrent.Exit[
    Context,
    E,
  ],
) -> Layer[E] {
  make_layer(memoize=true, build)
}

///|
/// Construct a `Layer[E]` succeeding immediately with all services in `ctx`.
pub fn[E] Layer::succeed_context(ctx : Context) -> Layer[E] {
  make_layer((_input, _scope, _memo) => @Concurrent.Exit::ExitSuccess(ctx))
}

///|
/// Construct a `Layer[E]` lazily evaluating `make()` synchronously to produce a `Context`.
pub fn[E] Layer::sync_context(make : () -> Context) -> Layer[E] {
  make_layer((_input, _scope, _memo) => @Concurrent.Exit::ExitSuccess(make()))
}

///|
/// Construct a `Layer[E]` that runs an async effect for its side effects (with access to
/// `(input_context, scope)`), discards its value, and provides an empty `Context`.
pub fn[A, E] Layer::effect_discard(
  build : async (Context, @Async.AsyncScope) -> @Concurrent.Outcome[A, E],
) -> Layer[E] {
  make_layer((input, scope, _memo) => {
    let out = match
      (@async.handle_cancellation(() => build(input, scope)) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "Layer::effect_discard raised: \{@debug.to_string(err)}",
              location: "Layer::effect_discard",
            }),
          )
      }) {
      Some(o) => o
      None =>
        @Concurrent.Outcome::Interrupted(
          UserRequested("Layer::effect_discard cancelled"),
        )
    }
    @Concurrent.Exit::from_outcome(out).map(_ => Context::empty())
  })
}

///|
/// Lazily construct a `Layer[E]` via `make()` when first built, preserving memoization semantics.
pub fn[E] Layer::suspend(make : () -> Layer[E]) -> Layer[E] {
  make_layer((input, scope, memo) => memo.get_or_build(make(), input, scope))
}

///|
/// Dynamically construct a follow-up `Layer[E]` from the output `Context` of `self`,
/// building both inside the same `@Async.AsyncScope` and `MemoMap`.
pub fn[E] Layer::flat_map(
  self : Layer[E],
  f : (Context) -> Layer[E],
) -> Layer[E] {
  make_layer((input, scope, memo) => {
    match memo.get_or_build(self, input, scope) {
      ExitFailure(cause) => @Concurrent.Exit::ExitFailure(cause)
      ExitSuccess(ctx) => memo.get_or_build(f(ctx), input, scope)
    }
  })
}

///|
/// Recover from a typed domain error `E` in `self` by closing any partially acquired
/// resources in `self`'s child scope via protected LIFO teardown and building `on_error(err)`.
/// Defects and interruptions are never caught and propagate unchanged.
pub fn[E, E2] Layer::catch_all(
  self : Layer[E],
  on_error : (E) -> Layer[E2],
) -> Layer[E2] {
  make_layer((input, scope, memo) => {
    let child_scope = match scope.fork() {
      Ok(c) => c
      Err(msg) =>
        return @Concurrent.Exit::ExitFailure(
          @Concurrent.Cause::die({
            message: "Layer::catch_all failed to fork child scope: \{msg}",
            location: "Layer::catch_all",
          }),
        )
    }
    let attempt_memo = memo.fork()
    match attempt_memo.get_or_build(self, input, child_scope) {
      ExitSuccess(ctx) => @Concurrent.Exit::ExitSuccess(ctx)
      ExitFailure(cause) => {
        let cfs = close_scope_protected(
          child_scope,
          cause_exit_status(cause),
          5000,
        )
        let mut full = cause
        for cf in cfs {
          full = full.append_reason(Cleanup(cf))
        }
        if !full.has_interrupt() && !full.has_dies() {
          match full.first_failure() {
            Some(err) => return memo.get_or_build(on_error(err), input, scope)
            None => ()
          }
        }
        let mut unrecovered : @Concurrent.Cause[E2] = @Concurrent.Cause::empty()
        for reason in full.reasons {
          match reason {
            Fail(_) => ()
            Die(d) => unrecovered = unrecovered.append_reason(Die(d))
            Interrupt(r) =>
              unrecovered = unrecovered.append_reason(Interrupt(r))
            Cleanup(cf) => unrecovered = unrecovered.append_reason(Cleanup(cf))
          }
        }
        @Concurrent.Exit::ExitFailure(unrecovered)
      }
    }
  })
}

///|
/// Recover from any failure `@Concurrent.Cause[E]` in `self` (typed errors, defects, or
/// layer-level interrupts) by closing any partially acquired resources in `self`'s child scope
/// via protected LIFO teardown and building `on_cause(cause)`.
/// External coroutine cancellation is respected and never swallowed.
pub fn[E, E2] Layer::catch_cause(
  self : Layer[E],
  on_cause : (@Concurrent.Cause[E]) -> Layer[E2],
) -> Layer[E2] {
  make_layer((input, scope, memo) => {
    let child_scope = match scope.fork() {
      Ok(c) => c
      Err(msg) =>
        return @Concurrent.Exit::ExitFailure(
          @Concurrent.Cause::die({
            message: "Layer::catch_cause failed to fork child scope: \{msg}",
            location: "Layer::catch_cause",
          }),
        )
    }
    let attempt_memo = memo.fork()
    match attempt_memo.get_or_build(self, input, child_scope) {
      ExitSuccess(ctx) => @Concurrent.Exit::ExitSuccess(ctx)
      ExitFailure(cause) => {
        let cfs = close_scope_protected(
          child_scope,
          cause_exit_status(cause),
          5000,
        )
        let mut full = cause
        for cf in cfs {
          full = full.append_reason(Cleanup(cf))
        }
        if @async.is_being_cancelled() {
          let mut int_cause : @Concurrent.Cause[E2] = @Concurrent.Cause::empty()
          for r in full.all_interrupts() {
            int_cause = int_cause.append_reason(Interrupt(r))
          }
          if int_cause.is_empty() {
            int_cause = @Concurrent.Cause::interrupt(
              UserRequested("Layer::catch_cause cancelled"),
            )
          }
          for cf in cfs {
            int_cause = int_cause.append_reason(Cleanup(cf))
          }
          @Concurrent.Exit::ExitFailure(int_cause)
        } else {
          memo.get_or_build(on_cause(full), input, scope)
        }
      }
    }
  })
}

///|
/// Convert every typed failure `Fail(e)` in this layer's `Cause` into a `Die` defect
/// formatted via `format(e)`, leaving defects, interruptions, and cleanup failures intact.
pub fn[E, E2] Layer::or_die_with(
  self : Layer[E],
  format : (E) -> String,
) -> Layer[E2] {
  make_layer((input, scope, memo) => {
    match memo.get_or_build(self, input, scope) {
      ExitSuccess(ctx) => @Concurrent.Exit::ExitSuccess(ctx)
      ExitFailure(cause) => {
        let mut next : @Concurrent.Cause[E2] = @Concurrent.Cause::empty()
        for reason in cause.reasons {
          match reason {
            Fail(e) =>
              next = next.append_reason(
                Die({ message: format(e), location: "Layer::or_die", }),
              )
            Die(d) => next = next.append_reason(Die(d))
            Interrupt(r) => next = next.append_reason(Interrupt(r))
            Cleanup(cf) => next = next.append_reason(Cleanup(cf))
          }
        }
        @Concurrent.Exit::ExitFailure(next)
      }
    }
  })
}

///|
/// Convert every typed failure `Fail(e)` in this layer's `Cause` into a `Die` defect
/// formatted via `Show`, leaving defects, interruptions, and cleanup failures intact.
pub fn[E : Show, E2] Layer::or_die(self : Layer[E]) -> Layer[E2] {
  self.or_die_with(e => e.to_string())
}

///|
/// Transform the incoming service bound to `tag` in the input `Context` via `f` before
/// building `self` (leaves the input unchanged if `tag` is absent).
pub fn[S, E] Layer::update_service(
  self : Layer[E],
  tag : ServiceTag[S],
  f : (S) -> S,
) -> Layer[E] {
  make_layer((input, scope, memo) => {
    memo.get_or_build(self, input.update(tag, f), scope)
  })
}

///|
/// Construct a test mock `Layer[E]` supplying `(tag, value)`.
pub fn[S, E] Layer::mock(tag : ServiceTag[S], value : S) -> Layer[E] {
  Layer::succeed(tag, value)
}

///|
/// Build this `Layer[E]` using an explicit `MemoMap` and `@Async.AsyncScope`
/// (Effect-v4 parameter order: `(memo, scope)`).
pub async fn[E] Layer::build_with_memo_map(
  self : Layer[E],
  memo : MemoMap,
  scope : @Async.AsyncScope,
  input? : Context,
) -> @Concurrent.Exit[Context, E] noraise {
  self.build_scoped(scope, memo~, input?)
}

///|
/// Built-in `ServiceTag[@Observe.Span]` identifying the active parent span in a `Context`
/// (Effect `Tracer.ParentSpan` counterpart).
pub let parent_span_tag : ServiceTag[@Observe.Span] = ServiceTag::new(
  "Tracer.ParentSpan",
)

///|
/// Built-in `ServiceTag[@Observe.Tracer]` consulted by `Layer::span` / `Layer::with_span`
/// when no explicit `tracer` argument is supplied.
pub let tracer_tag : ServiceTag[@Observe.Tracer] = ServiceTag::new("Tracer")

///|
/// Construct a `Layer[E]` that provides an existing `@Observe.Span` under `parent_span_tag`
/// without managing its lifetime (Effect `Layer.parentSpan` parity).
pub fn[E] Layer::parent_span(span : @Observe.Span) -> Layer[E] {
  Layer::succeed(parent_span_tag, span)
}

///|
/// Construct a scoped `Layer[E]` that starts a new `@Observe.Span` named `name` (inheriting
/// any `parent_span_tag` from the input `Context` as parent), registers a scope finalizer
/// that ends the span with the scope's `ExitStatus` (and invokes optional `on_end`), and
/// provides the span under `parent_span_tag` (Effect `Layer.span` parity).
pub fn[E] Layer::span(
  name : String,
  tracer? : @Observe.Tracer,
  kind~ : @Observe.SpanKind = Internal,
  attributes~ : ArrayView[(String, String)] = [][:],
  on_end? : (@Observe.Span, @Concurrent.ExitStatus) -> Unit,
) -> Layer[E] {
  let copied_attrs : Array[(String, String)] = []
  for pair in attributes {
    copied_attrs.push(pair)
  }
  make_layer((input, scope, _memo) => {
    if scope.is_closed() {
      return @Concurrent.Exit::ExitFailure(
        @Concurrent.Cause::die({
          message: "Layer::span '\{name}' cannot start on closed scope",
          location: "Layer::span",
        }),
      )
    }
    let active_tracer = match tracer {
      Some(t) => t
      None =>
        match input.get(tracer_tag) {
          Some(t) => t
          None => @Observe.Tracer::new()
        }
    }
    let parent = input.get(parent_span_tag)
    let sp = active_tracer.start_span(
      name,
      parent?,
      attributes=copied_attrs[:],
      kind~,
    )
    match
      scope.add_finalizer("Layer::span:\{name}", status => {
        sp.end(status~)
        if on_end is Some(cb) {
          cb(sp, status)
        }
        Ok(())
      }) {
      Ok(_) => @Concurrent.Exit::ExitSuccess(Context::make(parent_span_tag, sp))
      Err(msg) => {
        let st = @Concurrent.ExitStatus::Failed(msg)
        sp.end(status=st)
        if on_end is Some(cb) {
          cb(sp, st)
        }
        @Concurrent.Exit::ExitFailure(
          @Concurrent.Cause::die({
            message: "Layer::span failed to register finalizer: \{msg}",
            location: "Layer::span",
          }),
        )
      }
    }
  })
}

///|
/// Wrap `self` so that its build receives `span` bound to `parent_span_tag` in its input
/// `Context`, without creating or ending `span` (Effect `Layer.withParentSpan` parity).
pub fn[E] Layer::with_parent_span(
  self : Layer[E],
  span : @Observe.Span,
) -> Layer[E] {
  make_layer((input, scope, memo) => {
    memo.get_or_build(self, input.add(parent_span_tag, span), scope)
  })
}

///|
/// Wrap `self` in a new scoped tracing span named `name` (inheriting any `parent_span_tag`
/// from the input `Context`), passing the span under `parent_span_tag` during construction
/// of `self` and ending the span when the layer's scope closes or immediately with the
/// failure status if building `self` fails (Effect `Layer.withSpan` parity).
pub fn[E] Layer::with_span(
  self : Layer[E],
  name : String,
  tracer? : @Observe.Tracer,
  kind~ : @Observe.SpanKind = Internal,
  attributes~ : ArrayView[(String, String)] = [][:],
  on_end? : (@Observe.Span, @Concurrent.ExitStatus) -> Unit,
) -> Layer[E] {
  let copied_attrs : Array[(String, String)] = []
  for pair in attributes {
    copied_attrs.push(pair)
  }
  make_layer((input, scope, memo) => {
    if scope.is_closed() {
      return @Concurrent.Exit::ExitFailure(
        @Concurrent.Cause::die({
          message: "Layer::with_span '\{name}' cannot start on closed scope",
          location: "Layer::with_span",
        }),
      )
    }
    let active_tracer = match tracer {
      Some(t) => t
      None =>
        match input.get(tracer_tag) {
          Some(t) => t
          None => @Observe.Tracer::new()
        }
    }
    let parent = input.get(parent_span_tag)
    let sp = active_tracer.start_span(
      name,
      parent?,
      attributes=copied_attrs[:],
      kind~,
    )
    let notified : Ref[Bool] = { val: false, }
    let finish = (status : @Concurrent.ExitStatus) => {
      if !notified.val {
        notified.val = true
        sp.end(status~)
        if on_end is Some(cb) {
          cb(sp, status)
        }
      }
    }
    match
      scope.add_finalizer("Layer::with_span:\{name}", status => {
        finish(status)
        Ok(())
      }) {
      Ok(_) => {
        let exit = memo.get_or_build(
          self,
          input.add(parent_span_tag, sp),
          scope,
        )
        if exit is ExitFailure(cause) {
          finish(cause_exit_status(cause))
        }
        exit
      }
      Err(msg) => {
        finish(@Concurrent.ExitStatus::Failed(msg))
        @Concurrent.Exit::ExitFailure(
          @Concurrent.Cause::die({
            message: "Layer::with_span failed to register finalizer: \{msg}",
            location: "Layer::with_span",
          }),
        )
      }
    }
  })
}
