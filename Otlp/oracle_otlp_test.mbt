///|
// Differential test of OTLP protobuf export bodies against Effect 4.2.0
// (Wave 11 thickened suite); fixture from scripts/oracle/suites/otlp.mjs.

///|
fn ootlp_bytes(b : Bytes) -> Json {
  Json::array(b.to_array().map(x => Json::number(x.to_int().to_double())))
}

///|
/// Revive fixture-canon non-finite number strings under known numeric keys so
/// OtlpSerialization sees real Doubles (Effect recorded NaN/Infinity).
fn ootlp_revive(j : Json) -> Json {
  match j {
    Array(xs) => Json::array(xs.map(ootlp_revive))
    Object(m) => {
      let out : Map[String, Json] = Map([])
      for k, v in m {
        let revived = match (k, v) {
          (
            "doubleValue"
            | "asDouble"
            | "sum"
            | "min"
            | "max"
            | "quantile"
            | "value"
            | "ratio",
            String("NaN"),
          ) => Json::number(@double.not_a_number)
          (
            "doubleValue"
            | "asDouble"
            | "sum"
            | "min"
            | "max"
            | "quantile"
            | "value"
            | "ratio",
            String("Infinity"),
          ) => Json::number(@double.infinity)
          (
            "doubleValue"
            | "asDouble"
            | "sum"
            | "min"
            | "max"
            | "quantile"
            | "value"
            | "ratio",
            String("-Infinity"),
          ) => Json::number(@double.neg_infinity)
          (
            "doubleValue"
            | "asDouble"
            | "sum"
            | "min"
            | "max"
            | "quantile"
            | "value"
            | "ratio",
            String("-0"),
          ) => Json::number(-0.0)
          _ => ootlp_revive(v)
        }
        out[k] = revived
      }
      Json::object(out)
    }
    _ => j
  }
}

///|
fn ootlp_body_bytes(body : @Http.HttpBody) -> Json raise {
  match body {
    BytesBody(bs, content_type~) => {
      guard content_type == "application/x-protobuf" else {
        fail("otlp oracle: unexpected content type \{content_type}")
      }
      ootlp_bytes(bs)
    }
    _ => fail("otlp oracle: expected BytesBody")
  }
}

///|
fn ootlp_run(op : String, input : Json) -> Json raise {
  let pb = @Otlp.OtlpSerialization::protobuf()
  let payload = ootlp_revive(input)
  match op {
    "traces.protobuf" => ootlp_body_bytes(pb.traces(payload))
    "metrics.protobuf" => ootlp_body_bytes(pb.metrics(payload))
    "logs.protobuf" => ootlp_body_bytes(pb.logs(payload))
    "resource.unknown_to_attr" =>
      @Otlp.OtlpResource::unknown_to_attribute_value(payload).to_json()
    "resource.entries_to_attrs" => {
      guard payload is Array(rows) else { fail("expected array of entries") }
      let pairs : Array[(String, Json)] = []
      for row in rows {
        guard row is Array(pair) && pair.length() == 2 && pair[0] is String(k) else {
          fail("expected [key, val] pair")
        }
        pairs.push((k, pair[1]))
      }
      Json::array(
        @Otlp.OtlpResource::entries_to_attributes(pairs).map(kv => kv.to_json()),
      )
    }
    _ => fail("otlp oracle: unknown op \{op}")
  }
}

///|
test "oracle: Otlp protobuf export bodies match Effect" {
  oracle_check("otlp", oracle_otlp_fixture, oracle_otlp_allowlist, ootlp_run)
}
