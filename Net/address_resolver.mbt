/// - **Overlay**: raii-async — Tri-target AddressResolver service turning HostPort/host:port strings into resolved InetAddress values, backed by DnsResolver or OS resolution.

///|
/// Error produced while resolving an endpoint to one or more InetAddresses.
#derive(Eq, @debug.Debug)
pub(all) suberror AddressResolverError {
  /// Domain lookup failed in the underlying DnsResolver.
  DnsFailure(DnsError)
  /// Input address, port, zone, or family filter was invalid.
  InvalidAddress(NetAddressError)
  /// OS address resolution is unsupported on the current target.
  Unsupported(String)
}

///|
/// Human-readable error message for an AddressResolverError.
pub fn AddressResolverError::message(self : AddressResolverError) -> String {
  match self {
    DnsFailure(e) => e.message()
    InvalidAddress(e) => e.message()
    Unsupported(msg) => "AddressResolverUnsupported: \{msg}"
  }
}

///|
pub impl Show for AddressResolverError with fn output(self, logger) {
  logger.write_string(self.message())
}

///|
/// Service that resolves `HostPort` and `host:port` endpoints to `InetAddress` values.
/// Numeric IP literals convert directly without DNS lookups; domain names delegate to
/// the backing `DnsResolver` (or live OS resolver on native/wasm).
pub struct AddressResolver {
  priv resolve_host_port_fn : async (HostPort, IpFamily?) -> @Concurrent.Outcome[
    Array[InetAddress],
    AddressResolverError,
  ] noraise
}

///|
fn check_inet_family(
  inet : InetAddress,
  family : IpFamily?,
) -> @Concurrent.Outcome[Array[InetAddress], AddressResolverError] {
  match family {
    Some(f) if inet.family() != f =>
      Failure(
        InvalidAddress(
          net_err(inet.to_string(), "expected an \{f.to_string()} address"),
        ),
      )
    _ => Success([inet])
  }
}

///|
priv struct AddressCacheEntry {
  addrs : Array[InetAddress]
  expires_at_ms : Int64
}

///|
/// Construct an AddressResolver backed by a DnsResolver, optional IPv6 scope ID
/// lookup callback, and optional TTL caching (`cache_ttl` + optional `clock`).
pub fn AddressResolver::make(
  dns : DnsResolver,
  scope_id? : async (String) -> @Concurrent.Outcome[UInt32?, NetAddressError] noraise,
  cache_ttl? : @Concurrent.Duration,
  clock? : @Concurrent.Clock,
) -> AddressResolver {
  let resolve_hp : async (HostPort, IpFamily?) -> @Concurrent.Outcome[
    Array[InetAddress],
    AddressResolverError,
  ] noraise = (endpoint, family) => {
    match endpoint.host {
      Ip(V4(v4)) =>
        try InetAddressV4::make(v4, endpoint.port) catch {
          e => Failure(InvalidAddress(e))
        } noraise {
          i4 => check_inet_family(V4(i4), family)
        }
      Ip(V6(v6)) =>
        match v6.zone_id() {
          None =>
            try InetAddressV6::make(v6, endpoint.port) catch {
              e => Failure(InvalidAddress(e))
            } noraise {
              i6 => check_inet_family(V6(i6), family)
            }
          Some(zone) =>
            match parse_uint_decimal(zone[:]) {
              Some(sid) =>
                try InetAddressV6::make(v6, endpoint.port, scope_id=sid) catch {
                  e => Failure(InvalidAddress(e))
                } noraise {
                  i6 => check_inet_family(V6(i6), family)
                }
              None =>
                match scope_id {
                  None =>
                    Failure(
                      InvalidAddress(
                        net_err(
                          v6.to_string(),
                          "unknown IPv6 interface: \{zone}",
                        ),
                      ),
                    )
                  Some(lookup_scope) =>
                    match lookup_scope(zone) {
                      Success(Some(sid)) =>
                        try
                          InetAddressV6::make(v6, endpoint.port, scope_id=sid)
                        catch {
                          e => Failure(InvalidAddress(e))
                        } noraise {
                          i6 => check_inet_family(V6(i6), family)
                        }
                      Success(None) =>
                        Failure(
                          InvalidAddress(
                            net_err(
                              v6.to_string(),
                              "unknown IPv6 interface: \{zone}",
                            ),
                          ),
                        )
                      Failure(e) => Failure(InvalidAddress(e))
                      FailureWithCleanup(e, c) =>
                        FailureWithCleanup(InvalidAddress(e), c)
                      Interrupted(r) => Interrupted(r)
                      InterruptedWithCleanup(r, c) =>
                        InterruptedWithCleanup(r, c)
                      Defect(d) => Defect(d)
                    }
                }
            }
        }
      Domain(dom) =>
        match dns.lookup(dom.as_string()[:], family?) {
          Success(addrs) => {
            let usable : Array[InetAddress] = []
            for addr in addrs {
              match addr {
                V6(v6) if v6.is_link_local() => ()
                _ => {
                  let made : InetAddress? = try
                    Some(InetAddress::make(addr, endpoint.port))
                  catch {
                    _ => None
                  } noraise {
                    v => v
                  }
                  if made is Some(inet) {
                    usable.push(inet)
                  }
                }
              }
            }
            if usable.length() == 0 {
              Failure(
                InvalidAddress(
                  net_err(
                    dom.as_string(),
                    "only link-local IPv6 addresses were found, and lookups do not report their scope",
                  ),
                ),
              )
            } else {
              Success(usable)
            }
          }
          Failure(e) => Failure(DnsFailure(e))
          FailureWithCleanup(e, c) => FailureWithCleanup(DnsFailure(e), c)
          Interrupted(r) => Interrupted(r)
          InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
          Defect(d) => Defect(d)
        }
    }
  }
  let base : AddressResolver = { resolve_host_port_fn: resolve_hp, }
  match cache_ttl {
    Some(ttl) => base.cached(ttl, clock?)
    None => base
  }
}

///|
/// Wrap this AddressResolver with in-memory TTL caching for domain resolutions.
/// Numeric IP addresses bypass the cache; failed lookups are never cached.
pub fn AddressResolver::cached(
  self : AddressResolver,
  ttl : @Concurrent.Duration,
  clock? : @Concurrent.Clock,
) -> AddressResolver {
  let cache : Map[String, AddressCacheEntry] = Map([])
  let now_ms = () => {
    match clock {
      Some(c) => c.now_ms()
      None => @async.now()
    }
  }
  let resolve_cached : async (HostPort, IpFamily?) -> @Concurrent.Outcome[
    Array[InetAddress],
    AddressResolverError,
  ] noraise = (endpoint, family) => {
    match endpoint.host {
      Ip(_) => (self.resolve_host_port_fn)(endpoint, family)
      Domain(dom) => {
        let max_i64 = 9223372036854775807L
        let ttl_ms = match ttl.to_millis() {
          Some(ms) => ms
          None => max_i64
        }
        if ttl_ms <= 0L {
          return (self.resolve_host_port_fn)(endpoint, family)
        }
        let fam_tag = match family {
          Some(IPv4) => "4"
          Some(IPv6) => "6"
          None => "*"
        }
        let key = "\{dom.to_relative().as_string()}:\{endpoint.port}:\{fam_tag}"
        let now = now_ms()
        match cache.get(key) {
          Some(entry) if now < entry.expires_at_ms =>
            return Success(entry.addrs.copy())
          _ => ()
        }
        let out = (self.resolve_host_port_fn)(endpoint, family)
        match out {
          Success(addrs) => {
            let expires_at_ms = if ttl_ms == max_i64 || now > max_i64 - ttl_ms {
              max_i64
            } else {
              now + ttl_ms
            }
            cache[key] = { addrs: addrs.copy(), expires_at_ms, }
            Success(addrs)
          }
          other => other
        }
      }
    }
  }
  { resolve_host_port_fn: resolve_cached, }
}

///|
/// Construct a live AddressResolver backed by the OS resolver on native/wasm
/// (`@socket.Addr::resolve`) and returning `Unsupported` for domain lookups on js
/// (numeric IP literals still convert on all targets).
pub fn AddressResolver::live() -> AddressResolver {
  let resolve_hp : async (HostPort, IpFamily?) -> @Concurrent.Outcome[
    Array[InetAddress],
    AddressResolverError,
  ] noraise = (endpoint, family) => {
    match endpoint.host {
      Ip(_) => {
        let dummy_dns = DnsResolver::make(lookup=(host, _fam) => {
          Failure(dns_error(NotFound, "lookup", host.to_string()))
        })
        AddressResolver::make(dummy_dns).resolve_host_port(endpoint, family?)
      }
      Domain(dom) => os_resolve_host(dom.as_string(), endpoint.port, family)
    }
  }
  { resolve_host_port_fn: resolve_hp, }
}

///|
/// Resolve a parsed HostPort to all matching InetAddresses.
pub async fn AddressResolver::resolve_all_host_port(
  self : AddressResolver,
  endpoint : HostPort,
  family? : IpFamily,
) -> @Concurrent.Outcome[Array[InetAddress], AddressResolverError] noraise {
  (self.resolve_host_port_fn)(endpoint, family)
}

///|
/// Alias for `resolve_all_host_port`.
pub async fn AddressResolver::resolve_host_port(
  self : AddressResolver,
  endpoint : HostPort,
  family? : IpFamily,
) -> @Concurrent.Outcome[Array[InetAddress], AddressResolverError] noraise {
  (self.resolve_host_port_fn)(endpoint, family)
}

///|
/// Parse a `host:port` (or `[IPv6]:port`) string and resolve all matching InetAddresses.
pub async fn AddressResolver::resolve_all(
  self : AddressResolver,
  target : StringView,
  family? : IpFamily,
) -> @Concurrent.Outcome[Array[InetAddress], AddressResolverError] noraise {
  let hp = HostPort::from_string(target) catch {
    e => return Failure(InvalidAddress(e))
  }
  (self.resolve_host_port_fn)(hp, family)
}

///|
/// Parse a `host:port` (or `[IPv6]:port`) string and return the first resolved InetAddress.
pub async fn AddressResolver::resolve(
  self : AddressResolver,
  target : StringView,
  family? : IpFamily,
) -> @Concurrent.Outcome[InetAddress, AddressResolverError] noraise {
  match self.resolve_all(target, family?) {
    Success(addrs) =>
      if addrs.length() > 0 {
        Success(addrs[0])
      } else {
        Failure(
          InvalidAddress(
            net_err(target.to_owned(), "resolver returned no addresses"),
          ),
        )
      }
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
/// Passthrough resolution for an already-concrete InetAddress without DNS lookup,
/// validating the optional `family` filter.
pub fn AddressResolver::resolve_inet(
  _self : AddressResolver,
  target : InetAddress,
  family? : IpFamily,
) -> @Concurrent.Outcome[Array[InetAddress], AddressResolverError] {
  check_inet_family(target, family)
}

///|
/// Passthrough resolution for a Unix-domain socket path address without DNS lookup.
pub fn AddressResolver::resolve_unix(
  _self : AddressResolver,
  target : UnixPathAddress,
) -> @Concurrent.Outcome[Array[UnixPathAddress], AddressResolverError] {
  Success([target])
}

///|
/// Passthrough resolution for a concrete NetSocketAddress (`Inet` or `Unix`) without
/// DNS lookup. The optional `family` filter applies to `Inet` addresses and is ignored
/// for `Unix` addresses.
pub fn AddressResolver::resolve_socket_address(
  _self : AddressResolver,
  target : NetSocketAddress,
  family? : IpFamily,
) -> @Concurrent.Outcome[Array[NetSocketAddress], AddressResolverError] {
  match target {
    Unix(u) => Success([Unix(u)])
    Inet(inet) =>
      match check_inet_family(inet, family) {
        Success(addrs) => Success(addrs.map(a => NetSocketAddress::Inet(a)))
        Failure(e) => Failure(e)
        FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
        Defect(d) => Defect(d)
      }
  }
}

///|
let address_resolver_tag : @Layer.ServiceTag[AddressResolver] = @Layer.ServiceTag::new(
  "opraying/concurrent/Net/AddressResolver",
)

///|
/// Service tag under which an AddressResolver is registered in a @Layer.Context.
pub fn AddressResolver::tag() -> @Layer.ServiceTag[AddressResolver] {
  address_resolver_tag
}

///|
/// Layer that provides an AddressResolver derived from the DnsResolver service in Context.
pub fn AddressResolver::layer(
  scope_id? : async (String) -> @Concurrent.Outcome[UInt32?, NetAddressError] noraise,
) -> @Layer.Layer[AddressResolverError] {
  @Layer.Layer::sync_outcome(address_resolver_tag, ctx => {
    match ctx.get(DnsResolver::tag()) {
      Some(dns) => Success(AddressResolver::make(dns, scope_id?))
      None =>
        Failure(
          InvalidAddress(
            net_err("DnsResolver", "DnsResolver service not found in Context"),
          ),
        )
    }
  })
}

///|
/// Layer that provides a concrete AddressResolver instance under AddressResolver::tag().
pub fn[E] AddressResolver::layer_value(
  resolver : AddressResolver,
) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(address_resolver_tag, resolver)
}
