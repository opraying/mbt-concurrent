// Crypto: Digest.digestHex, Password.decode/encode PHC strings, Mac.sign with
// fixed keys, Aead.encrypt/decrypt with fixed nonces, Ed25519 sign/verify,
// X25519 deriveSharedSecret, Cipher AES-CTR/CBC with fixed IVs, HKDF/PBKDF2
// derive, and AES-KW wrap/unwrap. Also records named-constructor metadata
// (Digest.sha256, Mac.hmacSha256, Aead.aes256Gcm, Cipher.aes128Ctr,
// Kdf.hkdfSha256, KeyWrap.aes256Kw, ...). Recorded from Effect 4.2.0; errors
// compare as {raised: true}. Bcrypt PHC strings stay excluded (Effect
// Password.decode rejects them). ECDSA/RSA/ML-DSA signatures, ECDH keygen,
// and RSA-OAEP wrap use WebCrypto CSPRNG and cannot be seeded — see
// docs/AUDIT_WAVE11.md and docs/AUDIT_WAVE12.md.

export const suite = {
  name: "crypto",
  pkg: "Crypto",
  async cases({ load, rng }) {
    const Effect = await load("Effect")
    const Layer = await load("Layer")
    const Digest = await load("crypto/Digest")
    const Mac = await load("crypto/Mac")
    const SecureRandom = await load("crypto/SecureRandom")
    const Password = await load("crypto/Password")
    const out = []
    const add = (op, id, input, value, tags) =>
      out.push({ id: `${op}/${id}`, op, tags, in: input, out: value })
    const bytes = (u8) => Array.from(u8 instanceof Uint8Array ? u8 : new Uint8Array(u8))
    const enc = new TextEncoder()
    const runExit = (eff) => {
      const ex = Effect.runSync(Effect.exit(eff))
      return ex._tag === "Success" ? { ok: true, value: ex.value } : { raised: true }
    }

    const digAlgs = [
      ["md5", Digest.md5],
      ["sha1", Digest.sha1],
      ["sha256", Digest.sha256],
      ["sha384", Digest.sha384],
      ["sha512", Digest.sha512]
    ]
    const digInputs = [
      "", "a", "abc", "hi", "message", "The quick brown fox jumps over the lazy dog",
      "The quick brown fox jumps over the lazy dog.", "\u0000", "é", "😀", "a\nb", "x".repeat(64), "y".repeat(128)
    ]
    const digSvc = await Effect.runPromise(
      Effect.gen(function* () {
        return yield* Digest.Digest
      }).pipe(Effect.provide(Digest.layerWebCrypto))
    )
    for (const [name, alg] of digAlgs) {
      for (const s of digInputs) {
        const data = enc.encode(s)
        const hex = await Effect.runPromise(digSvc.digestHex(alg, data))
        const raw = await Effect.runPromise(digSvc.digest(alg, data))
        add("digest.hex", `${name}:${JSON.stringify(s)}`, { alg: name, data: bytes(data) }, hex)
        add("digest.bytes", `${name}:${JSON.stringify(s)}`, { alg: name, data: bytes(data) }, bytes(raw))
      }
      // a few binary-only inputs
      const binary = [[0], [255], [0, 1, 2, 3, 4], Array.from({ length: 17 }, (_, i) => (i * 37) & 255)]
      for (const bs of binary) {
        const data = new Uint8Array(bs)
        const hex = await Effect.runPromise(digSvc.digestHex(alg, data))
        add("digest.hex", `${name}:bin:${JSON.stringify(bs)}`, { alg: name, data: bs }, hex)
      }
    }

    const phcs = [
      "$argon2id$v=19$m=65536,t=3,p=4$c2FsdHNhbHRzYWx0c2FsdA$aGFzaGhhc2hoYXNoaGFzaGhhc2hoYXNoaGFzaGhhc2g",
      "$argon2id$v=19$m=8,t=1,p=1$c2FsdA$aGFzaA",
      "$argon2id$v=18$m=1,t=1,p=1$c2FsdA$aGFzaA",
      "$pbkdf2-sha256$i=600000$c2FsdA$aGFzaA",
      "$pbkdf2-sha256$i=600000,l=4$c2FsdA$aGFzaA",
      "$pbkdf2-sha256$i=1000,l=32$BRIfLDlGU2BteoeUoa67yA$wCzzis0O-c6VT4oWeaxYHL8BmqctiovnUln5HJq6PlI",
      "$pbkdf2-sha1$i=4096$c2FsdA$aGFzaA",
      "$pbkdf2-sha1$i=1000,l=32$BRIfLDlGU2BteoeUoa67yA$bInNBysmNnKs8BNJ1CeOqPhGouLBUQNMO4-LC74b6iY",
      "$pbkdf2-sha384$i=1500,l=32$BRIfLDlGU2BteoeUoa67yA$EkNXo5xJR5fWcLzEsKhGiy-6ZduC8PR0tx18MhOqhHc",
      "$pbkdf2-sha512$i=2000,l=32$BRIfLDlGU2BteoeUoa67yA$qj2IJbb5s935yBle3XB5rwbS7eTI7iSMOxbGW6dU3Kk",
      "$pbkdf2-sha256$i=600000,l=5$c2FsdA$aGFzaA",
      "$pbkdf2-md5$i=1$c2FsdA$aGFzaA",
      "$pbkdf2-sha256$i=01$c2FsdA$aGFzaA",
      "$pbkdf2-sha256$i=1$c2FsdA==$aGFzaA",
      "$pbkdf2-sha256$i=1$c2FsdB$aGFzaA",
      "$pbkdf2-sha256$i=1$$aGFzaA",
      "$scrypt$ln=1$c2FsdA$aGFzaA",
      "not-a-hash",
      "",
      "$argon2id$v=19$m=65536,t=3,p=4$c2FsdA",
      "$pbkdf2-sha256$i=1000,l=4$c2FsdA$aGFz"
    ]
    for (const phc of phcs) {
      const r = runExit(Password.decode(phc))
      if (r.raised) {
        add("password.decode", JSON.stringify(phc), phc, { raised: true })
      } else {
        const h = r.value
        add("password.decode", JSON.stringify(phc), phc, {
          algorithm: h.algorithm.name,
          salt: bytes(h.salt),
          hash: bytes(h.hash),
          encoded: Password.encode(h)
        })
      }
    }

    // Mac.sign with fixed keys
    const macLayer = Mac.layerWebCrypto.pipe(Layer.provide(SecureRandom.layerWebCrypto))
    const macAlgs = [
      ["hmacSha1", Mac.hmacSha1, 20],
      ["hmacSha256", Mac.hmacSha256, 32],
      ["hmacSha384", Mac.hmacSha384, 48],
      ["hmacSha512", Mac.hmacSha512, 64]
    ]
    const macMessages = ["", "a", "msg", "message", "abc", "x".repeat(80)]
    const r = rng(11)
    const keySets = [
      [1], [7], [255],
      Array.from({ length: 16 }, () => 0),
      Array.from({ length: 32 }, (_, i) => i + 1),
      Array.from({ length: 48 }, (_, i) => (i * 3) & 255),
      Array.from({ length: 64 }, (_, i) => (i * 7) & 255)
    ]
    for (let i = 0; i < 3; i++) {
      keySets.push(Array.from({ length: 32 }, () => Math.floor(r() * 256)))
    }
    for (const [name, alg, minLen] of macAlgs) {
      for (const keyBytes of keySets) {
        if (keyBytes.length === 0) continue
        // pad/trim to at least something; Effect accepts any non-empty length
        const kb = keyBytes.length >= 1 ? keyBytes : [1]
        const key = await Effect.runPromise(Mac.key(alg, new Uint8Array(kb)))
        for (const msg of macMessages) {
          const tag = await Effect.runPromise(
            Effect.gen(function* () {
              const svc = yield* Mac.Mac
              return yield* svc.sign(key, enc.encode(msg))
            }).pipe(Effect.provide(macLayer))
          )
          add(
            "mac.sign",
            `${name}:k${kb.length}:${JSON.stringify(msg)}:${JSON.stringify(kb).slice(0, 40)}`,
            { alg: name, key: kb, data: bytes(enc.encode(msg)) },
            bytes(tag)
          )
        }
      }
    }

    // empty key must raise
    for (const [name, alg] of macAlgs) {
      const r = runExit(Mac.key(alg, new Uint8Array([])))
      add("mac.key", `${name}:empty`, { alg: name, key: [] }, r.raised ? { raised: true } : { ok: true })
    }


    // ---- Aead.encrypt / decrypt with fixed keys and nonces (deterministic)
    // Effect Aead.encrypt takes an explicit nonce, so ciphertext‖tag is
    // reproducible without seeding SecureRandom.
    const Aead = await load("crypto/Aead")
    const aeadLayer = Aead.layerWebCrypto.pipe(Layer.provide(SecureRandom.layerWebCrypto))
    const aeadAlgs = [
      ["aes128Gcm", Aead.aes128Gcm, 16, 12],
      ["aes256Gcm", Aead.aes256Gcm, 32, 12],
      ["chacha20Poly1305", Aead.chacha20Poly1305, 32, 12],
      ["xchacha20Poly1305", Aead.xchacha20Poly1305, 32, 24]
    ]
    const aeadPlaintexts = ["", "a", "hi", "message", "\u0000\u0001", "x".repeat(40), "😀"]
    const aeadAads = [[], [1], [255, 0, 1], Array.from(enc.encode("aad"))]
    for (const [name, alg, keyLen, nonceLen] of aeadAlgs) {
      const keySets = [
        Array.from({ length: keyLen }, () => 0),
        Array.from({ length: keyLen }, () => 1),
        Array.from({ length: keyLen }, (_, i) => (i * 17 + 3) & 255)
      ]
      for (let ki = 0; ki < keySets.length; ki++) {
        const kb = keySets[ki]
        const key = await Effect.runPromise(Aead.key(alg, new Uint8Array(kb)))
        const nonceSets = [
          Array.from({ length: nonceLen }, () => 0),
          Array.from({ length: nonceLen }, () => 2),
          Array.from({ length: nonceLen }, (_, i) => (i * 9 + ki) & 255)
        ]
        for (let ni = 0; ni < nonceSets.length; ni++) {
          const nb = nonceSets[ni]
          for (const pt of aeadPlaintexts) {
            for (const aad of aeadAads) {
              // keep the cartesian product bounded
              if (aad.length > 1 && pt.length > 2 && ni > 0) continue
              if (ki > 0 && ni > 0 && aad.length === 0 && pt !== "hi" && pt !== "") continue
              const input = {
                alg: name,
                key: kb,
                nonce: nb,
                plaintext: bytes(enc.encode(pt)),
                aad
              }
              const sealed = await Effect.runPromise(
                Effect.gen(function* () {
                  const aead = yield* Aead.Aead
                  return yield* aead.encrypt(key, enc.encode(pt), {
                    nonce: new Uint8Array(nb),
                    aad: new Uint8Array(aad)
                  })
                }).pipe(Effect.provide(aeadLayer))
              )
              const aadId = JSON.stringify(aad)
              add(
                "aead.encrypt",
                `${name}:k${ki}:n${ni}:${JSON.stringify(pt)}:aad${aadId}`,
                input,
                bytes(sealed)
              )
              const opened = await Effect.runPromise(
                Effect.gen(function* () {
                  const aead = yield* Aead.Aead
                  return yield* aead.decrypt(key, sealed, {
                    nonce: new Uint8Array(nb),
                    aad: new Uint8Array(aad)
                  })
                }).pipe(Effect.provide(aeadLayer))
              )
              add(
                "aead.decrypt",
                `${name}:k${ki}:n${ni}:${JSON.stringify(pt)}:aad${aadId}`,
                { alg: name, key: kb, nonce: nb, ciphertext: bytes(sealed), aad },
                bytes(opened)
              )
            }
          }
        }
      }
      // wrong nonce length / empty key must raise
      const badKey = runExit(Aead.key(alg, new Uint8Array(keyLen === 16 ? 15 : 16)))
      add("aead.key", `${name}:bad-len`, { alg: name, key: Array.from({ length: keyLen === 16 ? 15 : 16 }, () => 1) }, badKey.raised ? { raised: true } : { ok: true })
      const goodKey = await Effect.runPromise(Aead.key(alg, new Uint8Array(keyLen).fill(3)))
      const badNonce = await Effect.runPromise(
        Effect.exit(
          Effect.gen(function* () {
            const aead = yield* Aead.Aead
            return yield* aead.encrypt(goodKey, enc.encode("x"), {
              nonce: new Uint8Array(nonceLen === 12 ? 11 : 12)
            })
          }).pipe(Effect.provide(aeadLayer))
        )
      )
      add(
        "aead.encrypt",
        `${name}:bad-nonce`,
        {
          alg: name,
          key: Array.from({ length: keyLen }, () => 3),
          nonce: Array.from({ length: nonceLen === 12 ? 11 : 12 }, () => 0),
          plaintext: bytes(enc.encode("x")),
          aad: []
        },
        badNonce._tag === "Failure" ? { raised: true } : bytes(badNonce.value)
      )
      // tampered tag -> decrypt raised
      const sealedOk = await Effect.runPromise(
        Effect.gen(function* () {
          const aead = yield* Aead.Aead
          return yield* aead.encrypt(goodKey, enc.encode("x"), {
            nonce: new Uint8Array(nonceLen).fill(1)
          })
        }).pipe(Effect.provide(aeadLayer))
      )
      const tampered = new Uint8Array(sealedOk)
      tampered[tampered.length - 1] ^= 0xff
      const decBad = await Effect.runPromise(
        Effect.exit(
          Effect.gen(function* () {
            const aead = yield* Aead.Aead
            return yield* aead.decrypt(goodKey, tampered, {
              nonce: new Uint8Array(nonceLen).fill(1)
            })
          }).pipe(Effect.provide(aeadLayer))
        )
      )
      add(
        "aead.decrypt",
        `${name}:tampered`,
        {
          alg: name,
          key: Array.from({ length: keyLen }, () => 3),
          nonce: Array.from({ length: nonceLen }, () => 1),
          ciphertext: bytes(tampered),
          aad: []
        },
        decBad._tag === "Failure" ? { raised: true } : bytes(decBad.value)
      )
    }

    // ---- Ed25519 sign/verify (deterministic with fixed seed)
    // ECDSA / RSA-PSS / RSASSA-PKCS1-v1_5 signatures draw WebCrypto CSPRNG and
    // cannot be seeded — excluded (see docs/AUDIT_WAVE11.md). ML-DSA likewise.
    const Signature = await load("crypto/Signature")
    const sigLayer = Signature.layerWebCrypto.pipe(Layer.provide(SecureRandom.layerWebCrypto))
    const edSeeds = [
      // RFC 8032 test 1
      "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
      // RFC 8032 test 2
      "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb",
      // all-zero / patterned
      "00".repeat(32),
      "ff".repeat(32),
      Array.from({ length: 32 }, (_, i) => (i * 7 + 1).toString(16).padStart(2, "0")).join("")
    ]
    const edMsgs = ["", "a", "abc", "\u0000", "message", "x".repeat(64), "😀"]
    for (const seedHex of edSeeds) {
      const seed = Buffer.from(seedHex, "hex")
      const priv = await Effect.runPromise(Signature.privateKey(Signature.ed25519, seed))
      const pub = await Effect.runPromise(
        Effect.gen(function* () {
          const s = yield* Signature.Signature
          return yield* s.publicKeyOf(priv)
        }).pipe(Effect.provide(sigLayer))
      )
      const pubBytes = await Effect.runPromise(Signature.toBytes(pub))
      for (const msg of edMsgs) {
        const data = enc.encode(msg)
        const sig = await Effect.runPromise(
          Effect.gen(function* () {
            const s = yield* Signature.Signature
            return yield* s.sign(priv, data)
          }).pipe(Effect.provide(sigLayer))
        )
        add(
          "signature.ed25519.sign",
          `${seedHex.slice(0, 16)}:${JSON.stringify(msg)}`,
          { seed: bytes(seed), data: bytes(data) },
          bytes(sig)
        )
        const ok = await Effect.runPromise(
          Effect.gen(function* () {
            const s = yield* Signature.Signature
            return yield* s.verify(pub, sig, data)
          }).pipe(Effect.provide(sigLayer))
        )
        add(
          "signature.ed25519.verify",
          `${seedHex.slice(0, 16)}:${JSON.stringify(msg)}`,
          { publicKey: bytes(pubBytes), signature: bytes(sig), data: bytes(data) },
          ok
        )
        // tampered signature
        const badSig = new Uint8Array(sig)
        badSig[0] ^= 0x01
        const bad = await Effect.runPromise(
          Effect.gen(function* () {
            const s = yield* Signature.Signature
            return yield* s.verify(pub, badSig, data)
          }).pipe(Effect.provide(sigLayer))
        )
        add(
          "signature.ed25519.verify",
          `${seedHex.slice(0, 16)}:${JSON.stringify(msg)}:tampered`,
          { publicKey: bytes(pubBytes), signature: bytes(badSig), data: bytes(data) },
          bad
        )
      }
    }
    // bad seed length
    {
      const r = runExit(Signature.privateKey(Signature.ed25519, new Uint8Array(31)))
      add("signature.ed25519.key", "seed-31", { seed: Array.from({ length: 31 }, () => 1) }, r.raised ? { raised: true } : { ok: true })
    }

    // ---- X25519 shared secret (deterministic with fixed private/public bytes)
    // ECDH P-256/384/521 private keys have no raw constructor from seed in the
    // same way for recording here; key generation uses WebCrypto CSPRNG.
    const KeyAgreement = await load("crypto/KeyAgreement")
    const kaLayer = KeyAgreement.layerWebCrypto.pipe(Layer.provide(SecureRandom.layerWebCrypto))
    const xPairs = [
      // RFC 7748 §5.2
      {
        priv: "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51dbdf3c4",
        peer: "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f",
        // shared: 4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742
      },
      {
        priv: "a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4",
        peer: "e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c"
      },
      {
        priv: "01".repeat(32),
        peer: "09".repeat(32)
      }
    ]
    for (let i = 0; i < xPairs.length; i++) {
      const { priv, peer } = xPairs[i]
      const privBytes = Buffer.from(priv, "hex")
      const peerBytes = Buffer.from(peer, "hex")
      const sk = await Effect.runPromise(KeyAgreement.privateKey(KeyAgreement.x25519, privBytes))
      const pk = await Effect.runPromise(KeyAgreement.publicKey(KeyAgreement.x25519, peerBytes))
      const secret = await Effect.runPromise(
        Effect.gen(function* () {
          const ka = yield* KeyAgreement.KeyAgreement
          return yield* ka.deriveSharedSecret(sk, pk)
        }).pipe(Effect.provide(kaLayer))
      )
      add(
        "keyagreement.x25519.derive",
        String(i),
        { privateKey: bytes(privBytes), publicKey: bytes(peerBytes) },
        bytes(secret)
      )
    }


    // ---- Named-constructor metadata (Effect Digest.sha256, Mac.hmacSha256, ...)
    for (const [name, alg] of digAlgs) {
      add("digest.alg", name, { alg: name }, { name: alg.name, outputLength: alg.outputLength })
    }
    for (const [name, alg] of macAlgs) {
      add("mac.alg", name, { alg: name }, { name: alg.name, hash: alg.hash.name })
    }
    for (const [name, alg] of aeadAlgs) {
      add("aead.alg", name, { alg: name }, {
        name: alg.name,
        keyLength: alg.keyLength,
        nonceLength: alg.nonceLength
      })
    }

    // ---- Cipher AES-CTR / AES-CBC with an explicit 16-byte IV (deterministic)
    const Cipher = await load("crypto/Cipher")
    const cipherLayer = Cipher.layerWebCrypto.pipe(Layer.provide(SecureRandom.layerWebCrypto))
    const cipherAlgs = [
      ["aes128Ctr", Cipher.aes128Ctr],
      ["aes256Ctr", Cipher.aes256Ctr],
      ["aes128Cbc", Cipher.aes128Cbc],
      ["aes256Cbc", Cipher.aes256Cbc]
    ]
    for (const [name, alg] of cipherAlgs) {
      add("cipher.alg", name, { alg: name }, {
        name: alg.name,
        mode: alg.mode,
        keyLength: alg.keyLength
      })
    }
    const cipherPlaintexts = [
      "", "a", "hi", "message", "\u0000\u0001",
      "x".repeat(15), "x".repeat(16), "x".repeat(17), "y".repeat(40)
    ]
    for (const [name, alg] of cipherAlgs) {
      const keySets = [
        Array.from({ length: alg.keyLength }, () => 0),
        Array.from({ length: alg.keyLength }, (_, i) => (i * 17 + 5) & 255)
      ]
      const ivSets = [
        Array.from({ length: 16 }, () => 0),
        Array.from({ length: 16 }, (_, i) => (i * 11 + 3) & 255)
      ]
      for (let ki = 0; ki < keySets.length; ki++) {
        const kb = keySets[ki]
        const key = await Effect.runPromise(Cipher.key(alg, new Uint8Array(kb)))
        for (let vi = 0; vi < ivSets.length; vi++) {
          const iv = ivSets[vi]
          for (const pt of cipherPlaintexts) {
            if (ki > 0 && vi > 0 && pt.length > 2 && pt !== "message") continue
            const input = {
              alg: name,
              key: kb,
              iv,
              plaintext: bytes(enc.encode(pt))
            }
            const sealed = await Effect.runPromise(
              Effect.gen(function* () {
                const cipher = yield* Cipher.Cipher
                return yield* cipher.encrypt(key, enc.encode(pt), { iv: new Uint8Array(iv) })
              }).pipe(Effect.provide(cipherLayer))
            )
            add("cipher.encrypt", `${name}:k${ki}:iv${vi}:${JSON.stringify(pt)}`, input, bytes(sealed))
            const opened = await Effect.runPromise(
              Effect.gen(function* () {
                const cipher = yield* Cipher.Cipher
                return yield* cipher.decrypt(key, sealed, { iv: new Uint8Array(iv) })
              }).pipe(Effect.provide(cipherLayer))
            )
            add(
              "cipher.decrypt",
              `${name}:k${ki}:iv${vi}:${JSON.stringify(pt)}`,
              { alg: name, key: kb, iv, ciphertext: bytes(sealed) },
              bytes(opened)
            )
          }
        }
      }
      const badKey = runExit(Cipher.key(alg, new Uint8Array(alg.keyLength === 16 ? 15 : 16)))
      add(
        "cipher.key",
        `${name}:bad-len`,
        { alg: name, key: Array.from({ length: alg.keyLength === 16 ? 15 : 16 }, () => 1) },
        badKey.raised ? { raised: true } : { ok: true }
      )
      const goodKey = await Effect.runPromise(Cipher.key(alg, new Uint8Array(alg.keyLength).fill(3)))
      const badIv = await Effect.runPromise(
        Effect.exit(
          Effect.gen(function* () {
            const cipher = yield* Cipher.Cipher
            return yield* cipher.encrypt(goodKey, enc.encode("x"), { iv: new Uint8Array(15) })
          }).pipe(Effect.provide(cipherLayer))
        )
      )
      add(
        "cipher.encrypt",
        `${name}:bad-iv`,
        {
          alg: name,
          key: Array.from({ length: alg.keyLength }, () => 3),
          iv: Array.from({ length: 15 }, () => 0),
          plaintext: bytes(enc.encode("x"))
        },
        badIv._tag === "Failure" ? { raised: true } : bytes(badIv.value)
      )
      if (alg.mode === "AES-CBC") {
        const badCt = await Effect.runPromise(
          Effect.exit(
            Effect.gen(function* () {
              const cipher = yield* Cipher.Cipher
              return yield* cipher.decrypt(goodKey, new Uint8Array(15), { iv: new Uint8Array(16) })
            }).pipe(Effect.provide(cipherLayer))
          )
        )
        add(
          "cipher.decrypt",
          `${name}:bad-len`,
          {
            alg: name,
            key: Array.from({ length: alg.keyLength }, () => 3),
            iv: Array.from({ length: 16 }, () => 0),
            ciphertext: Array.from({ length: 15 }, () => 1)
          },
          badCt._tag === "Failure" ? { raised: true } : bytes(badCt.value)
        )
      }
    }

    // ---- Kdf.derive: HKDF / PBKDF2 are deterministic for a fixed secret/salt/info
    const Kdf = await load("crypto/Kdf")
    const kdfNamed = [
      ["hkdfSha1", Kdf.hkdfSha1],
      ["hkdfSha256", Kdf.hkdfSha256],
      ["hkdfSha384", Kdf.hkdfSha384],
      ["hkdfSha512", Kdf.hkdfSha512],
      ["pbkdf2Sha256", Kdf.pbkdf2Sha256]
    ]
    for (const [name, alg] of kdfNamed) {
      const outMeta = { name: alg.name, hash: alg.hash.name }
      if (alg.iterations !== undefined) outMeta.iterations = alg.iterations
      add("kdf.alg", name, { alg: name }, outMeta)
    }
    const kdfLayer = Kdf.layerWebCrypto
    const hkdfAlgs = [
      ["hkdfSha1", Kdf.hkdfSha1],
      ["hkdfSha256", Kdf.hkdfSha256],
      ["hkdfSha384", Kdf.hkdfSha384],
      ["hkdfSha512", Kdf.hkdfSha512]
    ]
    const kdfSecrets = [
      Array.from({ length: 16 }, () => 1),
      Array.from({ length: 32 }, (_, i) => (i * 13 + 7) & 255)
    ]
    const kdfSalts = [
      [],
      Array.from({ length: 16 }, () => 2)
    ]
    const kdfInfos = [undefined, Array.from(enc.encode("encryption"))]
    for (const [name, alg] of hkdfAlgs) {
      for (let si = 0; si < kdfSecrets.length; si++) {
        for (let ti = 0; ti < kdfSalts.length; ti++) {
          for (let ii = 0; ii < kdfInfos.length; ii++) {
            const secret = kdfSecrets[si]
            const salt = kdfSalts[ti]
            const info = kdfInfos[ii]
            for (const length of [...new Set([16, 32, alg.hash.outputLength])]) {
              if (si > 0 && ti > 0 && ii > 0 && length !== 32) continue
              const options = { salt: new Uint8Array(salt), length }
              if (info) options.info = new Uint8Array(info)
              const derived = await Effect.runPromise(
                Effect.gen(function* () {
                  const kdf = yield* Kdf.Kdf
                  return yield* kdf.derive(alg, new Uint8Array(secret), options)
                }).pipe(Effect.provide(kdfLayer))
              )
              const input = { alg: name, secret, salt, length }
              if (info) input.info = info
              add("kdf.derive", `${name}:s${si}:salt${ti}:info${ii}:l${length}`, input, bytes(derived))
            }
          }
        }
      }
    }
    // PBKDF2: use the generic constructor with a small iteration count (the
    // named pbkdf2Sha256 is 600,000 iterations; only its metadata is recorded).
    const pbkdf2Algs = [
      ["pbkdf2Sha1", Kdf.pbkdf2({ hash: Digest.sha1, iterations: 10 })],
      ["pbkdf2Sha256", Kdf.pbkdf2({ hash: Digest.sha256, iterations: 10 })],
      ["pbkdf2Sha384", Kdf.pbkdf2({ hash: Digest.sha384, iterations: 10 })],
      ["pbkdf2Sha512", Kdf.pbkdf2({ hash: Digest.sha512, iterations: 10 })]
    ]
    for (const [name, alg] of pbkdf2Algs) {
      for (const [si, secret] of kdfSecrets.entries()) {
        for (const [ti, salt] of kdfSalts.entries()) {
          if (salt.length === 0) continue
          const length = 32
          const derived = await Effect.runPromise(
            Effect.gen(function* () {
              const kdf = yield* Kdf.Kdf
              return yield* kdf.derive(alg, new Uint8Array(secret), { salt: new Uint8Array(salt), length })
            }).pipe(Effect.provide(kdfLayer))
          )
          add(
            "kdf.derive",
            `${name}:i${alg.iterations}:s${si}:salt${ti}:l${length}`,
            { alg: name, iterations: alg.iterations, secret, salt, length },
            bytes(derived)
          )
        }
      }
    }
    const kdfErrs = [
      [
        "hkdfSha256",
        Kdf.hkdfSha256,
        { salt: new Uint8Array(16), length: 0 },
        { alg: "hkdfSha256", secret: kdfSecrets[0], salt: Array.from({ length: 16 }, () => 2), length: 0 }
      ],
      [
        "hkdfMd5",
        Kdf.hkdf(Digest.md5),
        { salt: new Uint8Array(16), length: 16 },
        { alg: "hkdfMd5", secret: kdfSecrets[0], salt: Array.from({ length: 16 }, () => 2), length: 16 }
      ],
      [
        "pbkdf2Md5",
        Kdf.pbkdf2({ hash: Digest.md5, iterations: 10 }),
        { salt: new Uint8Array(16), length: 16 },
        { alg: "pbkdf2Md5", iterations: 10, secret: kdfSecrets[0], salt: Array.from({ length: 16 }, () => 2), length: 16 }
      ],
      [
        "pbkdf2Sha256",
        Kdf.pbkdf2({ hash: Digest.sha256, iterations: 10 }),
        { salt: new Uint8Array(16), length: 16, info: new Uint8Array([1]) },
        { alg: "pbkdf2Sha256", iterations: 10, secret: kdfSecrets[0], salt: Array.from({ length: 16 }, () => 2), length: 16, info: [1] }
      ],
      [
        "pbkdf2Sha256",
        Kdf.pbkdf2({ hash: Digest.sha256, iterations: 0 }),
        { salt: new Uint8Array(16), length: 16 },
        { alg: "pbkdf2Sha256", iterations: 0, secret: kdfSecrets[0], salt: Array.from({ length: 16 }, () => 2), length: 16 }
      ]
    ]
    for (let i = 0; i < kdfErrs.length; i++) {
      const [name, alg, options, input] = kdfErrs[i]
      const ex = await Effect.runPromise(
        Effect.exit(
          Effect.gen(function* () {
            const kdf = yield* Kdf.Kdf
            return yield* kdf.derive(alg, new Uint8Array(kdfSecrets[0]), options)
          }).pipe(Effect.provide(kdfLayer))
        )
      )
      add("kdf.derive", `${name}:err${i}`, input, ex._tag === "Failure" ? { raised: true } : bytes(ex.value))
    }

    // ---- AES-KW wrap/unwrap (RFC 3394) is deterministic; RSA-OAEP wrap is not
    const KeyWrap = await load("crypto/KeyWrap")
    const kwLayer = KeyWrap.layerWebCrypto.pipe(Layer.provide(SecureRandom.layerWebCrypto))
    const kwAlgs = [
      ["aes128Kw", KeyWrap.aes128Kw],
      ["aes256Kw", KeyWrap.aes256Kw]
    ]
    for (const [name, alg] of kwAlgs) {
      add("keywrap.alg", name, { alg: name }, { name: alg.name, keyLength: alg.keyLength })
    }
    const aes128KeyBytes = Array.from({ length: 16 }, () => 9)
    const aes256KeyBytes = Array.from({ length: 32 }, () => 8)
    const macKeyBytes = Array.from({ length: 32 }, () => 7)
    const targets = [
      ["aes128Gcm", await Effect.runPromise(Aead.key(Aead.aes128Gcm, new Uint8Array(aes128KeyBytes))), aes128KeyBytes, Aead.aes128Gcm],
      ["aes256Gcm", await Effect.runPromise(Aead.key(Aead.aes256Gcm, new Uint8Array(aes256KeyBytes))), aes256KeyBytes, Aead.aes256Gcm],
      ["hmacSha256", await Effect.runPromise(Mac.key(Mac.hmacSha256, new Uint8Array(macKeyBytes))), macKeyBytes, Mac.hmacSha256]
    ]
    for (const [name, alg] of kwAlgs) {
      const kekBytes = Array.from({ length: alg.keyLength }, (_, i) => (i * 19 + 1) & 255)
      const kek = await Effect.runPromise(KeyWrap.key(alg, new Uint8Array(kekBytes)))
      const badKek = runExit(KeyWrap.key(alg, new Uint8Array(alg.keyLength === 16 ? 15 : 16)))
      add(
        "keywrap.key",
        `${name}:bad-len`,
        { alg: name, key: Array.from({ length: alg.keyLength === 16 ? 15 : 16 }, () => 1) },
        badKek.raised ? { raised: true } : { ok: true }
      )
      for (const [tName, tKey, tBytes, tAlg] of targets) {
        const wrapped = await Effect.runPromise(
          Effect.gen(function* () {
            const kw = yield* KeyWrap.KeyWrap
            return yield* kw.wrap(kek, tKey)
          }).pipe(Effect.provide(kwLayer))
        )
        add(
          "keywrap.wrap",
          `${name}:${tName}`,
          { alg: name, kek: kekBytes, targetAlg: tName, targetKey: tBytes },
          bytes(wrapped)
        )
        const unwrapped = await Effect.runPromise(
          Effect.gen(function* () {
            const kw = yield* KeyWrap.KeyWrap
            return yield* kw.unwrap(kek, tAlg, wrapped)
          }).pipe(Effect.provide(kwLayer))
        )
        const unwrappedBytes = tName.startsWith("hmac")
          ? await Effect.runPromise(Mac.toBytes(unwrapped))
          : await Effect.runPromise(Aead.toBytes(unwrapped))
        add(
          "keywrap.unwrap",
          `${name}:${tName}`,
          { alg: name, kek: kekBytes, targetAlg: tName, wrapped: bytes(wrapped) },
          { algorithm: tName, key: bytes(unwrappedBytes) }
        )
        const tampered = new Uint8Array(wrapped)
        tampered[tampered.length - 1] ^= 0xff
        const decBad = await Effect.runPromise(
          Effect.exit(
            Effect.gen(function* () {
              const kw = yield* KeyWrap.KeyWrap
              return yield* kw.unwrap(kek, tAlg, tampered)
            }).pipe(Effect.provide(kwLayer))
          )
        )
        add(
          "keywrap.unwrap",
          `${name}:${tName}:tampered`,
          { alg: name, kek: kekBytes, targetAlg: tName, wrapped: bytes(tampered) },
          decBad._tag === "Failure" ? { raised: true } : { algorithm: tName, key: [] }
        )
      }
      // AES-KW rejects a key that is not a multiple of 8 bytes or shorter than 16
      const shortMac = await Effect.runPromise(Mac.key(Mac.hmacSha256, new Uint8Array([1, 2, 3, 4, 5, 6, 7, 8])))
      const shortWrap = await Effect.runPromise(
        Effect.exit(
          Effect.gen(function* () {
            const kw = yield* KeyWrap.KeyWrap
            return yield* kw.wrap(kek, shortMac)
          }).pipe(Effect.provide(kwLayer))
        )
      )
      add(
        "keywrap.wrap",
        `${name}:short-mac`,
        { alg: name, kek: kekBytes, targetAlg: "hmacSha256", targetKey: [1, 2, 3, 4, 5, 6, 7, 8] },
        shortWrap._tag === "Failure" ? { raised: true } : bytes(shortWrap.value)
      )
    }


    return out
  }
}

