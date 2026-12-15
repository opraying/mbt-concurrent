///|
/// Cloudflare Cache API handle (`caches.default` or named `caches.open(name)`).
#warnings("-struct_never_constructed")
pub struct CfCache {
  priv raw : RawCache
  name : String
}

///|
/// Returns the default Cloudflare edge cache (`caches.default`).
pub fn CfCache::default() -> CfCache raise CfError {
  { raw: raw_cache_default(), name: "default", }
}

///|
/// Opens a named Cloudflare Cache API namespace (`await caches.open(name)`).
pub async fn CfCache::open(
  name : String,
) -> @Concurrent.Outcome[CfCache, CfError] noraise {
  raw_cache_open(name).map(raw => { raw, name, })
}

///|
/// Looks up a cached HTTP response by absolute URL (`cache.match(url)`), optionally ignoring HTTP method.
pub async fn CfCache::match_url(
  self : CfCache,
  url : String,
  ignore_method~ : Bool = false,
) -> @Concurrent.Outcome[@Http.HttpServerResponse?, CfError] noraise {
  raw_cache_match(self.raw, url, ignore_method)
}

///|
/// Stores `response` in edge cache keyed by `url` (`cache.put(url, resp)`).
pub async fn CfCache::put(
  self : CfCache,
  url : String,
  response : @Http.HttpServerResponse,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  raw_cache_put(self.raw, url, response)
}

///|
/// Removes a cached entry by `url`, returning whether an entry existed.
pub async fn CfCache::delete(
  self : CfCache,
  url : String,
) -> @Concurrent.Outcome[Bool, CfError] noraise {
  raw_cache_delete(self.raw, url)
}
