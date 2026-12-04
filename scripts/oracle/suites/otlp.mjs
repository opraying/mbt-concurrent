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

    for (const [id, payload] of logPayloads) {
      add("logs.protobuf", id, payload, attempt(() => enc("logs", payload)))
    }

    return out
  }
}
