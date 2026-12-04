// Otlp: OTLP protobuf export bodies (traces / metrics / logs) recorded from
// Effect 4.2.0 observability/internal/otlpProtobuf. Extends the existing
// unit/parity byte-for-byte checks with a structured oracle fixture suite.

export const suite = {
  name: "otlp",
  pkg: "Otlp",
  async cases({ load }) {
    const otlpPb = await load("observability/internal/otlpProtobuf")
    const out = []
    const add = (op, id, input, value, tags) =>
      out.push({ id: `${op}/${id}`, op, tags, in: input, out: value })
    const bytes = (u8) => Array.from(u8)
    const attempt = (fn) => {
      try {
        return fn()
      } catch {
        return { raised: true }
      }
    }

    const emptyResource = { attributes: [], droppedAttributesCount: 0 }
    const serviceResource = {
      attributes: [{ key: "service.name", value: { stringValue: "svc" } }],
      droppedAttributesCount: 0
    }
    const richResource = {
      attributes: [
        { key: "service.name", value: { stringValue: "api" } },
        { key: "service.version", value: { stringValue: "1.2.3" } },
        { key: "process.pid", value: { intValue: "4242" } },
        { key: "flag", value: { boolValue: true } },
        { key: "ratio", value: { doubleValue: 0.5 } },
        { key: "empty", value: { stringValue: "" } },
        { key: "bytes", value: { bytesValue: "AQID" } }, // base64 of 1,2,3 — Effect may expect Uint8Array; see below
        {
          key: "arr",
          value: {
            arrayValue: {
              values: [{ stringValue: "a" }, { intValue: "1" }, { boolValue: false }]
            }
          }
        }
      ],
      droppedAttributesCount: 2
    }

    // Prefer Effect's attribute encoding path: use string/int/bool/double only
    // in the main corpus; bytesValue as Uint8Array where needed.
    const attrResource = {
      attributes: [
        { key: "service.name", value: { stringValue: "api" } },
        { key: "service.version", value: { stringValue: "1.2.3" } },
        { key: "process.pid", value: { intValue: "4242" } },
        { key: "flag", value: { boolValue: true } },
        { key: "ratio", value: { doubleValue: 0.5 } },
        { key: "neg", value: { doubleValue: -1.5 } },
        { key: "inf", value: { doubleValue: Infinity } },
        { key: "ninf", value: { doubleValue: -Infinity } },
        { key: "nan", value: { doubleValue: NaN } },
        { key: "empty", value: { stringValue: "" } },
        { key: "i64min", value: { intValue: "-9223372036854775808" } },
        { key: "i64max", value: { intValue: "9223372036854775807" } },
        { key: "neg1", value: { intValue: "-1" } },
        {
          key: "arr",
          value: {
            arrayValue: {
              values: [{ stringValue: "a" }, { intValue: "1" }, { boolValue: false }]
            }
          }
        },
        {
          key: "kv",
          value: {
            kvlistValue: {
              values: [
                { key: "k", value: { stringValue: "v" } },
                { key: "n", value: { intValue: "9" } }
              ]
            }
          }
        }
      ],
      droppedAttributesCount: 2
    }

    // ---- traces
    const tracePayloads = [
      { resourceSpans: [] },
      { resourceSpans: [{ resource: emptyResource, scopeSpans: [] }] },
      { resourceSpans: [{ resource: serviceResource, scopeSpans: [], schemaUrl: "https://opentelemetry.io/schemas/1.30.0" }] },
      {
        resourceSpans: [
          {
            resource: attrResource,
            scopeSpans: [
              {
                scope: { name: "lib", version: "0.1.0" },
                spans: [],
                schemaUrl: ""
              }
            ]
          }
        ]
      },
      {
        resourceSpans: [
          {
            resource: serviceResource,
            scopeSpans: [
              {
                scope: { name: "pb", version: "1.0.0", attributes: [{ key: "m", value: { stringValue: "v" } }], droppedAttributesCount: 1 },
                spans: [
                  {
                    traceId: "0102030405060708090a0b0c0d0e0f10",
                    spanId: "0102030405060708",
                    parentSpanId: "1112131415161718",
                    traceState: "congo=t61rcWkgMzE",
                    name: "GET /",
                    kind: 2,
                    startTimeUnixNano: "1000",
                    endTimeUnixNano: "2000",
                    attributes: [
                      { key: "http.method", value: { stringValue: "GET" } },
                      { key: "http.status_code", value: { intValue: "200" } }
                    ],
                    droppedAttributesCount: 0,
                    events: [
                      {
                        timeUnixNano: "1500",
                        name: "exception",
                        attributes: [{ key: "exception.type", value: { stringValue: "Error" } }],
                        droppedAttributesCount: 0
                      }
                    ],
                    droppedEventsCount: 0,
                    links: [
                      {
                        traceId: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                        spanId: "bbbbbbbbbbbbbbbb",
                        traceState: "",
                        attributes: [],
                        droppedAttributesCount: 0,
                        flags: 1
                      }
                    ],
                    droppedLinksCount: 0,
                    status: { message: "ok", code: 1 },
                    flags: 256
                  },
                  {
                    traceId: "ffffffffffffffffffffffffffffffff",
                    spanId: "ffffffffffffffff",
                    name: "child",
                    kind: 0,
                    startTimeUnixNano: "0",
                    endTimeUnixNano: "1",
                    attributes: [],
                    droppedAttributesCount: 3,
                    events: [],
                    droppedEventsCount: 1,
                    links: [],
                    droppedLinksCount: 2,
                    status: { message: "", code: 2 }
                  }
                ]
              }
            ],
            schemaUrl: "https://opentelemetry.io/schemas/1.25.0"
          }
        ]
      }
    ]
    for (let i = 0; i < tracePayloads.length; i++) {
      const payload = tracePayloads[i]
      add("traces.protobuf", String(i), payload, attempt(() => bytes(otlpPb.encodeTracesData(payload))))
    }

    // ---- metrics
    const metricPayloads = [
      { resourceMetrics: [] },
      { resourceMetrics: [{ resource: emptyResource, scopeMetrics: [] }] },
      {
        resourceMetrics: [
          {
            resource: serviceResource,
            scopeMetrics: [
              {
                scope: { name: "s" },
                metrics: [
                  {
                    name: "requests",
                    description: "count",
                    unit: "1",
                    sum: {
                      dataPoints: [
                        {
                          attributes: [{ key: "route", value: { stringValue: "/" } }],
                          startTimeUnixNano: "1",
                          timeUnixNano: "2",
                          asInt: "10",
                          flags: 0
                        },
                        {
                          attributes: [],
                          startTimeUnixNano: "1",
                          timeUnixNano: "3",
                          asDouble: 1.5
                        },
                        {
                          attributes: [],
                          timeUnixNano: "4",
                          asDouble: Infinity
                        },
                        {
                          attributes: [],
                          timeUnixNano: "5",
                          asDouble: NaN
                        }
                      ],
                      aggregationTemporality: 2,
                      isMonotonic: true
                    }
                  },
                  {
                    name: "gauge",
                    gauge: {
                      dataPoints: [
                        { attributes: [], timeUnixNano: "9", asDouble: -0.25 },
                        { attributes: [], timeUnixNano: "10", asInt: "-1" }
                      ]
                    }
                  },
                  {
                    name: "hist",
                    histogram: {
                      dataPoints: [
                        {
                          attributes: [],
                          startTimeUnixNano: "1",
                          timeUnixNano: "2",
                          count: "3",
                          sum: 6,
                          bucketCounts: ["1", "1", "1"],
                          explicitBounds: [0.5, 1.5],
                          min: 0.1,
                          max: 2.0
                        }
                      ],
                      aggregationTemporality: 1
                    }
                  },
                  {
                    name: "s",
                    summary: {
                      dataPoints: [
                        {
                          attributes: [],
                          startTimeUnixNano: "1",
                          timeUnixNano: "2",
                          count: 3,
                          sum: 6.0,
                          quantileValues: [
                            { quantile: 0.5, value: 2.0 },
                            { quantile: 0.99, value: 5.0 }
                          ]
                        }
                      ]
                    }
                  }
                ]
              }
            ]
          }
        ]
      }
    ]
    for (let i = 0; i < metricPayloads.length; i++) {
      const payload = metricPayloads[i]
      add("metrics.protobuf", String(i), payload, attempt(() => bytes(otlpPb.encodeMetricsData(payload))))
    }

    // ---- logs
    const logPayloads = [
      { resourceLogs: [] },
      { resourceLogs: [{ resource: emptyResource, scopeLogs: [] }] },
      {
        resourceLogs: [
          {
            resource: serviceResource,
            scopeLogs: [
              {
                scope: { name: "logger" },
                logRecords: [
                  {
                    timeUnixNano: "100",
                    observedTimeUnixNano: "101",
                    severityNumber: 9,
                    severityText: "INFO",
                    body: { stringValue: "hello" },
                    attributes: [{ key: "a", value: { stringValue: "b" } }],
                    droppedAttributesCount: 0,
                    flags: 1,
                    traceId: "0102030405060708090a0b0c0d0e0f10",
                    spanId: "0102030405060708"
                  },
                  {
                    timeUnixNano: "200",
                    severityNumber: 17,
                    severityText: "ERROR",
                    body: { intValue: "-1" },
                    attributes: [],
                    droppedAttributesCount: 1
                  },
                  {
                    timeUnixNano: "300",
                    body: { doubleValue: Infinity },
                    attributes: []
                  },
                  {
                    timeUnixNano: "301",
                    body: { doubleValue: NaN },
                    attributes: []
                  },
                  {
                    timeUnixNano: "302",
                    body: { boolValue: false },
                    attributes: []
                  },
                  {
                    timeUnixNano: "303",
                    body: {
                      arrayValue: { values: [{ stringValue: "x" }, { intValue: "2" }] }
                    },
                    attributes: []
                  },
                  {
                    timeUnixNano: "304",
                    body: { intValue: "-9223372036854775808" },
                    attributes: []
                  },
                  {
                    timeUnixNano: "305",
                    body: { intValue: "9223372036854775807" },
                    attributes: []
                  }
                ]
              }
            ]
          }
        ]
      }
    ]
    for (let i = 0; i < logPayloads.length; i++) {
      const payload = logPayloads[i]
      add("logs.protobuf", String(i), payload, attempt(() => bytes(otlpPb.encodeLogsData(payload))))
    }

    return out
  }
}
