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
    return out
  }
}