/// - **Overlay**: raii-async — JS target stub for live OS address resolution (DnsResolver-backed AddressResolver and numeric IP literals work on JS).

///|
#warnings("-unused_async")
async fn os_resolve_host(
  host : String,
  _port : Int32,
  _family : IpFamily?,
) -> @Concurrent.Outcome[Array[InetAddress], AddressResolverError] noraise {
  Failure(
    Unsupported(
      "Net.AddressResolver::live OS DNS resolution for '\{host}' is not supported on the js target; use AddressResolver::make(dns) with DnsResolver::make_static()",
    ),
  )
}
