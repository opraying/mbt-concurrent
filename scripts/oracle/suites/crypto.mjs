// Crypto: Digest.digestHex, Password.decode/encode PHC strings, and Mac.sign
// with fixed keys. Recorded from Effect 4.2.0; errors compare as {raised: true}.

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

    return out
  }
}
