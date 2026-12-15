///|
#warnings("-struct_never_constructed")
priv struct RawCache {
  _unit : Unit
}

///|
fn raw_cache_default() -> RawCache raise CfError {
  raise cf_unsupported("CfCache::default")
}

///|
#warnings("-unused_async")
async fn raw_cache_open(
  _name : String,
) -> @Concurrent.Outcome[RawCache, CfError] noraise {
  Failure(cf_unsupported("CfCache::open"))
}

///|
#warnings("-unused_async")
async fn raw_cache_match(
  _cache : RawCache,
  _url : String,
  _ignore_method : Bool,
) -> @Concurrent.Outcome[@Http.HttpServerResponse?, CfError] noraise {
  Failure(cf_unsupported("CfCache::match_url"))
}

///|
#warnings("-unused_async")
async fn raw_cache_put(
  _cache : RawCache,
  _url : String,
  _response : @Http.HttpServerResponse,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  Failure(cf_unsupported("CfCache::put"))
}

///|
#warnings("-unused_async")
async fn raw_cache_delete(
  _cache : RawCache,
  _url : String,
) -> @Concurrent.Outcome[Bool, CfError] noraise {
  Failure(cf_unsupported("CfCache::delete"))
}
