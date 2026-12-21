// Cli: argument parsing, help, errors and shell completions of Effect's
// effect/cli (Command, Flag, Argument, Primitive, CliOutput, Completions).
// A command tree is a small JSON spec interpreted identically on both sides
// (Cli/oracle_cli_test.mbt). Each "run" case runs Command.runWith with pinned
// output (colours off via a colourless Formatter and TerminalCapabilities,
// captured Console) and records the handler calls, the captured stdout and
// stderr, and the failure (its tag, and for ShowHelp the inner errors' tags
// and messages). Parsed values are mapped to JSON: Option as {"some": v} or
// "none", Redacted as its content, key/value records as objects.

const tree = {}

// Param spec: {k: "flag" | "arg", t, name, values?, m: [[mod, ...args]]}.
const F = (t, name, ...m) => ({ k: "flag", t, name, m })
const A = (t, name, ...m) => ({ k: "arg", t, name, m })

tree.greet = {
  name: "greet",
  desc: "Greet someone politely",
  params: [
    ["name", F("string", "name", ["alias", "n"], ["desc", "Who to greet"])],
    ["count", F("int", "count", ["alias", "c"], ["default", 1], ["desc", "How many times"])],
    ["loud", F("boolean", "loud", ["alias", "l"])],
    ["color", { ...F("choice", "color", ["optional"], ["desc", "Text colour"]), values: ["red", "green", "blue"] }],
    ["tags", F("string", "tag", ["alias", "t"], ["atLeast", 0])],
    ["target", A("string", "target", ["optional"], ["desc", "Optional target"])]
  ]
}

tree.files = {
  name: "cp",
  desc: "Copy files",
  params: [
    ["force", F("boolean", "force", ["alias", "f"], ["desc", "Overwrite existing files"])],
    ["mode", { ...F("choice", "mode", ["default", "copy"]), values: ["copy", "link", "move"] }],
    ["depth", F("int", "depth", ["optional"], ["metavar", "N"])],
    ["src", A("string", "source", ["desc", "Source file"])],
    ["dest", A("string", "dest", ["variadic", 1, null], ["desc", "Destinations"])]
  ]
}

tree.nums = {
  name: "calc",
  params: [
    ["a", F("int", "a")],
    ["b", F("float", "b", ["default", 0.5])],
    ["c", F("int", "c", ["between", 1, 3])],
    ["d", A("float", "d", ["atMost", 2])]
  ]
}

tree.args = {
  name: "pick",
  desc: "Pick values",
  params: [
    ["mode", { ...A("choice", "mode", ["desc", "How to pick"]), values: ["first", "last", "all"] }],
    ["count", A("int", "count", ["optional"])],
    ["items", A("string", "item", ["variadic", null, 3], ["metavar", "ITEM"])],
    ["sep", F("string", "sep", ["default", ","], ["alias", "s"])],
    ["limit", F("int", "limit", ["atMost", 2], ["desc", "Limits"])],
    ["ratio", F("float", "ratio", ["optional"])]
  ]
}

tree.misc = {
  name: "misc",
  params: [
    ["env", F("keyValue", "env", ["alias", "e"], ["optional"])],
    ["secret", F("redacted", "secret", ["optional"])],
    ["watch", { ...F("choice", "watch", ["optionalValue", "first"], ["optional"]), values: ["first", "all"] }],
    ["validate", F("boolean", "validate", ["default", true], ["negation", "skip-validate"])],
    ["cache", F("boolean", "cache", ["default", true])],
    ["strict", F("boolean", "strict", ["withoutNegation"], ["default", false])],
    ["debug", F("boolean", "debug", ["hidden"], ["default", false])],
    ["level", A("int", "level", ["default", 3])]
  ]
}

const commit = {
  name: "commit",
  desc: "Record changes to the repository",
  short: "Record changes",
  params: [
    ["message", F("string", "message", ["alias", "m"], ["desc", "Commit message"])],
    ["all", F("boolean", "all", ["alias", "a"], ["default", false])],
    ["amend", F("boolean", "amend", ["default", false])]
  ],
  examples: [["git commit -m fix", "Commit with a message"], ["git commit --amend -m x", null]]
}
const clone = {
  name: "clone",
  alias: "cl",
  desc: "Clone a repository",
  params: [
    ["repo", A("string", "repository")],
    ["dir", A("string", "directory", ["optional"])],
    ["depth", F("int", "depth", ["optional"])]
  ]
}
const remote = {
  name: "remote",
  desc: "Manage remotes",
  noHandler: true,
  params: [],
  subs: [
    { name: "add", desc: "Add a remote", params: [["name", A("string", "name")], ["url", A("string", "url")]] },
    { name: "remove", alias: "rm", desc: "Remove a remote", params: [["name", A("string", "name")]] }
  ]
}
const gc = { name: "gc", desc: "Cleanup", unlisted: true, params: [] }
tree.git = {
  name: "git",
  desc: "A tiny version control system",
  params: [],
  shared: [["verbose", F("boolean", "verbose", ["default", false], ["desc", "Be chatty"])]],
  subs: [clone, commit, gc, { group: "Management", commands: [remote] }]
}

// Run arguments per tree.
const runs = {
  greet: [
    ["--name", "Ann", "--loud"], ["-n", "Ann", "-l"], ["--name=Ann", "--loud=false"], ["--name", "Ann", "--loud", "false"],
    ["--name", "Ann", "--loud", "true"], ["--name", "Ann", "--loud", "yes"], ["--name", "Ann", "--loud", "no"],
    ["--name", "Ann", "--no-loud"], ["--name", "Ann", "--loud", "--count", "3"], ["--name", "Ann", "--loud", "-c", "3"],
    ["--name", "Ann", "--loud", "-c3"], ["--name", "Ann", "--loud", "--count=7"], ["--name", "Ann", "--loud", "--count", "x"],
    ["--name", "Ann", "--loud", "--count", "1.5"], ["--name", "Ann", "--loud", "--count", "-2"], ["--name", "Ann", "--loud", "--count"],
    ["--name", "Ann", "--loud", "--color", "red"], ["--name", "Ann", "--loud", "--color", "pink"], ["--name", "Ann", "--loud", "--color"],
    ["--name", "Ann", "--loud", "--color=green"], ["--name", "Ann", "--loud", "-t", "a", "-t", "b", "--tag", "c"],
    ["--name", "Ann", "--loud", "--tag=a,b"], ["--name", "Ann", "--loud", "world"], ["--name", "Ann", "--loud", "world", "extra"],
    ["--name", "Ann", "--loud", "--", "--weird"], ["--name", "Ann", "--loud", "--", "a", "b"], ["--loud"], ["--name", "Ann"],
    [], ["--nam", "Ann", "--loud"], ["--name", "Ann", "--lod"], ["--name", "Ann", "--loud", "--colour", "red"],
    ["--name", "Ann", "--loud", "--x", "--y"], ["-ln", "Ann"], ["-nl", "Ann"], ["-l", "-n", "Ann", "-c", "2"],
    ["--name", "Ann", "--name", "Bob", "--loud"], ["--name", "", "--loud"], ["--name", "-x", "--loud"],
    ["--name", "Ann", "--loud", "-q"], ["--name", "Ann", "--loud", "--help"], ["--help"], ["-h"], ["--version"],
    ["-v"], ["--name", "Ann", "--loud", "--count", "2147483648"], ["--name", "Ann", "--loud", "--count", " 5"],
    ["--name", "Ann", "--loud", "--count", "0x10"], ["--name", "Ann", "--loud", "--count", "1e2"], ["--name", "Ann", "--loud", "--log-level", "debug"],
    ["--name", "Ann", "--loud", "--log-level", "loud"], ["--name", "Ann", "--loud", "--completions", "nope"], ["--NAME", "Ann", "--loud"],
    ["--name", "Ann", "--loud", "-"], ["--name", "Ann", "--loud", "--", "--"], ["--name", "Ann", "-l", "--color", "RED"]
  ],
  files: [
    ["a.txt", "b.txt"], ["a.txt", "b.txt", "c.txt"], ["a.txt"], [], ["-f", "a", "b"], ["--force", "a", "b", "--mode", "link"],
    ["a", "--mode=move", "b"], ["a", "b", "--mode", "zip"], ["--depth", "2", "a", "b"], ["--depth", "two", "a", "b"],
    ["a", "b", "-f"], ["--", "-a", "-b"], ["a", "--", "--force"], ["--mode", "a", "b"], ["-f", "--force", "a", "b"],
    ["--help"], ["--depth=", "a", "b"], ["a", "b", "--unknown"], ["--forc", "a", "b"], ["--mod", "copy", "a", "b"]
  ],
  nums: [
    ["--a", "1", "--c", "5"], ["--a", "1", "--c", "5", "--c", "6"], ["--a", "1", "--c", "5", "--c", "6", "--c", "7"],
    ["--a", "1", "--c", "5", "--c", "6", "--c", "7", "--c", "8"], ["--a", "1"], ["--a", "1", "--c", "1", "2.5"],
    ["--a", "1", "--c", "1", "2.5", "3"], ["--a", "1", "--c", "1", "2.5", "3", "4"], ["--a", "1", "--c", "1", "--b", "1e3"],
    ["--a", "1", "--c", "1", "--b", "x"], ["--a", "1", "--c", "1", "--b", "-0.25"], ["--a", "1", "--c", "1", "--b", "Infinity"],
    ["--a", "1", "--c", "1", "--b", "NaN"], ["--a", "1", "--c", "1", "nope"], ["--a", "-5", "--c", "1"], ["--a=-5", "--c", "1"],
    ["--a", "007", "--c", "1"], ["--a", "+3", "--c", "1"], ["--a", "1_000", "--c", "1"], ["--a", "9007199254740993", "--c", "1"],
    ["--c", "1"], ["--help"], ["--a", "1", "--c", "1", "--", "-3.5"], ["--a", "1", "--c", "1", "-3.5"], ["--a", "1", "--c", "1", ".5"]
  ],
  misc: [
    [], ["--env", "A=1"], ["-e", "A=1", "-e", "B=2"], ["--env", "A=1=2"], ["--env", "A"], ["--env", "=x"], ["--env", "A="],
    ["--secret", "hunter2"], ["--watch"], ["--watch=all"], ["--watch", "all"], ["--watch=bogus"], ["--no-validate"],
    ["--skip-validate"], ["--validate=false"], ["--no-cache"], ["--cache", "false"], ["--strict"], ["--no-strict"],
    ["--debug"], ["--debu"], ["5"], ["x"], ["5", "6"], ["--help"], ["--validate", "--skip-validate"], ["--env", "A=1", "7"],
    ["--watch", "--strict"], ["--no-loud"], ["--no-debug"]
  ],
  args: [
    ["first"], ["last", "2"], ["all", "2", "a", "b", "c"], ["all", "2", "a", "b", "c", "d"], ["none"], [], ["first", "x"],
    ["first", "-s", ";", "1", "a"], ["first", "--limit", "1", "--limit", "2"], ["first", "--limit", "1", "--limit", "2", "--limit", "3"],
    ["--ratio", ".25", "first"], ["--ratio", "1e-3", "first"], ["--ratio", "-0", "first"], ["--ratio", "1e999", "first"],
    ["--help"], ["first", "--", "-1"], ["first", "-1"], ["--sep=", "first"], ["firs"], ["first", "1", "--rat", "2"]
  ],
  git: [
    [], ["--help"], ["commit", "-m", "fix"], ["commit", "-m", "fix", "-a"], ["commit", "-am", "fix"], ["commit", "--message=x", "--amend"],
    ["commit"], ["commit", "--help"], ["commit", "-h"], ["--verbose", "commit", "-m", "x"], ["commit", "-m", "x", "--verbose"],
    ["clone", "url"], ["clone", "url", "dir"], ["cl", "url"], ["clone"], ["clone", "url", "dir", "more"], ["clone", "--depth", "1", "url"],
    ["clone", "--help"], ["remote"], ["remote", "--help"], ["remote", "add", "origin", "u"], ["remote", "add", "origin"],
    ["remote", "rm", "origin"], ["remote", "remove", "origin"], ["remote", "add", "--help"], ["remote", "ad"], ["remote", "del"],
    ["comit"], ["clon", "u"], ["gc"], ["g"], ["xyz"], ["--verbose"], ["--verbos", "commit"], ["commit", "-m", "x", "--depth", "1"],
    ["clone", "u", "--verbose"], ["--version"], ["commit", "--version"], ["clone", "--", "--odd"], ["--", "commit"],
    ["remote", "add", "a", "b", "--verbose"], ["commit", "-m"], ["--wizard", "--help"], ["help"], ["commit", "remote"]
  ]
}

export const suite = {
  name: "cli",
  pkg: "Cli",
  async cases({ load }) {
    const Effect = await load("Effect")
    const Layer = await load("Layer")
    const Exit = await load("Exit")
    const Cause = await load("Cause")
    const Option = await load("Option")
    const Redacted = await load("Redacted")
    const Console = await load("Console")
    const Stdio = await load("Stdio")
    const FileSystem = await load("FileSystem")
    const Path = await load("Path")
    const Terminal = await load("Terminal")
    const Command = await load("cli/Command")
    const Flag = await load("cli/Flag")
    const Argument = await load("cli/Argument")
    const Primitive = await load("cli/Primitive")
    const CliOutput = await load("cli/CliOutput")
    const Completions = await load("cli/Completions")
    const TC = await load("cli/TerminalCapabilities")
    const CPS = await load("process/ChildProcessSpawner")
    const Param = await load("cli/Param")
    const Config = await load("Config")
    const ConfigProvider = await load("ConfigProvider")
    const GlobalFlag = await load("cli/GlobalFlag")
    const CliConfig = await load("cli/CliConfig")
    const cfgOf = (t, name) => t === "int" ? Config.Int(name) : t === "boolean" ? Config.Boolean(name) : t === "float" ? Config.Finite(name) : Config.String(name)

    const toJson = (v) => {
      if (Option.isOption(v)) return Option.isSome(v) ? { some: toJson(v.value) } : "none"
      if (Redacted.isRedacted(v)) return Redacted.value(v)
      if (v instanceof Date) return v.toISOString()
      if (Array.isArray(v)) return v.map(toJson)
      if (v && typeof v === "object") {
        const o = {}
        for (const k of Object.keys(v)) o[k] = toJson(v[k])
        return o
      }
      return v
    }

    const param = (p) => {
      const M = p.k === "flag" ? Flag : Argument
      let x
      switch (p.t) {
        case "string": x = M.String(p.name); break
        case "boolean": x = Flag.Boolean(p.name); break
        case "int": x = M.Int(p.name); break
        case "float": x = M.Finite(p.name); break
        case "choice": x = M.Literals(p.name, p.values); break
        case "keyValue": x = Flag.KeyValuePair(p.name); break
        case "redacted": x = M.Redacted(p.name); break
        case "date": x = M.Date(p.name); break
        default: throw new Error("param type " + p.t)
      }
      for (const [mod, a, b] of p.m) {
        switch (mod) {
          case "alias": x = Flag.withAlias(x, a); break
          case "desc": x = M.withDescription(x, a); break
          case "optional": x = M.optional(x); break
          case "default": x = M.withDefault(x, a); break
          case "atLeast": x = M.atLeast(x, a); break
          case "atMost": x = M.atMost(x, a); break
          case "between": x = M.between(x, a, b); break
          case "variadic": x = Argument.variadic(x, { ...(a === null ? {} : { min: a }), ...(b === null ? {} : { max: b }) }); break
          case "negation": x = Flag.withNegation(x, a); break
          case "withoutNegation": x = Flag.withoutNegation(x); break
          case "metavar": x = M.withMetavar(x, a); break
          case "hidden": x = Flag.withHidden(x); break
          case "optionalValue": x = Flag.withOptionalValue(x, a); break
          case "fallbackConfig": x = Param.withFallbackConfig(x, cfgOf(a, b)); break
          case "repeated": x = M.atLeast(x, 0); break
          default: throw new Error("mod " + mod)
        }
      }
      return x
    }

    let calls = []
    // Global flag spec: {kind: "action" | "setting", id, t?, flag, alias?}
    const settings = {}
    const globalFlag = (g) => {
      const flag = param(g.flag)
      if (g.kind === "action") {
        return GlobalFlag.Action({ flag, run: () => Console.log("ACTION " + g.id) })
      }
      const s = GlobalFlag.Setting(g.id)({ flag })
      settings[g.id] = s
      return s
    }
    const build = (spec, root) => {
      const config = {}
      for (const [k, p] of spec.params) config[k] = param(p)
      const self = { cmd: undefined }
      const handler = spec.noHandler ? undefined : (value) =>
        Effect.gen(function*() {
          const call = { cmd: spec.name, value: toJson(value) }
          if (spec.settings) {
            const got = {}
            for (const id of spec.settings) got[id] = toJson(yield* settings[id])
            call.settings = got
          }
          if (root && root.cmd !== self.cmd) {
            const parent = yield* root.cmd
            call.shared = toJson(parent)
          }
          calls.push(call)
        })
      let c = handler ? Command.make(spec.name, config, handler) : Command.make(spec.name, config)
      if (spec.desc) c = Command.withDescription(c, spec.desc)
      if (spec.short) c = Command.withShortDescription(c, spec.short)
      if (spec.alias) c = Command.withAlias(c, spec.alias)
      if (spec.unlisted) c = Command.unlisted(c)
      if (spec.examples) {
        c = Command.withExamples(c, spec.examples.map(([command, description]) => description === null ? { command } : { command, description }))
      }
      if (spec.shared) {
        const sh = {}
        for (const [k, p] of spec.shared) sh[k] = param(p)
        c = Command.withSharedFlags(c, sh)
      }
      if (spec.globals) {
        c = Command.withGlobalFlags(c, spec.globals.map(globalFlag))
      }
      self.cmd = c
      const r = root ?? self
      if (spec.subs) {
        c = Command.withSubcommands(c, spec.subs.map((s) =>
          s.group ? { group: s.group, commands: s.commands.map((x) => build(x, r)) } : build(s, r)
        ))
        self.cmd = c
      }
      return c
    }

    const layer = Layer.mergeAll(
      FileSystem.layerNoop({}),
      Path.layer,
      Stdio.layerTest({}),
      Layer.succeed(Terminal.Terminal, Terminal.make({
        columns: Effect.succeed(80), rows: Effect.succeed(24), size: Effect.die("unused"),
        readInput: Effect.die("unused"), readLine: Effect.die("unused"), display: () => Effect.void
      })),
      Layer.succeed(CPS.ChildProcessSpawner, CPS.make(() => Effect.die("unused"))),
      CliOutput.layer(CliOutput.defaultFormatter({ colors: false }))
    )

    const runCmd = async (spec, args, formatter, extra = {}) => {
      calls = []
      for (const k of Object.keys(settings)) delete settings[k]
      const out = []
      const err = []
      const consoleImpl = {
        ...globalThis.console,
        log: (...a) => out.push(a.join(" ") + "\n"),
        error: (...a) => err.push(a.join(" ") + "\n")
      }
      const cmd = build(spec, undefined)
      const prog = Command.runWith(cmd, { version: "1.2.3" })(args).pipe(
        Effect.provide(formatter ? Layer.merge(layer, CliOutput.layer(CliOutput.defaultFormatter({ colors: false, ...formatter }))) : layer),
        Effect.provideService(Console.Console, consoleImpl),
        Effect.provideService(TC.TerminalCapabilities, { canColor: false, canAnimate: false, canPrompt: false })
      )
      let prog2 = prog
      if (extra.env) prog2 = prog2.pipe(Effect.provideService(ConfigProvider.ConfigProvider, ConfigProvider.fromUnknown(extra.env)))
      if (extra.builtIns) {
        const all = { help: GlobalFlag.Help, version: GlobalFlag.Version, wizard: GlobalFlag.Wizard, completions: GlobalFlag.Completions, "log-level": GlobalFlag.LogLevel }
        prog2 = prog2.pipe(Effect.provideService(CliConfig.CliConfig, CliConfig.make({ builtIns: extra.builtIns.map((b) => all[b]) })))
      }
      const exit = await Effect.runPromiseExit(prog2)
      const res = { calls, out: out.join(""), err: err.join("") }
      if (Exit.isSuccess(exit)) {
        res.exit = "ok"
      } else {
        const fail = exit.cause.reasons.find(Cause.isFailReason)
        if (!fail) throw new Error("cli oracle: defect " + String(exit.cause))
        const e = fail.error
        res.exit = e._tag
        if (e._tag === "ShowHelp") res.errors = e.errors.map((x) => ({ tag: x._tag, message: x.message }))
        else res.message = e.message
      }
      return res
    }

    const out = []
    for (const [t, argsList] of Object.entries(runs)) {
      for (const args of argsList) {
        // Our Int is 32-bit; Effect accepts any safe integer.
        const tags = args.some((a) => /^[-+]?\d{10,}$/.test(a) && Number.isSafeInteger(Number(a)) && Math.abs(Number(a)) > 2147483647) ? ["int32"] : []
        out.push({ id: "run/" + t + "/" + JSON.stringify(args), op: "run", tags, in: { cmd: tree[t], args }, out: await runCmd(tree[t], args) })
      }
    }

    // Help with the inherited/global flag sections in summary or hidden mode.
    for (const inheritedFlags of ["full", "summary", "none"]) {
      for (const globalFlags of ["full", "summary", "none"]) {
        for (const args of [["--help"], ["commit", "--help"], ["remote", "add", "--help"]]) {
          const formatter = { inheritedFlags, globalFlags }
          out.push({
            id: "help/" + inheritedFlags + "/" + globalFlags + "/" + JSON.stringify(args),
            op: "run",
            in: { cmd: tree.git, args, formatter },
            out: await runCmd(tree.git, args, formatter)
          })
        }
      }
    }

    // Completion descriptors (Completions.fromCommand) in a canonical JSON
    // form: the negation is the effective negated long name (or null).
    const descJson = (d) => ({
      name: d.name,
      description: d.description ?? null,
      flags: d.flags.map((f) => ({
        name: f.name,
        aliases: [...f.aliases],
        description: f.description ?? null,
        type: { ...f.type },
        optionalValue: f.optionalValue === true,
        repeatable: f.repeatable === true,
        negation: f.type._tag !== "Boolean" || f.negation === false ? null : f.negation ?? "no-" + f.name
      })),
      arguments: d.arguments.map((a) => ({ name: a.name, description: a.description ?? null, required: a.required, variadic: a.variadic, type: { ...a.type } })),
      subcommands: d.subcommands.map(descJson)
    })
    for (const [t, spec] of Object.entries(tree)) {
      out.push({ id: "descriptor/" + t, op: "descriptor", in: { cmd: spec }, out: descJson(Completions.fromCommand(build(spec, undefined))) })
    }

    // Completion scripts for each tree and shell.
    for (const [t, spec] of Object.entries(tree)) {
      for (const shell of ["bash", "zsh", "fish", "powershell"]) {
        const text = Completions.generate(spec.name, shell, Completions.fromCommand(build(spec, undefined)))
        out.push({ id: "completions/" + t + "/" + shell, op: "completions", in: { cmd: spec, shell }, out: text })
      }
    }

    // Primitive parsing on its own.
    const prims = {
      boolean: Primitive.Boolean,
      int: Primitive.Int,
      float: Primitive.Finite,
      string: Primitive.String,
      choice: Primitive.Choice([["a", "A"], ["bb", "B"], ["Ccc", "C"]]),
      keyValue: Primitive.KeyValuePair
    }
    const inputs = [
      "", " ", "0", "1", "-1", "+1", "01", "1.0", "1.5", "-1.5", ".5", "5.", "1e3", "1E-2", "0x1f", "0b11", "1_000", "Infinity", "-Infinity",
      "NaN", "2147483647", "2147483648", "-2147483648", "-2147483649", "9007199254740991", "9007199254740993", "true", "false", "TRUE",
      "False", "yes", "no", "y", "n", "on", "off", "1 ", " 1", "a", "A", "bb", "BB", "Ccc", "ccc", "k=v", "k=", "=v", "k=v=w", "k", "日本",
      "1e999", "-1e999", "-0", "1e-400", "00", "1.", "-.5", "+.5e+3", "2147483648.0", "1.0e1", "9007199254740992", "4.5e15", "1e", "e1",
      "--1", "1e+", ".", "+", "-", "1..2", "١"
    ]
    for (const [pn, prim] of Object.entries(prims)) {
      for (const s of inputs) {
        const exit = await Effect.runPromiseExit(prim.parse(s).pipe(Effect.provide(layer)))
        const res = Exit.isSuccess(exit)
          ? { ok: toJson(exit.value) }
          : { err: String(exit.cause.reasons.find(Cause.isFailReason)?.error ?? "defect") }
        const int32 = pn === "int" && typeof res.ok === "number" && Math.abs(res.ok) > 2147483647
        out.push({ id: "primitive/" + pn + "/" + JSON.stringify(s), op: "primitive", tags: int32 ? ["int32"] : [], in: { prim: pn, value: s }, out: res })
      }
    }

    // Terminal display width.
    for (const s of ["", "file", "ファイル", "é", "é", "1️⃣", "\u001b[1mbold\u001b[0m", "😀", "a\tb", "한국어", "Ｆｕｌｌ", "​"]) {
      out.push({ id: "displayWidth/" + JSON.stringify(s), op: "displayWidth", in: s, out: CliOutput.displayWidth(s) })
    }
        // ------------------------------------------------------------------
    // Wave 21: global flags, CliConfig built-ins, environment fallbacks
    // and further parsing edge cases.
    // ------------------------------------------------------------------
    const serve = {
      name: "serve",
      desc: "Start the server",
      params: [["port", F("int", "port", ["default", 80])]]
    }
    const buildCmd = {
      name: "build",
      desc: "Build the project",
      params: [["out", F("string", "out", ["optional"])]]
    }
    tree.app = {
      name: "app",
      desc: "Global flag demo",
      params: [["name", F("string", "name", ["default", "n"])]],
      settings: ["mode", "level"],
      globals: [
        { kind: "action", id: "custom", flag: F("boolean", "custom", ["default", false], ["desc", "Run the custom action"]) },
        { kind: "action", id: "dump", flag: F("boolean", "dump", ["alias", "d"], ["default", false]) },
        { kind: "setting", id: "mode", flag: F("string", "mode", ["default", "prod"]) },
        { kind: "setting", id: "level", flag: { ...F("choice", "level", ["optional"]), values: ["low", "high"] } }
      ],
      subs: [
        { ...serve, globals: [{ kind: "action", id: "serve-only", flag: F("boolean", "serve-only", ["default", false]) }] },
        buildCmd
      ]
    }
    const appRuns = [
      [], ["--custom"], ["--dump"], ["-d"], ["--custom=false"], ["--no-custom"], ["--custom", "--dump"], ["--dump", "--custom"],
      ["--mode", "dev"], ["--mode"], ["--mode", "dev", "--name", "q"], ["--level", "high"], ["--level", "mid"], ["--level"],
      ["serve", "--custom"], ["--custom", "serve"], ["serve", "--serve-only"], ["--serve-only"], ["--serve-only", "serve"],
      ["build", "--serve-only"], ["serve", "--port", "1", "--mode", "x"],
      ["--custom", "--help"], ["--help", "--custom"], ["--version", "--help"], ["--help", "--version"],
      ["--", "--help"], ["--help", "--"], ["--custom", "--"], ["--", "--custom"], ["serve", "--", "--custom"],
      ["--completions"], ["--completions", "sh"], ["--completions", "pwsh"], ["--log-level"], ["--log-level=warn"],
      ["--log-level", "warning", "serve"], ["--LOG-LEVEL", "debug"], ["--Help"], ["--custom", "--bogus"], ["--bogus", "--custom"],
      ["--help"], ["serve", "--help"], ["--wizard", "--help"], ["--CUSTOM"], ["--custom", "--version"]
    ]
    for (const args of appRuns) {
      out.push({ id: "global/app/" + JSON.stringify(args), op: "run", in: { cmd: tree.app, args }, out: await runCmd(tree.app, args) })
    }
    // CliConfig: restrict or drop the built-in global flags.
    for (const [builtIns, argsList] of [
      [[], [["--help"], ["--version"], ["--custom"], ["-h"], ["--log-level", "debug"], ["--completions", "bash"], []]],
      [["version"], [["--help"], ["--version"], ["-v"], ["serve", "--help"]]],
      [["help", "log-level"], [["--version"], ["--log-level", "all"], ["--wizard"], ["--help"]]]
    ]) {
      for (const args of argsList) {
        out.push({
          id: "cliconfig/" + JSON.stringify(builtIns) + "/" + JSON.stringify(args),
          op: "run",
          in: { cmd: tree.app, args, builtIns },
          out: await runCmd(tree.app, args, undefined, { builtIns })
        })
      }
    }

    // Environment fallbacks (withFallbackConfig) on flags and arguments.
    tree.env = {
      name: "deploy",
      desc: "Deploy",
      params: [
        ["token", F("string", "token", ["fallbackConfig", "string", "DEPLOY_TOKEN"])],
        ["retries", F("int", "retries", ["fallbackConfig", "int", "DEPLOY_RETRIES"], ["default", 2])],
        ["target", A("string", "target", ["fallbackConfig", "string", "DEPLOY_TARGET"])],
        ["verbose", F("boolean", "verbose", ["default", false])]
      ]
    }
    for (const [args, env] of [
      [[], {}],
      [[], { DEPLOY_TOKEN: "t1", DEPLOY_TARGET: "prod" }],
      [["--token", "cli"], { DEPLOY_TOKEN: "t1", DEPLOY_TARGET: "prod" }],
      [[], { DEPLOY_TOKEN: "t1" }],
      [["staging"], { DEPLOY_TOKEN: "t1" }],
      [[], { DEPLOY_TOKEN: "t1", DEPLOY_TARGET: "prod", DEPLOY_RETRIES: "5" }],
      [[], { DEPLOY_TOKEN: "t1", DEPLOY_TARGET: "prod", DEPLOY_RETRIES: "many" }],
      [["--retries", "3"], { DEPLOY_TOKEN: "t1", DEPLOY_TARGET: "prod", DEPLOY_RETRIES: "many" }],
      [["--token", ""], { DEPLOY_TARGET: "prod" }],
      [["--verbose"], { DEPLOY_TOKEN: "env", DEPLOY_TARGET: "x" }]
    ]) {
      out.push({ id: "env/" + JSON.stringify(args) + "/" + JSON.stringify(env), op: "run", in: { cmd: tree.env, args, env }, out: await runCmd(tree.env, args, undefined, { env }) })
    }

    // More parsing edges: repeated single flags, aliases of subcommands,
    // key/value maps, optional values, negations, suggestions.
    const edgeRuns = [
      ["misc", ["--env", "A=1", "--env", "A=2"]],
      ["misc", ["--env", "A=1", "-e", "A=3", "--env", "B=2"]],
      ["misc", ["--watch", "first"]],
      ["misc", ["--watch", "--strict"]],
      ["misc", ["--no-validate", "--validate"]],
      ["misc", ["--validate=true", "--no-validate"]],
      ["misc", ["--secret", ""]],
      ["misc", ["--", "4"]],
      ["git", ["cl", "u", "--depth", "2"]],
      ["git", ["remote", "rm"]],
      ["git", ["remote", "remove"]],
      ["git", ["remote", "remov"]],
      ["git", ["commit", "--message", "a", "--message", "b"]],
      ["git", ["commit", "-ma", "-m", "b"]],
      ["git", ["--verbose", "--verbose", "commit", "-m", "x"]],
      ["git", ["commit", "--all=false", "-a"]],
      ["git", ["commit", "-a", "--no-all"]],
      ["git", ["commit", "-m", "x", "--help", "--amend"]],
      ["git", ["remote", "add", "--help", "x"]],
      ["greet", ["--name", "Ann", "--loud", "--tag", "a", "--tag"]],
      ["greet", ["--name=Ann", "-lt", "x"]],
      ["greet", ["-ltx", "Ann"]],
      ["greet", ["--name", "Ann", "-lc", "2"]],
      ["greet", ["--name", "Ann", "--count", "2", "--count", "3"]],
      ["files", ["a", "b", "--force=false"]],
      ["files", ["a", "b", "--no-force"]],
      ["files", ["a", "b", "--depth", "-1"]],
      ["args", ["all", "1", "--", "--limit"]],
      ["args", ["all", "--limit", "1", "--limit", "2", "--limit", "3", "--limit", "4"]]
    ]
    for (const [t, args] of edgeRuns) {
      out.push({ id: "edge/" + t + "/" + JSON.stringify(args), op: "run", in: { cmd: tree[t], args }, out: await runCmd(tree[t], args) })
    }

    // ------------------------------------------------------------------
    // Wave 25: further flags, options, aliases, subcommands, choices,
    // defaults, repeated flags, negation, arguments, help/usage/error
    // formatting, environment fallbacks, global flags and completions.
    // ------------------------------------------------------------------
    const seenIds = new Set(out.map((c) => c.id))
    const w25run = async (id, spec, args, formatter, extra = {}) => {
      if (seenIds.has(id)) return
      seenIds.add(id)
      const c = { id, op: "run", in: { cmd: spec, args }, out: undefined }
      if (formatter) c.in.formatter = formatter
      if (extra.env) c.in.env = extra.env
      if (extra.builtIns) c.in.builtIns = extra.builtIns
      if (args.some((a) => /^[-+]?\d{10,}$/.test(a) && Number.isSafeInteger(Number(a)) && Math.abs(Number(a)) > 2147483647)) c.tags = ["int32"]
      c.out = await runCmd(spec, args, formatter, extra)
      out.push(c)
    }
    const w25 = {
      greet: [
        ["--name", "Ann", "--count", "+3"], ["--name", "Ann", "--count", "00"], ["--name", "Ann", "--count", "-0"],
        ["--name", "Ann", "--count", "2.0"], ["--name", "Ann", "--count=2"], ["--name", "Ann", "--count=-2"],
        ["--name", "Ann", "--loud=true"], ["--name", "Ann", "--loud=0"], ["--name", "Ann", "--loud=1"],
        ["--name", "Ann", "--loud", "TRUE"], ["--name", "Ann", "--loud", "NO"], ["--name", "Ann", "--loud", "on"],
        ["--name", "Ann", "-l=false"], ["--name", "Ann", "--color", "BLUE"], ["--name", "Ann", "--color=Blue"],
        ["--name", "Ann", "--color", ""], ["--name", "Ann", "--color", "red", "--color", "blue"],
        ["--name", "Ann", "--tag"], ["--name", "Ann", "-t"], ["--name", "Ann", "-ta"], ["--name", "Ann", "-t", "a", "-tb"],
        ["--name=Ann", "--loud", "--tag=x"], ["--name", "Ann", "--", "--", "x"], ["--name", "Ann", "-", "-"],
        ["--name", "Ann", "--loud", "--help=1"], ["--name", "Ann", "-h"], ["--name", "Ann", "--version"],
        ["--name", "Ann", "-v"], ["--name", "日本", "世界"], ["--name", "Ann", "--loud", "  spaced arg "],
        ["--name", "Ann Bob"], ["--name", "Ann", "--count", "3", "--count", "4", "--count", "5"],
        ["--completions", "bash"], ["--completions", "zsh"],
        ["--completions", "fish"], ["--completions", "powershell"], ["--completions"], ["--completions=zsh"],
        ["--log-level", "trace"], ["--log-level", "info"], ["--log-level", "warn"], ["--log-level", "error"],
        ["--log-level", "fatal"], ["--log-level", "none"], ["--log-level", "all"], ["--log-level=DEBUG"],
        ["--na", "Ann"], ["--co", "2", "--name", "Ann"], ["--name", "Ann", "--l"], ["--name", "Ann", "-x"],
        ["--name", "Ann", "--loud", "--unknown", "value"], ["--name", "Ann", "--no-count"], ["--name", "Ann", "--no-name"],
        ["--name"], ["-n"], ["--name="], ["--name", "Ann", "--count="]
      ],
      files: [
        ["a", "b", "--mode", "COPY"], ["a", "b", "--mode=Link"], ["a", "b", "--mode"], ["a", "b", "--mode="],
        ["a", "b", "--mode", "copy", "--mode", "move"], ["a", "b", "c", "d", "e"], ["a", "b", "--force=true"],
        ["a", "b", "--force", "true"], ["a", "b", "--force", "no"], ["--force=1", "a", "b"], ["a", "--depth", "0", "b"],
        ["a", "--depth", "3", "--depth", "4", "b"], ["a", "--depth=-3", "b"], ["--depth", "a", "b"], ["-fa", "b"],
        ["a", "b", "-fh"], ["--help", "a"], ["a", "b", "--version"], ["a", "-b"], ["a", "b", "--"], ["-", "b"],
        ["a", "b", "--for"], ["a", "b", "--mod"], ["a", "b", "--dep", "2"], ["a", "b", "--mo"], ["a b", "c d"]
      ],
      nums: [
        ["--a", "1", "--c", "0"], ["--a", "1", "--c", "4"], ["--a", "1", "--c", "2"], ["--a", "1", "--c", "3"],
        ["--a", "1", "--c", "1", "--b", "1e-3"], ["--a", "1", "--c", "1", "--b", "+1.5"], ["--a", "1", "--c", "1", "--b", "1."],
        ["--a", "1", "--c", "1", "--b", "."], ["--a", "1", "--c", "1", "--b", "-Infinity"], ["--a", "1", "--c", "1", "--b", " 2 "],
        ["--a", "1", "--c", "1", "--b=2.5"], ["--a", "1.0", "--c", "1"], ["--a", "1", "--c", "1.0"], ["--a", "--1", "--c", "1"],
        ["--a", "1", "--c", "1", "5."], ["--a", "1", "--c", "1", "-.5"], ["--a", "1", "--c", "1", "+.5"],
        ["--a", "1", "--c", "1", "1e-400"], ["--a", "1", "--c", "1", "1e999"], ["--a", "-2147483648", "--c", "1"],
        ["--a", "2147483647", "--c", "1"], ["--a", "-2147483649", "--c", "1"], ["--a", "1", "--c", "1", "--a", "2"],
        ["--a", "1", "--c", "1", "--b", "0x10"], ["--a", "", "--c", "1"], ["--a", "1", "--c", ""], ["--a=1", "--c=2", "2"]
      ],
      misc: [
        ["--env", "A=1", "--env", "B=2", "--env", "A=3"], ["--env", "A = 1"], ["--env", "A=b=c"], ["--env", "=  "],
        ["-e", "A=1=2", "-e", "B="], ["--secret", "a b"], ["--secret"], ["--secret="], ["--watch=first"], ["--watch="],
        ["--watch", "bogus"], ["--watch", "--watch"], ["--watch=all", "--watch"], ["--no-validate=false"], ["--no-validate", "true"],
        ["--skip-validate", "--no-validate"], ["--validate=no"], ["--validate=yes"], ["--cache=0"], ["--cache=1"],
        ["--cache", "--no-cache"], ["--no-cache", "--cache"], ["--strict=true"], ["--strict", "false"], ["--debug=true"],
        ["--debug", "false"], ["-0"], ["+1"], ["3.0"], ["2147483648"], ["--level", "5"], ["0", "--env", "K=V"],
        ["--de", "--strict"], ["--str"], ["--val"], ["--cach=false"], ["--watc"]
      ],
      args: [
        ["first", "1", "a"], ["last"], ["all"], ["FIRST"], ["first", "2", "a", "b", "c", "d"], ["first", "-2"],
        ["first", "2.5"], ["first", "--limit", "0"], ["first", "--limit", "3"], ["first", "--limit"], ["first", "--limit="],
        ["first", "--ratio"], ["first", "--ratio="], ["first", "--ratio", "x"], ["--sep", ";", "first"], ["-s", "", "first"],
        ["first", "1", "a", "b", "c", "--sep", "|"], ["first", "--", "--sep"], ["first", "--", "-s", ";"], ["all", "--", "-1"],
        ["first", "--help"], ["-h"], ["first", "--version"], ["--ratio", "2", "last", "3"], ["first", "1", "--lim", "1"]
      ],
      git: [
        ["commit", "-am", "x"], ["commit", "-ma"], ["commit", "-a", "-m"], ["commit", "-m", ""], ["commit", "-m=", "-a"],
        ["commit", "--all", "--amend", "-m", "x"], ["commit", "--no-all", "-m", "x"], ["commit", "--all=true", "-m", "x"],
        ["commit", "-m", "x", "extra"], ["commit", "--amend", "--no-amend"], ["cl"], ["cl", "u", "d", "x"], ["clone", "u", "--depth", "x"],
        ["clone", "--depth=3", "u", "d"], ["clone", "u", "d", "--depth"], ["clone", "u", "--help"], ["clo", "u"], ["com", "-m", "x"],
        ["co", "-m", "x"], ["r", "add", "a", "b"], ["re", "rm", "a"], ["remote", "add"], ["remote", "add", "a"], ["remote", "remove"],
        ["remote", "r", "a"], ["remote", "add", "a", "b", "c"], ["remote", "xyz"], ["remote", "--version"], ["gc", "--help"],
        ["gc", "x"], ["--verbose", "gc"], ["--verbose", "remote", "rm", "x"], ["--verbose", "--help"], ["help", "commit"],
        ["--help", "commit"], ["commit", "--help", "--help"], ["remote", "add", "-h"], 
        ["--completions", "bash"], ["--completions", "zsh"], ["commit", "--completions", "fish"], ["--log-level", "debug", "commit", "-m", "x"],
        ["--version", "commit"], ["-v", "clone", "u"], ["--", "--verbose"], ["commit", "--", "-m"], ["--verbose=false", "commit", "-m", "x"],
        ["--no-verbose", "commit", "-m", "x"], ["GIT"], ["Commit", "-m", "x"], ["remote", "Add", "a", "b"]
      ]
    }
    for (const [t, list] of Object.entries(w25)) {
      for (const args of list) await w25run("run/" + t + "/" + JSON.stringify(args), tree[t], args)
    }

    // Help formatting modes on other trees and on error paths.
    for (const inheritedFlags of ["full", "summary", "none"]) {
      for (const globalFlags of ["full", "summary", "none"]) {
        const formatter = { inheritedFlags, globalFlags }
        for (const [t, args] of [["greet", ["--help"]], ["greet", ["--wizard", "--help"]], ["misc", ["--help"]], ["files", ["--help"]], ["git", ["clone", "--help"]], ["git", ["remote", "--help"]], ["git", ["gc", "--help"]]]) {
          await w25run("help/" + inheritedFlags + "/" + globalFlags + "/" + t + "/" + JSON.stringify(args), tree[t], args, formatter)
        }
      }
    }

    // Global flags: custom actions and settings, built-in restrictions.
    const appRuns25 = [
      ["--dump=true"], ["--no-dump"], ["--dump", "false"], ["-d", "serve"], ["serve", "-d"], ["--mode", "dev", "--mode", "qa"],
      ["--mode=dev"], ["--level=low"], ["--level=high", "--mode", "x"], ["--level="], ["build"], ["build", "--out", "o"],
      ["build", "--custom"], ["serve", "--port", "x"], ["serve", "--port"], ["--name", "z", "serve", "--port", "2"],
      ["--custom", "--custom"], ["--dump", "--dump"], ["serve", "--serve-only", "--serve-only"], ["serve", "--no-serve-only"],
      ["--completions", "bash"], ["--completions", "zsh"], ["--completions", "fish"],
      ["--completions", "powershell"], ["build", "--completions", "zsh"], ["--log-level", "trace"], ["--log-level", "none"],
      ["--log-level", "all", "--custom"], ["--version"], ["-v"], ["-h"], ["serv"], ["bui"], ["se"], ["serve", "--help", "--custom"],
      ["--custom", "--dump", "--mode", "m", "--level", "low", "build"], ["--", "--dump"], ["--name"]
    ]
    for (const args of appRuns25) await w25run("global/app/" + JSON.stringify(args), tree.app, args)
    for (const [builtIns, argsList] of [
      [[], [["-v"], ["--wizard"], ["--completions"], ["serve", "--version"], ["--custom", "-h"]]],
      [["version"], [["-h"], ["--completions", "bash"], ["--log-level", "debug"], ["--wizard"], ["serve", "-v"]]],
      [["help", "log-level"], [["-h"], ["-v"], ["--log-level"], ["serve", "--version"], ["--help", "--version"]]],
      [["help", "version", "completions"], [["--completions", "fish"], ["--log-level", "info"], ["--wizard"], ["-v"], ["--help"]]]
    ]) {
      for (const args of argsList) {
        await w25run("cliconfig/" + JSON.stringify(builtIns) + "/" + JSON.stringify(args), tree.app, args, undefined, { builtIns })
      }
    }

    // Environment fallbacks.
    for (const [args, env] of [
      [["--token", "cli"], {}],
      [[], { DEPLOY_TARGET: "prod" }],
      [[], { DEPLOY_TOKEN: "t1", DEPLOY_TARGET: "prod", DEPLOY_RETRIES: "0" }],
      [[], { DEPLOY_TOKEN: "t1", DEPLOY_TARGET: "prod", DEPLOY_RETRIES: "-3" }],
      [[], { DEPLOY_TOKEN: "t1", DEPLOY_TARGET: "prod", DEPLOY_RETRIES: "" }],
      [[], { DEPLOY_TOKEN: "", DEPLOY_TARGET: "prod" }],
      [["--retries", "x"], { DEPLOY_TOKEN: "t1", DEPLOY_TARGET: "prod" }],
      [["staging", "extra"], { DEPLOY_TOKEN: "t1" }],
      [["--help"], { DEPLOY_TOKEN: "t1", DEPLOY_TARGET: "prod" }],
      [["--verbose=false"], { DEPLOY_TOKEN: "env", DEPLOY_TARGET: "x" }],
      [["--no-verbose"], { DEPLOY_TOKEN: "env", DEPLOY_TARGET: "x" }],
      [["--token"], { DEPLOY_TOKEN: "t1", DEPLOY_TARGET: "prod" }],
      [["--token=", "t"], { DEPLOY_TARGET: "prod" }],
      [["--retries", "2147483648"], { DEPLOY_TOKEN: "t1", DEPLOY_TARGET: "prod" }]
    ]) {
      await w25run("env/" + JSON.stringify(args) + "/" + JSON.stringify(env), tree.env, args, undefined, { env })
    }

    // Descriptors and completion scripts for the global-flag and env trees.
    for (const t of ["app", "env"]) {
      const spec = tree[t]
      const did = "descriptor/" + t
      if (!seenIds.has(did)) { seenIds.add(did); out.push({ id: did, op: "descriptor", in: { cmd: spec }, out: descJson(Completions.fromCommand(build(spec, undefined))) }) }
      for (const shell of ["bash", "zsh", "fish", "powershell"]) {
        const cid = "completions/" + t + "/" + shell
        if (seenIds.has(cid)) continue
        seenIds.add(cid)
        out.push({ id: cid, op: "completions", in: { cmd: spec, shell }, out: Completions.generate(spec.name, shell, Completions.fromCommand(build(spec, undefined))) })
      }
    }

    // Primitive parsing: more spellings, whitespace, signs and Unicode.
    const inputs25 = [
      "True", "FALSE", "Yes", "No", "Y", "N", "ON", "Off", "t", "f", " true", "true ", "2", "-0.0", "+0", "0.5",
      "1e+3", "1E3", "0001", "-00", "1_0", "0o17", "0X1F", "2147483646", "-2147483647", "2147483649", "-2147483649",
      "1e21", "abc", "k = v", " k=v", "k=v ", "k==v", "==", "=", "K=V", "k=日本", "a=b=c=d", "bb ", " bb", "ccc", "CC",
      "\t1", "1\n", "1.5e", "1.5e-", "--", "+-1", "-+1", "1,5", "٠", "½", "1e309", "-1e309", "4e-324",
      "9007199254740991.0", "-9007199254740993", "1.7976931348623157e308"
    ]
    for (const [pn, prim] of Object.entries(prims)) {
      for (const s of inputs25) {
        const id = "primitive/" + pn + "/" + JSON.stringify(s)
        if (seenIds.has(id)) continue
        seenIds.add(id)
        const exit = await Effect.runPromiseExit(prim.parse(s).pipe(Effect.provide(layer)))
        const res = Exit.isSuccess(exit)
          ? { ok: toJson(exit.value) }
          : { err: String(exit.cause.reasons.find(Cause.isFailReason)?.error ?? "defect") }
        const int32 = pn === "int" && typeof res.ok === "number" && Math.abs(res.ok) > 2147483647
        out.push({ id, op: "primitive", tags: int32 ? ["int32"] : [], in: { prim: pn, value: s }, out: res })
      }
    }

    // Terminal display width: more scripts, emoji and control sequences.
    for (const s of ["\u001b[31mred\u001b[0m", "👍🏽", "👨‍👩‍👧", "🏳️‍🌈", "Ａ", "ｶﾀｶﾅ", "ﾊﾝｶｸ", "Ω", "→", "★", "中文abc", "abc\ndef", "\u0000", "  ", "́", "ﬁ"]) {
      const id = "displayWidth/" + JSON.stringify(s)
      if (seenIds.has(id)) continue
      seenIds.add(id)
      out.push({ id, op: "displayWidth", in: s, out: CliOutput.displayWidth(s) })
    }

    return out
  }
}