///|
#warnings("-struct_never_constructed")
priv struct RawKv {
  _unit : Unit
}

///|
fn raw_env_get_kv(_env : RawEnv, _name : String) -> RawKv raise CfError {
  raise cf_unsupported("CfEnv::kv")
}

///|
#warnings("-unused_async")
async fn raw_kv_get_text(
  _kv : RawKv,
  _key : String,
) -> @Concurrent.Outcome[String?, CfError] noraise {
  Failure(cf_unsupported("KvNamespace::get_text"))
}

///|
#warnings("-unused_async")
async fn raw_kv_get_bytes(
  _kv : RawKv,
  _key : String,
) -> @Concurrent.Outcome[Bytes?, CfError] noraise {
  Failure(cf_unsupported("KvNamespace::get_bytes"))
}

///|
#warnings("-unused_async")
async fn raw_kv_get_with_metadata(
  _kv : RawKv,
  _key : String,
) -> @Concurrent.Outcome[KvValueWithMetadata[String], CfError] noraise {
  Failure(cf_unsupported("KvNamespace::get_with_metadata"))
}

///|
#warnings("-unused_async")
async fn raw_kv_put_text(
  _kv : RawKv,
  _key : String,
  _value : String,
  _options : KvPutOptions,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  Failure(cf_unsupported("KvNamespace::put_text"))
}

///|
#warnings("-unused_async")
async fn raw_kv_put_bytes(
  _kv : RawKv,
  _key : String,
  _value : Bytes,
  _options : KvPutOptions,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  Failure(cf_unsupported("KvNamespace::put_bytes"))
}

///|
#warnings("-unused_async")
async fn raw_kv_delete(
  _kv : RawKv,
  _key : String,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  Failure(cf_unsupported("KvNamespace::delete"))
}

///|
#warnings("-unused_async")
async fn raw_kv_list(
  _kv : RawKv,
  _options : KvListOptions,
) -> @Concurrent.Outcome[KvListResult, CfError] noraise {
  Failure(cf_unsupported("KvNamespace::list"))
}
