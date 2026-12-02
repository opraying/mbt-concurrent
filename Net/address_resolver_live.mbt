/// - **Overlay**: raii-async — Native and Wasm live OS address resolution via moonbitlang/core/async/socket Addr::resolve.

///|
fn inet_from_core_addr(addr : @socket.Addr) -> InetAddress {
  let port = addr.port.to_int()
  match addr.ip {
    Ipv4(v4) => V4({ address: Ipv4Address::from_u32(v4), port, })
    Ipv6(bytes, scope_id~) =>
      V6({ address: Ipv6Address::from_bytes_unsafe(bytes[:]), port, scope_id, })
  }
}

///|
fn core_addr_from_inet(inet : InetAddress) -> @socket.Addr {
  match inet {
    V4(i4) =>
      @socket.Addr::Addr(
        @socket.IpAddr::v4(i4.address.to_u32()),
        i4.port.to_uint16(),
      )
    V6(i6) =>
      @socket.Addr::Addr(
        @socket.IpAddr::v6(i6.address.to_bytes(), scope_id=i6.scope_id),
        i6.port.to_uint16(),
      )
  }
}

///|
async fn os_resolve_host(
  host : String,
  port : Int32,
  family : IpFamily?,
) -> @Concurrent.Outcome[Array[InetAddress], AddressResolverError] noraise {
  if port < 0 || port > 65535 {
    return Failure(
      InvalidAddress(
        net_err(
          "\{host}:\{port}",
          "port must be an integer from 0 through 65535",
        ),
      ),
    )
  }
  let protocol : @socket.IpProtocolPreference = match family {
    Some(IPv4) => OnlyV4
    Some(IPv6) => OnlyV6
    None => NoPreference
  }
  let resolved = @async.handle_cancellation(() => {
    @socket.Addr::resolve(host[:], port=port.to_uint16(), protocol~)
  }) catch {
    err =>
      return Failure(
        DnsFailure(
          dns_error(NotFound, "lookup", host, detail=@debug.to_string(err)),
        ),
      )
  }
  match resolved {
    Some(addr) => Success([inet_from_core_addr(addr)])
    None => Interrupted(UserRequested("AddressResolver::resolve cancelled"))
  }
}
