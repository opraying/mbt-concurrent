/// - **Overlay**: builder-values — key material shared by the asymmetric families (Signature, KeyAgreement, KeyWrap RSA-OAEP): validated constructors and stored byte forms.

///|
/// The kind of an asymmetric key, which decides its encodings.
#derive(Eq)
priv enum KeyKind {
  Ed25519
  X25519
  Ec(EcCurve)
  Rsa
}

///|
fn KeyKind::label(self : KeyKind) -> String {
  match self {
    Ed25519 => "Ed25519"
    X25519 => "X25519"
    Ec(c) => c.name()
    Rsa => "RSA"
  }
}

///|
/// Validated private key material.
priv enum PrivMaterial {
  /// The 32-byte seed and its public key.
  Ed25519(Bytes, Bytes)
  /// The 32-byte private key and its public key.
  X25519(Bytes, Bytes)
  /// The scalar (curve-size big-endian bytes) and the uncompressed public point.
  Ec(EcCurve, Bytes, Bytes)
  Rsa(RsaPrivate)
}

///|
/// Validated public key material.
priv enum PubMaterial {
  Ed25519(Bytes)
  X25519(Bytes)
  /// The uncompressed SEC1 point.
  Ec(EcCurve, Bytes)
  Rsa(RsaPublic)
}

///|
fn PrivMaterial::public(self : PrivMaterial) -> PubMaterial {
  match self {
    Ed25519(_, p) => Ed25519(p)
    X25519(_, p) => X25519(p)
    Ec(c, _, p) => Ec(c, p)
    Rsa(k) => Rsa(k.public)
  }
}

///|
fn PrivMaterial::kind(self : PrivMaterial) -> KeyKind {
  match self {
    PrivMaterial::Ed25519(_, _) => KeyKind::Ed25519
    PrivMaterial::X25519(_, _) => KeyKind::X25519
    PrivMaterial::Ec(c, _, _) => KeyKind::Ec(c)
    PrivMaterial::Rsa(_) => KeyKind::Rsa
  }
}

///|
fn PubMaterial::kind(self : PubMaterial) -> KeyKind {
  match self {
    PubMaterial::Ed25519(_) => KeyKind::Ed25519
    PubMaterial::X25519(_) => KeyKind::X25519
    PubMaterial::Ec(c, _) => KeyKind::Ec(c)
    PubMaterial::Rsa(_) => KeyKind::Rsa
  }
}

///|
fn ed25519_private_material(seed : BytesView) -> PrivMaterial {
  let seed = seed.to_owned()
  Ed25519(seed, ed25519_public(seed))
}

///|
fn x25519_private_material(scalar : BytesView) -> PrivMaterial {
  let scalar = scalar.to_owned()
  X25519(scalar, x25519_public(scalar))
}

///|
/// EC private material from a big-endian scalar of at most the curve size; checks
/// 1 <= d < n and, when given, that `point` is the matching public point.
fn ec_private_material(
  curve : EcCurve,
  d : BytesView,
  point : BytesView?,
) -> Result[PrivMaterial, String] {
  let c = curve.params()
  guard c.scalar_limbs(d) is Some(dl) else {
    return Err("The \{curve.name()} private scalar is out of range")
  }
  let public = c.public_of(dl)
  match point {
    Some(given) =>
      match c.decode_point(given) {
        Some(q) =>
          if c.encode_point(q) != Some(public) {
            return Err(
              "The \{curve.name()} public point does not match the private key",
            )
          }
        None => return Err("Invalid \{curve.name()} public point")
      }
    None => ()
  }
  Ok(Ec(curve, limbs_to_be(dl, c.size), public))
}

///|
/// EC public material from a SEC1 point (compressed points are accepted only when
/// `allow_compressed`); stored uncompressed.
fn ec_public_material(
  curve : EcCurve,
  point : BytesView,
  allow_compressed~ : Bool,
) -> Result[PubMaterial, String] {
  let c = curve.params()
  if !allow_compressed && (point.length() == 0 || point[0] != b'\x04') {
    return Err(
      "Expected an uncompressed \{curve.name()} point (04 || X || Y) of \{1 + 2 * c.size} bytes",
    )
  }
  guard c.decode_point(point) is Some(q) else {
    return Err("Invalid \{curve.name()} public point")
  }
  Ok(Ec(curve, c.encode_point(q).unwrap()))
}

///|
/// Random private material of `kind` (RSA uses `modulus_length` bits).
fn generate_material(
  kind : KeyKind,
  random : SecureRandom,
  modulus_length : Int32,
) -> PrivMaterial {
  match kind {
    Ed25519 => ed25519_private_material(random.next_bytes(32))
    X25519 => x25519_private_material(random.next_bytes(32))
    Ec(curve) => {
      let c = curve.params()
      let d = c.random_scalar(random)
      Ec(curve, limbs_to_be(d, c.size), c.public_of(d))
    }
    Rsa => Rsa(rsa_generate(modulus_length, random))
  }
}

///|
/// Check an RSA modulus length for key generation.
fn check_modulus_length(bits : Int32) -> String? {
  if bits < rsa_min_bits || bits > rsa_max_bits || bits % 8 != 0 {
    Some(
      "RSA modulus lengths must be a multiple of 8 from \{rsa_min_bits} to \{rsa_max_bits} bits, not \{bits}",
    )
  } else {
    None
  }
}
