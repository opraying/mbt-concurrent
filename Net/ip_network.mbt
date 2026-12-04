/// - **Overlay**: builder-values — Pure-MoonBit tri-target CIDR Ipv4Network, Ipv6Network, and IpNetwork algebra.

// =============================================================================
// Internal masking helpers
// =============================================================================

///|
fn ipv4_netmask_u32(prefix : Int32) -> UInt32 {
  if prefix <= 0 {
    0U
  } else if prefix >= 32 {
    0xffffffffU
  } else {
    0xffffffffU << (32 - prefix)
  }
}

///|
fn ipv6_netmask_u64(prefix : Int32) -> (UInt64, UInt64) {
  if prefix <= 0 {
    (0UL, 0UL)
  } else if prefix < 64 {
    (0xffffffffffffffffUL << (64 - prefix), 0UL)
  } else if prefix == 64 {
    (0xffffffffffffffffUL, 0UL)
  } else if prefix < 128 {
    (0xffffffffffffffffUL, 0xffffffffffffffffUL << (128 - prefix))
  } else {
    (0xffffffffffffffffUL, 0xffffffffffffffffUL)
  }
}

///|
fn split_cidr_text(
  input : StringView,
  require_prefix : Bool,
) -> (StringView, Int32?) raise NetAddressError {
  let slash = index_of_char(input, 47, 0)
  if slash < 0 {
    if require_prefix {
      raise net_err(
        input.to_owned(),
        "expected an address and prefix length separated by one slash",
      )
    }
    return (input, None)
  }
  if slash == 0 ||
    slash == input.length() - 1 ||
    index_of_char(input, 47, slash + 1) >= 0 {
    raise net_err(
      input.to_owned(),
      "expected an address and prefix length separated by one slash",
    )
  }
  let addr_part = input[0:slash]
  let prefix_part = input[slash + 1:]
  if !is_ascii_digits(prefix_part) ||
    (prefix_part.length() > 1 && prefix_part.code_unit_at(0) == 48) {
    raise net_err(
      input.to_owned(),
      "prefix length must be an unpadded ASCII decimal integer",
    )
  }
  let v = ascii_digits_value(prefix_part)
  (addr_part, Some(if v > 1000UL { 1000 } else { v.to_int() }))
}

///|
fn add_u64_pair(
  hi : UInt64,
  lo : UInt64,
  add_hi : UInt64,
  add_lo : UInt64,
) -> (UInt64, UInt64) {
  let new_lo = lo + add_lo
  let carry : UInt64 = if new_lo < lo { 1UL } else { 0UL }
  (hi + add_hi + carry, new_lo)
}

// =============================================================================
// Ipv4Network
// =============================================================================

///|
/// Immutable canonical IPv4 CIDR network prefix (host bits are guaranteed zero).
#derive(Eq, Compare, Hash, @debug.Debug)
pub struct Ipv4Network {
  priv addr : Ipv4Address
  priv prefix : Int32
}

///|
/// Create an Ipv4Network when `address` has no host bits set for `prefix_length` (`0..=32`).
pub fn Ipv4Network::make(
  address : Ipv4Address,
  prefix_length : Int32,
) -> Ipv4Network raise NetAddressError {
  if prefix_length < 0 || prefix_length > 32 {
    raise net_err(
      "\{address}/\{prefix_length}",
      "prefix length must be an integer from 0 through 32",
    )
  }
  let mask = ipv4_netmask_u32(prefix_length)
  if (address.to_u32() & mask) != address.to_u32() {
    raise net_err(
      "\{address}/\{prefix_length}",
      "address has non-zero host bits",
    )
  }
  { addr: address, prefix: prefix_length, }
}

///|
/// Create the canonical Ipv4Network containing `address` by clearing its host bits.
pub fn Ipv4Network::from_address(
  address : Ipv4Address,
  prefix_length : Int32,
) -> Ipv4Network raise NetAddressError {
  if prefix_length < 0 || prefix_length > 32 {
    raise net_err(
      "\{address}/\{prefix_length}",
      "prefix length must be an integer from 0 through 32",
    )
  }
  let mask = ipv4_netmask_u32(prefix_length)
  {
    addr: Ipv4Address::from_u32(address.to_u32() & mask),
    prefix: prefix_length,
  }
}

///|
/// Derive the canonical Ipv4Network containing an Ipv4Interface.
pub fn Ipv4Network::from_interface(iface : Ipv4Interface) -> Ipv4Network {
  let mask = ipv4_netmask_u32(iface.prefix_length())
  {
    addr: Ipv4Address::from_u32(iface.address().to_u32() & mask),
    prefix: iface.prefix_length(),
  }
}

///|
/// Parse a strict IPv4 CIDR string (`a.b.c.d/prefix`), rejecting non-zero host bits.
pub fn Ipv4Network::parse(
  input : StringView,
) -> Ipv4Network raise NetAddressError {
  let (addr_part, opt_p) = split_cidr_text(input, true)
  guard opt_p is Some(p) else {
    raise net_err(input.to_owned(), "missing CIDR prefix")
  }
  Ipv4Network::make(Ipv4Address::parse(addr_part), p)
}

///|
/// Return the network (lowest) IPv4 address.
#alias(first_address)
pub fn Ipv4Network::network_address(self : Ipv4Network) -> Ipv4Address {
  self.addr
}

///|
/// Return the broadcast (highest) IPv4 address in this prefix.
#alias(last_address)
pub fn Ipv4Network::broadcast_address(self : Ipv4Network) -> Ipv4Address {
  let hostmask = ipv4_netmask_u32(self.prefix).lnot()
  Ipv4Address::from_u32(self.addr.to_u32() | hostmask)
}

///|
/// Return the CIDR prefix length (`0..=32`).
pub fn Ipv4Network::prefix_length(self : Ipv4Network) -> Int32 {
  self.prefix
}

///|
/// Return the subnet mask as an Ipv4Address (e.g. `255.255.255.0` for `/24`).
pub fn Ipv4Network::netmask(self : Ipv4Network) -> Ipv4Address {
  Ipv4Address::from_u32(ipv4_netmask_u32(self.prefix))
}

///|
/// Return the host (wildcard) mask as an Ipv4Address (e.g. `0.0.0.255` for `/24`).
pub fn Ipv4Network::hostmask(self : Ipv4Network) -> Ipv4Address {
  Ipv4Address::from_u32(ipv4_netmask_u32(self.prefix).lnot())
}

///|
/// Return true when this network contains `address`.
pub fn Ipv4Network::contains(self : Ipv4Network, address : Ipv4Address) -> Bool {
  let mask = ipv4_netmask_u32(self.prefix)
  (address.to_u32() & mask) == self.addr.to_u32()
}

///|
/// Return true when this network contains every address in `other`.
pub fn Ipv4Network::contains_network(
  self : Ipv4Network,
  other : Ipv4Network,
) -> Bool {
  self.prefix <= other.prefix && self.contains(other.addr)
}

///|
/// Return true when `self` is a subnet of (contained in) `other`.
pub fn Ipv4Network::is_subnet_of(
  self : Ipv4Network,
  other : Ipv4Network,
) -> Bool {
  other.contains_network(self)
}

///|
/// Return true when `self` is a supernet of (contains) `other`.
pub fn Ipv4Network::is_supernet_of(
  self : Ipv4Network,
  other : Ipv4Network,
) -> Bool {
  self.contains_network(other)
}

///|
/// Return true when `self` and `other` share at least one address.
pub fn Ipv4Network::overlaps(self : Ipv4Network, other : Ipv4Network) -> Bool {
  if self.prefix <= other.prefix {
    self.contains(other.addr)
  } else {
    other.contains(self.addr)
  }
}

///|
/// Return the exact number of addresses in this prefix (`2^(32 - prefix)`).
#alias(address_count)
pub fn Ipv4Network::size(self : Ipv4Network) -> BigInt {
  BigInt::from_int(1) << (32 - self.prefix)
}

///|
/// Return the parent supernet with `new_prefix` (defaults to `prefix - 1`).
pub fn Ipv4Network::supernet(
  self : Ipv4Network,
  new_prefix? : Int32,
) -> Ipv4Network raise NetAddressError {
  let target = match new_prefix {
    Some(p) => p
    None => self.prefix - 1
  }
  if target < 0 || target > self.prefix {
    raise net_err(
      self.to_string(),
      "supernet prefix must be between 0 and \{self.prefix}",
    )
  }
  Ipv4Network::from_address(self.addr, target)
}

///|
/// Partition this network into subnets of length `new_prefix` (defaults to `prefix + 1`,
/// capped at a delta of 16 bits / 65536 subnets to prevent accidental OOM).
pub fn Ipv4Network::subnets(
  self : Ipv4Network,
  new_prefix? : Int32,
) -> Array[Ipv4Network] raise NetAddressError {
  let target = match new_prefix {
    Some(p) => p
    None => self.prefix + 1
  }
  if target < self.prefix || target > 32 {
    raise net_err(
      self.to_string(),
      "subnet prefix must be between \{self.prefix} and 32",
    )
  }
  let diff = target - self.prefix
  if diff > 16 {
    raise net_err(
      self.to_string(),
      "subnet expansion delta \{diff} exceeds safety cap of 16 bits",
    )
  }
  let count = 1 << diff
  let step : UInt32 = if target == 32 { 1U } else { 1U << (32 - target) }
  let base = self.addr.to_u32()
  let out : Array[Ipv4Network] = Array(capacity=count)
  for i = 0; i < count; i = i + 1 {
    let net_u32 = base + step * i.reinterpret_as_uint()
    out.push({ addr: Ipv4Address::from_u32(net_u32), prefix: target, })
  }
  out
}

///|
/// Format as canonical CIDR `a.b.c.d/prefix`.
pub fn Ipv4Network::to_string(self : Ipv4Network) -> String {
  "\{self.addr.to_string()}/\{self.prefix}"
}

///|
pub impl Show for Ipv4Network with fn output(self, logger) {
  logger.write_string(self.to_string())
}

// =============================================================================
// Ipv6Network
// =============================================================================

///|
/// Immutable canonical IPv6 CIDR network prefix (host bits are guaranteed zero).
#derive(Eq, Compare, Hash, @debug.Debug)
pub struct Ipv6Network {
  priv addr : Ipv6Address
  priv prefix : Int32
}

///|
/// Create an Ipv6Network when `address` has no zone and no host bits set for `prefix_length` (`0..=128`).
pub fn Ipv6Network::make(
  address : Ipv6Address,
  prefix_length : Int32,
) -> Ipv6Network raise NetAddressError {
  if address.zone_id() is Some(_) {
    raise net_err(
      address.to_string(),
      "CIDR network address cannot include a zone",
    )
  }
  if prefix_length < 0 || prefix_length > 128 {
    raise net_err(
      "\{address}/\{prefix_length}",
      "prefix length must be an integer from 0 through 128",
    )
  }
  let (mhi, mlo) = ipv6_netmask_u64(prefix_length)
  if (address.hi() & mhi) != address.hi() ||
    (address.lo() & mlo) != address.lo() {
    raise net_err(
      "\{address}/\{prefix_length}",
      "address has non-zero host bits",
    )
  }
  { addr: address.without_zone(), prefix: prefix_length, }
}

///|
/// Create the canonical Ipv6Network containing `address` by clearing its host bits.
pub fn Ipv6Network::from_address(
  address : Ipv6Address,
  prefix_length : Int32,
) -> Ipv6Network raise NetAddressError {
  if prefix_length < 0 || prefix_length > 128 {
    raise net_err(
      "\{address}/\{prefix_length}",
      "prefix length must be an integer from 0 through 128",
    )
  }
  let (mhi, mlo) = ipv6_netmask_u64(prefix_length)
  {
    addr: Ipv6Address::from_u64(address.hi() & mhi, address.lo() & mlo),
    prefix: prefix_length,
  }
}

///|
/// Derive the canonical Ipv6Network containing an Ipv6Interface.
pub fn Ipv6Network::from_interface(iface : Ipv6Interface) -> Ipv6Network {
  let (mhi, mlo) = ipv6_netmask_u64(iface.prefix_length())
  let a = iface.address()
  {
    addr: Ipv6Address::from_u64(a.hi() & mhi, a.lo() & mlo),
    prefix: iface.prefix_length(),
  }
}

///|
/// Parse a strict IPv6 CIDR string (`addr/prefix`), rejecting non-zero host bits.
pub fn Ipv6Network::parse(
  input : StringView,
) -> Ipv6Network raise NetAddressError {
  let (addr_part, opt_p) = split_cidr_text(input, true)
  guard opt_p is Some(p) else {
    raise net_err(input.to_owned(), "missing CIDR prefix")
  }
  Ipv6Network::make(Ipv6Address::parse(addr_part), p)
}

///|
/// Return the network (lowest) IPv6 address.
#alias(first_address)
pub fn Ipv6Network::network_address(self : Ipv6Network) -> Ipv6Address {
  self.addr
}

///|
/// Return the highest IPv6 address in this prefix.
#alias(last_address)
pub fn Ipv6Network::broadcast_address(self : Ipv6Network) -> Ipv6Address {
  let (mhi, mlo) = ipv6_netmask_u64(self.prefix)
  Ipv6Address::from_u64(
    self.addr.hi() | mhi.lnot(),
    self.addr.lo() | mlo.lnot(),
  )
}

///|
/// Return the CIDR prefix length (`0..=128`).
pub fn Ipv6Network::prefix_length(self : Ipv6Network) -> Int32 {
  self.prefix
}

///|
/// Return the subnet mask as an Ipv6Address.
pub fn Ipv6Network::netmask(self : Ipv6Network) -> Ipv6Address {
  let (mhi, mlo) = ipv6_netmask_u64(self.prefix)
  Ipv6Address::from_u64(mhi, mlo)
}

///|
/// Return the host (wildcard) mask as an Ipv6Address.
pub fn Ipv6Network::hostmask(self : Ipv6Network) -> Ipv6Address {
  let (mhi, mlo) = ipv6_netmask_u64(self.prefix)
  Ipv6Address::from_u64(mhi.lnot(), mlo.lnot())
}

///|
/// Return true when this network contains `address`.
pub fn Ipv6Network::contains(self : Ipv6Network, address : Ipv6Address) -> Bool {
  let (mhi, mlo) = ipv6_netmask_u64(self.prefix)
  (address.hi() & mhi) == self.addr.hi() &&
  (address.lo() & mlo) == self.addr.lo()
}

///|
/// Return true when this network contains every address in `other`.
pub fn Ipv6Network::contains_network(
  self : Ipv6Network,
  other : Ipv6Network,
) -> Bool {
  self.prefix <= other.prefix && self.contains(other.addr)
}

///|
/// Return true when `self` is a subnet of `other`.
pub fn Ipv6Network::is_subnet_of(
  self : Ipv6Network,
  other : Ipv6Network,
) -> Bool {
  other.contains_network(self)
}

///|
/// Return true when `self` is a supernet of `other`.
pub fn Ipv6Network::is_supernet_of(
  self : Ipv6Network,
  other : Ipv6Network,
) -> Bool {
  self.contains_network(other)
}

///|
/// Return true when `self` and `other` share at least one address.
pub fn Ipv6Network::overlaps(self : Ipv6Network, other : Ipv6Network) -> Bool {
  if self.prefix <= other.prefix {
    self.contains(other.addr)
  } else {
    other.contains(self.addr)
  }
}

///|
/// Return the exact number of addresses in this prefix (`2^(128 - prefix)`).
#alias(address_count)
pub fn Ipv6Network::size(self : Ipv6Network) -> BigInt {
  BigInt::from_int(1) << (128 - self.prefix)
}

///|
/// Return the parent supernet with `new_prefix` (defaults to `prefix - 1`).
pub fn Ipv6Network::supernet(
  self : Ipv6Network,
  new_prefix? : Int32,
) -> Ipv6Network raise NetAddressError {
  let target = match new_prefix {
    Some(p) => p
    None => self.prefix - 1
  }
  if target < 0 || target > self.prefix {
    raise net_err(
      self.to_string(),
      "supernet prefix must be between 0 and \{self.prefix}",
    )
  }
  Ipv6Network::from_address(self.addr, target)
}

///|
/// Partition this IPv6 network into subnets of length `new_prefix` (defaults to `prefix + 1`,
/// capped at a delta of 16 bits / 65536 subnets).
pub fn Ipv6Network::subnets(
  self : Ipv6Network,
  new_prefix? : Int32,
) -> Array[Ipv6Network] raise NetAddressError {
  let target = match new_prefix {
    Some(p) => p
    None => self.prefix + 1
  }
  if target < self.prefix || target > 128 {
    raise net_err(
      self.to_string(),
      "subnet prefix must be between \{self.prefix} and 128",
    )
  }
  let diff = target - self.prefix
  if diff > 16 {
    raise net_err(
      self.to_string(),
      "subnet expansion delta \{diff} exceeds safety cap of 16 bits",
    )
  }
  let count = 1 << diff
  let shift = 128 - target
  let (step_hi, step_lo) : (UInt64, UInt64) = if shift == 0 {
    (0UL, 1UL)
  } else if shift < 64 {
    (0UL, 1UL << shift)
  } else {
    (1UL << (shift - 64), 0UL)
  }
  let out : Array[Ipv6Network] = Array(capacity=count)
  let mut cur_hi = self.addr.hi()
  let mut cur_lo = self.addr.lo()
  for _i = 0; _i < count; _i = _i + 1 {
    out.push({ addr: Ipv6Address::from_u64(cur_hi, cur_lo), prefix: target, })
    let (next_hi, next_lo) = add_u64_pair(cur_hi, cur_lo, step_hi, step_lo)
    cur_hi = next_hi
    cur_lo = next_lo
  }
  out
}

///|
/// Format as canonical CIDR `addr/prefix`.
pub fn Ipv6Network::to_string(self : Ipv6Network) -> String {
  "\{self.addr.to_string()}/\{self.prefix}"
}

///|
pub impl Show for Ipv6Network with fn output(self, logger) {
  logger.write_string(self.to_string())
}

// =============================================================================
// IpNetwork (unified V4 | V6)
// =============================================================================

///|
/// Immutable canonical IPv4 or IPv6 CIDR network prefix.
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) enum IpNetwork {
  /// IPv4 network prefix.
  V4(Ipv4Network)
  /// IPv6 network prefix.
  V6(Ipv6Network)
}

///|
/// Create a canonical IpNetwork when `address` has no host bits set.
pub fn IpNetwork::make(
  address : IpAddress,
  prefix_length : Int32,
) -> IpNetwork raise NetAddressError {
  match address {
    V4(v4) => V4(Ipv4Network::make(v4, prefix_length))
    V6(v6) => V6(Ipv6Network::make(v6, prefix_length))
  }
}

///|
/// Create the canonical IpNetwork containing `address` by clearing its host bits.
pub fn IpNetwork::from_address(
  address : IpAddress,
  prefix_length : Int32,
) -> IpNetwork raise NetAddressError {
  match address {
    V4(v4) => V4(Ipv4Network::from_address(v4, prefix_length))
    V6(v6) => V6(Ipv6Network::from_address(v6, prefix_length))
  }
}

///|
/// Derive the canonical IpNetwork containing an IpInterface.
pub fn IpNetwork::from_interface(iface : IpInterface) -> IpNetwork {
  match iface {
    V4(i4) => V4(Ipv4Network::from_interface(i4))
    V6(i6) => V6(Ipv6Network::from_interface(i6))
  }
}

///|
/// Parse a strict IPv4 CIDR string.
pub fn IpNetwork::ipv4_from_string(
  input : StringView,
) -> Ipv4Network raise NetAddressError {
  Ipv4Network::parse(input)
}

///|
/// Parse a strict IPv6 CIDR string.
pub fn IpNetwork::ipv6_from_string(
  input : StringView,
) -> Ipv6Network raise NetAddressError {
  Ipv6Network::parse(input)
}

///|
/// Parse a strict IPv4 or IPv6 CIDR string.
pub fn IpNetwork::from_string(
  input : StringView,
) -> IpNetwork raise NetAddressError {
  let (addr_part, opt_p) = split_cidr_text(input, true)
  guard opt_p is Some(p) else {
    raise net_err(input.to_owned(), "missing CIDR prefix")
  }
  IpNetwork::make(IpAddress::parse(addr_part), p)
}

///|
/// Flexible input accepted by `IpNetwork::ipv4_from_input`
/// (Effect `IpNetwork.Ipv4NetworkInput`).
#derive(Eq, @debug.Debug)
pub(all) enum Ipv4NetworkInput {
  Network(Ipv4Network)
  Text(String)
  Parts(address~ : Ipv4AddressInput, prefix_length~ : Int32)
}

///|
/// Flexible input accepted by `IpNetwork::ipv6_from_input`
/// (Effect `IpNetwork.Ipv6NetworkInput`).
#derive(Eq, @debug.Debug)
pub(all) enum Ipv6NetworkInput {
  Network(Ipv6Network)
  Text(String)
  Parts(address~ : Ipv6AddressInput, prefix_length~ : Int32)
}

///|
/// Flexible input accepted by `IpNetwork::from_input`
/// (Effect `IpNetwork.IpNetworkInput`).
#derive(Eq, @debug.Debug)
pub(all) enum IpNetworkInput {
  Network(IpNetwork)
  Text(String)
  Parts(address~ : IpAddressInput, prefix_length~ : Int32)
}

///|
/// Convert an `Ipv4NetworkInput` into a canonical `Ipv4Network`, rejecting non-zero host bits
/// (Effect `IpNetwork.ipv4FromInput`).
pub fn IpNetwork::ipv4_from_input(
  input : Ipv4NetworkInput,
) -> Ipv4Network raise NetAddressError {
  match input {
    Network(net) => net
    Text(s) => Ipv4Network::parse(s[:])
    Parts(address~, prefix_length~) =>
      Ipv4Network::make(ipv4_from_input(address), prefix_length)
  }
}

///|
/// Convert an `Ipv6NetworkInput` into a canonical `Ipv6Network`, rejecting non-zero host bits
/// (Effect `IpNetwork.ipv6FromInput`).
pub fn IpNetwork::ipv6_from_input(
  input : Ipv6NetworkInput,
) -> Ipv6Network raise NetAddressError {
  match input {
    Network(net) => net
    Text(s) => Ipv6Network::parse(s[:])
    Parts(address~, prefix_length~) =>
      Ipv6Network::make(ipv6_from_input(address), prefix_length)
  }
}

///|
/// Convert an `IpNetworkInput` into a canonical `IpNetwork`, rejecting non-zero host bits
/// (Effect `IpNetwork.fromInput`).
pub fn IpNetwork::from_input(
  input : IpNetworkInput,
) -> IpNetwork raise NetAddressError {
  match input {
    Network(net) => net
    Text(s) => IpNetwork::from_string(s[:])
    Parts(address~, prefix_length~) =>
      IpNetwork::make(ip_from_input(address), prefix_length)
  }
}

///|
/// Convert a trusted `IpNetworkInput` into a canonical `IpNetwork`, aborting on invalid input
/// (Effect `IpNetwork.fromInputUnsafe`).
pub fn IpNetwork::from_input_unsafe(input : IpNetworkInput) -> IpNetwork {
  IpNetwork::from_input(input) catch {
    err => abort(err.message())
  }
}

///|
/// Return the network (lowest) IP address of this prefix.
#alias(first_address)
pub fn IpNetwork::network_address(self : IpNetwork) -> IpAddress {
  match self {
    V4(n) => V4(n.network_address())
    V6(n) => V6(n.network_address())
  }
}

///|
/// Return the broadcast (highest) IP address of this prefix.
#alias(last_address)
pub fn IpNetwork::broadcast_address(self : IpNetwork) -> IpAddress {
  match self {
    V4(n) => V4(n.broadcast_address())
    V6(n) => V6(n.broadcast_address())
  }
}

///|
/// Return the prefix length (`0..=32` for IPv4, `0..=128` for IPv6).
pub fn IpNetwork::prefix_length(self : IpNetwork) -> Int32 {
  match self {
    V4(n) => n.prefix_length()
    V6(n) => n.prefix_length()
  }
}

///|
/// Return the subnet mask as an IpAddress.
pub fn IpNetwork::netmask(self : IpNetwork) -> IpAddress {
  match self {
    V4(n) => V4(n.netmask())
    V6(n) => V6(n.netmask())
  }
}

///|
/// Return the host mask as an IpAddress.
pub fn IpNetwork::hostmask(self : IpNetwork) -> IpAddress {
  match self {
    V4(n) => V4(n.hostmask())
    V6(n) => V6(n.hostmask())
  }
}

///|
/// Return true when this network contains `address`.
pub fn IpNetwork::contains(self : IpNetwork, address : IpAddress) -> Bool {
  match (self, address) {
    (V4(n), V4(a)) => n.contains(a)
    (V6(n), V6(a)) => n.contains(a)
    _ => false
  }
}

///|
/// Return true when this network contains every address in `other`.
pub fn IpNetwork::contains_network(self : IpNetwork, other : IpNetwork) -> Bool {
  match (self, other) {
    (V4(a), V4(b)) => a.contains_network(b)
    (V6(a), V6(b)) => a.contains_network(b)
    _ => false
  }
}

///|
/// Return true when `self` is a subnet of `other`.
pub fn IpNetwork::is_subnet_of(self : IpNetwork, other : IpNetwork) -> Bool {
  other.contains_network(self)
}

///|
/// Return true when `self` is a supernet of `other`.
pub fn IpNetwork::is_supernet_of(self : IpNetwork, other : IpNetwork) -> Bool {
  self.contains_network(other)
}

///|
/// Return true when `self` and `other` share at least one address.
pub fn IpNetwork::overlaps(self : IpNetwork, other : IpNetwork) -> Bool {
  match (self, other) {
    (V4(a), V4(b)) => a.overlaps(b)
    (V6(a), V6(b)) => a.overlaps(b)
    _ => false
  }
}

///|
/// Partition this network into subnets of length `new_prefix` (defaults to `prefix + 1`).
pub fn IpNetwork::subnets(
  self : IpNetwork,
  new_prefix? : Int32,
) -> Array[IpNetwork] raise NetAddressError {
  match self {
    V4(n) => n.subnets(new_prefix?).map(s => V4(s))
    V6(n) => n.subnets(new_prefix?).map(s => V6(s))
  }
}

///|
/// Return the parent supernet with `new_prefix` (defaults to `prefix - 1`).
pub fn IpNetwork::supernet(
  self : IpNetwork,
  new_prefix? : Int32,
) -> IpNetwork raise NetAddressError {
  match self {
    V4(n) => V4(n.supernet(new_prefix?))
    V6(n) => V6(n.supernet(new_prefix?))
  }
}

///|
/// Return the exact number of addresses in this network prefix.
#alias(address_count)
pub fn IpNetwork::size(self : IpNetwork) -> BigInt {
  match self {
    V4(n) => n.size()
    V6(n) => n.size()
  }
}

///|
/// Format as canonical CIDR `addr/prefix`.
pub fn IpNetwork::format(self : IpNetwork) -> String {
  match self {
    V4(n) => n.to_string()
    V6(n) => n.to_string()
  }
}

///|
/// Format as canonical CIDR `addr/prefix`.
pub fn IpNetwork::to_string(self : IpNetwork) -> String {
  self.format()
}

///|
pub impl Show for IpNetwork with fn output(self, logger) {
  logger.write_string(self.to_string())
}
