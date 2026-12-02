/// - **Overlay**: builder-values — Runner-wide `CliConfig` service controlling built-in global flags (Effect `CliConfig`).

///|
/// Configuration shared by CLI parsing, help generation, and command execution (Effect `CliConfig`).
pub(all) struct CliConfig {
  built_ins : Array[GlobalFlag]
}

///|
let cli_config_tag : @Layer.ServiceTag[CliConfig] = @Layer.ServiceTag::new(
  "Cli.CliConfig",
)

///|
/// The `@Layer.ServiceTag` under which `CliConfig` is stored in a `@Layer.Context`.
pub fn CliConfig::tag() -> @Layer.ServiceTag[CliConfig] {
  cli_config_tag
}

///|
/// Default `CliConfig` containing all built-in global flags (Effect `CliConfig.defaults`).
pub fn CliConfig::defaults() -> CliConfig {
  { built_ins: GlobalFlag::built_ins(), }
}

///|
/// Construct a `CliConfig` overriding `built_ins` when provided (Effect `CliConfig.make`).
pub fn CliConfig::make(built_ins? : ArrayView[GlobalFlag]) -> CliConfig {
  match built_ins {
    Some(xs) => { built_ins: xs.to_owned(), }
    None => CliConfig::defaults()
  }
}

///|
/// Create a `@Layer.Layer` providing a customized `CliConfig` (Effect `CliConfig.layer`).
pub fn[E] CliConfig::layer(
  built_ins? : ArrayView[GlobalFlag],
) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(cli_config_tag, CliConfig::make(built_ins?))
}
