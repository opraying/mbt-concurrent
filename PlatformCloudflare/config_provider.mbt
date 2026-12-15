///|
/// Builds an `@Config.ConfigProvider` backed by the plaintext variables in `CfEnv`.
pub fn CfEnv::config_provider(self : CfEnv) -> @Config.ConfigProvider {
  @Config.ConfigProvider::from_env_record(self.vars())
}

///|
/// Provides `@Layer.config_provider_tag` backed by `self.config_provider()`.
pub fn[E] CfEnv::config_layer(self : CfEnv) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(@Layer.config_provider_tag, self.config_provider())
}
