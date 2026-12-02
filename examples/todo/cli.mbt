/// - **Overlay**: cli — `todo` command line: `serve`, `migrate` and `seed` subcommands over the same layers.

///|
/// Overrides shared by every subcommand (they win over the environment).
#derive(Debug)
pub(all) struct CommonFlags {
  data_dir : String?
}

///|
/// Options of `todo serve`.
#derive(Debug)
pub(all) struct ServeFlags {
  host : String?
  port : Int32?
  data_dir : String?
}

///|
fn data_dir_flag() -> @Cli.Param[String?] {
  @Cli.Flag::string("data-dir")
  .with_description("KeyValueStore directory (overrides TODO_DATA_DIR)")
  .optional()
  .as_param()
}

///|
fn apply_overrides(
  config : AppConfig,
  host? : String,
  port? : Int32,
  data_dir? : String,
) -> AppConfig {
  {
    ..config,
    host: host.unwrap_or(config.host),
    port: port.unwrap_or(config.port),
    data_dir: data_dir.unwrap_or(config.data_dir),
  }
}

///|
fn to_cli_error(e : AppError) -> @Cli.CliError {
  @Cli.CliError::user_error(e.message(), user_message=e.message())
}

///|
fn load_config(
  provider : @Config.ConfigProvider,
) -> AppConfig raise @Cli.CliError {
  match AppConfig::load(provider) {
    Ok(c) => c
    Err(e) => raise to_cli_error(ConfigFailed(e))
  }
}

///|
/// Build the `todo` command tree. `provider` supplies the environment
/// (`ConfigProvider::from_env()` in production); `out` receives the
/// human-readable output of `migrate` and `seed` (stdout by default).
pub fn cli(
  provider? : @Config.ConfigProvider,
  out? : (String) -> Unit,
  kv? : @Persistence.KeyValueStore,
  log_sink? : (String) -> Unit,
) -> @Cli.Command[Unit] {
  let provider = provider.unwrap_or(@Config.ConfigProvider::from_env())
  let print = out.unwrap_or(line => println(line))
  let serve_cmd = @Cli.Command::make(
    "serve",
    @Cli.Param::zip3(
      @Cli.Flag::string("host")
      .with_description("Interface to bind (overrides TODO_HOST)")
      .optional()
      .as_param(),
      @Cli.Flag::integer("port")
      .with_description("TCP port, 0 for any free port (overrides TODO_PORT)")
      .optional()
      .as_param(),
      data_dir_flag(),
    ).map(t => ({ host: t.0, port: t.1, data_dir: t.2, } : ServeFlags)),
    handler=(flags, _ctx) => {
      let config = apply_overrides(
        load_config(provider) catch {
          e => return Failure(e)
        },
        host?=flags.host,
        port?=flags.port,
        data_dir?=flags.data_dir,
      )
      run_server(config, kv?, log_sink?).map_error(to_cli_error)
    },
  ).with_description(
    "Serve the HTTP API until SIGTERM/SIGINT, then drain in-flight requests",
  )
  let migrate_cmd = @Cli.Command::make(
    "migrate",
    data_dir_flag().map(d => ({ data_dir: d, } : CommonFlags)),
    handler=(flags, _ctx) => {
      let config = apply_overrides(
        load_config(provider) catch {
          e => return Failure(e)
        },
        data_dir?=flags.data_dir,
      )
      with_store(config, kv?, log_sink?, (store, _t) => {
        match store.migrate() {
          Success(applied) => {
            if applied.is_empty() {
              print("store already at schema v\{current_schema_version}")
            } else {
              let vs = applied.map(v => "v\{v}").join(", ")
              print("applied migrations: \{vs}")
            }
            Success(())
          }
          other => forward(other.map_error(e => StoreFailed(e)))
        }
      }).map_error(to_cli_error)
    },
  ).with_description("Bring the store to the current schema version")
  let seed_cmd = @Cli.Command::make(
    "seed",
    @Cli.Param::zip(
      @Cli.Flag::integer("count")
      .with_description("Number of sample todos to insert")
      .with_default(3)
      .as_param()
      .filter(n => n > 0 && n <= 10000, n => {
        "count must be in 1..10000, got \{n}"
      }),
      data_dir_flag(),
    ),
    handler=(flags, _ctx) => {
      let (count, data_dir) = flags
      let config = apply_overrides(
        load_config(provider) catch {
          e => return Failure(e)
        },
        data_dir?,
      )
      with_store(config, kv?, log_sink?, (store, _t) => {
        match store.migrate().map_error(e => StoreFailed(e)) {
          Success(_) => ()
          other => return forward(other)
        }
        match store.seed(count) {
          Success(todos) => {
            let ids = todos.map(t => t.id.to_string()).join(",")
            print("seeded \{todos.length()} todos (ids \{ids})")
            Success(())
          }
          other => forward(other.map_error(e => StoreFailed(e)))
        }
      }).map_error(to_cli_error)
    },
  ).with_description("Insert sample todos (migrating first)")
  @Cli.Command::empty("todo")
  .with_description("Reference todo service built on opraying/concurrent")
  .with_subcommands([serve_cmd.erase(), migrate_cmd.erase(), seed_cmd.erase()])
}
