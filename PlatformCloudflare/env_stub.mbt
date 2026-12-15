///|
#warnings("-struct_never_constructed")
priv struct RawEnv {
  _unit : Unit
}

///|
#warnings("-struct_never_constructed")
priv struct RawCtx {
  _unit : Unit
}

///|
fn cf_unsupported(op : String) -> CfError {
  Unsupported(
    op~,
    message="Cloudflare Workers runtime is only available on target=js",
  )
}

///|
fn raw_env_get_var(_env : RawEnv, _name : String) -> String? {
  None
}

///|
fn raw_env_vars(_env : RawEnv) -> Map[String, String] {
  Map([])
}

///|
fn raw_env_take_d1(
  _env : RawEnv,
  name : String,
) -> @SqlD1.D1Handle raise CfError {
  let _ = name
  raise cf_unsupported("CfEnv::d1")
}

///|
fn raw_ctx_wait_until(_ctx : RawCtx, _task : async () -> Unit noraise) -> Unit {
  ()
}

///|
fn raw_ctx_pass_through(_ctx : RawCtx) -> Unit {
  ()
}
