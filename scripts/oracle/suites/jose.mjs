// Jose: JWK parse/stringify/thumbprint, JWS HMAC sign, JWT HMAC sign, and
// JWE dir/A256GCM encrypt/decrypt with a seeded SecureRandom (fixed IV
// stream). Recorded from Effect 4.2.0; errors compare as {raised: true}.

export const suite = {
  name: "jose",
  pkg: "Jose",
  async cases({ load }) {
    const Effect = await load("Effect")
    const Layer = await load("Layer")
    const Schema = await load("Schema")
    const Redacted = await load("Redacted")
    const Jwk = await load("jose/Jwk")
    const Jws = await load("jose/Jws")
    const Jwt = await load("jose/Jwt")
    const Digest = await load("crypto/Digest")
    const Mac = await load("crypto/Mac")
    const SecureRandom = await load("crypto/SecureRandom")
    const cryptoLayer = Layer.mergeAll(
      Digest.layerWebCrypto,
      Mac.layerWebCrypto.pipe(Layer.provide(SecureRandom.layerWebCrypto)),
      SecureRandom.layerWebCrypto
    )
    const out = []
    const add = (op, id, input, value, tags) =>
      out.push({ id: `${op}/${id}`, op, tags, in: input, out: value })
    const enc = new TextEncoder()
    const b64url = (u8) =>
      Buffer.from(u8)
        .toString("base64")
        .replace(/=+$/, "")
        .replace(/\+/g, "-")
        .replace(/\//g, "_")
    const runExit = async (eff) => {
      try {
        return { ok: true, value: await Effect.runPromise(eff.pipe(Effect.provide(cryptoLayer))) }
      } catch {
        return { raised: true }
      }
    }

    // ---- JWK parse / stringify / thumbprint
    const jwks = [
      { kty: "oct", k: "AyM1SysPpbyDfgZld3umj1qzKObwVMkoqQ-EstJQLr_T-1qS0gZH75aKtMN3Yj0" },
      { kty: "oct", k: "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09o", kid: "k1", alg: "HS256", use: "sig" },
      { kty: "oct", k: "AQgPFh0kKzI5QEdOVVxjag" },
      {
        kty: "EC",
        crv: "P-256",
        x: "MKBCTNIcKUSDii11ySs3526iDZ8AiTo7Tu6KPAqv7D4",
        y: "4Etl6SRW2YiLUrN5vfvVHuhp7x8PxltmWWlbbM4IFyM"
      },
      {
        kty: "EC",
        crv: "P-256",
        x: "MKBCTNIcKUSDii11ySs3526iDZ8AiTo7Tu6KPAqv7D4",
        y: "4Etl6SRW2YiLUrN5vfvVHuhp7x8PxltmWWlbbM4IFyM",
        d: "870MB6gfuTJ4HtUnUvYMyJpr5eUZNP4Bk43bVdj3eAE",
        kid: "ec1"
      },
      {
        kty: "OKP",
        crv: "Ed25519",
        x: "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo"
      },
      {
        kty: "RSA",
        n: "0vx7agoebGcQSuuPiLJXZptN9nndrQmbXEps2aiAFbWhM78LhWx4cbbfAAtVT86zwu1RK7aPFFxuhDR1L6tSoc_BJECPebWKRXjBZCiFV4n3oknjhMstn64tZ_2W-5JsGY4Hc5n9yBXArwl93lqt7_RN5w6Cf0h4QyQ5v-65YGjQR0_FDW2QvzqY368QQMicAtaSqzs8KJZgnYb9c7d0zgdAZHzu6qMQvRL5hajrn1n91CbOpbISD08qNLyrdkt-bFTWhAI4vMQFh6WeZu0fM4lFd2NcRwr3XPksINHaQ-G_xBniIqbw0Ls1jF44-csFCur-kEgU8awapJzKnqDKgw",
        e: "AQAB"
      },
      { kty: "oct" },
      { kty: "oct", k: "" },
      { kty: "EC", crv: "P-256", x: "AA", y: "AA" },
      "not-json",
      "{",
      "null",
      "[]",
      '{"kty":"oct","k":"AQgPFh0kKzI5QEdOVVxjag"}'
    ]
    for (let ji = 0; ji < jwks.length; ji++) {
      const item = jwks[ji]
      const text = typeof item === "string" ? item : JSON.stringify(item)
      const id = `${ji}:${JSON.stringify(text).slice(0, 60)}`
      let parsed
      try {
        parsed = typeof item === "string" ? JSON.parse(item) : item
      } catch {
        add("jwk.parse", id, text, { raised: true })
        continue
      }
      // Effect Schema decode via Jwk modules: use thumbprint as a parse gate for structured JWKs
      const tp = await runExit(Jwk.thumbprint(parsed))
      if (tp.raised) {
        add("jwk.thumbprint", id, parsed, { raised: true })
      } else {
        add("jwk.thumbprint", id, parsed, tp.value)
        const tp384 = await runExit(Jwk.thumbprint(parsed, Digest.sha384))
        const tp512 = await runExit(Jwk.thumbprint(parsed, Digest.sha512))
        add("jwk.thumbprint.sha384", id, parsed, tp384.raised ? { raised: true } : tp384.value)
        add("jwk.thumbprint.sha512", id, parsed, tp512.raised ? { raised: true } : tp512.value)
        const uri = await runExit(Jwk.thumbprintUri(parsed))
        add("jwk.thumbprintUri", id, parsed, uri.raised ? { raised: true } : uri.value)
      }
    }

    // ---- JWS HMAC sign
    const payloads = ["", "hi", '{"sub":"a"}', '{"sub":"alice","n":1}', "x".repeat(100)]
    const algs = [
      ["HS256", 32],
      ["HS384", 48],
      ["HS512", 64]
    ]
    for (const [alg, len] of algs) {
      const keyBytes = new Uint8Array(len).fill(7)
      const key = await Effect.runPromise(Jwk.importSecret(Redacted.make({ kty: "oct", k: b64url(keyBytes), kid: `k-${alg}`, alg, use: "sig" }), alg).pipe(Effect.provide(cryptoLayer)))
      for (const p of payloads) {
        const token = Redacted.value(await Effect.runPromise(Jws.sign(enc.encode(p), key).pipe(Effect.provide(cryptoLayer))))
        add("jws.sign", `${alg}:${JSON.stringify(p)}`, { alg, key: Array.from(keyBytes), kid: `k-${alg}`, payload: p }, token)
        const verified = await runExit(Jws.verify(token, key))
        add(
          "jws.verify",
          `${alg}:${JSON.stringify(p)}`,
          { token, alg, key: Array.from(keyBytes), kid: `k-${alg}` },
          verified.raised
            ? { raised: true }
            : { payload: new TextDecoder().decode(verified.value.payload), alg: verified.value.protectedHeader.alg, kid: verified.value.protectedHeader.kid }
        )
      }
      // truncated / garbled token
      const good = Redacted.value(await Effect.runPromise(Jws.sign(enc.encode("ok"), key).pipe(Effect.provide(cryptoLayer))))
      for (const bad of [good.slice(0, 10), good + "x", "a.b.c", "", "..."]) {
        const v = await runExit(Jws.verify(bad, key))
        add("jws.verify", `${alg}:bad:${JSON.stringify(bad).slice(0, 40)}`, { token: bad, alg, key: Array.from(keyBytes), kid: `k-${alg}` }, v.raised ? { raised: true } : { ok: true })
      }
    }

    // ---- JWT HMAC sign
    const claimsList = [
      { sub: "alice", n: 1 },
      { sub: "bob" },
      { sub: "a", aud: "web", iss: "https://issuer.example" },
      {}
    ]
    for (const [alg, len] of algs) {
      const keyBytes = new Uint8Array(len).fill(9)
      const key = await Effect.runPromise(Jwk.importSecret(Redacted.make({ kty: "oct", k: b64url(keyBytes), kid: `jwt-${alg}`, alg, use: "sig" }), alg).pipe(Effect.provide(cryptoLayer)))
      for (const claims of claimsList) {
        const token = Redacted.value(await Effect.runPromise(
          Jwt.sign(Schema.Unknown, claims, key, { typ: "JWT" }).pipe(Effect.provide(cryptoLayer))
        ))
        add(
          "jwt.sign",
          `${alg}:${JSON.stringify(claims)}`,
          { alg, key: Array.from(keyBytes), kid: `jwt-${alg}`, claims },
          token
        )
      }
    }


    // ---- JWE dir/A256GCM with seeded SecureRandom (deterministic IV)
    // Effect 4.2.0's jose/Jwe only exposes dir + A256GCM. encrypt draws a
    // 12-byte IV from SecureRandom; SecureRandom.make pins that stream.
    // Other key-management algs (AES-KW, PBES2, ECDH-ES, RSA-OAEP) exist in
    // our MoonBit port but have no Effect 4.2.0 oracle surface here.
    const Jwe = await load("jose/Jwe")
    const Aead = await load("crypto/Aead")
    const makeSeeded = (start = 0) => {
      let seq = start
      return SecureRandom.make((size) => {
        const u8 = new Uint8Array(size)
        for (let i = 0; i < size; i++) u8[i] = (seq + i) & 255
        seq += size
        return u8
      })
    }
    const jweLayer = (seeded) =>
      Aead.layerWebCrypto.pipe(Layer.provideMerge(Layer.succeed(SecureRandom.SecureRandom, seeded)))
    const jweRun = async (eff, layer) => {
      try {
        return { ok: true, value: await Effect.runPromise(eff.pipe(Effect.provide(layer))) }
      } catch {
        return { raised: true }
      }
    }
    const jwePlaintexts = ["", "hi", "private message", '{"a":1}', "x".repeat(50), "😀"]
    const jweKeys = [
      Array.from({ length: 32 }, () => 7),
      Array.from({ length: 32 }, () => 0),
      Array.from({ length: 32 }, (_, i) => (i * 3 + 1) & 255)
    ]
    for (let ki = 0; ki < jweKeys.length; ki++) {
      const keyBytes = new Uint8Array(jweKeys[ki])
      const kid = `jwe-${ki}`
      // import once under a throwaway layer (dir import does not draw random)
      const key = await Effect.runPromise(
        Jwk.importSecret(
          Redacted.make({ kty: "oct", k: b64url(keyBytes), kid, alg: "dir" }),
          "dir"
        ).pipe(Effect.provide(jweLayer(makeSeeded(0))))
      )
      for (const p of jwePlaintexts) {
        for (const seedStart of [0, 16, 200]) {
          const layer = jweLayer(makeSeeded(seedStart))
          const token = Redacted.value(
            await Effect.runPromise(
              Jwe.encrypt(enc.encode(p), key, { kid, typ: "JWE" }).pipe(Effect.provide(layer))
            )
          )
          add(
            "jwe.encrypt",
            `dir:k${ki}:s${seedStart}:${JSON.stringify(p)}`,
            { alg: "dir", enc: "A256GCM", key: Array.from(keyBytes), kid, plaintext: p, seedStart },
            token
          )
          const decLayer = jweLayer(makeSeeded(0))
          const dec = await jweRun(Jwe.decrypt(token, key), decLayer)
          add(
            "jwe.decrypt",
            `dir:k${ki}:s${seedStart}:${JSON.stringify(p)}`,
            { token, key: Array.from(keyBytes), kid },
            dec.raised
              ? { raised: true }
              : {
                  plaintext: new TextDecoder().decode(dec.value.plaintext),
                  alg: dec.value.protectedHeader.alg,
                  enc: dec.value.protectedHeader.enc,
                  kid: dec.value.protectedHeader.kid ?? null,
                  typ: dec.value.protectedHeader.typ ?? null
                }
          )
        }
      }
      const good = Redacted.value(
        await Effect.runPromise(Jwe.encrypt(enc.encode("ok"), key).pipe(Effect.provide(jweLayer(makeSeeded(1)))))
      )
      const parts = good.split(".")
      const flipped = parts.slice()
      flipped[4] = flipped[4].slice(0, -1) + (flipped[4].slice(-1) === "A" ? "B" : "A")
      const badTokens = [good.slice(0, 10), good + "x", "a.b.c.d.e", "", "...", flipped.join(".")]
      for (let bi = 0; bi < badTokens.length; bi++) {
        const tok = badTokens[bi]
        const v = await jweRun(Jwe.decrypt(tok, key), jweLayer(makeSeeded(0)))
        add(
          "jwe.decrypt",
          `dir:k${ki}:bad:${bi}`,
          { token: tok, key: Array.from(keyBytes), kid },
          v.raised ? { raised: true } : { ok: true }
        )
      }
    }

    // ---- JWKS key sets and local key selection (live Effect 4.2.0)
    {
      const Jwks = await load("jose/Jwks")
      const ec = {
        kty: "EC",
        crv: "P-256",
        x: "MKBCTNIcKUSDii11ySs3526iDZ8AiTo7Tu6KPAqv7D4",
        y: "4Etl6SRW2YiLUrN5vfvVHuhp7x8PxltmWWlbbM4IFyM",
        kid: "ec-1"
      }
      const rsa = {
        kty: "RSA",
        n: "0vx7agoebGcQSuuPiLJXZptN9nndrQmbXEps2aiAFbWhM78LhWx4cbbfAAtVT86zwu1RK7aPFFxuhDR1L6tSoc_BJECPebWKRXjBZCiFV4n3oknjhMstn64tZ_2W-5JsGY4Hc5n9yBXArwl93lqt7_RN5w6Cf0h4QyQ5v-65YGjQR0_FDW2QvzqY368QQMicAtaSqzs8KJZgnYb9c7d0zgdAZHzu6qMQvRL5hajrn1n91CbOpbISD08qNLyrdkt-bFTWhAI4vMQFh6WeZu0fM4lFd2NcRwr3XPksINHaQ-G_xBniIqbw0Ls1jF44-csFCur-kEgU8awapJzKnqDKgw",
        e: "AQAB",
        kid: "rsa-1"
      }
      const ed = { kty: "OKP", crv: "Ed25519", x: "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo", kid: "ed-1" }
      const summary = (k) => ({ kty: k.kty, kid: k.kid ?? null, crv: k.crv ?? null, alg: k.alg ?? null, use: k.use ?? null })
      const decodeSet = async (doc) => {
        const exit = await Effect.runPromiseExit(Schema.decodeUnknownEffect(Jwks.KeySet)(doc))
        return exit._tag === "Success" ? exit.value : undefined
      }
      const parseCases = [
        ["mixed", { keys: [ec, rsa, ed] }],
        ["empty", { keys: [] }],
        ["oct_rejected", { keys: [{ kty: "oct", k: "AAAA" }] }],
        ["private_ec_rejected", { keys: [{ ...ec, d: "870MB6gfuTJ4HtUnUvYMyJpr5eUZNP4Bk43bVdj3eAE" }] }],
        ["keys_not_array", { keys: {} }],
        ["missing_keys", {}],
        ["unsupported_ed448_missing_x", { keys: [{ kty: "OKP", crv: "Ed448" }] }],
        ["unsupported_secp256k1_bad_x", { keys: [{ kty: "EC", crv: "secp256k1", x: "!!", y: ec.y }] }],
        ["unknown_kty", { keys: [{ kty: "foo", kid: "f" }] }],
        ["ec_missing_crv", { keys: [{ kty: "EC", x: ec.x, y: ec.y }] }],
        ["ec_missing_y", { keys: [{ kty: "EC", crv: "P-256", x: ec.x }] }],
        ["key_ops_duplicates", { keys: [{ ...ec, key_ops: ["verify", "verify"] }] }],
        ["ec_empty_x", { keys: [{ ...ec, x: "" }] }]
      ]
      for (const [id, doc] of parseCases) {
        const ks = await decodeSet(doc)
        add("jwks.parse", id, doc, ks === undefined ? { raised: true } : { keys: ks.keys.map(summary) })
      }
      const resolveCases = [
        ["ec", [ec], "ES256"],
        ["ec_by_kid", [ec, rsa], "ES256", "ec-1"],
        ["kid_not_found", [ec], "ES256", "nope"],
        ["ambiguous", [ec, { ...ec, kid: "ec-2" }], "ES256"],
        ["ambiguous_resolved_by_kid", [ec, { ...ec, kid: "ec-2" }], "ES256", "ec-2"],
        ["use_enc", [{ ...ec, use: "enc" }], "ES256"],
        ["alg_mismatch", [{ ...ec, alg: "ES384" }], "ES256"],
        ["key_ops_sign_only", [{ ...ec, key_ops: ["sign"] }], "ES256"],
        ["key_ops_verify", [{ ...ec, key_ops: ["verify"] }], "ES256"],
        ["rsa_ps256", [rsa], "PS256"],
        ["eddsa", [ed, ec], "EdDSA"],
        ["curve_mismatch", [ec], "ES384"],
        ["symmetric_hs256", [ec], "HS256"],
        ["empty_set", [], "ES256"],
        ["unsupported_curve_kept", [{ kty: "OKP", crv: "Ed448", x: "abc" }, ec], "ES256"],
        ["ec_empty_x", [{ ...ec, x: "" }], "ES256"],
        ["key_ops_duplicates", [{ ...ec, key_ops: ["verify", "verify"] }], "ES256"],
      ]
      for (const [id, keys, algorithm, kid] of resolveCases) {
        const input = kid === undefined ? { keys, algorithm } : { keys, algorithm, kid }
        const ks = await decodeSet({ keys })
        let value
        if (ks === undefined) value = { raised: true }
        else {
          try {
            const jwks = await Effect.runPromise(Jwks.makeLocal(ks))
            const exit = await Effect.runPromiseExit(
              jwks.resolve(kid === undefined ? { algorithm } : { algorithm, kid }).pipe(Effect.provide(cryptoLayer))
            )
            value = exit._tag === "Success"
              ? { kid: exit.value.kid ?? null, alg: exit.value.algorithm }
              : { raised: true }
          } catch {
            value = { raised: true }
          }
        }
        add("jwks.resolve", id, input, value)
      }
    }

    // ---- Extended RFC 7638 JWK thumbprint edge cases (private fields ignored, extra members ignored, P-384/P-521/Ed25519 priv)
    {
      const extraJwks = [
        [
          "ec_p256_extra_members",
          {
            kty: "EC",
            crv: "P-256",
            x: "MKBCTNIcKUSDii11ySs3526iDZ8AiTo7Tu6KPAqv7D4",
            y: "4Etl6SRW2YiLUrN5vfvVHuhp7x8PxltmWWlbbM4IFyM",
            kid: "ignored-kid",
            alg: "ES256",
            use: "sig",
            key_ops: ["verify"]
          }
        ],
        [
          "ec_p384",
          {
            kty: "EC",
            crv: "P-384",
            x: "lInTxl8fjLKp_UCrxI0WDklahi-7-_6JbtiHjiUWRvOYBIa0wQ1Y6_T3t5m7b2u_",
            y: "y6N1IC-2mXxHreETBW7K3mBJTbvlbhjp5kgapXBOWmIWkhjHZhKCuvHBgs4_H234"
          }
        ],
        [
          "okp_ed25519_priv",
          {
            kty: "OKP",
            crv: "Ed25519",
            x: "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo",
            d: "nWGxne_9WmC6hEr0kuwsxERJxWl7MmkZcDusAxyuf2A",
            kid: "ed-priv"
          }
        ],
        ["rsa_missing_e", { kty: "RSA", n: "AQAB" }],
        ["okp_missing_x", { kty: "OKP", crv: "Ed25519" }],
        ["unknown_kty", { kty: "unknown", k: "AAAA" }]
      ]
      for (const [id, parsed] of extraJwks) {
        const tp = await runExit(Jwk.thumbprint(parsed))
        add("jwk.thumbprint", `ext:${id}`, parsed, tp.raised ? { raised: true } : tp.value)
        if (!tp.raised) {
          const uri = await runExit(Jwk.thumbprintUri(parsed))
          add("jwk.thumbprintUri", `ext:${id}`, parsed, uri.raised ? { raised: true } : uri.value)
        }
      }
    }

    // ---- JWS security & wire edge cases (alg:none, alg mismatch, crit, b64, strict base64url padding, segments)
    {
      const crypto = await import("node:crypto")
      const hs256Bytes = new Uint8Array(32).fill(11)
      const hs384Bytes = new Uint8Array(48).fill(11)
      const hs256Key = await Effect.runPromise(
        Jwk.importSecret(
          Redacted.make({ kty: "oct", k: b64url(hs256Bytes), kid: "sec-256", alg: "HS256", use: "sig" }),
          "HS256"
        ).pipe(Effect.provide(cryptoLayer))
      )
      const hs384Key = await Effect.runPromise(
        Jwk.importSecret(
          Redacted.make({ kty: "oct", k: b64url(hs384Bytes), kid: "sec-384", alg: "HS384", use: "sig" }),
          "HS384"
        ).pipe(Effect.provide(cryptoLayer))
      )
      const signRawHs256 = (hdrObj, payloadStr) => {
        const h = b64url(enc.encode(JSON.stringify(hdrObj)))
        const p = b64url(enc.encode(payloadStr))
        const sig = crypto.createHmac("sha256", hs256Bytes).update(`${h}.${p}`).digest()
        return `${h}.${p}.${b64url(sig)}`
      }
      const validHs256 = signRawHs256({ alg: "HS256", kid: "sec-256" }, "hello")
      const validHs384 = Redacted.value(
        await Effect.runPromise(Jws.sign(enc.encode("hello"), hs384Key).pipe(Effect.provide(cryptoLayer)))
      )
      const [vh, vp, vs] = validHs256.split(".")
      const secTokens = [
        ["alg_none_empty_sig", `${b64url(enc.encode('{"alg":"none"}'))}.${vp}.`],
        ["alg_none_with_sig", signRawHs256({ alg: "none" }, "hello")],
        ["alg_mismatch_hs384_token", validHs384],
        ["alg_mismatch_header_hs384", signRawHs256({ alg: "HS384" }, "hello")],
        ["crit_nonempty", signRawHs256({ alg: "HS256", crit: ["x-ext"], "x-ext": true }, "hello")],
        ["crit_empty_array", signRawHs256({ alg: "HS256", crit: [] }, "hello")],
        ["b64_false", signRawHs256({ alg: "HS256", b64: false }, "hello")],
        ["b64_true", signRawHs256({ alg: "HS256", b64: true }, "hello")],
        ["pad_header", `${vh}=.${vp}.${vs}`],
        ["pad_payload", `${vh}.${vp}=.${vs}`],
        ["pad_sig", `${vh}.${vp}.${vs}=`],
        ["non_b64url_plus", `${vh}.${vp}+${vs.slice(1)}`],
        ["whitespace_in_token", ` ${validHs256}`],
        ["newline_in_token", `${validHs256}\n`],
        ["two_segments", `${vh}.${vp}`],
        ["four_segments", `${vh}.${vp}.${vs}.extra`],
        ["empty_sig", `${vh}.${vp}.`],
        ["empty_payload_valid_sig", signRawHs256({ alg: "HS256", kid: "sec-256" }, "")],
        ["non_object_header", `${b64url(enc.encode("[]"))}.${vp}.${vs}`]
      ]
      for (const [id, tok] of secTokens) {
        const v = await runExit(Jws.verify(tok, hs256Key))
        add(
          "jws.verify",
          `sec:${id}`,
          { token: tok, alg: "HS256", key: Array.from(hs256Bytes), kid: "sec-256" },
          v.raised
            ? { raised: true }
            : {
                payload: new TextDecoder().decode(v.value.payload),
                alg: v.value.protectedHeader.alg,
                kid: v.value.protectedHeader.kid ?? null
              }
        )
      }
    }

    // ---- JWT verify (pinned Clock: exp/nbf/iat boundaries, clockTolerance, maxTokenAge, iss/aud/sub/typ/requiredClaims)
    {
      const Clock = await load("Clock")
      const nowSec = 1700000000
      const nowMs = nowSec * 1000
      const fixedClock = {
        currentTimeMillis: Effect.succeed(nowMs),
        currentTimeNanos: Effect.succeed(BigInt(nowMs) * 1000000n),
        currentTimeMillisUnsafe: () => nowMs,
        currentTimeNanosUnsafe: () => BigInt(nowMs) * 1000000n,
        monotonicTimeNanos: Effect.succeed(0n),
        monotonicTimeNanosUnsafe: () => 0n,
        sleep: () => Effect.void
      }
      const jwtLayer = Layer.mergeAll(cryptoLayer, Layer.succeed(Clock.Clock, fixedClock))
      const runJwt = async (eff) => {
        try {
          return { ok: true, value: await Effect.runPromise(eff.pipe(Effect.provide(jwtLayer))) }
        } catch {
          return { raised: true }
        }
      }
      const keyBytes = new Uint8Array(32).fill(13)
      const key = await Effect.runPromise(
        Jwk.importSecret(
          Redacted.make({ kty: "oct", k: b64url(keyBytes), kid: "jwt-v", alg: "HS256", use: "sig" }),
          "HS256"
        ).pipe(Effect.provide(jwtLayer))
      )
      const signJwt = async (claims, header = { typ: "JWT" }) =>
        Redacted.value(
          await Effect.runPromise(Jwt.sign(Schema.Unknown, claims, key, header).pipe(Effect.provide(jwtLayer)))
        )

      const jwtCases = [
        // exp boundaries
        ["exp_future", { sub: "u1", exp: nowSec + 1 }, { typ: "JWT" }, {}],
        ["exp_exact_now", { sub: "u1", exp: nowSec }, { typ: "JWT" }, {}],
        ["exp_past_1s", { sub: "u1", exp: nowSec - 1 }, { typ: "JWT" }, {}],
        ["exp_past_5s_tol_5s", { sub: "u1", exp: nowSec - 5 }, { typ: "JWT" }, { clockTolerance: 5000 }],
        ["exp_past_5s_tol_6s", { sub: "u1", exp: nowSec - 5 }, { typ: "JWT" }, { clockTolerance: 6000 }],
        ["exp_past_5s_tol_4s", { sub: "u1", exp: nowSec - 5 }, { typ: "JWT" }, { clockTolerance: 4000 }],
        // nbf boundaries
        ["nbf_past", { sub: "u1", nbf: nowSec - 1 }, { typ: "JWT" }, {}],
        ["nbf_exact_now", { sub: "u1", nbf: nowSec }, { typ: "JWT" }, {}],
        ["nbf_future_1s", { sub: "u1", nbf: nowSec + 1 }, { typ: "JWT" }, {}],
        ["nbf_future_5s_tol_5s", { sub: "u1", nbf: nowSec + 5 }, { typ: "JWT" }, { clockTolerance: 5000 }],
        ["nbf_future_5s_tol_4s", { sub: "u1", nbf: nowSec + 5 }, { typ: "JWT" }, { clockTolerance: 4000 }],
        // iat + maxTokenAge
        ["iat_now_max_60s", { sub: "u1", iat: nowSec }, { typ: "JWT" }, { maxTokenAge: 60000 }],
        ["iat_60s_ago_max_60s", { sub: "u1", iat: nowSec - 60 }, { typ: "JWT" }, { maxTokenAge: 60000 }],
        ["iat_61s_ago_max_60s", { sub: "u1", iat: nowSec - 61 }, { typ: "JWT" }, { maxTokenAge: 60000 }],
        ["iat_65s_ago_max_60s_tol_5s", { sub: "u1", iat: nowSec - 65 }, { typ: "JWT" }, { maxTokenAge: 60000, clockTolerance: 5000 }],
        ["iat_65s_ago_max_60s_tol_6s", { sub: "u1", iat: nowSec - 65 }, { typ: "JWT" }, { maxTokenAge: 60000, clockTolerance: 6000 }],
        ["iat_missing_max_age", { sub: "u1" }, { typ: "JWT" }, { maxTokenAge: 60000 }],
        ["iat_future_no_max_age", { sub: "u1", iat: nowSec + 10 }, { typ: "JWT" }, {}],
        ["iat_future_with_max_age", { sub: "u1", iat: nowSec + 10 }, { typ: "JWT" }, { maxTokenAge: 60000 }],
        ["iat_future_5s_with_max_age_tol_5s", { sub: "u1", iat: nowSec + 5 }, { typ: "JWT" }, { maxTokenAge: 60000, clockTolerance: 5000 }],
        // iss
        ["iss_match_single", { iss: "https://a.example" }, { typ: "JWT" }, { issuer: "https://a.example" }],
        ["iss_mismatch_single", { iss: "https://b.example" }, { typ: "JWT" }, { issuer: "https://a.example" }],
        ["iss_missing", { sub: "u1" }, { typ: "JWT" }, { issuer: "https://a.example" }],
        ["iss_match_array", { iss: "https://b.example" }, { typ: "JWT" }, { issuer: ["https://a.example", "https://b.example"] }],
        ["iss_mismatch_array", { iss: "https://c.example" }, { typ: "JWT" }, { issuer: ["https://a.example", "https://b.example"] }],
        // aud
        ["aud_str_match_str", { aud: "api" }, { typ: "JWT" }, { audience: "api" }],
        ["aud_str_mismatch_str", { aud: "web" }, { typ: "JWT" }, { audience: "api" }],
        ["aud_str_match_arr", { aud: "api" }, { typ: "JWT" }, { audience: ["web", "api"] }],
        ["aud_arr_match_str", { aud: ["web", "api"] }, { typ: "JWT" }, { audience: "api" }],
        ["aud_arr_match_arr", { aud: ["web", "api"] }, { typ: "JWT" }, { audience: ["mobile", "api"] }],
        ["aud_arr_mismatch_arr", { aud: ["web", "admin"] }, { typ: "JWT" }, { audience: ["mobile", "api"] }],
        ["aud_missing", { sub: "u1" }, { typ: "JWT" }, { audience: "api" }],
        // sub
        ["sub_match", { sub: "alice" }, { typ: "JWT" }, { subject: "alice" }],
        ["sub_mismatch", { sub: "bob" }, { typ: "JWT" }, { subject: "alice" }],
        ["sub_missing", { iss: "x" }, { typ: "JWT" }, { subject: "alice" }],
        // typ (media-type normalization)
        ["typ_exact", { sub: "u1" }, { typ: "JWT" }, { typ: "JWT" }],
        ["typ_case_insensitive", { sub: "u1" }, { typ: "jwt" }, { typ: "JWT" }],
        ["typ_application_prefix_token", { sub: "u1" }, { typ: "application/JWT" }, { typ: "JWT" }],
        ["typ_application_prefix_opt", { sub: "u1" }, { typ: "JWT" }, { typ: "application/jwt" }],
        ["typ_mismatch", { sub: "u1" }, { typ: "at+jwt" }, { typ: "JWT" }],
        ["typ_missing", { sub: "u1" }, {}, { typ: "JWT" }],
        // requiredClaims
        ["req_claims_ok", { iss: "i", sub: "s", jti: "j1" }, { typ: "JWT" }, { requiredClaims: ["iss", "sub", "jti"] }],
        ["req_claims_missing_jti", { iss: "i", sub: "s" }, { typ: "JWT" }, { requiredClaims: ["iss", "sub", "jti"] }],
        ["req_claims_exp_present", { exp: nowSec + 60 }, { typ: "JWT" }, { requiredClaims: ["exp"] }],
        ["req_claims_exp_missing", { sub: "s" }, { typ: "JWT" }, { requiredClaims: ["exp"] }]
      ]

      for (const [id, claims, header, opts] of jwtCases) {
        const token = await signJwt(claims, header)
        const v = await runJwt(Jwt.verify(Schema.Unknown, token, key, opts))
        add(
          "jwt.verify",
          id,
          { token, alg: "HS256", key: Array.from(keyBytes), kid: "jwt-v", nowMs, opts },
          v.raised
            ? { raised: true }
            : {
                claims: v.value.claims,
                alg: v.value.protectedHeader.alg,
                typ: v.value.protectedHeader.typ ?? null
              }
        )
      }

      // non-object JSON payload signed with JWS and verified as JWT
      const nonObjPayloads = [
        ["array_payload", "[1,2,3]"],
        ["string_payload", '"hello"'],
        ["invalid_json_payload", "{bad"]
      ]
      for (const [id, raw] of nonObjPayloads) {
        const token = Redacted.value(
          await Effect.runPromise(Jws.sign(enc.encode(raw), key).pipe(Effect.provide(jwtLayer)))
        )
        const v = await runJwt(Jwt.verify(Schema.Unknown, token, key))
        add(
          "jwt.verify",
          id,
          { token, alg: "HS256", key: Array.from(keyBytes), kid: "jwt-v", nowMs, opts: {} },
          v.raised ? { raised: true } : { ok: true }
        )
      }

      // jwt.decodeUnverified
      const validJwt = await signJwt({ sub: "alice", iss: "https://ex", exp: nowSec + 10 }, { typ: "JWT" })
      const decodeCases = [
        ["valid", validJwt],
        ["malformed", "not.a.jwt"],
        ["bad_json", Redacted.value(await Effect.runPromise(Jws.sign(enc.encode("{bad"), key).pipe(Effect.provide(jwtLayer))))],
        ["non_object", Redacted.value(await Effect.runPromise(Jws.sign(enc.encode("[1]"), key).pipe(Effect.provide(jwtLayer))))]
      ]
      for (const [id, token] of decodeCases) {
        const v = await runJwt(Jwt.decodeUnverified(token))
        add(
          "jwt.decodeUnverified",
          id,
          { token },
          v.raised
            ? { raised: true }
            : {
                alg: v.value.protectedHeader.alg,
                typ: v.value.protectedHeader.typ ?? null,
                claims: v.value.claims
              }
        )
      }
    }

    // ---- JWE dir/A256GCM header, padding, IV/tag length, non-empty CEK, and JWT malformed/fractional claims
    {
      const keyBytes = new Uint8Array(32).fill(7)
      const key = await Effect.runPromise(
        Jwk.importSecret(
          Redacted.make({ kty: "oct", k: b64url(keyBytes), kid: "jwe-edge", alg: "dir" }),
          "dir"
        ).pipe(Effect.provide(jweLayer(makeSeeded(0))))
      )
      const good = Redacted.value(
        await Effect.runPromise(Jwe.encrypt(enc.encode("secret"), key, { kid: "jwe-edge" }).pipe(Effect.provide(jweLayer(makeSeeded(5)))))
      )
      const [jh, jk, jiv, jct, jtag] = good.split(".")
      const jweEdgeTokens = [
        ["nonempty_cek", `${jh}.AA.${jiv}.${jct}.${jtag}`],
        ["pad_hdr", `${jh}=.${jk}.${jiv}.${jct}.${jtag}`],
        ["pad_iv", `${jh}.${jk}.${jiv}=.${jct}.${jtag}`],
        ["pad_ct", `${jh}.${jk}.${jiv}.${jct}=.${jtag}`],
        ["pad_tag", `${jh}.${jk}.${jiv}.${jct}.${jtag}=`],
        ["short_iv", `${jh}.${jk}.${b64url(new Uint8Array(11))}.${jct}.${jtag}`],
        ["long_iv", `${jh}.${jk}.${b64url(new Uint8Array(13))}.${jct}.${jtag}`],
        ["short_tag", `${jh}.${jk}.${jiv}.${jct}.${b64url(new Uint8Array(15))}`],
        ["crit_hdr", `${b64url(enc.encode('{"alg":"dir","enc":"A256GCM","crit":["x"],"x":1}'))}.${jk}.${jiv}.${jct}.${jtag}`],
        ["wrong_enc", `${b64url(enc.encode('{"alg":"dir","enc":"A128GCM"}'))}.${jk}.${jiv}.${jct}.${jtag}`],
        ["wrong_alg", `${b64url(enc.encode('{"alg":"A256KW","enc":"A256GCM"}'))}.${jk}.${jiv}.${jct}.${jtag}`],
        ["four_segments", `${jh}.${jk}.${jiv}.${jct}`],
        ["six_segments", `${jh}.${jk}.${jiv}.${jct}.${jtag}.x`]
      ]
      for (const [id, tok] of jweEdgeTokens) {
        const v = await jweRun(Jwe.decrypt(tok, key), jweLayer(makeSeeded(0)))
        add(
          "jwe.decrypt",
          `edge:${id}`,
          { token: tok, key: Array.from(keyBytes), kid: "jwe-edge" },
          v.raised ? { raised: true } : { ok: true }
        )
      }

      // JWT fractional / malformed registered claims
      const Clock = await load("Clock")
      const nowSec = 1700000000
      const nowMs = nowSec * 1000
      const fixedClock = {
        currentTimeMillis: Effect.succeed(nowMs),
        currentTimeNanos: Effect.succeed(BigInt(nowMs) * 1000000n),
        currentTimeMillisUnsafe: () => nowMs,
        currentTimeNanosUnsafe: () => BigInt(nowMs) * 1000000n,
        monotonicTimeNanos: Effect.succeed(0n),
        monotonicTimeNanosUnsafe: () => 0n,
        sleep: () => Effect.void
      }
      const jwtLayer = Layer.mergeAll(cryptoLayer, Layer.succeed(Clock.Clock, fixedClock))
      const runJwt = async (eff) => {
        try {
          return { ok: true, value: await Effect.runPromise(eff.pipe(Effect.provide(jwtLayer))) }
        } catch {
          return { raised: true }
        }
      }
      const hsKeyBytes = new Uint8Array(32).fill(13)
      const hsKey = await Effect.runPromise(
        Jwk.importSecret(
          Redacted.make({ kty: "oct", k: b64url(hsKeyBytes), kid: "jwt-v", alg: "HS256", use: "sig" }),
          "HS256"
        ).pipe(Effect.provide(jwtLayer))
      )
      const malformedClaimPayloads = [
        ["exp_fractional_future", JSON.stringify({ sub: "u1", exp: nowSec + 0.5 }), {}],
        ["exp_fractional_past", JSON.stringify({ sub: "u1", exp: nowSec - 0.5 }), {}],
        ["exp_string", JSON.stringify({ sub: "u1", exp: String(nowSec + 60) }), {}],
        ["nbf_string", JSON.stringify({ sub: "u1", nbf: String(nowSec - 60) }), {}],
        ["iat_string", JSON.stringify({ sub: "u1", iat: String(nowSec) }), {}],
        ["iss_number", JSON.stringify({ iss: 123 }), {}],
        ["sub_number", JSON.stringify({ sub: 123 }), {}],
        ["aud_empty_array", JSON.stringify({ aud: [] }), { audience: "api" }],
        ["aud_number_element", JSON.stringify({ aud: [123] }), {}],
        ["jti_number", JSON.stringify({ jti: 42 }), {}]
      ]
      for (const [id, raw, opts] of malformedClaimPayloads) {
        const token = Redacted.value(
          await Effect.runPromise(Jws.sign(enc.encode(raw), hsKey, { typ: "JWT" }).pipe(Effect.provide(jwtLayer)))
        )
        const v = await runJwt(Jwt.verify(Schema.Unknown, token, hsKey, opts))
        add(
          "jwt.verify",
          `edge:${id}`,
          { token, alg: "HS256", key: Array.from(hsKeyBytes), kid: "jwt-v", nowMs, opts },
          v.raised
            ? { raised: true }
            : {
                claims: v.value.claims,
                alg: v.value.protectedHeader.alg,
                typ: v.value.protectedHeader.typ ?? null
              }
        )
      }
    }

    return out
  }
}
