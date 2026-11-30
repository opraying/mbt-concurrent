#!/usr/bin/env node
// Hand-Written Overlay Governance & `.mbti` MoonBit Idiom Linter / Ratchet Gate.
// Zero external dependencies; designed to run in <2s across all 8 platform repos
// or inside any individual repo's `scripts/ci.sh`.
//
// Usage:
//   node scripts/check-mbt-idioms.mjs [<repo-dir> ...]
//   node scripts/check-mbt-idioms.mjs --report [<repo-dir> ...]
//   node scripts/check-mbt-idioms.mjs --json [<repo-dir> ...]
//   node scripts/check-mbt-idioms.mjs --markdown <file.md> [<repo-dir> ...]
//   node scripts/check-mbt-idioms.mjs --update-ratchet [<repo-dir> ...]
//   node scripts/check-mbt-idioms.mjs --help

import { existsSync, mkdirSync, readdirSync, readFileSync, statSync, writeFileSync, writeSync } from "node:fs"
import { basename, dirname, join, relative, resolve, sep } from "node:path"
import { fileURLToPath } from "node:url"

const __dirname = dirname(fileURLToPath(import.meta.url))

const ALL_REPOS = [
  "mbt-objc2",
  "mbt-jni",
  "mbt-win32",
  "mbt-linux",
  "mbt-js",
  "mbt-hermes",
  "mbt-effect",
  "mbt-alchemy",
  "mbt-agent",
  "mbt-effect-ui",
  "mbt-ui",
  "mbt-playwright",
  "mbt-concurrent",
]

const SKIP_DIRS = new Set([
  "_build",
  "_cache",
  "_release",
  ".git",
  ".mooncakes",
  "node_modules",
  "generated",
  "reference",
  "examples",
  "deps",
  "metadata",
  "target",
  "kit",
  "spikes",
])

const ESCAPE_NAMES = new Set([
  "as_ptr",
  "from_ptr",
  "raw",
  "from_raw",
  "to_raw",
  "unsafe_from_raw",
  "as_object",
  "from_object",
  "as_cftype",
  "from_cftype",
  "as_jobject",
  "from_jobject",
  "as_gobject",
  "from_gobject",
  "as_boxed",
  "from_boxed",
  "as_com",
  "from_com",
  "as_com_ptr",
  "com_from_ptr",
  "as_any",
  "from_any",
  "cast",
  "from",
])

const RAW_HANDLE_RE = {
  "mbt-objc2": /@(?:Objc2Runtime\.)?(?:Ptr|Object|CFType)\b/,
  "mbt-jni": /@(?:JniRuntime\.)?JObject\b/,
  "mbt-win32": /@(?:Win32Runtime\.)?(?:ComPtr|RawPtr)\b/,
  "mbt-linux": /@(?:LinuxRuntime\.)?(?:GObjectHandle|BoxedHandle)\b/,
  "mbt-js": /@(?:JsRuntime\.)?Any\b/,
  "mbt-hermes": /\b(?:RuntimeBox|ValueBox|HbcBox|CdpBox)\b/,
  "mbt-effect": /@ffi\.Js\b/,
  "mbt-alchemy": /@ffi\.Js\b/,
  "mbt-agent": /@ffi\.Js\b/,
  "mbt-effect-ui": /@ffi\.Js\b/,
  "mbt-ui": /@(?:JsRuntime\.)?Any\b|@ffi\.Js\b/,
  "mbt-playwright": /@ffi\.Js\b/,
  "mbt-concurrent": /@(?:JsRuntime\.)?Any\b|@ffi\.Js\b/,
}

const RAW_DISPATCH_RE =
  /@(?:Objc2Runtime\.msg_send|JniRuntime\.call_|LinuxRuntime\.g_signal_connect_raw)/

// Internal/generator support packages & workspace-tested packages exempt from local *_test.mbt requirement.
const GENERATOR_SUPPORT_PKGS = new Set(["JniGen", "JniHarness", "JniHostGen"])
const WORKSPACE_TESTED_OVERLAY_PKGS = {
  "mbt-effect": new Map([["Async", "tests/phase9_verify/phase9_verify_test.mbt"]]),
}

const OVERLAY_ROLES = [
  "higher-order",
  "raii-async",
  "stdlib-traits",
  "sum-view",
  "c-procedural",
  "builder-values",
]

function printHelp() {
  console.log(`Usage: node scripts/check-mbt-idioms.mjs [options] [<repo-dir> ...]

Audits hand-written overlay .mbt quality and pkg.generated.mbti idioms across
MoonBit platform/runtime repositories against hard rules and idiom-ratchet.json.

Options:
  --report             Print summary and findings without failing exit status
  --json               Emit machine-readable JSON report to stdout
  --markdown <file>    Write Markdown governance report to <file>
  --update-ratchet     Save/tighten scripts/idiom-ratchet.json from current metrics
  --ratchet <file>     Use explicit ratchet JSON path
  -h, --help           Show this help message`)
}

function parseArgs(argv) {
  const opts = {
    report: false,
    json: false,
    updateRatchet: false,
    markdownOut: null,
    ratchetPath: null,
    targets: [],
  }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === "-h" || a === "--help") {
      printHelp()
      process.exit(0)
    } else if (a === "--report") {
      opts.report = true
    } else if (a === "--json") {
      opts.json = true
    } else if (a === "--update-ratchet") {
      opts.updateRatchet = true
    } else if (a === "--markdown") {
      const next = argv[++i]
      if (!next || next.startsWith("--")) {
        console.error("check-mbt-idioms: --markdown requires an output file path")
        process.exit(2)
      }
      opts.markdownOut = resolve(process.cwd(), next)
    } else if (a === "--ratchet") {
      const next = argv[++i]
      if (!next || next.startsWith("--")) {
        console.error("check-mbt-idioms: --ratchet requires a file path")
        process.exit(2)
      }
      opts.ratchetPath = resolve(process.cwd(), next)
    } else if (a.startsWith("--")) {
      console.error(`check-mbt-idioms: unknown option '${a}'`)
      process.exit(2)
    } else {
      opts.targets.push(resolve(process.cwd(), a))
    }
  }
  return opts
}

function detectRepoName(repoDir) {
  const base = basename(repoDir)
  if (ALL_REPOS.includes(base)) return base
  const modPath = join(repoDir, "moon.mod")
  if (existsSync(modPath)) {
    const txt = readFileSync(modPath, "utf8")
    const m = /name\s*=\s*"opraying\/([^"]+)"/.exec(txt)
    if (m) return `mbt-${m[1]}`
  }
  return base
}

function resolveTargets(explicitTargets) {
  if (explicitTargets.length > 0) {
    return explicitTargets
  }
  const cwd = process.cwd()
  if (existsSync(join(cwd, "moon.mod"))) {
    return [cwd]
  }
  const scriptParent = resolve(__dirname, "..")
  if (existsSync(join(scriptParent, "moon.mod"))) {
    return [scriptParent]
  }
  const ghRoot = resolve(__dirname, "../../github")
  if (existsSync(ghRoot)) {
    const found = []
    for (const r of ALL_REPOS) {
      const p = join(ghRoot, r)
      if (existsSync(p)) found.push(p)
    }
    if (found.length > 0) return found
  }
  return [cwd]
}

function isRuntimeOrSupportPkg(pkgRel) {
  const base = pkgRel.includes("/") ? pkgRel.split("/").pop() : pkgRel
  return (
    pkgRel.startsWith("internal/") ||
    pkgRel === "internal" ||
    base.endsWith("Runtime") ||
    base.endsWith("Tools") ||
    base.endsWith("Encode")
  )
}

function discoverPackages(repoDir) {
  const pkgs = []
  function scan(dir, relPrefix) {
    let entries
    try {
      entries = readdirSync(dir, { withFileTypes: true })
    } catch {
      return
    }
    entries.sort((a, b) => a.name.localeCompare(b.name))
    const hasMoonPkg = entries.some((e) => e.isFile() && e.name === "moon.pkg")
    if (hasMoonPkg && relPrefix) {
      pkgs.push(relPrefix)
      if (!relPrefix.startsWith("internal")) return
    }
    for (const e of entries) {
      if (!e.isDirectory() || SKIP_DIRS.has(e.name)) continue
      const nextRel = relPrefix ? `${relPrefix}/${e.name}` : e.name
      if (relPrefix === "" && !["internal"].includes(e.name)) {
        if (existsSync(join(dir, e.name, "moon.pkg"))) {
          pkgs.push(e.name)
        }
      } else if (relPrefix === "internal") {
        scan(join(dir, e.name), nextRel)
      }
      if (relPrefix === "" && e.name === "internal") {
        scan(join(dir, e.name), "internal")
      }
    }
  }
  scan(repoDir, "")
  return [...new Set(pkgs)].sort()
}

function stripStringLiterals(line) {
  return line.replace(/"(?:\\.|[^"\\])*"/g, '""').replace(/'(?:\\.|[^'\\])'/g, "''")
}

function stripNonDocCommentsAndStrings(src) {
  const out = []
  for (const rawLine of src.split("\n")) {
    const t = rawLine.trimStart()
    if (t.startsWith("#|") || t.startsWith("$|")) {
      out.push("")
      continue
    }
    if (t.startsWith("//") && !t.startsWith("///")) {
      out.push("")
      continue
    }
    if (t.startsWith("///")) {
      out.push(rawLine)
      continue
    }
    let clean = stripStringLiterals(rawLine)
    const idx = clean.indexOf("//")
    if (idx >= 0) clean = clean.slice(0, idx)
    out.push(clean)
  }
  return out
}

function scanMbtiFile(mbtiPath, rawPat, needFnStats) {
  const syms = new Set()
  const bareNames = new Set()
  let hasDeriveShow = false
  let fnCount = 0
  let rawLeaks = 0
  let arrayInputs = 0
  let legacyResults = 0
  let hasScoped = false
  let hasIoOrIter = false
  if (!existsSync(mbtiPath)) {
    return { exists: false, syms, bareNames, hasDeriveShow, fnCount, rawLeaks, arrayInputs, legacyResults, hasScoped, hasIoOrIter }
  }
  const text = readFileSync(mbtiPath, "utf8")
  if (text.includes("#derive(") && /#derive\([^)]*\bShow\b/.test(text)) {
    hasDeriveShow = true
  }
  const fnRe = /^pub\s+(?:async\s+)?fn(?:\[[^\]]*\])?\s+(?:([A-Za-z0-9_]+)::)?([A-Za-z0-9_]+)\s*\([^\n]*/gm
  let m
  while ((m = fnRe.exec(text)) !== null) {
    const owner = m[1] || ""
    const fnName = m[2]
    bareNames.add(fnName)
    if (owner) syms.add(`${owner}::${fnName}`)
    else syms.add(fnName)
    if (!needFnStats) continue
    fnCount++
    const s = m[0]
    if (
      rawPat &&
      !ESCAPE_NAMES.has(fnName) &&
      !fnName.endsWith("_raw") &&
      rawPat.test(s)
    ) {
      rawLeaks++
    }
    if (s.includes("Array[") && hasOutermostArrayParam(s)) {
      arrayInputs++
    }
    if (s.includes("Result[")) {
      const arrowIdx = s.lastIndexOf("->")
      if (arrowIdx >= 0 && /\bResult\[[^\]]*,\s*(?:UInt32|Int32|Int|UInt)\s*\]/.test(s.slice(arrowIdx + 2))) {
        legacyResults++
      }
    }
    if (fnName.startsWith("with_") || fnName.startsWith("on_") || s.includes("Subscription")) {
      hasScoped = true
    }
    if (fnName === "iter" || fnName === "iter2" || fnName === "to_binary_reader" || s.includes("@io.Binary")) {
      hasIoOrIter = true
    }
  }
  return { exists: true, syms, bareNames, hasDeriveShow, fnCount, rawLeaks, arrayInputs, legacyResults, hasScoped, hasIoOrIter }
}

function parseGeneratedTopFns(pkgPath) {
  const genFns = new Set()
  const files = readdirSync(pkgPath).filter((f) => f.endsWith(".generated.mbt"))
  for (const fname of files) {
    const txt = readFileSync(join(pkgPath, fname), "utf8")
    const re = /^pub(?:\([^)]+\))?\s+(?:extern\s+"C"\s+|async\s+)?fn(?:\[[^\]]*\])?\s+(?:([A-Za-z0-9_]+)::)?([A-Za-z0-9_]+)\s*\(/gm
    let m
    while ((m = re.exec(txt)) !== null) {
      const key = m[1] ? `${m[1]}::${m[2]}` : m[2]
      genFns.add(key)
    }
  }
  return genFns
}

function classifyOverlayFile(fname, src) {
  const explicit = /\/\/\/\s*-\s*\*\*Overlay\*\*:\s*([a-z-]+)/.exec(src)
  if (explicit && OVERLAY_ROLES.includes(explicit[1])) return explicit[1]
  const lower = fname.toLowerCase()
  if (/async|stream|pcm|audio|hotkey|drop/.test(lower) || /\bpub fn with_/.test(src) || /\bSubscription\b/.test(src)) {
    return "raii-async"
  }
  if (/view|variant|json|sum/.test(lower) && /pub(?:\(all\))?\s+enum\s+\w+View\b/.test(src)) {
    return "sum-view"
  }
  if (/stream|trait|using|iter|io_stream|view_ext/.test(lower) || /impl\s+@io\.(?:BinaryReader|BinaryWriter)\b/.test(src) || /pub\s+fn\s+[A-Za-z0-9_]+::iter\b/.test(src) || /#alias\("_\[_\]"\)/.test(src)) {
    return "stdlib-traits"
  }
  if (/action|delegate|app|life|kvo|curated|hook|signal|subclass|atom/.test(lower) || /->\s*Unit\)/.test(src)) {
    return "higher-order"
  }
  if (/typed\.mbt$/.test(lower) || /sec\.mbt$|sqlite_helpers\.mbt$|crypto\.mbt$|hmac\.mbt$/.test(lower)) {
    if (/@[A-Za-z0-9_]+Runtime\.(?:wide_cstr|cstr_ptr|keep_alive|read_u)/.test(src) || /_sys\(/.test(src)) {
      return "c-procedural"
    }
  }
  if (/value|color|bundle|chrome|geometry|uikit|constants|prefs|system|path/.test(lower) || /\bpub const\b/.test(src)) {
    return "builder-values"
  }
  return "higher-order"
}

function collectPubSignature(lines, startIdx) {
  const parts = []
  let k = startIdx
  while (k < lines.length && k < startIdx + 20) {
    const cleaned = stripStringLiterals(lines[k]).replace(/\/\/.*$/, "")
    parts.push(cleaned.trim())
    if (cleaned.includes("{") || /=\s*$/.test(cleaned.trim()) || /=\s*[#"$]/.test(cleaned)) {
      break
    }
    k++
  }
  return parts.join(" ").split("{")[0]
}

function hasOutermostArrayParam(sig) {
  const openIdx = sig.indexOf("(")
  if (openIdx < 0) return false
  let depth = 0
  let closeIdx = -1
  for (let i = openIdx; i < sig.length; i++) {
    const ch = sig[i]
    if (ch === "(") depth++
    else if (ch === ")") {
      depth--
      if (depth === 0) {
        closeIdx = i
        break
      }
    }
  }
  if (closeIdx < 0) return false
  const paramStr = sig.slice(openIdx + 1, closeIdx)
  // Split top-level params
  let bDepth = 0
  let pDepth = 0
  let cur = ""
  const params = []
  for (let i = 0; i < paramStr.length; i++) {
    const ch = paramStr[i]
    if (ch === "[" || ch === "{") bDepth++
    else if (ch === "]" || ch === "}") bDepth--
    else if (ch === "(") pDepth++
    else if (ch === ")") pDepth--
    if (ch === "," && bDepth === 0 && pDepth === 0) {
      params.push(cur.trim())
      cur = ""
    } else {
      cur += ch
    }
  }
  if (cur.trim()) params.push(cur.trim())
  for (const p of params) {
    // Strip optional default value `= ...`
    const noDef = p.split("=")[0].trim()
    const colonIdx = noDef.indexOf(":")
    const ty = (colonIdx >= 0 ? noDef.slice(colonIdx + 1) : noDef).trim()
    if (/^Array\[/.test(ty)) return true
  }
  return false
}

function analyzeRepo(repoDir) {
  const repoName = detectRepoName(repoDir)
  const pkgs = discoverPackages(repoDir)
  const rawPat = RAW_HANDLE_RE[repoName] || null
  const wsTested = WORKSPACE_TESTED_OVERLAY_PKGS[repoName] || new Map()

  const metrics = {
    total_pkgs: pkgs.length,
    hand_overlay_pkgs: 0,
    using_only_pkgs: 0,
    gen_only_pkgs: 0,
    hand_files: 0,
    provenance_tagged_files: 0,
    active_hand_pub_fns: 0,
    deprecated_hand_pub_fns: 0,
    // Hard rules
    non_snake_pub_fns: 0,
    deprecated_derive_show: 0,
    bare_op_index: 0,
    generated_symbol_collisions: 0,
    broken_deprecated_targets: 0,
    mbti_deprecated_derive_show: 0,
    // Ratcheted overlay hygiene
    undocumented_hand_pub_fns: 0,
    hand_legacy_result_fns: 0,
    hand_array_input_fns: 0,
    raw_runtime_dispatch_files: 0,
    untested_overlay_pkgs: 0,
    // Ratcheted .mbti surface metrics
    mbti_total_pub_fns: 0,
    mbti_non_escape_raw_handle_fns: 0,
    mbti_array_input_fns: 0,
    mbti_legacy_result_fns: 0,
  }

  const findings = {
    non_snake_pub_fns: [],
    deprecated_derive_show: [],
    bare_op_index: [],
    generated_symbol_collisions: [],
    broken_deprecated_targets: [],
    undocumented_hand_pub_fns: [],
    hand_legacy_result_fns: [],
    hand_array_input_fns: [],
    raw_runtime_dispatch_files: [],
    untested_overlay_pkgs: [],
    mbti_deprecated_derive_show: [],
  }

  const roleCounts = Object.fromEntries(OVERLAY_ROLES.map((r) => [r, 0]))
  const pkgStats = new Map()

  for (const pkgRel of pkgs) {
    const pkgPath = join(repoDir, pkgRel)
    const isSupport = isRuntimeOrSupportPkg(pkgRel)
    const entries = readdirSync(pkgPath)
    const mbtFiles = entries.filter((f) => f.endsWith(".mbt")).sort()
    const handFiles = mbtFiles.filter(
      (f) => !f.endsWith(".generated.mbt") && !f.endsWith("_test.mbt") && !f.endsWith("_wbtest.mbt")
    )
    const testFiles = mbtFiles.filter((f) => f.endsWith("_test.mbt") || f.endsWith("_wbtest.mbt"))
    const nonUsingHand = handFiles.filter((f) => f !== "using.mbt")
    const mbtiInfo = scanMbtiFile(join(pkgPath, "pkg.generated.mbti"), rawPat, !isSupport)

    let pkgRawLeaks = mbtiInfo.rawLeaks
    let pkgArrayInputs = mbtiInfo.arrayInputs
    let pkgLegacyResults = mbtiInfo.legacyResults
    let pkgHasScoped = mbtiInfo.hasScoped
    let pkgHasIoOrIter = mbtiInfo.hasIoOrIter

    if (!isSupport && mbtiInfo.exists) {
      if (mbtiInfo.hasDeriveShow) {
        metrics.mbti_deprecated_derive_show++
        findings.mbti_deprecated_derive_show.push(`${pkgRel}/pkg.generated.mbti`)
      }
      metrics.mbti_total_pub_fns += mbtiInfo.fnCount
      metrics.mbti_non_escape_raw_handle_fns += mbtiInfo.rawLeaks
      metrics.mbti_array_input_fns += mbtiInfo.arrayInputs
      metrics.mbti_legacy_result_fns += mbtiInfo.legacyResults
    }

    let pkgActiveHandPub = 0
    if (!isSupport) {
      if (handFiles.length === 0) {
        metrics.gen_only_pkgs++
      } else if (nonUsingHand.length === 0) {
        metrics.using_only_pkgs++
      } else {
        metrics.hand_overlay_pkgs++
        if (
          testFiles.length === 0 &&
          !GENERATOR_SUPPORT_PKGS.has(pkgRel) &&
          !(wsTested.has(pkgRel) && existsSync(join(repoDir, wsTested.get(pkgRel))))
        ) {
          metrics.untested_overlay_pkgs++
          findings.untested_overlay_pkgs.push(pkgRel)
        }
      }
    }

    if (isSupport || nonUsingHand.length === 0) {
      pkgStats.set(pkgRel, {
        pkg: pkgRel,
        handFiles: nonUsingHand.length,
        testFiles: testFiles.length + (wsTested.has(pkgRel) ? 1 : 0),
        activeHandPub: 0,
        mbtiFns: mbtiInfo.fnCount,
        mbtiRawLeaks: pkgRawLeaks,
        hasScoped: pkgHasScoped,
        hasIoOrIter: pkgHasIoOrIter,
      })
      continue
    }

    const genTopFns = parseGeneratedTopFns(pkgPath)

    for (const fname of nonUsingHand) {
      metrics.hand_files++
      const fullPath = join(pkgPath, fname)
      const relFile = `${pkgRel}/${fname}`
      const src = readFileSync(fullPath, "utf8")
      if (/\/\/\/\s*-\s*\*\*(?:Overlay|Upstream|Extension)\*\*:/.test(src)) {
        metrics.provenance_tagged_files++
      }
      const lines = src.split("\n")
      const cleanLines = stripNonDocCommentsAndStrings(src)
      const role = classifyOverlayFile(fname, src)
      roleCounts[role] = (roleCounts[role] || 0) + 1

      if (/derive\([^)]*\bShow\b/.test(cleanLines.join("\n"))) {
        metrics.deprecated_derive_show++
        findings.deprecated_derive_show.push(relFile)
      }

      if (RAW_DISPATCH_RE.test(cleanLines.join("\n"))) {
        metrics.raw_runtime_dispatch_files++
        findings.raw_runtime_dispatch_files.push(relFile)
      }

      const seenCfgWindowsFns = new Set()

      for (let i = 0; i < lines.length; i++) {
        const s = lines[i].trim()
        const m = /^pub(?:\([^)]+\))?\s+(?:async\s+)?fn(?:\[[^\]]*\])?\s+(?:([A-Za-z0-9_]+)::)?([A-Za-z0-9_]+)\s*(?:\(|$)/.exec(s)
        if (!m) continue

        const owner = m[1] || ""
        const fnName = m[2]
        const key = owner ? `${owner}::${fnName}` : fnName

        // Gather contiguous attributes and doc comments immediately preceding declaration
        let j = i - 1
        const attrs = []
        while (j >= 0 && (lines[j].trim().startsWith("#") || lines[j].trim() === "")) {
          const t = lines[j].trim()
          if (t.startsWith("#|") || t.startsWith("$|")) break
          if (t.startsWith("#")) attrs.push(t)
          j--
        }
        const hasDoc = j >= 0 && lines[j].trim().startsWith("///")
        const isDep = attrs.some((a) => a.startsWith("#deprecated"))
        const isCfgNotWin = attrs.some((a) => /#cfg\(\s*not\(/.test(a))
        const isCfgPlatform = attrs.some((a) => /^#cfg\(\s*platform\s*=/.test(a))
        const hasIndexAlias = attrs.some((a) => /#alias\(\s*"_\[_\](?:=_)?"\s*\)|#alias\(\s*"_\[_:_\]"\s*\)/.test(a))

        if (isCfgPlatform) {
          seenCfgWindowsFns.add(key)
        }
        const isTwinStub = isCfgNotWin && seenCfgWindowsFns.has(key)

        if (!/^[a-z_][a-z0-9_]*$/.test(fnName)) {
          metrics.non_snake_pub_fns++
          findings.non_snake_pub_fns.push(`${relFile}:${i + 1}: ${fnName}`)
        }

        if (/^op_(?:get|set|as_view)$/.test(fnName) && !hasIndexAlias) {
          metrics.bare_op_index++
          findings.bare_op_index.push(`${relFile}:${i + 1}: ${key}`)
        }

        if (!isTwinStub && genTopFns.has(key)) {
          metrics.generated_symbol_collisions++
          findings.generated_symbol_collisions.push(`${relFile}:${i + 1}: ${key}`)
        }

        // Check #deprecated("use `Target` ...") target existence within same package
        for (const attr of attrs) {
          const dm = /^#deprecated\("([^"]*)"\)/.exec(attr)
          if (!dm) continue
          const msg = dm[1]
          if (/@[A-Za-z0-9_]+\./.test(msg)) continue
          const useMatch = /(?:use|Use)\s+`([^`]+)`/.exec(msg)
          if (!useMatch) continue
          let tgt = useMatch[1].trim().replace(/\(\)$/, "")
          if (/\s|\./.test(tgt)) continue
          if (tgt.startsWith("::")) tgt = tgt.slice(2)
          const exists =
            mbtiInfo.syms.has(tgt) ||
            (!tgt.includes("::") && mbtiInfo.bareNames.has(tgt))
          if (!exists && mbtiInfo.exists) {
            metrics.broken_deprecated_targets++
            findings.broken_deprecated_targets.push(`${relFile}:${i + 1}: #deprecated mentions '${tgt}' (missing from ${pkgRel}/pkg.generated.mbti)`)
          }
        }

        if (isDep) {
          if (!isTwinStub) metrics.deprecated_hand_pub_fns++
          continue
        }
        if (isTwinStub) continue

        metrics.active_hand_pub_fns++
        pkgActiveHandPub++

        if (!hasDoc) {
          metrics.undocumented_hand_pub_fns++
          findings.undocumented_hand_pub_fns.push(`${relFile}:${i + 1}: ${key}`)
        }

        const sig = collectPubSignature(lines, i)
        if (hasOutermostArrayParam(sig)) {
          metrics.hand_array_input_fns++
          findings.hand_array_input_fns.push(`${relFile}:${i + 1}: ${key}`)
        }

        const arrowIdx = sig.lastIndexOf("->")
        if (arrowIdx >= 0 && /\bResult\[[^\]]*,\s*(?:UInt32|Int32|Int|UInt)\s*\]/.test(sig.slice(arrowIdx + 2))) {
          metrics.hand_legacy_result_fns++
          findings.hand_legacy_result_fns.push(`${relFile}:${i + 1}: ${key}`)
        }
      }
    }

    pkgStats.set(pkgRel, {
      pkg: pkgRel,
      handFiles: nonUsingHand.length,
      testFiles: testFiles.length + (wsTested.has(pkgRel) ? 1 : 0),
      activeHandPub: pkgActiveHandPub,
      mbtiFns: mbtiInfo.fnCount,
      mbtiRawLeaks: pkgRawLeaks,
      mbtiArrayInputs: pkgArrayInputs,
      mbtiLegacyResults: pkgLegacyResults,
      hasScoped: pkgHasScoped,
      hasIoOrIter: pkgHasIoOrIter,
    })
  }

  return {
    repo: repoName,
    metrics,
    roles: roleCounts,
    findings,
    pkgStats,
  }
}

const HARD_ZERO_KEYS = [
  "non_snake_pub_fns",
  "deprecated_derive_show",
  "bare_op_index",
  "generated_symbol_collisions",
  "broken_deprecated_targets",
  "mbti_deprecated_derive_show",
]

const RATCHET_KEYS = [
  "undocumented_hand_pub_fns",
  "hand_legacy_result_fns",
  "hand_array_input_fns",
  "raw_runtime_dispatch_files",
  "untested_overlay_pkgs",
  "mbti_non_escape_raw_handle_fns",
  "mbti_array_input_fns",
  "mbti_legacy_result_fns",
]

function buildRatchetDoc(results) {
  const repos = {}
  for (const r of results) {
    const entry = {}
    for (const k of RATCHET_KEYS) {
      entry[k] = r.metrics[k]
    }
    repos[r.repo] = entry
  }
  return {
    schemaVersion: 1,
    description: "Ratchet upper-bound caps for MoonBit hand-written overlays and pkg.generated.mbti surface idioms. Numbers may only decrease or stay equal.",
    repos,
  }
}

function findRatchetPath(explicitPath, repoDirs) {
  if (explicitPath) return explicitPath
  const nextToScript = join(__dirname, "idiom-ratchet.json")
  if (existsSync(nextToScript)) return nextToScript
  if (repoDirs.length === 1) {
    const inRepo = join(repoDirs[0], "scripts", "idiom-ratchet.json")
    if (existsSync(inRepo)) return inRepo
  }
  return null
}

function loadTierSMatrix() {
  const candidates = [
    join(__dirname, "tier-s-matrix.json"),
    resolve(__dirname, "../../mbt-platforms/scripts/tier-s-matrix.json"),
  ]
  for (const c of candidates) {
    if (existsSync(c)) {
      return JSON.parse(readFileSync(c, "utf8"))
    }
  }
  return null
}

function computeTierSCells(results, matrix) {
  if (!matrix) return []
  const byRepo = new Map(results.map((r) => [r.repo, r]))
  const rows = []
  for (const dom of matrix.domains) {
    const cells = {}
    for (const [repoName, pkgList] of Object.entries(dom.repos)) {
      const res = byRepo.get(repoName)
      if (!res) continue
      let handFiles = 0
      let activeHandPub = 0
      let mbtiFns = 0
      let mbtiRawLeaks = 0
      let testFiles = 0
      let hasScoped = false
      let hasIoOrIter = false
      const missingPkgs = []
      for (const pkg of pkgList) {
        const st = res.pkgStats.get(pkg)
        if (!st) {
          missingPkgs.push(pkg)
          continue
        }
        handFiles += st.handFiles
        activeHandPub += st.activeHandPub
        mbtiFns += st.mbtiFns
        mbtiRawLeaks += st.mbtiRawLeaks
        testFiles += st.testFiles
        if (st.hasScoped) hasScoped = true
        if (st.hasIoOrIter) hasIoOrIter = true
      }
      const leakPct = mbtiFns > 0 ? Number(((mbtiRawLeaks * 100) / mbtiFns).toFixed(1)) : 0
      let grade = "Thin"
      if (missingPkgs.length === pkgList.length) {
        grade = "Missing"
      } else if (handFiles > 0 && activeHandPub >= 12 && leakPct <= 10.0 && testFiles > 0) {
        grade = "Strong"
      } else if (handFiles > 0 || (mbtiFns > 0 && leakPct <= 5.0)) {
        grade = "Moderate"
      }
      cells[repoName] = {
        pkgs: pkgList,
        missingPkgs,
        handFiles,
        activeHandPub,
        mbtiFns,
        mbtiRawLeaks,
        leakPct,
        testFiles,
        hasScoped,
        hasIoOrIter,
        grade,
      }
    }
    rows.push({ id: dom.id, label: dom.label, cells })
  }
  return rows
}

function renderMarkdown(results, tierRows) {
  const totals = {
    pkgs: results.reduce((s, r) => s + r.metrics.total_pkgs, 0),
    overlays: results.reduce((s, r) => s + r.metrics.hand_overlay_pkgs, 0),
    usingOnly: results.reduce((s, r) => s + r.metrics.using_only_pkgs, 0),
    genOnly: results.reduce((s, r) => s + r.metrics.gen_only_pkgs, 0),
    handFiles: results.reduce((s, r) => s + r.metrics.hand_files, 0),
    provenanceTagged: results.reduce((s, r) => s + r.metrics.provenance_tagged_files, 0),
    handFns: results.reduce((s, r) => s + r.metrics.active_hand_pub_fns, 0),
    mbtiFns: results.reduce((s, r) => s + r.metrics.mbti_total_pub_fns, 0),
    rawLeaks: results.reduce((s, r) => s + r.metrics.mbti_non_escape_raw_handle_fns, 0),
  }

  const lines = []
  lines.push(`# Hand-Written Overlay Governance & MoonBit Idiom Baseline`)
  lines.push(``)
  lines.push(`> Auto-generated metrics snapshot via \`node scripts/check-mbt-idioms.mjs --markdown HANDWRITTEN_OVERLAY_GOVERNANCE.md\`.`)
  lines.push(`> Companion docs: [\`MOONBIT_LANGUAGE_AND_FFI_HANDBOOK.md\`](MOONBIT_LANGUAGE_AND_FFI_HANDBOOK.md), [\`MOONBIT_IDIOM_GUIDE.md\`](MOONBIT_IDIOM_GUIDE.md), [\`ALIGNMENT.md\`](ALIGNMENT.md).`)
  lines.push(``)
  lines.push(`## 1. Cross-Repo Inventory (${totals.pkgs} Packages Across ${results.length} Repositories)`)
  lines.push(``)
  lines.push(`| Repo | Pkgs | Semantic Overlays | \`using.mbt\`-Only | Gen-Only | Overlay Files (Tagged) | Active Hand \`pub fn\` | Deprecated Shims | Undoc Hand Fns | Untested Overlays | \`.mbti\` Fns | Raw Handle Leaks | Legacy \`Result\` (\`.mbti\`) |`)
  lines.push(`|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|`)
  for (const r of results) {
    const m = r.metrics
    lines.push(
      `| \`${r.repo}\` | ${m.total_pkgs} | ${m.hand_overlay_pkgs} | ${m.using_only_pkgs} | ${m.gen_only_pkgs} | ${m.hand_files} (${m.provenance_tagged_files}) | ${m.active_hand_pub_fns} | ${m.deprecated_hand_pub_fns} | ${m.undocumented_hand_pub_fns} | ${m.untested_overlay_pkgs} | ${m.mbti_total_pub_fns} | ${m.mbti_non_escape_raw_handle_fns} | ${m.mbti_legacy_result_fns} |`
    )
  }
  lines.push(
    `| **Total** | **${totals.pkgs}** | **${totals.overlays}** | **${totals.usingOnly}** | **${totals.genOnly}** | **${totals.handFiles} (${totals.provenanceTagged})** | **${totals.handFns}** | **${results.reduce((s, r) => s + r.metrics.deprecated_hand_pub_fns, 0)}** | **${results.reduce((s, r) => s + r.metrics.undocumented_hand_pub_fns, 0)}** | **${results.reduce((s, r) => s + r.metrics.untested_overlay_pkgs, 0)}** | **${totals.mbtiFns}** | **${totals.rawLeaks}** | **${results.reduce((s, r) => s + r.metrics.mbti_legacy_result_fns, 0)}** |`
  )
  lines.push(``)
  lines.push(`## 2. Overlay Role Distribution`)
  lines.push(``)
  lines.push(`Every hand-written overlay file should justify its existence under one of 6 canonical roles (\`/// - **Overlay**: <role>\`):`)
  lines.push(``)
  lines.push(`1. \`higher-order\` — Closures, delegates, subclasses, KVO/signal hooks, Effect layers/combinators`)
  lines.push(`2. \`raii-async\` — Scoped \`with_*\` brackets + \`defer\`, \`Subscription\`, async/cancellation adapters`)
  lines.push(`3. \`stdlib-traits\` — \`@io.BinaryReader\`/\`BinaryWriter\`, \`Iter\`/\`Iter2\`, \`Eq\`/\`Hash\`/\`Show\`, \`_[_]\` indexing, \`Is<Class>\``)
  lines.push(`4. \`sum-view\` — Pattern-matchable algebraic enum views (\`VariantView\`, \`JsonView\`, \`JsView\`)`)
  lines.push(`5. \`c-procedural\` — Memory/out-buffer/C-string-safe overlays for procedural C SDKs`)
  lines.push(`6. \`builder-values\` — Declarative constructors, geometry/color constants, literal collections`)
  lines.push(``)
  lines.push(`| Repo | \`higher-order\` | \`raii-async\` | \`stdlib-traits\` | \`sum-view\` | \`c-procedural\` | \`builder-values\` |`)
  lines.push(`|---|---:|---:|---:|---:|---:|---:|`)
  for (const r of results) {
    const c = r.roles
    lines.push(
      `| \`${r.repo}\` | ${c["higher-order"]} | ${c["raii-async"]} | ${c["stdlib-traits"]} | ${c["sum-view"]} | ${c["c-procedural"]} | ${c["builder-values"]} |`
    )
  }
  lines.push(``)

  if (tierRows.length > 0) {
    lines.push(`## 3. Tier-S App-Spine Coverage & Priority Queue`)
    lines.push(``)
    lines.push(`Grading criteria per domain cell: **Strong** = has overlay file(s), >= 12 active hand-written \`pub fn\`s, unit test coverage, and <= 10% \`.mbti\` raw-handle leaks; **Moderate** = partial overlay or low raw-handle leaks; **Thin** = raw generated bindings only or heavy raw-handle leakage without ergonomic overlay.`)
    lines.push(``)
    lines.push(`| Domain | \`mbt-objc2\` | \`mbt-jni\` | \`mbt-win32\` | \`mbt-linux\` | \`mbt-js\` | \`mbt-hermes\` | \`mbt-effect\` | \`mbt-alchemy\` |`)
    lines.push(`|---|---|---|---|---|---|---|---|---|`)
    const thinQueue = []
    for (const row of tierRows) {
      const cols = ALL_REPOS.map((repo) => {
        const cell = row.cells[repo]
        if (!cell) return "—"
        if (cell.grade === "Thin" || cell.grade === "Moderate") {
          thinQueue.push({ domain: row.label, repo, ...cell })
        }
        return `${cell.grade} (${cell.pkgs.join("/")}: ${cell.activeHandPub} fn, ${cell.leakPct}% raw)`
      })
      lines.push(`| ${row.label} | ${cols.join(" | ")} |`)
    }
    lines.push(``)
    const prioritized = thinQueue
      .filter((x) => x.grade === "Thin" || x.activeHandPub === 0 || x.leakPct > 10)
      .sort((a, b) => (a.grade === "Thin" ? 0 : 1) - (b.grade === "Thin" ? 0 : 1) || b.leakPct - a.leakPct)
    if (prioritized.length > 0) {
      lines.push(`### Priority Queue: Core App-Spine Packages Most in Need of Overlays or Generator Fixes`)
      lines.push(``)
      for (const item of prioritized) {
        lines.push(
          `- **${item.repo}** (${item.domain} — \`${item.pkgs.join("`, `")}\`): **${item.grade}** — ${item.handFiles} overlay file(s), ${item.activeHandPub} hand \`pub fn\`s, ${item.testFiles} test file(s), ${item.mbtiRawLeaks}/${item.mbtiFns} (${item.leakPct}%) non-escape raw handles in \`.mbti\`.`
        )
      }
      lines.push(``)
    }
  }

  lines.push(`## 4. Lifecycle & Maintenance Rules`)
  lines.push(``)
  lines.push(`1. **Do NOT hand-wrap Tier-B long-tail packages** (~${totals.genOnly} generated-only packages). Fix systematic ergonomics once in \`<Tools>/\` generators so all packages benefit together.`)
  lines.push(`2. **Annotate new Tier-S overlay files** with \`/// - **Overlay**: <role>\` (or \`/// - **Extension**:\` / \`/// - **Upstream**:\` in \`mbt-effect\`).`)
  lines.push(`3. **Every semantic overlay package must have host-runnable unit tests** (\`*_test.mbt\` / \`*_wbtest.mbt\`, or workspace integration tests).`)
  lines.push(`4. **Zero-regression CI ratchet**: Every repo runs \`node ./scripts/check-mbt-idioms.mjs\` in \`scripts/ci.sh\`; when refactoring overlays or improving generators, tighten the baseline with \`node ./scripts/check-mbt-idioms.mjs --update-ratchet\`.`)
  lines.push(`5. **Deprecation graduation rule**: When a generator absorbs a hand-written helper, mark the old helper \`#deprecated("use \\\`new_name\\\`")\` for one release, verify the target exists in \`pkg.generated.mbti\`, and remove only on major/next release after updating \`api-baselines\`.`)
  lines.push(``)
  return lines.join("\n")
}

// ---- Main -------------------------------------------------------------------

const opts = parseArgs(process.argv.slice(2))
const targetDirs = resolveTargets(opts.targets)
const results = targetDirs.map(analyzeRepo)
const matrix = loadTierSMatrix()
const tierRows = computeTierSCells(results, matrix)

if (opts.updateRatchet) {
  const outPath = opts.ratchetPath || join(__dirname, "idiom-ratchet.json")
  const doc = buildRatchetDoc(results)
  mkdirSync(dirname(outPath), { recursive: true })
  writeFileSync(outPath, JSON.stringify(doc, null, 2) + "\n", "utf8")
  console.log(`check-mbt-idioms: wrote ratchet baseline to ${outPath}`)
}

if (opts.markdownOut) {
  const md = renderMarkdown(results, tierRows)
  mkdirSync(dirname(opts.markdownOut), { recursive: true })
  writeFileSync(opts.markdownOut, md, "utf8")
  console.log(`check-mbt-idioms: wrote Markdown report to ${opts.markdownOut}`)
}

if (opts.json) {
  const payload = {
    repos: results.map(({ pkgStats: _ps, ...rest }) => rest),
    tierS: tierRows,
  }
  const out = JSON.stringify(payload, null, 2) + "\n"
  process.stdout.write(out, () => process.exit(0))
} else {

const ratchetFile = findRatchetPath(opts.ratchetPath, targetDirs)
const ratchetData = ratchetFile ? JSON.parse(readFileSync(ratchetFile, "utf8")) : null

let hasFailure = false
const messages = []

for (const res of results) {
  const m = res.metrics
  // 1. Check hard zero rules
  for (const key of HARD_ZERO_KEYS) {
    if (m[key] > 0) {
      hasFailure = true
      const samples = (res.findings[key] || []).slice(0, 10)
      messages.push(`FAIL [${res.repo}] hard rule ${key}=${m[key]} (expected 0): ${samples.join("; ")}`)
    }
  }

  // 2. Check ratcheted metrics
  const repoCap = ratchetData?.repos?.[res.repo]
  if (repoCap) {
    for (const key of RATCHET_KEYS) {
      const cap = repoCap[key]
      if (typeof cap !== "number") continue
      const actual = m[key]
      if (actual > cap) {
        hasFailure = true
        const samples = (res.findings[key] || []).slice(0, 8)
        const suffix = samples.length ? ` | e.g. ${samples.join("; ")}` : ""
        messages.push(`FAIL [${res.repo}] ratchet regression ${key}: actual=${actual} > cap=${cap}${suffix}`)
      } else if (actual < cap) {
        messages.push(`IMPROVED [${res.repo}] ${key}: ${cap} -> ${actual} (run --update-ratchet to lock)`)
      }
    }
  }
}

if (opts.report || !opts.updateRatchet) {
  for (const res of results) {
    const m = res.metrics
    console.log(
      `[check-mbt-idioms] ${res.repo}: pkgs=${m.total_pkgs} (overlays=${m.hand_overlay_pkgs}, using=${m.using_only_pkgs}, gen=${m.gen_only_pkgs}) | hand_fns=${m.active_hand_pub_fns} (undoc=${m.undocumented_hand_pub_fns}, untested_pkgs=${m.untested_overlay_pkgs}, array_in=${m.hand_array_input_fns}) | mbti_fns=${m.mbti_total_pub_fns} (raw_leaks=${m.mbti_non_escape_raw_handle_fns}, legacy_res=${m.mbti_legacy_result_fns})`
    )
  }
}

for (const msg of messages) {
  if (msg.startsWith("FAIL")) console.error(msg)
  else console.log(msg)
}

if (!opts.report && !opts.updateRatchet && hasFailure) {
  process.exit(1)
}
if (!hasFailure && !opts.updateRatchet) {
  console.log("check-mbt-idioms: ok (0 hard violations, 0 ratchet regressions)")
}
}
