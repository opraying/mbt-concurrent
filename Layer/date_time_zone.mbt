/// - **Overlay**: higher-order — Effect-v4 `CurrentTimeZone` service tag, `EnvRef`, `Env` modifiers, and `Layer` builders.

///|
/// Built-in `@Async.EnvRef[@Data.TimeZone]` holding the active time zone on an `@Async.Env`
/// (defaults to `@Data.TimeZone::utc()`, Effect `DateTime.CurrentTimeZone` parity).
pub let current_time_zone_ref : @Async.EnvRef[@Data.TimeZone] = @Async.EnvRef::make(
  "effect/DateTime/CurrentTimeZone",
  @Data.TimeZone::utc(),
)

///|
/// Built-in `ServiceTag[@Data.TimeZone]` for providing `CurrentTimeZone` through a `Layer` / `Context`.
pub let current_time_zone_tag : ServiceTag[@Data.TimeZone] = ServiceTag::new(
  "effect/DateTime/CurrentTimeZone",
)

///|
/// Namespace for Effect-v4 `DateTime.CurrentTimeZone` runtime helpers and `Layer` constructors.
pub(all) struct CurrentTimeZone {}

///|
/// Resolve a named time zone by `zone_id` (consulting optional `database`), returning an
/// `@Async.Task` that fails with `@Concurrent.IllegalArgumentError` when the zone is unknown
/// (Effect `DateTime.zoneMakeNamedEffect` parity).
pub fn CurrentTimeZone::zone_make_named_effect(
  zone_id : StringView,
  database? : @Data.TimeZoneDatabase,
) -> @Async.Task[@Data.TimeZone, @Concurrent.IllegalArgumentError] {
  let id = zone_id.to_owned()
  @Async.Task::make(() => {
    match @Data.TimeZone::make_named(id, database?) {
      Some(tz) => @Concurrent.Exit::succeed(tz)
      None =>
        @Concurrent.Exit::fail(
          @Concurrent.IllegalArgumentError::make("Unknown time zone: \{id}"),
        )
    }
  })
}

///|
/// Return `dt` converted into the `CurrentTimeZone` active in `env`
/// (Effect `DateTime.setZoneCurrent` parity).
pub fn CurrentTimeZone::set_zone_current(
  dt : @Data.DateTime,
  env : @Async.Env,
) -> @Data.DateTime {
  dt.set_zone(env.get(current_time_zone_ref))
}

///|
/// Return a new `@Async.Env` with `current_time_zone_ref` set to `zone`
/// (Effect `DateTime.withCurrentZone` parity).
pub fn CurrentTimeZone::with_current_zone(
  env : @Async.Env,
  zone : @Data.TimeZone,
) -> @Async.Env {
  env.with_ref(current_time_zone_ref, zone)
}

///|
/// Return a new `@Async.Env` with `current_time_zone_ref` set to the portable local time zone
/// (`@Data.TimeZone::utc()` in zero-FFI mode; Effect `DateTime.withCurrentZoneLocal` parity).
pub fn CurrentTimeZone::with_current_zone_local(env : @Async.Env) -> @Async.Env {
  env.with_ref(current_time_zone_ref, @Data.TimeZone::utc())
}

///|
/// Return a new `@Async.Env` with `current_time_zone_ref` set to a fixed offset in milliseconds
/// (Effect `DateTime.withCurrentZoneOffset` parity).
pub fn CurrentTimeZone::with_current_zone_offset(
  env : @Async.Env,
  offset_ms : Int64,
) -> @Async.Env {
  env.with_ref(current_time_zone_ref, @Data.TimeZone::make_offset(offset_ms))
}

///|
/// Return a new `@Async.Env` with `current_time_zone_ref` set to the named time zone `zone_id`
/// (consulting optional `database`), or `Err(@Concurrent.IllegalArgumentError)` if unknown
/// (Effect `DateTime.withCurrentZoneNamed` parity).
pub fn CurrentTimeZone::with_current_zone_named(
  env : @Async.Env,
  zone_id : StringView,
  database? : @Data.TimeZoneDatabase,
) -> Result[@Async.Env, @Concurrent.IllegalArgumentError] {
  match @Data.TimeZone::make_named(zone_id, database?) {
    Some(tz) => Ok(env.with_ref(current_time_zone_ref, tz))
    None =>
      Err(
        @Concurrent.IllegalArgumentError::make("Unknown time zone: \{zone_id}"),
      )
  }
}

///|
/// Return a lazy `@Async.Task` yielding the current timestamp from `env.clock()` zoned with
/// `env.get(current_time_zone_ref)` (Effect `DateTime.nowInCurrentZone` parity).
pub fn[E] CurrentTimeZone::now_in_current_zone(
  env : @Async.Env,
) -> @Async.Task[@Data.DateTime, E] {
  @Async.Task::sync(() => {
    let now_ms = env.clock().now_ms()
    let zone = env.get(current_time_zone_ref)
    @Data.DateTime::from_epoch_millis(now_ms).set_zone(zone)
  })
}

///|
/// Construct a `Layer[E]` providing `zone` under `current_time_zone_tag`
/// (Effect `DateTime.layerCurrentZone` parity).
pub fn[E] CurrentTimeZone::layer_current_zone(
  zone : @Data.TimeZone,
) -> Layer[E] {
  Layer::succeed(current_time_zone_tag, zone)
}

///|
/// Construct a `Layer[E]` providing a fixed-offset time zone (`offset_ms`) under
/// `current_time_zone_tag` (Effect `DateTime.layerCurrentZoneOffset` parity).
pub fn[E] CurrentTimeZone::layer_current_zone_offset(
  offset_ms : Int64,
) -> Layer[E] {
  Layer::succeed(current_time_zone_tag, @Data.TimeZone::make_offset(offset_ms))
}

///|
/// Construct a `Layer[@Concurrent.IllegalArgumentError]` resolving the named zone `zone_id`
/// (consulting optional `database`) and providing it under `current_time_zone_tag`
/// (Effect `DateTime.layerCurrentZoneNamed` parity).
pub fn CurrentTimeZone::layer_current_zone_named(
  zone_id : StringView,
  database? : @Data.TimeZoneDatabase,
) -> Layer[@Concurrent.IllegalArgumentError] {
  let id = zone_id.to_owned()
  Layer::sync_outcome(current_time_zone_tag, _input => {
    match @Data.TimeZone::make_named(id, database?) {
      Some(tz) => @Concurrent.Outcome::Success(tz)
      None =>
        @Concurrent.Outcome::Failure(
          @Concurrent.IllegalArgumentError::make("Unknown time zone: \{id}"),
        )
    }
  })
}

///|
/// Construct a `Layer[E]` providing the portable local time zone under `current_time_zone_tag`
/// (Effect `DateTime.layerCurrentZoneLocal` parity).
pub fn[E] CurrentTimeZone::layer_current_zone_local() -> Layer[E] {
  Layer::sync(current_time_zone_tag, () => @Data.TimeZone::utc())
}
