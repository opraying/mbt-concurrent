// Otlp: OTLP protobuf export bodies (traces / metrics / logs) recorded from
// Effect 4.2.0 observability/internal/otlpProtobuf. Extends the existing
// unit/parity byte-for-byte checks with a structured oracle fixture suite.
//
// Wave 11: thicken export-body coverage (attribute types, span status/events/
// links, metric variants, log body variants). bytesValue is stored as base64
// in fixture inputs (MoonBit's JSON form) and converted to Uint8Array before
// Effect encoding. ExponentialHistogram is not encoded by Effect 4.2.0's
// otlpProtobuf writer, so it is not recorded.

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

    // Fixture JSON keeps bytesValue as base64; Effect wants Uint8Array.
    const toEffect = (v) => {
      if (Array.isArray(v)) return v.map(toEffect)
      if (v !== null && typeof v === "object") {
        const out = {}
        for (const [k, x] of Object.entries(v)) {
          if (k === "bytesValue" && typeof x === "string") {
            out[k] = Buffer.from(x, "base64")
          } else if (
            (k === "doubleValue" || k === "asDouble" || k === "sum" || k === "min" || k === "max" || k === "value" || k === "ratio") &&
            x === "-0"
          ) {
            out[k] = -0
          } else {
            out[k] = toEffect(x)
          }
        }
        return out
      }
      return v
    }
    const enc = (kind, payload) => {
      const p = toEffect(payload)
      if (kind === "traces") return bytes(otlpPb.encodeTracesData(p))
      if (kind === "metrics") return bytes(otlpPb.encodeMetricsData(p))
      return bytes(otlpPb.encodeLogsData(p))
    }

    const emptyResource = { attributes: [], droppedAttributesCount: 0 }
    const serviceResource = {
      attributes: [{ key: "service.name", value: { stringValue: "svc" } }],
      droppedAttributesCount: 0
    }
    const attr = (key, value) => ({ key, value })
    const b64 = (u8) => Buffer.from(u8).toString("base64")

    // ---- attribute / AnyValue matrix (as a resource on an empty scopeSpans)
    const attributeCases = [
      ["str", attr("k", { stringValue: "v" })],
      ["str-empty", attr("k", { stringValue: "" })],
      ["str-unicode", attr("k", { stringValue: "é😀\n\t" })],
      ["bool-true", attr("k", { boolValue: true })],
      ["bool-false", attr("k", { boolValue: false })],
      ["int-0", attr("k", { intValue: "0" })],
      ["int-1", attr("k", { intValue: "1" })],
      ["int-neg1", attr("k", { intValue: "-1" })],
      ["int-i64min", attr("k", { intValue: "-9223372036854775808" })],
      ["int-i64max", attr("k", { intValue: "9223372036854775807" })],
      ["dbl-0", attr("k", { doubleValue: 0 })],
      ["dbl-neg0", attr("k", { doubleValue: "-0" })],
      ["dbl-1.5", attr("k", { doubleValue: 1.5 })],
      ["dbl-neg", attr("k", { doubleValue: -1.5 })],
      ["dbl-inf", attr("k", { doubleValue: Infinity })],
      ["dbl-ninf", attr("k", { doubleValue: -Infinity })],
      ["dbl-nan", attr("k", { doubleValue: NaN })],
      ["bytes-empty", attr("k", { bytesValue: b64([]) })],
      ["bytes-hi", attr("k", { bytesValue: b64([104, 105]) })],
      ["bytes-ff", attr("k", { bytesValue: b64([255, 0, 1, 2]) })],
      ["arr-empty", attr("k", { arrayValue: { values: [] } })],
      [
        "arr-mixed",
        attr("k", {
          arrayValue: {
            values: [
              { stringValue: "a" },
              { intValue: "1" },
              { boolValue: false },
              { doubleValue: NaN },
              { bytesValue: b64([1]) }
            ]
          }
        })
      ],
      ["kv-empty", attr("k", { kvlistValue: { values: [] } })],
      [
        "kv-nested",
        attr("k", {
          kvlistValue: {
            values: [
              attr("n", { stringValue: "v" }),
              attr("m", { intValue: "9" }),
              attr("inner", { arrayValue: { values: [{ boolValue: true }] } })
            ]
          }
        })
      ],
      ["dropped-0", null],
      ["dropped-3", null]
    ]
    for (const [id, a] of attributeCases) {
      const resource =
        id === "dropped-0"
          ? { attributes: [], droppedAttributesCount: 0 }
          : id === "dropped-3"
            ? { attributes: [attr("x", { stringValue: "y" })], droppedAttributesCount: 3 }
            : { attributes: [a], droppedAttributesCount: 0 }
      const payload = { resourceSpans: [{ resource, scopeSpans: [] }] }
      add("traces.protobuf", `attr:${id}`, payload, attempt(() => enc("traces", payload)))
    }

    // rich multi-attr resource (keeps Wave 10 coverage shape)
    const attrResource = {
      attributes: [
        attr("service.name", { stringValue: "api" }),
        attr("service.version", { stringValue: "1.2.3" }),
        attr("process.pid", { intValue: "4242" }),
        attr("flag", { boolValue: true }),
        attr("ratio", { doubleValue: 0.5 }),
        attr("neg", { doubleValue: -1.5 }),
        attr("inf", { doubleValue: Infinity }),
        attr("ninf", { doubleValue: -Infinity }),
        attr("nan", { doubleValue: NaN }),
        attr("empty", { stringValue: "" }),
        attr("i64min", { intValue: "-9223372036854775808" }),
        attr("i64max", { intValue: "9223372036854775807" }),
        attr("neg1", { intValue: "-1" }),
        attr("raw", { bytesValue: b64([1, 2, 3]) }),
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
              values: [attr("k", { stringValue: "v" }), attr("n", { intValue: "9" })]
            }
          }
        }
      ],
      droppedAttributesCount: 2
    }

    // ---- traces: structural + span status/events/links/kind matrix
    const baseSpan = (over = {}) => ({
      traceId: "0102030405060708090a0b0c0d0e0f10",
      spanId: "0102030405060708",
      name: "op",
      kind: 1,
      startTimeUnixNano: "1000",
      endTimeUnixNano: "2000",
      attributes: [],
      droppedAttributesCount: 0,
      events: [],
      droppedEventsCount: 0,
      links: [],
      droppedLinksCount: 0,
      status: { message: "", code: 0 },
      ...over
    })

    const tracePayloads = [
      ["empty", { resourceSpans: [] }],
      ["empty-resource", { resourceSpans: [{ resource: emptyResource, scopeSpans: [] }] }],
      [
        "schema-url",
        {
          resourceSpans: [
            {
              resource: serviceResource,
              scopeSpans: [],
              schemaUrl: "https://opentelemetry.io/schemas/1.30.0"
            }
          ]
        }
      ],
      [
        "scope-empty-spans",
        {
          resourceSpans: [
            {
              resource: attrResource,
              scopeSpans: [
                { scope: { name: "lib", version: "0.1.0" }, spans: [], schemaUrl: "" }
              ]
            }
          ]
        }
      ],
      [
        "multi-resource",
        {
          resourceSpans: [
            { resource: emptyResource, scopeSpans: [], schemaUrl: "a" },
            {
              resource: serviceResource,
              scopeSpans: [{ scope: { name: "s2" }, spans: [baseSpan({ name: "r2" })] }],
              schemaUrl: "b"
            }
          ]
        }
      ],
      [
        "scope-attrs",
        {
          resourceSpans: [
            {
              resource: serviceResource,
              scopeSpans: [
                {
                  scope: {
                    name: "pb",
                    version: "1.0.0",
                    attributes: [attr("m", { stringValue: "v" })],
                    droppedAttributesCount: 1
                  },
                  spans: [],
                  schemaUrl: "https://opentelemetry.io/schemas/1.25.0"
                }
              ]
            }
          ]
        }
      ]
    ]

    // span kinds 0..5
    for (let kind = 0; kind <= 5; kind++) {
      tracePayloads.push([
        `kind-${kind}`,
        {
          resourceSpans: [
            {
              resource: serviceResource,
              scopeSpans: [{ scope: { name: "k" }, spans: [baseSpan({ kind, name: `k${kind}` })] }]
            }
          ]
        }
      ])
    }

    // status codes
    for (const [id, status] of [
      ["status-unset", { message: "", code: 0 }],
      ["status-ok", { message: "ok", code: 1 }],
      ["status-error", { message: "boom", code: 2 }],
      ["status-error-empty-msg", { message: "", code: 2 }],
      ["status-ok-long", { message: "x".repeat(64), code: 1 }]
    ]) {
      tracePayloads.push([
        id,
        {
          resourceSpans: [
            {
              resource: serviceResource,
              scopeSpans: [{ scope: { name: "st" }, spans: [baseSpan({ status })] }]
            }
          ]
        }
      ])
    }

    // events
    tracePayloads.push([
      "events-rich",
      {
        resourceSpans: [
          {
            resource: serviceResource,
            scopeSpans: [
              {
                scope: { name: "ev" },
                spans: [
                  baseSpan({
                    events: [
                      {
                        timeUnixNano: "1500",
                        name: "exception",
                        attributes: [
                          attr("exception.type", { stringValue: "Error" }),
                          attr("exception.escaped", { boolValue: true }),
                          attr("exception.stacktrace", { stringValue: "at x" })
                        ],
                        droppedAttributesCount: 0
                      },
                      {
                        timeUnixNano: "1600",
                        name: "marker",
                        attributes: [],
                        droppedAttributesCount: 2
                      },
                      {
                        timeUnixNano: "0",
                        name: "",
                        attributes: [attr("n", { intValue: "1" })],
                        droppedAttributesCount: 0
                      }
                    ],
                    droppedEventsCount: 1
                  })
                ]
              }
            ]
          }
        ]
      }
    ])

    // links
    tracePayloads.push([
      "links-rich",
      {
        resourceSpans: [
          {
            resource: serviceResource,
            scopeSpans: [
              {
                scope: { name: "lk" },
                spans: [
                  baseSpan({
                    parentSpanId: "1112131415161718",
                    traceState: "congo=t61rcWkgMzE",
                    links: [
                      {
                        traceId: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                        spanId: "bbbbbbbbbbbbbbbb",
                        traceState: "",
                        attributes: [],
                        droppedAttributesCount: 0,
                        flags: 1
                      },
                      {
                        traceId: "cccccccccccccccccccccccccccccccc",
                        spanId: "dddddddddddddddd",
                        traceState: "vendor=1",
                        attributes: [attr("link", { stringValue: "yes" }), attr("n", { intValue: "2" })],
                        droppedAttributesCount: 3,
                        flags: 0
                      },
                      {
                        // odd-length / non-hex handled by Effect hexBytes
                        traceId: "zz",
                        spanId: "1",
                        attributes: [],
                        droppedAttributesCount: 0
                      }
                    ],
                    droppedLinksCount: 2,
                    flags: 256
                  })
                ]
              }
            ]
          }
        ]
      }
    ])

    // Wave 10 combined span fixture (kept)
    tracePayloads.push([
      "wave10-combined",
      {
        resourceSpans: [
          {
            resource: serviceResource,
            scopeSpans: [
              {
                scope: {
                  name: "pb",
                  version: "1.0.0",
                  attributes: [attr("m", { stringValue: "v" })],
                  droppedAttributesCount: 1
                },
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
                      attr("http.method", { stringValue: "GET" }),
                      attr("http.status_code", { intValue: "200" })
                    ],
                    droppedAttributesCount: 0,
                    events: [
                      {
                        timeUnixNano: "1500",
                        name: "exception",
                        attributes: [attr("exception.type", { stringValue: "Error" })],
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
    ])

    // odd hex ids / empty name / flags edge
    for (const [id, over] of [
      ["hex-odd", { traceId: "abc", spanId: "1" }],
      ["hex-emptyish", { traceId: "", spanId: "" }],
      ["name-empty", { name: "" }],
      ["flags-0", { flags: 0 }],
      ["flags-max", { flags: 0xffffffff }],
      ["times-zero", { startTimeUnixNano: "0", endTimeUnixNano: "0" }]
    ]) {
      tracePayloads.push([
        id,
        {
          resourceSpans: [
            {
              resource: serviceResource,
              scopeSpans: [{ scope: { name: "edge" }, spans: [baseSpan(over)] }]
            }
          ]
        }
      ])
    }

    for (const [id, payload] of tracePayloads) {
      add("traces.protobuf", id, payload, attempt(() => enc("traces", payload)))
    }

    // ---- metrics
    const metricPayloads = [
      ["empty", { resourceMetrics: [] }],
      ["empty-resource", { resourceMetrics: [{ resource: emptyResource, scopeMetrics: [] }] }],
      [
        "sum-int-double-nonfinite",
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
                            attributes: [attr("route", { stringValue: "/" })],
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
                          { attributes: [], timeUnixNano: "4", asDouble: Infinity },
                          { attributes: [], timeUnixNano: "5", asDouble: NaN },
                          { attributes: [], timeUnixNano: "6", asDouble: -Infinity },
                          { attributes: [], timeUnixNano: "7", asInt: "-9223372036854775808" },
                          { attributes: [], timeUnixNano: "8", asInt: "9223372036854775807" }
                        ],
                        aggregationTemporality: 2,
                        isMonotonic: true
                      }
                    }
                  ]
                }
              ]
            }
          ]
        }
      ],
      [
        "sum-delta-nonmono",
        {
          resourceMetrics: [
            {
              resource: serviceResource,
              scopeMetrics: [
                {
                  scope: { name: "s" },
                  metrics: [
                    {
                      name: "delta",
                      unit: "By",
                      sum: {
                        dataPoints: [
                          { attributes: [], timeUnixNano: "1", asDouble: -3, flags: 1 }
                        ],
                        aggregationTemporality: 1,
                        isMonotonic: false
                      }
                    }
                  ]
                }
              ]
            }
          ]
        }
      ],
      [
        "gauge-variants",
        {
          resourceMetrics: [
            {
              resource: serviceResource,
              scopeMetrics: [
                {
                  scope: { name: "g" },
                  metrics: [
                    {
                      name: "gauge",
                      description: "g",
                      unit: "1",
                      gauge: {
                        dataPoints: [
                          { attributes: [], timeUnixNano: "9", asDouble: -0.25 },
                          { attributes: [], timeUnixNano: "10", asInt: "-1" },
                          {
                            attributes: [attr("host", { stringValue: "a" })],
                            startTimeUnixNano: "1",
                            timeUnixNano: "11",
                            asDouble: NaN,
                            flags: 2
                          },
                          { attributes: [], timeUnixNano: "12", asDouble: Infinity }
                        ]
                      }
                    },
                    { name: "gauge-empty", gauge: { dataPoints: [] } }
                  ]
                }
              ]
            }
          ]
        }
      ],
      [
        "histogram-variants",
        {
          resourceMetrics: [
            {
              resource: serviceResource,
              scopeMetrics: [
                {
                  scope: { name: "h" },
                  metrics: [
                    {
                      name: "hist",
                      description: "latency",
                      unit: "ms",
                      histogram: {
                        dataPoints: [
                          {
                            attributes: [attr("route", { stringValue: "/x" })],
                            startTimeUnixNano: "1",
                            timeUnixNano: "2",
                            count: "3",
                            sum: 6,
                            bucketCounts: ["1", "1", "1"],
                            explicitBounds: [0.5, 1.5],
                            min: 0.1,
                            max: 2.0,
                            flags: 0
                          },
                          {
                            attributes: [],
                            timeUnixNano: "3",
                            count: "0",
                            bucketCounts: ["0"],
                            explicitBounds: [],
                            sum: 0,
                            min: Infinity,
                            max: -Infinity
                          },
                          {
                            attributes: [],
                            timeUnixNano: "4",
                            count: "2",
                            bucketCounts: ["1", "1"],
                            explicitBounds: [1],
                            sum: NaN
                          }
                        ],
                        aggregationTemporality: 1
                      }
                    },
                    {
                      name: "hist-cum",
                      histogram: {
                        dataPoints: [
                          {
                            attributes: [],
                            startTimeUnixNano: "0",
                            timeUnixNano: "5",
                            count: "1",
                            bucketCounts: ["0", "1"],
                            explicitBounds: [10],
                            sum: 7.5,
                            min: 7.5,
                            max: 7.5
                          }
                        ],
                        aggregationTemporality: 2
                      }
                    }
                  ]
                }
              ]
            }
          ]
        }
      ],
      [
        "summary-variants",
        {
          resourceMetrics: [
            {
              resource: serviceResource,
              scopeMetrics: [
                {
                  scope: { name: "summ" },
                  metrics: [
                    {
                      name: "s",
                      unit: "1",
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
                          },
                          {
                            attributes: [attr("p", { stringValue: "x" })],
                            timeUnixNano: "3",
                            count: 0,
                            sum: 0,
                            quantileValues: [],
                            flags: 1
                          },
                          {
                            attributes: [],
                            timeUnixNano: "4",
                            count: 1,
                            sum: NaN,
                            quantileValues: [{ quantile: 0, value: Infinity }]
                          }
                        ]
                      }
                    },
                    { name: "s-empty", summary: { dataPoints: [] } }
                  ]
                }
              ]
            }
          ]
        }
      ],
      [
        "multi-scope-metrics",
        {
          resourceMetrics: [
            {
              resource: attrResource,
              scopeMetrics: [
                {
                  scope: { name: "a", version: "1" },
                  metrics: [{ name: "only-name" }],
                  schemaUrl: "m1"
                },
                {
                  scope: { name: "b", attributes: [attr("t", { boolValue: true })], droppedAttributesCount: 4 },
                  metrics: [
                    {
                      name: "g2",
                      gauge: { dataPoints: [{ attributes: [], timeUnixNano: "1", asInt: "0" }] }
                    }
                  ]
                }
              ],
              schemaUrl: "rm"
            }
          ]
        }
      ]
    ]

    for (const [id, payload] of metricPayloads) {
      add("metrics.protobuf", id, payload, attempt(() => enc("metrics", payload)))
    }

    // ---- logs
    const logBodies = [
      ["body-str", { stringValue: "hello" }],
      ["body-str-empty", { stringValue: "" }],
      ["body-int", { intValue: "-1" }],
      ["body-int-min", { intValue: "-9223372036854775808" }],
      ["body-int-max", { intValue: "9223372036854775807" }],
      ["body-bool", { boolValue: false }],
      ["body-bool-true", { boolValue: true }],
      ["body-dbl", { doubleValue: 1.25 }],
      ["body-inf", { doubleValue: Infinity }],
      ["body-ninf", { doubleValue: -Infinity }],
      ["body-nan", { doubleValue: NaN }],
      ["body-bytes", { bytesValue: b64([0, 255, 1]) }],
      ["body-arr", { arrayValue: { values: [{ stringValue: "x" }, { intValue: "2" }, { bytesValue: b64([7]) }] } }],
      ["body-kv", { kvlistValue: { values: [attr("a", { stringValue: "b" }), attr("n", { doubleValue: NaN })] } }],
      ["body-arr-empty", { arrayValue: { values: [] } }],
      ["body-kv-empty", { kvlistValue: { values: [] } }]
    ]

    const logPayloads = [
      ["empty", { resourceLogs: [] }],
      ["empty-resource", { resourceLogs: [{ resource: emptyResource, scopeLogs: [] }] }]
    ]

    for (const [id, body] of logBodies) {
      logPayloads.push([
        id,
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
                      body,
                      attributes: [attr("a", { stringValue: "b" })],
                      droppedAttributesCount: 0,
                      flags: 1,
                      traceId: "0102030405060708090a0b0c0d0e0f10",
                      spanId: "0102030405060708"
                    }
                  ]
                }
              ]
            }
          ]
        }
      ])
    }

    // severity / flags / ids / no body
    for (const [id, over] of [
      ["sev-trace", { severityNumber: 1, severityText: "TRACE" }],
      ["sev-fatal", { severityNumber: 21, severityText: "FATAL" }],
      ["sev-0", { severityNumber: 0, severityText: "" }],
      ["no-body", { body: undefined }],
      ["no-trace", { traceId: undefined, spanId: undefined, flags: 0 }],
      ["hex-odd-ids", { traceId: "ab", spanId: "1" }],
      ["attrs-dropped", { attributes: [], droppedAttributesCount: 5 }],
      [
        "attrs-rich",
        {
          attributes: [
            attr("s", { stringValue: "x" }),
            attr("i", { intValue: "3" }),
            attr("d", { doubleValue: -0.5 }),
            attr("b", { boolValue: true }),
            attr("raw", { bytesValue: b64([9, 8]) }),
            attr("arr", { arrayValue: { values: [{ stringValue: "z" }] } })
          ],
          droppedAttributesCount: 0
        }
      ]
    ]) {
      const rec = {
        timeUnixNano: "200",
        observedTimeUnixNano: "201",
        severityNumber: 17,
        severityText: "ERROR",
        body: { stringValue: "x" },
        attributes: [],
        droppedAttributesCount: 0,
        flags: 1,
        traceId: "ffffffffffffffffffffffffffffffff",
        spanId: "ffffffffffffffff",
        ...over
      }
      if (over.body === undefined) delete rec.body
      if (over.traceId === undefined) {
        delete rec.traceId
        delete rec.spanId
      }
      logPayloads.push([
        id,
        {
          resourceLogs: [
            {
              resource: serviceResource,
              scopeLogs: [{ scope: { name: "logger", version: "2" }, logRecords: [rec], schemaUrl: "log-schema" }],
              schemaUrl: "rl"
            }
          ]
        }
      ])
    }

    // Wave 10 combined logs fixture (kept as one multi-body case)
    logPayloads.push([
      "wave10-combined",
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
                    attributes: [attr("a", { stringValue: "b" })],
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
                  { timeUnixNano: "300", body: { doubleValue: Infinity }, attributes: [] },
                  { timeUnixNano: "301", body: { doubleValue: NaN }, attributes: [] },
                  { timeUnixNano: "302", body: { boolValue: false }, attributes: [] },
                  {
                    timeUnixNano: "303",
                    body: { arrayValue: { values: [{ stringValue: "x" }, { intValue: "2" }] } },
                    attributes: []
                  },
                  { timeUnixNano: "304", body: { intValue: "-9223372036854775808" }, attributes: [] },
                  { timeUnixNano: "305", body: { intValue: "9223372036854775807" }, attributes: [] }
                ]
              }
            ]
          }
        ]
      }
    ])

    // Wave 19: additional OTLP traces, metrics, and logs cases
    const fillSpan = (sp) => ({
      attributes: [],
      droppedAttributesCount: 0,
      events: [],
      droppedEventsCount: 0,
      links: [],
      droppedLinksCount: 0,
      status: { code: 0 },
      ...sp
    })
    const extraTraces = [
      ["span-all-kinds-batch", {
        resourceSpans: [{
          resource: serviceResource,
          scopeSpans: [{
            scope: { name: "wave19", version: "1.0" },
            spans: [1, 2, 3, 4, 5].map((k) => fillSpan({
              traceId: "0102030405060708090a0b0c0d0e0f10",
              spanId: "000000000000000" + k,
              name: "kind-" + k,
              kind: k,
              startTimeUnixNano: String(k * 100),
              endTimeUnixNano: String(k * 100 + 50),
              attributes: [attr("k", { intValue: String(k) })],
              status: { code: k === 3 ? 2 : 1, message: k === 3 ? "err" : "" }
            }))
          }]
        }]
      }],
      ["span-parent-and-tracestate", {
        resourceSpans: [{
          resource: serviceResource,
          scopeSpans: [{
            scope: { name: "ts" },
            spans: [fillSpan({
              traceId: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
              spanId: "bbbbbbbbbbbbbbbb",
              parentSpanId: "cccccccccccccccc",
              traceState: "rojo=00f067aa0ba902b7,congo=t61rcWkgMzE",
              name: "child-span",
              kind: 2,
              startTimeUnixNano: "1000",
              endTimeUnixNano: "2000",
              attributes: [attr("http.method", { stringValue: "POST" }), attr("http.status_code", { intValue: "201" })],
              droppedAttributesCount: 2,
              flags: 257
            })]
          }]
        }]
      }],
      ["span-rich-events-and-links", {
        resourceSpans: [{
          resource: serviceResource,
          scopeSpans: [{
            scope: { name: "ev" },
            spans: [fillSpan({
              traceId: "11111111111111111111111111111111",
              spanId: "2222222222222222",
              name: "with-events-links",
              kind: 1,
              startTimeUnixNano: "10",
              endTimeUnixNano: "90",
              events: [
                { timeUnixNano: "20", name: "ev1", attributes: [attr("a", { stringValue: "x" })], droppedAttributesCount: 1 },
                { timeUnixNano: "50", name: "ev2", attributes: [attr("b", { boolValue: true }), attr("c", { doubleValue: 3.14 })], droppedAttributesCount: 0 }
              ],
              droppedEventsCount: 3,
              links: [
                { traceId: "33333333333333333333333333333333", spanId: "4444444444444444", traceState: "k=v", attributes: [attr("rel", { stringValue: "parent" })], droppedAttributesCount: 0, flags: 1 },
                { traceId: "55555555555555555555555555555555", spanId: "6666666666666666", attributes: [], droppedAttributesCount: 2 }
              ],
              droppedLinksCount: 1,
              status: { code: 2, message: "boom" }
            })]
          }]
        }]
      }],
      ["span-multi-resource-batch", {
        resourceSpans: [
          { resource: { attributes: [attr("service.name", { stringValue: "svc-a" })], droppedAttributesCount: 0 }, scopeSpans: [{ scope: { name: "s1" }, spans: [fillSpan({ traceId: "01010101010101010101010101010101", spanId: "0202020202020202", name: "a", kind: 1, startTimeUnixNano: "1", endTimeUnixNano: "2" })] }] },
          { resource: { attributes: [attr("service.name", { stringValue: "svc-b" })], droppedAttributesCount: 1 }, scopeSpans: [{ scope: { name: "s2" }, spans: [fillSpan({ traceId: "03030303030303030303030303030303", spanId: "0404040404040404", name: "b", kind: 1, startTimeUnixNano: "3", endTimeUnixNano: "4" })] }] }
        ]
      }],
      ["span-kvlist-and-nested-array-attrs", {
        resourceSpans: [{
          resource: serviceResource,
          scopeSpans: [{
            scope: { name: "kv" },
            spans: [fillSpan({
              traceId: "abcdef0123456789abcdef0123456789",
              spanId: "0123456789abcdef",
              name: "nested-attrs",
              kind: 1,
              startTimeUnixNano: "100",
              endTimeUnixNano: "200",
              attributes: [
                attr("meta", { kvlistValue: { values: [attr("k1", { stringValue: "v1" }), attr("k2", { intValue: "42" })] } }),
                attr("matrix", { arrayValue: { values: [{ arrayValue: { values: [{ intValue: "1" }, { intValue: "2" }] } }] } })
              ]
            })]
          }]
        }]
      }],
      ["span-status-unset-and-ok", {
        resourceSpans: [{
          resource: serviceResource,
          scopeSpans: [{
            scope: { name: "st" },
            spans: [
              fillSpan({ traceId: "1234567890abcdef1234567890abcdef", spanId: "1234567890abcdef", name: "unset", kind: 1, startTimeUnixNano: "1", endTimeUnixNano: "2", status: { code: 0 } }),
              fillSpan({ traceId: "1234567890abcdef1234567890abcdef", spanId: "fedcba0987654321", name: "ok", kind: 1, startTimeUnixNano: "2", endTimeUnixNano: "3", status: { code: 1, message: "fine" } })
            ]
          }]
        }]
      }],
      ["span-unicode-name-and-attrs", {
        resourceSpans: [{
          resource: serviceResource,
          scopeSpans: [{
            scope: { name: "uni" },
            spans: [fillSpan({
              traceId: "00112233445566778899aabbccddeeff",
              spanId: "ffeeddccbbaa9988",
              name: "处理请求/🚀",
              kind: 1,
              startTimeUnixNano: "50",
              endTimeUnixNano: "60",
              attributes: [attr("user.name", { stringValue: "café" })]
            })]
          }]
        }]
      }],
      ["span-empty-scope-spans", {
        resourceSpans: [{ resource: serviceResource, scopeSpans: [] }]
      }]
    ]
    for (const [id, payload] of extraTraces) {
      add("traces.protobuf", id, payload, attempt(() => enc("traces", payload)))
    }

    const extraMetrics = [
      ["sum-monotonic-cumulative-int", {
        resourceMetrics: [{
          resource: serviceResource,
          scopeMetrics: [{
            scope: { name: "m" },
            metrics: [{
              name: "requests_total",
              description: "Total requests",
              unit: "1",
              sum: {
                aggregationTemporality: 2,
                isMonotonic: true,
                dataPoints: [
                  { attributes: [attr("method", { stringValue: "GET" })], startTimeUnixNano: "100", timeUnixNano: "200", asInt: "42" },
                  { attributes: [attr("method", { stringValue: "POST" })], startTimeUnixNano: "100", timeUnixNano: "200", asInt: "7" }
                ]
              }
            }]
          }]
        }]
      }],
      ["sum-non-monotonic-delta-double", {
        resourceMetrics: [{
          resource: serviceResource,
          scopeMetrics: [{
            scope: { name: "m" },
            metrics: [{
              name: "balance_delta",
              unit: "USD",
              sum: {
                aggregationTemporality: 1,
                isMonotonic: false,
                dataPoints: [{ attributes: [], startTimeUnixNano: "10", timeUnixNano: "20", asDouble: -12.5 }]
              }
            }]
          }]
        }]
      }],
      ["gauge-int-and-double", {
        resourceMetrics: [{
          resource: serviceResource,
          scopeMetrics: [{
            scope: { name: "g" },
            metrics: [{
              name: "cpu_usage",
              description: "CPU",
              unit: "%",
              gauge: {
                dataPoints: [
                  { attributes: [attr("core", { intValue: "0" })], timeUnixNano: "100", asDouble: 0.75 },
                  { attributes: [attr("core", { intValue: "1" })], timeUnixNano: "100", asInt: "1" }
                ]
              }
            }]
          }]
        }]
      }],
      ["gauge-with-flags-and-start-time", {
        resourceMetrics: [{
          resource: serviceResource,
          scopeMetrics: [{
            scope: { name: "g" },
            metrics: [{
              name: "mem_bytes",
              gauge: {
                dataPoints: [{ attributes: [attr("host", { stringValue: "h1" })], startTimeUnixNano: "1", timeUnixNano: "2", asInt: "1048576", flags: 1 }]
              }
            }]
          }]
        }]
      }],
      ["histogram-full-bounds", {
        resourceMetrics: [{
          resource: serviceResource,
          scopeMetrics: [{
            scope: { name: "h" },
            metrics: [{
              name: "http_latency",
              unit: "ms",
              histogram: {
                aggregationTemporality: 2,
                dataPoints: [{
                  attributes: [attr("route", { stringValue: "/api" })],
                  startTimeUnixNano: "1000",
                  timeUnixNano: "2000",
                  count: 5,
                  sum: 125.5,
                  bucketCounts: [1, 2, 1, 1],
                  explicitBounds: [10.0, 50.0, 100.0],
                  min: 5.0,
                  max: 110.5
                }]
              }
            }]
          }]
        }]
      }],
      ["histogram-delta-no-minmax", {
        resourceMetrics: [{
          resource: serviceResource,
          scopeMetrics: [{
            scope: { name: "h" },
            metrics: [{
              name: "queue_wait",
              histogram: {
                aggregationTemporality: 1,
                dataPoints: [{
                  attributes: [],
                  startTimeUnixNano: "1",
                  timeUnixNano: "2",
                  count: 0,
                  bucketCounts: [0, 0],
                  explicitBounds: [1.0]
                }]
              }
            }]
          }]
        }]
      }],
      ["summary-multiple-quantiles", {
        resourceMetrics: [{
          resource: serviceResource,
          scopeMetrics: [{
            scope: { name: "s" },
            metrics: [{
              name: "rpc_duration",
              unit: "s",
              summary: {
                dataPoints: [{
                  attributes: [attr("svc", { stringValue: "auth" })],
                  startTimeUnixNano: "10",
                  timeUnixNano: "20",
                  count: 100,
                  sum: 45.2,
                  quantileValues: [
                    { quantile: 0.0, value: 0.01 },
                    { quantile: 0.5, value: 0.35 },
                    { quantile: 0.95, value: 0.9 },
                    { quantile: 1.0, value: 2.1 }
                  ]
                }]
              }
            }]
          }]
        }]
      }],
      ["metrics-multi-resource-batch", {
        resourceMetrics: [
          { resource: { attributes: [attr("service.name", { stringValue: "r1" })], droppedAttributesCount: 0 }, scopeMetrics: [{ scope: { name: "s1" }, metrics: [{ name: "m1", gauge: { dataPoints: [{ attributes: [], timeUnixNano: "1", asInt: "1" }] } }] }] },
          { resource: { attributes: [attr("service.name", { stringValue: "r2" })], droppedAttributesCount: 0 }, scopeMetrics: [{ scope: { name: "s2" }, metrics: [{ name: "m2", gauge: { dataPoints: [{ attributes: [], timeUnixNano: "2", asDouble: 2.5 }] } }] }] }
        ]
      }],
      ["metrics-empty-resource-metrics", { resourceMetrics: [] }],
      ["metrics-mixed-types-same-scope", {
        resourceMetrics: [{
          resource: serviceResource,
          scopeMetrics: [{
            scope: { name: "mixed", version: "2.0" },
            metrics: [
              { name: "c", sum: { aggregationTemporality: 2, isMonotonic: true, dataPoints: [{ attributes: [], timeUnixNano: "1", asInt: "10" }] } },
              { name: "g", gauge: { dataPoints: [{ attributes: [], timeUnixNano: "1", asDouble: 3.5 }] } },
              { name: "h", histogram: { aggregationTemporality: 2, dataPoints: [{ attributes: [], timeUnixNano: "1", count: 1, sum: 2.0, bucketCounts: [1, 0], explicitBounds: [5.0] }] } }
            ]
          }]
        }]
      }],
      ["metrics-negative-int-gauge", {
        resourceMetrics: [{
          resource: serviceResource,
          scopeMetrics: [{
            scope: { name: "g" },
            metrics: [{ name: "temp", gauge: { dataPoints: [{ attributes: [], timeUnixNano: "1", asInt: "-273" }] } }]
          }]
        }]
      }],
      ["metrics-large-int-counter", {
        resourceMetrics: [{
          resource: serviceResource,
          scopeMetrics: [{
            scope: { name: "c" },
            metrics: [{ name: "bytes", sum: { aggregationTemporality: 2, isMonotonic: true, dataPoints: [{ attributes: [], timeUnixNano: "1", asInt: "9007199254740991" }] } }]
          }]
        }]
      }]
    ]
    for (const [id, payload] of extraMetrics) {
      add("metrics.protobuf", id, payload, attempt(() => enc("metrics", payload)))
    }

    const fillLog = (lr) => ({ attributes: [], droppedAttributesCount: 0, ...lr })
    const extraLogs = [
      ["severity-trace", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "1", severityNumber: 1, severityText: "TRACE", body: { stringValue: "t" } })] }] }] }],
      ["severity-debug", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "2", severityNumber: 5, severityText: "DEBUG", body: { stringValue: "d" } })] }] }] }],
      ["severity-info", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "3", severityNumber: 9, severityText: "INFO", body: { stringValue: "i" } })] }] }] }],
      ["severity-warn", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "4", severityNumber: 13, severityText: "WARN", body: { stringValue: "w" } })] }] }] }],
      ["severity-fatal", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "5", severityNumber: 21, severityText: "FATAL", body: { stringValue: "f" } })] }] }] }],
      ["wave19-body-kvlist", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "6", severityNumber: 9, body: { kvlistValue: { values: [attr("msg", { stringValue: "hi" }), attr("n", { intValue: "3" })] } } })] }] }] }],
      ["wave19-body-bytes", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "7", severityNumber: 9, body: { bytesValue: b64([1, 2, 3, 4]) } })] }] }] }],
      ["multi-resource-logs", {
        resourceLogs: [
          { resource: { attributes: [attr("service.name", { stringValue: "a" })], droppedAttributesCount: 0 }, scopeLogs: [{ scope: { name: "s1" }, logRecords: [fillLog({ timeUnixNano: "1", body: { stringValue: "a" } })] }] },
          { resource: { attributes: [attr("service.name", { stringValue: "b" })], droppedAttributesCount: 0 }, scopeLogs: [{ scope: { name: "s2" }, logRecords: [fillLog({ timeUnixNano: "2", body: { stringValue: "b" } })] }] }
        ]
      }],
      ["empty-resource-logs", { resourceLogs: [] }],
      ["trace-correlation-with-flags", {
        resourceLogs: [{
          resource: serviceResource,
          scopeLogs: [{
            scope: { name: "corr", version: "1.0" },
            logRecords: [fillLog({
              timeUnixNano: "100",
              observedTimeUnixNano: "105",
              severityNumber: 17,
              severityText: "ERROR",
              body: { stringValue: "failed" },
              attributes: [attr("err.type", { stringValue: "Timeout" })],
              flags: 1,
              traceId: "0123456789abcdef0123456789abcdef",
              spanId: "0123456789abcdef"
            })]
          }]
        }]
      }],
      ["unicode-log-body", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "u" }, logRecords: [fillLog({ timeUnixNano: "9", body: { stringValue: "日志: 日本語 & émoji 🎉" } })] }] }] }],
      ["multi-scope-logs", {
        resourceLogs: [{
          resource: serviceResource,
          scopeLogs: [
            { scope: { name: "s1" }, logRecords: [fillLog({ timeUnixNano: "1", body: { stringValue: "one" } })] },
            { scope: { name: "s2" }, logRecords: [fillLog({ timeUnixNano: "2", body: { stringValue: "two" } })] }
          ]
        }]
      }]
    ]
    for (const [id, payload] of extraLogs) {
      logPayloads.push([id, payload])
    }

    for (const [id, payload] of logPayloads) {
      add("logs.protobuf", id, payload, attempt(() => enc("logs", payload)))
    }


    // -------------------------------------------------------------------------
    // Wave 22: Deep OTLP protobuf boundary cases + OtlpResource parity (+68 cases)
    // -------------------------------------------------------------------------
    const OtlpResource = await load("observability/OtlpResource")

    const w22Traces = [
      ["w22-kind-unspecified", { resourceSpans: [{ resource: serviceResource, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ kind: 0, name: "k0" })] }] }] }],
      ["w22-kind-internal", { resourceSpans: [{ resource: serviceResource, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ kind: 1, name: "k1" })] }] }] }],
      ["w22-kind-server", { resourceSpans: [{ resource: serviceResource, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ kind: 2, name: "k2" })] }] }] }],
      ["w22-kind-client", { resourceSpans: [{ resource: serviceResource, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ kind: 3, name: "k3" })] }] }] }],
      ["w22-kind-producer", { resourceSpans: [{ resource: serviceResource, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ kind: 4, name: "k4" })] }] }] }],
      ["w22-kind-consumer", { resourceSpans: [{ resource: serviceResource, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ kind: 5, name: "k5" })] }] }] }],
      ["w22-status-ok-msg", { resourceSpans: [{ resource: serviceResource, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ status: { code: 1, message: "all good" } })] }] }] }],
      ["w22-status-err-empty-msg", { resourceSpans: [{ resource: serviceResource, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ status: { code: 2, message: "" } })] }] }] }],
      ["w22-status-unset-msg", { resourceSpans: [{ resource: serviceResource, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ status: { code: 0, message: "ignored?" } })] }] }] }],
      ["w22-flags-u32max", { resourceSpans: [{ resource: serviceResource, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ flags: 4294967295 })] }] }] }],
      ["w22-tracestate-multi", { resourceSpans: [{ resource: serviceResource, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ traceState: "rojo=00f067aa0ba902b7,congo=t61rcWkgMzE" })] }] }] }],
      ["w22-dropped-counts", { resourceSpans: [{ resource: serviceResource, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ droppedAttributesCount: 7, droppedEventsCount: 11, droppedLinksCount: 13 })] }] }] }],
      ["w22-schema-urls", { resourceSpans: [{ resource: serviceResource, schemaUrl: "https://opentelemetry.io/schemas/1.26.0", scopeSpans: [{ scope: { name: "t", version: "2.3.4", attributes: [attr("scope.k", { stringValue: "v" })], droppedAttributesCount: 2 }, schemaUrl: "https://opentelemetry.io/schemas/1.27.0", spans: [baseSpan({ name: "s" })] }] }] }],
      ["w22-events-multi", { resourceSpans: [{ resource: serviceResource, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ events: [
        { timeUnixNano: "100", name: "ev1", attributes: [attr("a", { intValue: "1" })], droppedAttributesCount: 1 },
        { timeUnixNano: "9223372036854775807", name: "事件🎉", attributes: [], droppedAttributesCount: 0 }
      ] })] }] }] }],
      ["w22-links-multi", { resourceSpans: [{ resource: serviceResource, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ links: [
        { traceId: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", spanId: "bbbbbbbbbbbbbbbb", traceState: "k=v", attributes: [attr("l", { boolValue: true })], droppedAttributesCount: 2, flags: 1 },
        { traceId: "00000000000000000000000000000001", spanId: "0000000000000002", traceState: "", attributes: [], droppedAttributesCount: 0, flags: 0 }
      ] })] }] }] }],
      ["w22-parent-upper-hex", { resourceSpans: [{ resource: serviceResource, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ parentSpanId: "0123456789ABCDEF" })] }] }] }],
      ["w22-long-varint-200", { resourceSpans: [{ resource: { attributes: [attr("big", { stringValue: "a".repeat(200) })], droppedAttributesCount: 0 }, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ name: "n".repeat(160) })] }] }] }],
      ["w22-deep-nested-kv", { resourceSpans: [{ resource: { attributes: [attr("root", { kvlistValue: { values: [attr("arr", { arrayValue: { values: [{ kvlistValue: { values: [attr("leaf", { intValue: "-999" })] } }] } })] } })], droppedAttributesCount: 0 }, scopeSpans: [] }] }],
      ["w22-ts-zero-and-u64max", { resourceSpans: [{ resource: serviceResource, scopeSpans: [{ scope: { name: "t" }, spans: [baseSpan({ startTimeUnixNano: "0", endTimeUnixNano: "18446744073709551615" })] }] }] }],
      ["w22-empty-scope-spans", { resourceSpans: [{ resource: emptyResource, scopeSpans: [{ scope: { name: "" }, spans: [] }] }] }],
    ]
    for (const [id, payload] of w22Traces) {
      add("traces.protobuf", id, payload, attempt(() => enc("traces", payload)))
    }

    const w22Metrics = [
      ["w22-gauge-multi-dp", { resourceMetrics: [{ resource: serviceResource, scopeMetrics: [{ scope: { name: "m" }, metrics: [{ name: "g", description: "desc", unit: "ms", gauge: { dataPoints: [
        { attributes: [attr("k", { stringValue: "a" })], startTimeUnixNano: "1", timeUnixNano: "2", asInt: "-9223372036854775808", flags: 0 },
        { attributes: [], startTimeUnixNano: "2", timeUnixNano: "3", asDouble: "-0", flags: 1 },
        { attributes: [], startTimeUnixNano: "3", timeUnixNano: "4", asDouble: NaN, flags: 0 }
      ] } }] }] }] }],
      ["w22-gauge-inf-ninf", { resourceMetrics: [{ resource: serviceResource, scopeMetrics: [{ scope: { name: "m" }, metrics: [{ name: "gi", description: "", unit: "1", gauge: { dataPoints: [
        { attributes: [], startTimeUnixNano: "0", timeUnixNano: "10", asDouble: Infinity, flags: 0 },
        { attributes: [], startTimeUnixNano: "0", timeUnixNano: "11", asDouble: -Infinity, flags: 0 }
      ] } }] }] }] }],
      ["w22-sum-unspec-nonmono", { resourceMetrics: [{ resource: serviceResource, scopeMetrics: [{ scope: { name: "m" }, metrics: [{ name: "s0", description: "d", unit: "By", sum: { dataPoints: [{ attributes: [], startTimeUnixNano: "1", timeUnixNano: "2", asInt: "0", flags: 0 }], aggregationTemporality: 0, isMonotonic: false } }] }] }] }],
      ["w22-sum-delta-mono", { resourceMetrics: [{ resource: serviceResource, scopeMetrics: [{ scope: { name: "m" }, metrics: [{ name: "s1", description: "", unit: "", sum: { dataPoints: [{ attributes: [], startTimeUnixNano: "1", timeUnixNano: "2", asInt: "42", flags: 0 }], aggregationTemporality: 1, isMonotonic: true } }] }] }] }],
      ["w22-sum-cumul-nonmono", { resourceMetrics: [{ resource: serviceResource, scopeMetrics: [{ scope: { name: "m" }, metrics: [{ name: "s2", description: "", unit: "", sum: { dataPoints: [{ attributes: [], startTimeUnixNano: "1", timeUnixNano: "2", asDouble: -3.25, flags: 0 }], aggregationTemporality: 2, isMonotonic: false } }] }] }] }],
      ["w22-hist-empty-buckets", { resourceMetrics: [{ resource: serviceResource, scopeMetrics: [{ scope: { name: "m" }, metrics: [{ name: "h0", description: "", unit: "ms", histogram: { dataPoints: [{ attributes: [], startTimeUnixNano: "1", timeUnixNano: "2", count: "0", bucketCounts: [], explicitBounds: [], flags: 0 }], aggregationTemporality: 2 } }] }] }] }],
      ["w22-hist-10-buckets", { resourceMetrics: [{ resource: serviceResource, scopeMetrics: [{ scope: { name: "m" }, metrics: [{ name: "h10", description: "lat", unit: "ms", histogram: { dataPoints: [{ attributes: [attr("route", { stringValue: "/api" })], startTimeUnixNano: "10", timeUnixNano: "20", count: "15", sum: 123.5, bucketCounts: ["1","2","3","4","2","1","1","0","1","0","0"], explicitBounds: [1,2,5,10,25,50,100,250,500,1000], min: 0.5, max: 420.0, flags: 0 }], aggregationTemporality: 2 } }] }] }] }],
      ["w22-hist-delta-no-sum", { resourceMetrics: [{ resource: serviceResource, scopeMetrics: [{ scope: { name: "m" }, metrics: [{ name: "hd", description: "", unit: "", histogram: { dataPoints: [{ attributes: [], startTimeUnixNano: "1", timeUnixNano: "2", count: "3", bucketCounts: ["1", "2"], explicitBounds: [10], flags: 1 }], aggregationTemporality: 1 } }] }] }] }],
      ["w22-hist-neg0-sum", { resourceMetrics: [{ resource: serviceResource, scopeMetrics: [{ scope: { name: "m" }, metrics: [{ name: "hz", description: "", unit: "", histogram: { dataPoints: [{ attributes: [], startTimeUnixNano: "1", timeUnixNano: "2", count: "1", sum: "-0", bucketCounts: ["1"], explicitBounds: [], min: "-0", max: "-0", flags: 0 }], aggregationTemporality: 2 } }] }] }] }],
      ["w22-hist-exemplars", { resourceMetrics: [{ resource: serviceResource, scopeMetrics: [{ scope: { name: "m" }, metrics: [{ name: "he", description: "", unit: "ms", histogram: { dataPoints: [{ attributes: [], startTimeUnixNano: "1", timeUnixNano: "2", count: "2", sum: 15, bucketCounts: ["1","1"], explicitBounds: [10], flags: 0, exemplars: [
        { filteredAttributes: [attr("ex", { stringValue: "1" })], timeUnixNano: "2", asDouble: 12.5, spanId: "0123456789abcdef", traceId: "0123456789abcdef0123456789abcdef" },
        { filteredAttributes: [], timeUnixNano: "3", asInt: "7", spanId: "fedcba9876543210", traceId: "fedcba9876543210fedcba9876543210" }
      ] }], aggregationTemporality: 2 } }] }] }] }],
      ["w22-summary-5-quantiles", { resourceMetrics: [{ resource: serviceResource, scopeMetrics: [{ scope: { name: "m" }, metrics: [{ name: "sumq", description: "q", unit: "s", summary: { dataPoints: [{ attributes: [attr("env", { stringValue: "prod" })], startTimeUnixNano: "1", timeUnixNano: "100", count: "1000", sum: 456.78, quantileValues: [
        { quantile: 0, value: 0.01 },
        { quantile: 0.5, value: 0.25 },
        { quantile: 0.95, value: 1.2 },
        { quantile: 0.99, value: 3.4 },
        { quantile: 1, value: 9.9 }
      ], flags: 0 }] } }] }] }] }],
      ["w22-metric-unicode-meta", { resourceMetrics: [{ resource: serviceResource, scopeMetrics: [{ scope: { name: "指标", version: "1.0" }, metrics: [{ name: "延迟_ms", description: "请求延迟 🚀", unit: "毫秒", gauge: { dataPoints: [{ attributes: [], startTimeUnixNano: "1", timeUnixNano: "2", asInt: "10", flags: 0 }] } }] }] }] }],
      ["w22-metric-schema-urls", { resourceMetrics: [{ resource: serviceResource, schemaUrl: "https://opentelemetry.io/schemas/1.26.0", scopeMetrics: [{ scope: { name: "m", version: "3.0", attributes: [attr("sk", { intValue: "7" })], droppedAttributesCount: 1 }, schemaUrl: "https://opentelemetry.io/schemas/1.27.0", metrics: [] }] }] }],
      ["w22-gauge-i64max", { resourceMetrics: [{ resource: serviceResource, scopeMetrics: [{ scope: { name: "m" }, metrics: [{ name: "gmax", description: "", unit: "", gauge: { dataPoints: [{ attributes: [], startTimeUnixNano: "0", timeUnixNano: "1", asInt: "9223372036854775807", flags: 0 }] } }] }] }] }],
      ["w22-gauge-exemplar", { resourceMetrics: [{ resource: serviceResource, scopeMetrics: [{ scope: { name: "m" }, metrics: [{ name: "gex", description: "", unit: "", gauge: { dataPoints: [{ attributes: [], startTimeUnixNano: "0", timeUnixNano: "1", asDouble: 3.14, flags: 0, exemplars: [{ filteredAttributes: [], timeUnixNano: "1", asDouble: 3.14, spanId: "", traceId: "" }] }] } }] }] }] }],
      ["w22-sum-exemplar", { resourceMetrics: [{ resource: serviceResource, scopeMetrics: [{ scope: { name: "m" }, metrics: [{ name: "sex", description: "", unit: "", sum: { dataPoints: [{ attributes: [], startTimeUnixNano: "0", timeUnixNano: "1", asInt: "1", flags: 0, exemplars: [{ filteredAttributes: [attr("k", { boolValue: false })], timeUnixNano: "1", asInt: "1", spanId: "0123456789abcdef", traceId: "0123456789abcdef0123456789abcdef" }] }], aggregationTemporality: 2, isMonotonic: true } }] }] }] }],
      ["w22-multi-metrics-in-scope", { resourceMetrics: [{ resource: serviceResource, scopeMetrics: [{ scope: { name: "m" }, metrics: [
        { name: "m1", description: "", unit: "", gauge: { dataPoints: [{ attributes: [], startTimeUnixNano: "0", timeUnixNano: "1", asInt: "1", flags: 0 }] } },
        { name: "m2", description: "", unit: "", sum: { dataPoints: [{ attributes: [], startTimeUnixNano: "0", timeUnixNano: "1", asInt: "2", flags: 0 }], aggregationTemporality: 2, isMonotonic: true } }
      ] }] }] }],
      ["w22-empty-resource-metrics", { resourceMetrics: [] }],
    ]
    for (const [id, payload] of w22Metrics) {
      add("metrics.protobuf", id, payload, attempt(() => enc("metrics", payload)))
    }

    const w22Logs = [
      ["w22-obs-zero", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "100", observedTimeUnixNano: "0", body: { stringValue: "z" } })] }] }] }],
      ["w22-obs-later", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "100", observedTimeUnixNano: "250", body: { stringValue: "later" } })] }] }] }],
      ["w22-sev-0", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "1", severityNumber: 0, severityText: "", body: { stringValue: "s0" } })] }] }] }],
      ["w22-sev-24", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "1", severityNumber: 24, severityText: "FATAL4", body: { stringValue: "s24" } })] }] }] }],
      ["w22-body-bool-true", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "1", body: { boolValue: true } })] }] }] }],
      ["w22-body-bool-false", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "1", body: { boolValue: false } })] }] }] }],
      ["w22-body-int-min", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "1", body: { intValue: "-9223372036854775808" } })] }] }] }],
      ["w22-body-dbl-neg0", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "1", body: { doubleValue: "-0" } })] }] }] }],
      ["w22-body-array-nested", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "1", body: { arrayValue: { values: [{ stringValue: "a" }, { arrayValue: { values: [{ intValue: "2" }] } }] } } })] }] }] }],
      ["w22-dropped-attrs", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "1", droppedAttributesCount: 9, body: { stringValue: "d" } })] }] }] }],
      ["w22-schema-urls", { resourceLogs: [{ resource: serviceResource, schemaUrl: "https://opentelemetry.io/schemas/1.26.0", scopeLogs: [{ scope: { name: "l", version: "0.9", attributes: [attr("k", { stringValue: "v" })], droppedAttributesCount: 3 }, schemaUrl: "https://opentelemetry.io/schemas/1.27.0", logRecords: [fillLog({ timeUnixNano: "1", body: { stringValue: "u" } })] }] }] }],
      ["w22-long-body-200", { resourceLogs: [{ resource: serviceResource, scopeLogs: [{ scope: { name: "l" }, logRecords: [fillLog({ timeUnixNano: "1", body: { stringValue: "L".repeat(200) } })] }] }] }],
    ]
    for (const [id, payload] of w22Logs) {
      add("logs.protobuf", id, payload, attempt(() => enc("logs", payload)))
    }

    // OtlpResource.unknownToAttributeValue (+12 cases)
    const attrValCases = [
      ["str", "hello"],
      ["str-empty", ""],
      ["str-unicode", "你好🚀"],
      ["bool-true", true],
      ["bool-false", false],
      ["int-0", 0],
      ["int-42", 42],
      ["int-neg", -7],
      ["float", 3.5],
      ["null", null],
      ["arr-mixed", ["a", 1, true, 2.5]],
      ["obj-nested", { a: "x", b: 2, c: [true, "y"] }],
    ]
    for (const [id, val] of attrValCases) {
      add("resource.unknown_to_attr", id, val, OtlpResource.unknownToAttributeValue(val))
    }

    // OtlpResource.entriesToAttributes (+6 cases)
    const entriesCases = [
      ["empty", []],
      ["single", [["service.name", "api"]]],
      ["mixed", [["a", "s"], ["b", 10], ["c", true], ["d", 1.5]]],
      ["nested", [["meta", { k: "v", n: 3 }], ["tags", ["x", "y"]]]],
      ["unicode-keys", [["键", "值"], ["emoji", "🎯"]]],
      ["dup-keys", [["k", "first"], ["k", "second"]]],
    ]
    for (const [id, entries] of entriesCases) {
      add("resource.entries_to_attrs", id, entries, OtlpResource.entriesToAttributes(entries))
    }

    return out
  }
}
