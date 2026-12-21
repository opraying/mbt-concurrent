// Data collections: Chunk operations on random integer arrays and Graph
// algorithms on random small graphs. Graph nodes are 0..n-1 (node data equals
// the node index); unordered results (components, articulation points,
// bridges, path sets) are sorted on both sides, traversal orders are compared
// as produced.
import { attempt } from "../lib.mjs"

export const suite = {
  name: "collections",
  pkg: "Data",
  async cases({ load, rng }) {
    const C = await load("Chunk")
    const G = await load("Graph")
    const O = await load("Option")
    const Ord = await load("Order")
    const R = await load("Result")
    const r = rng(11)
    const int = (lo, hi) => lo + Math.floor(r() * (hi - lo + 1))
    const out = []
    const A = (c) => C.toArray(c)
    const opt = (o, f = (x) => x) => (O.isSome(o) ? f(o.value) : null)

    // ---- Chunk
    const chunkOps = (xs, k) => {
      const c = C.fromIterable(xs)
      const other = C.fromIterable([k, k + 1, 3, 1])
      return {
        chunksOf: A(C.chunksOf(c, Math.max(k, 1))).map(A),
        dedupe: A(C.dedupe(c)),
        dedupeAdjacent: A(C.dedupeAdjacent(c)),
        difference: A(C.difference(c, other)),
        intersection: A(C.intersection(c, other)),
        take: A(C.take(c, k)), drop: A(C.drop(c, k)), takeRight: A(C.takeRight(c, k)), dropRight: A(C.dropRight(c, k)),
        takeWhile: A(C.takeWhile(c, (x) => x < k)), dropWhile: A(C.dropWhile(c, (x) => x < k)),
        splitAt: C.splitAt(c, k).map(A), splitWhere: C.splitWhere(c, (x) => x >= k).map(A),
        split: A(C.split(c, Math.max(k, 1))).map(A),
        sort: A(C.sort(c, Ord.Number)), reverse: A(C.reverse(c)),
        mapAccum: (([s, ys]) => [s, A(ys)])(C.mapAccum(c, 0, (s, a) => [s + a, s * 10 + a])),
        remove: A(C.remove(c, k)), replace: opt(C.replace(c, k, 99), A), modify: opt(C.modify(c, k, (x) => x * 2), A),
        findFirstIndex: opt(C.findFirstIndex(c, (x) => x >= k)), findLastIndex: opt(C.findLastIndex(c, (x) => x >= k)),
        get: opt(C.get(c, k)), head: opt(C.head(c)), last: opt(C.last(c)),
        zip: A(C.zip(c, other)), contains: C.contains(c, k), every: C.every(c, (x) => x < 7), some: C.some(c, (x) => x > 7)
      }
    }
    for (let i = 0; i < 120; i++) {
      const xs = Array.from({ length: int(0, 10) }, () => int(0, 9))
      const k = int(-1, 6)
      out.push({ id: `chunk/${i}`, op: "chunk", in: [xs, k], out: chunkOps(xs, k) })
      const other = [k, k + 1, 3, 1]
      // Effect's union returns `that` unchanged (duplicates kept) when `self` is empty.
      out.push({
        id: `chunk.union/${i}`, op: "chunk.union", tags: [xs.length === 0 && "union-empty-self"], in: [xs, other],
        out: A(C.union(C.fromIterable(xs), C.fromIterable(other)))
      })
    }
    // More Chunk operations (wave 4 audit).
    const chunkOps2 = (xs, k) => {
      const c = C.fromIterable(xs)
      const other = C.fromIterable([k, k + 1, 3, 1])
      return {
        filter: A(C.filter(c, (x) => x % 2 === 0)),
        filterMapWhile: A(C.filterMapWhile(c, (x) => (x < k ? R.succeed(x * 2) : R.fail(x)))),
        // [excluded, satisfying]
        partition: C.partition(c, (x) => (x < k ? R.succeed(x) : R.fail(x))).map(A),
        flatMap: A(C.flatMap(c, (x) => C.fromIterable(x % 3 === 0 ? [] : [x, -x]))),
        reduceRight: C.reduceRight(c, "", (acc, x) => acc + String(x)),
        findFirst: opt(C.findFirst(c, (x) => x >= k)),
        findLast: opt(C.findLast(c, (x) => x >= k)),
        tail: opt(C.tail(c), A),
        zipWith: A(C.zipWith(c, other, (a, b) => a * 10 + b)),
        sortWith: A(C.sortWith(c, (x) => -x, Ord.Number)),
        differenceWith: A(C.differenceWith((a, b) => a % 3 === b % 3)(c, other)),
        prependAll: A(C.prependAll(c, other)),
        appendAll: A(C.appendAll(c, other)),
        join: C.join(C.map(c, String), "-")
      }
    }
    // A separate generator keeps the other cases' inputs unchanged.
    const r2 = rng(13)
    const int2 = (lo, hi) => lo + Math.floor(r2() * (hi - lo + 1))
    for (let i = 0; i < 80; i++) {
      const xs = Array.from({ length: int2(0, 9) }, () => int2(0, 9))
      const k = int2(-1, 6)
      out.push({ id: `chunk2/${i}`, op: "chunk2", in: [xs, k], out: chunkOps2(xs, k) })
    }
    for (const n of [0, 1, 4]) {
      // Effect's makeBy builds a non-empty chunk: a length below 1 counts as 1.
      out.push({ id: `chunk.makeBy/${n}`, op: "chunk.makeBy", tags: [n < 1 && "makeby-nonempty"], in: n, out: attempt(() => A(C.makeBy(n, (i) => i * i))) })
    }
    for (const [a, b] of [[1, 4], [3, 3], [5, 2], [-2, 1]]) {
      out.push({ id: `chunk.range/${a}/${b}`, op: "chunk.range", in: [a, b], out: A(C.range(a, b)) })
    }

    // ---- Graph
    const sortNums = (xs) => [...xs].sort((a, b) => a - b)
    const sortComps = (cs) => cs.map(sortNums).sort((a, b) => a[0] - b[0])
    const build = (directed, n, edges) =>
      (directed ? G.directed : G.undirected)((m) => {
        for (let i = 0; i < n; i++) G.addNode(m, i)
        for (const [s, t, w] of edges) G.addEdge(m, s, t, w)
      })
    const edgeEnds = (g, idx) => {
      const e = O.getOrThrow(G.getEdge(g, idx))
      return [e.source, e.target]
    }
    const walk = (w) => Array.from(G.indices(w))
    const graphCase = (directed, n, edges) => {
      const g = build(directed, n, edges)
      const last = n - 1
      const res = {
        bfs: walk(G.bfs(g, { start: [0] })),
        dfs: walk(G.dfs(g, { start: [0] })),
        dfsPostOrder: walk(G.dfsPostOrder(g, { start: [0] })),
        dijkstra: opt(G.dijkstra(g, { source: 0, target: last, cost: (e) => e }), (p) => [p.distance, p.path]),
        hasPath: G.hasPath(g, last, 0),
        acyclic: G.isAcyclic(g),
        simplePaths: Array.from(G.simplePaths(g, { source: 0, target: last })).map((p) => p.path).map(String).sort(),
      }
      const mst = attempt(() => {
        const f = G.minimumSpanningForest(g, (e) => e)
        return Array.from(G.edges(f)).reduce((acc, [, e]) => acc + e.data, 0)
      })
      if (directed) {
        res.topo = attempt(() => walk(G.topo(g)))
        res.scc = sortComps(G.stronglyConnectedComponents(g))
        res.maxFlow = attempt(() => G.maximumFlow(g, { source: 0, target: last, capacity: (e) => e }).value)
      } else {
        res.components = sortComps(G.connectedComponents(g))
        res.articulation = sortNums(G.articulationPoints(g))
        res.bridges = G.bridges(g).map((i) => sortNums(edgeEnds(g, i))).sort((a, b) => a[0] - b[0] || a[1] - b[1])
        res.bipartite = G.isBipartite(g)
      }
      return [res, mst]
    }
    for (let i = 0; i < 160; i++) {
      const directed = i % 2 === 0
      const n = int(2, 7)
      const seen = new Set()
      const edges = []
      for (let j = int(0, 12); j > 0; j--) {
        const s = int(0, n - 1), t = int(0, n - 1)
        const key = directed ? `${s}>${t}` : `${Math.min(s, t)}-${Math.max(s, t)}`
        if (s === t || seen.has(key)) continue
        seen.add(key)
        edges.push([s, t, int(1, 9)])
      }
      const [res, mst] = graphCase(directed, n, edges)
      const id = `${directed ? "directed" : "undirected"}/${i}`
      out.push({ id: `graph/${id}`, op: "graph", in: { directed, n, edges }, out: res })
      // Effect rejects minimum spanning forests of directed graphs.
      out.push({ id: `graph.mst/${id}`, op: "graph.mst", tags: [directed && "mst-directed"], in: { directed, n, edges }, out: mst })
    }
    // ---- Match (wave 20): value-bound matchers over Json inputs ----------
    const M = await load("Match")
    const preds = {
      isString: (u) => typeof u === "string",
      isNumber: (u) => typeof u === "number",
      isNull: (u) => u === null,
      isArray: (u) => Array.isArray(u),
      truthy: (u) => Boolean(u),
      even: (u) => typeof u === "number" && u % 2 === 0,
      gt3: (u) => typeof u === "number" && u > 3,
      short: (u) => typeof u === "string" && u.length < 3,
      hasA: (u) => u !== null && typeof u === "object" && "a" in u,
      nonEmptyString: M.nonEmptyString,
      defined: M.defined,
      record: M.record,
      any: M.any
    }
    const echo = (label) => (u) => [label, u === undefined ? null : u]
    const runMatch = (spec) => {
      let m = spec.mode === "type" ? M.type() : M.value(spec.input)
      for (const c of spec.clauses) {
        const h = echo(c.out)
        switch (c.t) {
          case "when": m = M.when(preds[c.p], h)(m); break
          case "whenLit": m = M.when(c.v, h)(m); break
          case "not": m = M.not(preds[c.p], h)(m); break
          case "whenOr": m = M.whenOr(...c.ps.map((p) => preds[p]), h)(m); break
          case "whenAnd": m = M.whenAnd(...c.ps.map((p) => preds[p]), h)(m); break
          case "tag": m = M.tag(...c.tags, h)(m); break
          case "tagStartsWith": m = M.tagStartsWith(c.prefix, h)(m); break
          case "discriminator": m = M.discriminator(c.field)(...c.values, h)(m); break
          case "tags": m = M.tags(Object.fromEntries(c.tags.map((t) => [t, echo(c.out + ":" + t)])))(m); break
          case "literals": m = M.literals(Object.fromEntries(c.lits.map((t) => [t, echo(c.out + ":" + t)])))(m); break
          default: throw new Error("match clause " + c.t)
        }
      }
      return attempt(() => {
        const fin = (f) => (spec.mode === "type" ? f(m)(spec.input) : f(m))
        switch (spec.end) {
          case "orElse": return fin(M.orElse(echo("else")))
          case "exhaustive": return fin(M.exhaustive)
          case "option": return O.getOrNull(fin(M.option))
          case "result": { const r = fin(M.result); return R.isSuccess(r) ? { ok: r.success } : { err: r.failure } }
          default: throw new Error("match end")
        }
      })
    }
    const matchInputs = [0, 2, 4, 5, "a", "abc", "", null, true, [1], { _tag: "A", a: 1 }, { _tag: "Alpha" }, { _tag: "B" }, { kind: "x" }, { a: 2 }]
    const clauseSets = [
      [{ t: "when", p: "isNumber", out: "num" }, { t: "when", p: "isString", out: "str" }],
      [{ t: "when", p: "even", out: "even" }, { t: "not", p: "isNumber", out: "notnum" }],
      [{ t: "not", p: "truthy", out: "falsy" }, { t: "when", p: "gt3", out: "gt3" }],
      [{ t: "whenOr", ps: ["isNull", "isArray"], out: "nullOrArr" }, { t: "whenAnd", ps: ["isNumber", "gt3"], out: "numGt3" }],
      [{ t: "tag", tags: ["A"], out: "A" }, { t: "tag", tags: ["B", "C"], out: "BC" }],
      [{ t: "tagStartsWith", prefix: "Al", out: "Al" }, { t: "tags", tags: ["A", "B"], out: "tags" }],
      [{ t: "discriminator", field: "kind", values: ["x"], out: "kindx" }, { t: "when", p: "hasA", out: "hasA" }],
      [{ t: "literals", lits: ["a", 2, 4], out: "lit" }, { t: "when", p: "nonEmptyString", out: "nes" }],
      [{ t: "whenLit", v: 4, out: "four" }, { t: "whenLit", v: "abc", out: "abc" }, { t: "when", p: "defined", out: "defined" }],
      [{ t: "when", p: "record", out: "record" }, { t: "whenAnd", ps: ["isString", "short"], out: "shortStr" }]
    ]
    let mi = 0
    for (const mode of ["value", "type"]) {
      for (let ci = 0; ci < clauseSets.length; ci++) {
        for (const input of matchInputs) {
          for (const end of ["orElse", "exhaustive", "option", "result"]) {
            const spec = { mode, input, clauses: clauseSets[ci], end }
            out.push({ id: "match/" + (mi++), op: "match", in: spec, out: runMatch(spec) })
          }
        }
      }
    }

    // ---- Trie (wave 20): scripted insert/remove with queries afterwards ---
    const T = await load("Trie")
    const r3 = rng(23)
    const pick = (xs) => xs[Math.floor(r3() * xs.length)]
    const words = ["", "a", "ap", "app", "apple", "apples", "application", "apply", "b", "ba", "ban", "banana", "band", "c", "car", "card", "care", "cat", "to", "tea", "ted", "ten", "in", "inn", "A", "App", "a b", "\u00e9", "\u65e5\u672c", "\u65e5\u672c\u8a9e"]
    const prefixes = ["", "a", "ap", "app", "b", "ba", "c", "ca", "t", "te", "i", "z", "A", "\u00e9", "\u65e5"]
    const runTrie = (ops) => {
      let t = T.empty()
      for (const [o, k, v] of ops) {
        if (o === "i") t = T.insert(t, k, v)
        else if (o === "r") t = T.remove(t, k)
        else if (o === "m") t = T.insertMany(t, k.map((kk, i) => [kk, v + i]))
        else if (o === "rm") t = T.removeMany(t, k)
      }
      const opt = (o) => (O.isSome(o) ? o.value : null)
      return {
        size: T.size(t),
        isEmpty: T.isEmpty(t),
        entries: Array.from(t),
        keys: Array.from(T.keys(t)),
        values: Array.from(T.values(t)),
        get: words.map((w) => opt(T.get(t, w))),
        has: words.map((w) => T.has(t, w)),
        longestPrefixOf: words.map((w) => opt(T.longestPrefixOf(t, w))),
        keysWithPrefix: prefixes.map((p) => Array.from(T.keysWithPrefix(t, p))),
        valuesWithPrefix: prefixes.map((p) => Array.from(T.valuesWithPrefix(t, p))),
        entriesWithPrefix: prefixes.map((p) => T.toEntriesWithPrefix(t, p)),
        reduce: T.reduce(t, "", (acc, v, k) => acc + k + "=" + v + ";")
      }
    }
    for (let i = 0; i < 90; i++) {
      const ops = []
      for (let j = int(1, 14); j > 0; j--) {
        const x = r3()
        if (x < 0.6) ops.push(["i", pick(words), int(0, 99)])
        else if (x < 0.85) ops.push(["r", pick(words)])
        else if (x < 0.93) ops.push(["m", Array.from({ length: int(0, 4) }, () => pick(words)), int(0, 50)])
        else ops.push(["rm", Array.from({ length: int(0, 4) }, () => pick(words))])
      }
      out.push({ id: "trie/" + i, op: "trie", in: ops, out: runTrie(ops) })
    }
    return out
  }
}