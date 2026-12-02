/// - **Overlay**: builder-values — Pure-MoonBit tri-target Ipv4Interface, Ipv6Interface, and IpInterface preserving host bits alongside prefix length.

// =============================================================================
// Ipv4Interface
// =============================================================================

///|
/// An IPv4 host address paired with a CIDR prefix length (`0..=32`), preserving host bits.
#derive(Eq, Compare, Hash, @debug.Debug)
pub struct Ipv4Interface {
  priv addr : Ipv4Address
  priv prefix : Int32
}

///|
/// Construct an Ipv4Interface while preserving all address bits.
pub fn Ipv4Interface::make(
  address : Ipv4Address,
  prefix_length : Int32,
) -> Ipv4Interface raise NetAddressError {
  if prefix_length < 0 || prefix_length > 32 {
    raise net_err(
      "\{address}/\{prefix_length}",
      "prefix length must be an integer from 0 through 32",
    )
  }
  { addr: address, prefix: prefix_length, }
}

///|
/// Parse an IPv4 interface address (`192.168.1.10/24`; missing prefix defaults to 32 unless `require_prefix=true`).
pub fn Ipv4Interface::from_string(
  input : StringView,
  require_prefix~ : Bool = false,
) -> Ipv4Interface raise NetAddressError {
  let (addr_part, opt_p) = split_cidr_text(input, require_prefix)
  Ipv4Interface::make(Ipv4Address::parse(addr_part), opt_p.unwrap_or(32))
}

///|
/// Return the preserved host IPv4 address.
pub fn Ipv4Interface::address(self : Ipv4Interface) -> Ipv4Address {
  self.addr
}

///|
/// Return the prefix length (`0..=32`).
pub fn Ipv4Interface::prefix_length(self : Ipv4Interface) -> Int32 {
  self.prefix
}

///|
/// Return the canonical containing Ipv4Network (host bits cleared).
pub fn Ipv4Interface::network(self : Ipv4Interface) -> Ipv4Network {
  Ipv4Network::from_interface(self)
}

///|
/// Format as `a.b.c.d/prefix`.
pub fn Ipv4Interface::format(self : Ipv4Interface) -> String {
  "\{self.addr.to_string()}/\{self.prefix}"
}

///|
/// Format as `a.b.c.d/prefix`.
pub fn Ipv4Interface::to_string(self : Ipv4Interface) -> String {
  self.format()
}

///|
pub impl Show for Ipv4Interface with fn output(self, logger) {
  logger.write_string(self.to_string())
}

// =============================================================================
// Ipv6Interface
// =============================================================================

///|
/// An IPv6 host address paired with a CIDR prefix length (`0..=128`), preserving host bits.
#derive(Eq, Compare, Hash, @debug.Debug)
pub struct Ipv6Interface {
  priv addr : Ipv6Address
  priv prefix : Int32
}

///|
/// Construct an Ipv6Interface while preserving all address bits.
pub fn Ipv6Interface::make(
  address : Ipv6Address,
  prefix_length : Int32,
) -> Ipv6Interface raise NetAddressError {
  if address.zone_id() is Some(_) {
    raise net_err(
      address.to_string(),
      "interface address cannot include an IPv6 zone",
    )
  }
  if prefix_length < 0 || prefix_length > 128 {
    raise net_err(
      "\{address}/\{prefix_length}",
      "prefix length must be an integer from 0 through 128",
    )
  }
  { addr: address.without_zone(), prefix: prefix_length, }
}

///|
/// Parse an IPv6 interface address (`2001:db8::1/64`; missing prefix defaults to 128 unless `require_prefix=true`).
pub fn Ipv6Interface::from_string(
  input : StringView,
  require_prefix~ : Bool = false,
) -> Ipv6Interface raise NetAddressError {
  let (addr_part, opt_p) = split_cidr_text(input, require_prefix)
  Ipv6Interface::make(Ipv6Address::parse(addr_part), opt_p.unwrap_or(128))
}

///|
/// Return the preserved host IPv6 address.
pub fn Ipv6Interface::address(self : Ipv6Interface) -> Ipv6Address {
  self.addr
}

///|
/// Return the prefix length (`0..=128`).
pub fn Ipv6Interface::prefix_length(self : Ipv6Interface) -> Int32 {
  self.prefix
}

///|
/// Return the canonical containing Ipv6Network (host bits cleared).
pub fn Ipv6Interface::network(self : Ipv6Interface) -> Ipv6Network {
  Ipv6Network::from_interface(self)
}

///|
/// Format as `addr/prefix`.
pub fn Ipv6Interface::format(self : Ipv6Interface) -> String {
  "\{self.addr.to_string()}/\{self.prefix}"
}

///|
/// Format as `addr/prefix`.
pub fn Ipv6Interface::to_string(self : Ipv6Interface) -> String {
  self.format()
}

///|
pub impl Show for Ipv6Interface with fn output(self, logger) {
  logger.write_string(self.to_string())
}

// =============================================================================
// IpInterface (unified V4 | V6)
// =============================================================================

///|
/// An IPv4 or IPv6 host interface address preserving host bits alongside a prefix length.
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) enum IpInterface {
  /// IPv4 interface address.
  V4(Ipv4Interface)
  /// IPv6 interface address.
  V6(Ipv6Interface)
}

///|
/// Construct an IpInterface from an IpAddress and prefix length.
pub fn IpInterface::make(
  address : IpAddress,
  prefix_length : Int32,
) -> IpInterface raise NetAddressError {
  match address {
    V4(v4) => V4(Ipv4Interface::make(v4, prefix_length))
    V6(v6) => V6(Ipv6Interface::make(v6, prefix_length))
  }
}

///|
/// Parse an IPv4 interface address string.
pub fn IpInterface::ipv4_from_string(
  input : StringView,
  require_prefix~ : Bool = false,
) -> Ipv4Interface raise NetAddressError {
  Ipv4Interface::from_string(input, require_prefix~)
}

///|
/// Parse an IPv6 interface address string.
pub fn IpInterface::ipv6_from_string(
  input : StringView,
  require_prefix~ : Bool = false,
) -> Ipv6Interface raise NetAddressError {
  Ipv6Interface::from_string(input, require_prefix~)
}

///|
/// Parse an IPv4 or IPv6 interface address string (missing prefix defaults to address width unless `require_prefix=true`).
pub fn IpInterface::from_string(
  input : StringView,
  require_prefix~ : Bool = false,
) -> IpInterface raise NetAddressError {
  let (addr_part, opt_p) = split_cidr_text(input, require_prefix)
  let addr = IpAddress::parse(addr_part)
  IpInterface::make(addr, opt_p.unwrap_or(addr.width()))
}

///|
/// Flexible input accepted by `IpInterface::ipv4_from_input`
/// (Effect `IpInterface.Ipv4InterfaceInput`).
#derive(Eq, @debug.Debug)
pub(all) enum Ipv4InterfaceInput {
  Interface(Ipv4Interface)
  Text(String)
  Parts(address~ : Ipv4AddressInput, prefix_length~ : Int32)
}

///|
/// Flexible input accepted by `IpInterface::ipv6_from_input`
/// (Effect `IpInterface.Ipv6InterfaceInput`).
#derive(Eq, @debug.Debug)
pub(all) enum Ipv6InterfaceInput {
  Interface(Ipv6Interface)
  Text(String)
  Parts(address~ : Ipv6AddressInput, prefix_length~ : Int32)
}

///|
/// Flexible input accepted by `IpInterface::from_input`
/// (Effect `IpInterface.IpInterfaceInput`).
#derive(Eq, @debug.Debug)
pub(all) enum IpInterfaceInput {
  Interface(IpInterface)
  Text(String)
  Parts(address~ : IpAddressInput, prefix_length~ : Int32)
}

///|
/// Convert an `Ipv4InterfaceInput` into an `Ipv4Interface`
/// (Effect `IpInterface.ipv4FromInput`).
pub fn IpInterface::ipv4_from_input(
  input : Ipv4InterfaceInput,
  require_prefix~ : Bool = false,
) -> Ipv4Interface raise NetAddressError {
  match input {
    Interface(iface) => iface
    Text(s) => Ipv4Interface::from_string(s[:], require_prefix~)
    Parts(address~, prefix_length~) =>
      Ipv4Interface::make(ipv4_from_input(address), prefix_length)
  }
}

///|
/// Convert an `Ipv6InterfaceInput` into an `Ipv6Interface`
/// (Effect `IpInterface.ipv6FromInput`).
pub fn IpInterface::ipv6_from_input(
  input : Ipv6InterfaceInput,
  require_prefix~ : Bool = false,
) -> Ipv6Interface raise NetAddressError {
  match input {
    Interface(iface) => iface
    Text(s) => Ipv6Interface::from_string(s[:], require_prefix~)
    Parts(address~, prefix_length~) =>
      Ipv6Interface::make(ipv6_from_input(address), prefix_length)
  }
}

///|
/// Convert an `IpInterfaceInput` into an `IpInterface`
/// (Effect `IpInterface.fromInput`).
pub fn IpInterface::from_input(
  input : IpInterfaceInput,
  require_prefix~ : Bool = false,
) -> IpInterface raise NetAddressError {
  match input {
    Interface(iface) => iface
    Text(s) => IpInterface::from_string(s[:], require_prefix~)
    Parts(address~, prefix_length~) =>
      IpInterface::make(ip_from_input(address), prefix_length)
  }
}

///|
/// Convert a trusted `IpInterfaceInput` into an `IpInterface`, aborting on invalid input
/// (Effect `IpInterface.fromInputUnsafe`).
pub fn IpInterface::from_input_unsafe(
  input : IpInterfaceInput,
  require_prefix~ : Bool = false,
) -> IpInterface {
  IpInterface::from_input(input, require_prefix~) catch {
    err => abort(err.message())
  }
}

///|
/// Return the preserved host IpAddress.
pub fn IpInterface::address(self : IpInterface) -> IpAddress {
  match self {
    V4(i) => V4(i.address())
    V6(i) => V6(i.address())
  }
}

///|
/// Return the prefix length (`0..=32` or `0..=128`).
pub fn IpInterface::prefix_length(self : IpInterface) -> Int32 {
  match self {
    V4(i) => i.prefix_length()
    V6(i) => i.prefix_length()
  }
}

///|
/// Return the canonical containing IpNetwork.
pub fn IpInterface::network(self : IpInterface) -> IpNetwork {
  IpNetwork::from_interface(self)
}

///|
/// Format as `addr/prefix`.
pub fn IpInterface::format(self : IpInterface) -> String {
  match self {
    V4(i) => i.format()
    V6(i) => i.format()
  }
}

///|
/// Format as `addr/prefix`.
pub fn IpInterface::to_string(self : IpInterface) -> String {
  self.format()
}

///|
pub impl Show for IpInterface with fn output(self, logger) {
  logger.write_string(self.to_string())
}
