#!/usr/bin/env node
// API parity matrix: Effect v4 (TypeScript exports) vs opraying/concurrent (pkg.generated.mbti).
//
//   node scripts/api-matrix.mjs                 # write API_MATRIX.md + API_MATRIX.json
//   node scripts/api-matrix.mjs --module Stream # print one module's detail to stdout
//   node scripts/api-matrix.mjs --summary       # print the summary table only
//   EFFECT_SRC=/path/to/effect/src node scripts/api-matrix.mjs
//
// Matching: every lowercase-initial value export of an Effect module is converted to
// snake_case and looked up on the MoonBit targets configured for that module in
// scripts/api-matrix.map.json (or, with no entry, a type named like the module).
//   same      - found on a target (name, or a #alias of it)
//   alias     - mapped by hand in the map file ("aliases")
//   elsewhere - same name exists on another type of the target packages (possible misplacement)
//   n/a       - declared not applicable (direct style, static typing, ...)
//   missing   - no counterpart
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const args = process.argv.slice(2);
const argOf = (f) => { const i = args.indexOf(f); return i >= 0 ? args[i + 1] : undefined; };
const map = JSON.parse(fs.readFileSync(path.join(root, "scripts/api-matrix.map.json"), "utf8"));
// Overlays: scripts/api-matrix.map.d/*.json may add { modules, aliases }; per module, "targets"/"skip"
// replace the base entry and "na" lists are concatenated.
const overlayDir = path.join(root, "scripts/api-matrix.map.d");
if (fs.existsSync(overlayDir)) for (const f of fs.readdirSync(overlayDir).filter((f) => f.endsWith(".json")).sort()) {
  const o = JSON.parse(fs.readFileSync(path.join(overlayDir, f), "utf8"));
  Object.assign(map.aliases, o.aliases ?? {});
  for (const [id, cfg] of Object.entries(o.modules ?? {})) {
    const base = map.modules[id] ?? {};
    map.modules[id] = {
      ...base,
      ...cfg,
      na: [...(base.na ?? []), ...(cfg.na ?? [])],
      naReasons: { ...(base.naReasons ?? {}), ...(cfg.naReasons ?? {}) }
    };
    if (cfg.targets) delete map.modules[id].skip;
  }
}

const effectSrc = [process.env.EFFECT_SRC, ...map.effectSrcCandidates.map((p) => path.resolve(root, p))]
  .filter(Boolean).find((p) => fs.existsSync(path.join(p, "Effect.ts")));
if (!effectSrc) { console.error("api-matrix: Effect source not found; set EFFECT_SRC=<effect/src>"); process.exit(2); }
const effectVersion = (() => { try { return JSON.parse(fs.readFileSync(path.join(effectSrc, "..", "package.json"), "utf8")).version; } catch { return "(unknown version)"; } })();

// ---------- MoonBit side ----------
const ours = []; // {pkg, type, name, sig, aliases}
const ourTypes = new Map(); // TypeName -> [pkg]
for (const pkg of fs.readdirSync(root).sort()) {
  const f = path.join(root, pkg, "pkg.generated.mbti");
  if (!fs.existsSync(f) || map.excludePackages.includes(pkg)) continue;
  let pending = [];
  for (const line of fs.readFileSync(f, "utf8").split("\n")) {
    const al = line.match(/^#alias\(([^)]*)\)/);
    if (al) { pending.push(...al[1].split(",").map((s) => s.trim().replace(/^"|"$/g, "").split(/\s/)[0])); continue; }
    const ty = line.match(/^(?:pub(?:\([a-z]+\))? )?(?:struct|enum|type|suberror|trait)\s+([A-Z]\w*)/);
    if (ty) { ourTypes.set(ty[1], [...(ourTypes.get(ty[1]) ?? []), pkg]); for (const a of pending) ourTypes.set(a, [...(ourTypes.get(a) ?? []), pkg]); pending = []; continue; }
    const fn = line.match(/^pub (?:async )?fn(?:\[.*?\])? (?:([A-Z]\w*)::)?(\w+)\(/);
    if (fn) { ours.push({ pkg, type: fn[1] ?? null, name: fn[2], sig: line.replace(/^pub /, ""), aliases: pending }); pending = []; continue; }
    if (!line.startsWith("#")) pending = [];
  }
}
const byName = new Map();
for (const o of ours) for (const n of [o.name, ...o.aliases]) byName.set(n, [...(byName.get(n) ?? []), o]);
const label = (o) => "@" + o.pkg + "." + (o.type ? o.type + "::" : "") + o.name;
const inTarget = (o, t) => { const [p, ty] = t.split("."); return o.pkg === p && (ty === undefined || (ty === "*" ? o.type === null : o.type === ty)); };

// ---------- Effect side ----------
function tsExports(file) {
  const src = fs.readFileSync(file, "utf8").replace(/\/\*[\s\S]*?\*\//g, "").replace(/^\s*\/\/.*$/gm, "");
  const values = new Set(), types = new Set();
  for (const m of src.matchAll(/^export (?:declare )?(const|function\*?|class|abstract class|interface|type|namespace) ([A-Za-z_$][\w$]*)/gm))
    (/const|function|class/.test(m[1]) ? values : types).add(m[2]);
  for (const m of src.matchAll(/^export \{([^}]*)\}/gm))
    for (const part of m[1].split(",")) { const n = part.trim().replace(/^type\s+/, "").split(/\s+as\s+/).pop().trim(); if (/^[A-Za-z_$][\w$]*$/.test(n)) values.add(n); }
  return { values: [...values].filter((v) => /^[a-z]/.test(v)), ctors: [...values].filter((v) => /^[A-Z]/.test(v)), types: [...types] };
}
const snake = (s) => s.replace(/([a-z0-9])([A-Z])/g, "$1_$2").replace(/([A-Z]+)([A-Z][a-z])/g, "$1_$2").toLowerCase();
function candidates(name) {
  const s = snake(name), out = [s, s + "_"];
  if (s.endsWith("_unsafe")) { const b = s.slice(0, -7); out.push("try_" + b, b + "_now", "unsafe_" + b, b); }
  for (const [from, to] of map.nameRewrites) if (s.includes(from)) out.push(s.replace(from, to));
  return out;
}
const modules = [];
for (const f of fs.readdirSync(effectSrc).filter((f) => f.endsWith(".ts")).sort()) modules.push({ id: f.slice(0, -3), file: path.join(effectSrc, f) });
for (const dir of map.includeDirs) {
  const d = path.join(effectSrc, dir);
  if (!fs.existsSync(d)) continue;
  for (const f of fs.readdirSync(d).filter((f) => f.endsWith(".ts") && f !== "index.ts").sort()) modules.push({ id: dir + "/" + f.slice(0, -3), file: path.join(d, f) });
}
// Every src/ subdirectory is either scanned (includeDirs) or excluded with a reason (excludeDirs).
// Excluded modules are listed and counted, recursing into public subdirectories (internal/ is private).
const excludeDirs = map.excludeDirs ?? {};
const excluded = []; // {dir, reason, modules: [{id, exports}]}
const unclassified = [];
function publicModules(dir, rel) {
  const out = [];
  for (const e of fs.readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name))) {
    if (e.isDirectory()) { if (e.name !== "internal") out.push(...publicModules(path.join(dir, e.name), rel + e.name + "/")); }
    else if (e.name.endsWith(".ts") && !e.name.endsWith(".d.ts") && e.name !== "index.ts") out.push({ id: rel + e.name.slice(0, -3), file: path.join(dir, e.name) });
  }
  return out;
}
for (const e of fs.readdirSync(effectSrc, { withFileTypes: true }).filter((e) => e.isDirectory()).sort((a, b) => a.name.localeCompare(b.name))) {
  if (map.includeDirs.includes(e.name)) continue;
  const mods = publicModules(path.join(effectSrc, e.name), e.name + "/").map((m) => ({ id: m.id, exports: tsExports(m.file).values.length }));
  if (excludeDirs[e.name] !== undefined) excluded.push({ dir: e.name, reason: excludeDirs[e.name], modules: mods });
  else unclassified.push({ dir: e.name, reason: "", modules: mods });
}
const globalNa = map.globalNa.map((r) => new RegExp(r));

const report = [];
function naReasonRe(k) {
  // naReasons keys are regex-like: "|" alternates, "*" is a glob (hmacSha*, *Unsafe).
  const src = k.replace(/[.+?^${}()[\]\\]/g, "\\$&").replace(/\*/g, ".*");
  return new RegExp("^(?:" + src + ")$");
}
for (const m of modules) {
  const cfg = map.modules[m.id] ?? {};
  const base = m.id.split("/").pop();
  const ex = tsExports(m.file);
  const row = { module: m.id, effectExports: ex.values.length, status: "", reason: cfg.skip ?? cfg.planned ?? "", targets: [], items: [], oursOnly: [] };
  if (cfg.skip) { row.status = "skip"; report.push(row); continue; }
  let targets = cfg.targets;
  if (!targets && ourTypes.has(base)) targets = ourTypes.get(base).map((p) => p + "." + base);
  if (!targets) { row.status = "module-missing"; row.items = ex.values.map((n) => ({ effect: n, status: "missing" })); report.push(row); continue; }
  row.targets = targets; row.status = "mapped";
  const used = new Set();
  const na = [...globalNa, new RegExp("^is" + base + "$"), ...(cfg.na ?? []).map((r) => new RegExp("^(?:" + r + ")$"))];
  for (const n of ex.values) {
    const item = { effect: n, status: "missing" };
    const alias = map.aliases[m.id + "." + n];
    if (alias) {
      const hit = ours.find((o) => label(o) === alias);
      item.status = hit ? "alias" : "missing"; item.ours = alias; if (hit) { item.sig = hit.sig; used.add(hit); } else item.note = "alias target not found";
    } else if (na.some((r) => r.test(n))) {
      item.status = "n/a";
      const reason = Object.entries(cfg.naReasons ?? {}).find(([k]) => naReasonRe(k).test(n))?.[1];
      if (reason) item.reason = reason;
    }
    else {
      let hit, where;
      for (const c of candidates(n)) { const hs = byName.get(c) ?? []; hit = hs.find((o) => targets.some((t) => inTarget(o, t))); if (hit) break; where ??= hs.find((o) => targets.some((t) => t.split(".")[0] === o.pkg)); }
      if (hit) { item.status = "same"; item.ours = label(hit); item.sig = hit.sig; used.add(hit); }
      else if (where) { item.status = "elsewhere"; item.ours = label(where); item.sig = where.sig; }
    }
    row.items.push(item);
  }
  row.oursOnly = ours.filter((o) => !used.has(o) && o.name !== "output" && o.name !== "to_string" && targets.some((t) => t.split(".")[1] && t.split(".")[1] !== "*" && inTarget(o, t))).map(label);
  report.push(row);
}
for (const r of report) { r.count = {}; for (const i of r.items) r.count[i.status] = (r.count[i.status] ?? 0) + 1; }

// ---------- output ----------
const pct = (r) => { const d = r.items.length - (r.count["n/a"] ?? 0); return d ? Math.round(100 * ((r.count.same ?? 0) + (r.count.alias ?? 0)) / d) + "%" : "-"; };
function summary() {
  const L = ["| Effect module | MoonBit targets | exports | same | alias | elsewhere | n/a | missing | ours-only | coverage |", "| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"];
  for (const r of report.filter((r) => r.status === "mapped")) { const c = r.count; L.push("| " + ["\x60" + r.module + "\x60", r.targets.map((t) => "\x60" + t + "\x60").join(" "), r.effectExports, c.same ?? 0, c.alias ?? 0, c.elsewhere ?? 0, c["n/a"] ?? 0, c.missing ?? 0, r.oursOnly.length, pct(r)].join(" | ") + " |"); }
  L.push("", "### Modules with no MoonBit counterpart", "", "| Effect module | exports | note |", "| --- | ---: | --- |");
  for (const r of report.filter((r) => r.status === "module-missing")) L.push("| \x60" + r.module + "\x60 | " + r.effectExports + " | " + (r.reason || "") + " |");
  L.push("", "### Skipped modules (covered by the language / core, or out of scope)", "", "| Effect module | exports | reason |", "| --- | ---: | --- |");
  for (const r of report.filter((r) => r.status === "skip")) L.push("| \x60" + r.module + "\x60 | " + r.effectExports + " | " + r.reason + " |");
  L.push("", "### Excluded directories (not scanned)", "", "Every \x60effect/src\x60 subdirectory is either scanned (\x60includeDirs\x60) or excluded here with a reason (\x60excludeDirs\x60 in \x60scripts/api-matrix.map.json\x60). Module counts recurse into public subdirectories; \x60internal/\x60 subdirectories are private and not counted.", "", "| Effect directory | modules | exports | reason |", "| --- | ---: | ---: | --- |");
  for (const x of [...excluded, ...unclassified]) L.push("| \x60" + x.dir + "/\x60 | " + x.modules.length + " | " + x.modules.reduce((a, m) => a + m.exports, 0) + " | " + (x.reason || "**unclassified: add it to includeDirs or excludeDirs**") + " |");
  L.push("");
  for (const x of [...excluded, ...unclassified]) L.push("<details><summary>\x60" + x.dir + "/\x60: " + x.modules.length + " modules</summary>", "", x.modules.map((m) => "\x60" + m.id + "\x60 (" + m.exports + ")").join(", ") || "(no modules)", "", "</details>", "");
  return L.join("\n");
}
function detail(r) {
  const L = ["## \x60" + r.module + "\x60 -> " + (r.targets.join(", ") || "(none)") + "  (" + pct(r) + ")", ""];
  const names = (s) => r.items.filter((i) => i.status === s);
  if (names("missing").length) L.push("**Missing (" + names("missing").length + "):** " + names("missing").map((i) => "\x60" + i.effect + "\x60").join(", "), "");
  if (names("elsewhere").length) L.push("**Elsewhere (" + names("elsewhere").length + "):** " + names("elsewhere").map((i) => "\x60" + i.effect + "\x60 -> \x60" + i.ours + "\x60").join(", "), "");
  if (names("n/a").length) L.push("**n/a (" + names("n/a").length + "):** " + names("n/a").map((i) => "\x60" + i.effect + "\x60" + (i.reason ? " (" + i.reason + ")" : "")).join(", "), "");
  if (r.oursOnly.length) L.push("**Ours only (" + r.oursOnly.length + "):** " + r.oursOnly.map((n) => "\x60" + n + "\x60").join(", "), "");
  const m = r.items.filter((i) => i.sig && i.status !== "elsewhere");
  if (m.length) { L.push("<details><summary>Matched (" + m.length + ") with MoonBit signatures</summary>", "", "| Effect | MoonBit signature |", "| --- | --- |"); for (const i of m) L.push("| \x60" + i.effect + "\x60 | \x60" + i.sig.replace(/\|/g, "\\|") + "\x60 |"); L.push("", "</details>", ""); }
  return L.join("\n");
}
const only = argOf("--module");
if (only) { const rs = report.filter((r) => r.module === only || r.module.endsWith("/" + only)); if (!rs.length) { console.error("unknown module " + only); process.exit(1); } console.log(rs.map(detail).join("\n")); }
else if (args.includes("--summary")) console.log(summary());
else {
  const tot = (k) => report.reduce((a, r) => a + (r.status === "mapped" ? r.count[k] ?? 0 : 0), 0);
  const head = ["# API matrix: Effect v4 vs \x60opraying/concurrent\x60", "", "Generated by \x60node scripts/api-matrix.mjs\x60 from \x60pkg.generated.mbti\x60 and the Effect sources; do not edit by hand. Mapping, aliases and n/a rules live in \x60scripts/api-matrix.map.json\x60.", "",
    "Effect " + effectVersion + " | mapped modules: " + report.filter((r) => r.status === "mapped").length + " | same " + tot("same") + " | alias " + tot("alias") + " | elsewhere " + tot("elsewhere") + " | n/a " + tot("n/a") + " | missing " + tot("missing") + " | modules without counterpart " + report.filter((r) => r.status === "module-missing").length + " | skipped modules " + report.filter((r) => r.status === "skip").length + " | excluded directories " + excluded.length + " (" + excluded.reduce((a, x) => a + x.modules.length, 0) + " modules)", "",
    "Name matching is mechanical (camelCase -> snake_case). \x60missing\x60 can mean a different name was chosen: add it to \x60aliases\x60; \x60same\x60 does not prove the semantics agree.", "", "## Summary", ""];
  fs.writeFileSync(path.join(root, "API_MATRIX.md"), head.join("\n") + summary() + "\n\n" + report.filter((r) => r.status === "mapped").map(detail).join("\n") + "\n");
  const excludedRows = [...excluded, ...unclassified].flatMap((x) => x.modules.map((m) => ({ module: m.id, effectExports: m.exports, status: x.reason ? "excluded" : "unclassified", reason: x.reason, targets: [], items: [], oursOnly: [], count: {} })));
  fs.writeFileSync(path.join(root, "API_MATRIX.json"), JSON.stringify([...report, ...excludedRows], null, 1) + "\n");
  console.log("api-matrix: wrote API_MATRIX.md, API_MATRIX.json (" + report.length + " modules; missing " + tot("missing") + ", elsewhere " + tot("elsewhere") + "; " + excluded.length + " excluded directories)");
}
if (unclassified.length) { console.error("api-matrix: unclassified effect/src directories (add to includeDirs or excludeDirs): " + unclassified.map((x) => x.dir).join(", ")); process.exitCode = 1; }
