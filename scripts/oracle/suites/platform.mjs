// Platform: Effect 4.2.0's deterministic platform helpers. Path (the posix
// implementation, with process.cwd pinned to "/work/dir"), PlatformError
// messages, CommandLine quote / join / display / template, ChildProcess command
// construction (make / prefix / setCwd / setEnv / pipeTo, parseFdName / fdName),
// UserDirectories resolution per platform and environment, TestTerminal input
// scripts, FileSystem.makeNoop results and error shapes, and the files
// KeyValueStore.layerFileSystem writes (names and contents). The MoonBit side
// replays the cases in Platform/oracle_platform_test.mbt.

export const suite = {
  name: "platform",
  pkg: "Platform",
  async cases({ load }) {
    const Effect = await load("Effect")
    const Exit = await load("Exit")
    const Layer = await load("Layer")
    const Option = await load("Option")
    const Redacted = await load("Redacted")
    const Path = await load("Path")
    const PlatformError = await load("PlatformError")
    const FileSystem = await load("FileSystem")
    const ConfigProvider = await load("ConfigProvider")
    const CommandLine = await load("process/CommandLine")
    const ChildProcess = await load("process/ChildProcess")
    const UserDirectories = await load("persistence/UserDirectories")
    const KeyValueStore = await load("persistence/KeyValueStore")
    const TestTerminal = await load("testing/TestTerminal")
    const out = []
    const add = (id, op, input, output, tags) => out.push(tags ? { id, op, in: input, out: output, tags } : { id, op, in: input, out: output })

    const exitJson = (exit) => {
      if (Exit.isSuccess(exit)) return { ok: exit.value === undefined ? null : exit.value }
      const r = exit.cause.reasons[0]
      if (r._tag === "Fail") {
        const e = r.error
        if (e && e._tag === "PlatformError") return { err: e.message, tag: e.reason._tag }
        return { err: e.message ?? String(e) }
      }
      return { die: String(r.defect) }
    }

    // ---- Path -----------------------------------------------------------
    const path = Effect.runSync(Effect.provide(Effect.gen(function*() { return yield* Path.Path }), Path.layer))
    const realCwd = process.cwd
    process.cwd = () => "/work/dir"
    try {
      const pathCase = (fn, args) => {
        let res
        switch (fn) {
          case "fromFileUrl": {
            let url
            try { url = new URL(args[0]) } catch { return }
            res = exitJson(Effect.runSyncExit(path.fromFileUrl(url)))
            break
          }
          case "toFileUrl":
            res = exitJson(Effect.runSyncExit(Effect.map(path.toFileUrl(args[0]), (u) => u.href)))
            break
          case "resolveWithin":
            res = Option.getOrNull(path.resolveWithin(args[0], args[1]))
            break
          case "sep":
            res = path.sep
            break
          default:
            res = path[fn](...args)
        }
        add("path/" + fn + "/" + JSON.stringify(args), "path", { fn, args }, res)
      }
      const samples = ["", "/", "//", "a", "/a/b/c", "a/b/c/", "/a/b/../c/./d", "../a", "./a/..", "a//b///c", "/foo/bar.txt", "foo.tar.gz", ".bashrc", "..", ".", "/a/b.", "file.", "/..", "a/../..", "../../x/./y/"]
      for (const s of samples) {
        for (const fn of ["basename", "dirname", "extname", "isAbsolute", "normalize", "parse", "toNamespacedPath"]) pathCase(fn, [s])
      }
      pathCase("basename", ["/a/b.txt", ".txt"])
      pathCase("basename", ["/a/b.txt", "b.txt"])
      pathCase("basename", ["/a/b.txt", "txt"])
      pathCase("basename", ["aaa/bbb", "bbb"])
      pathCase("basename", ["/a/b/", "b"])
      for (const args of [[], ["a"], ["a", "b"], ["/a", "b", "../c"], ["a", "", "b"], ["", ""], ["/", "x"], ["a/", "/b/"], [".", ".."]]) pathCase("join", args)
      for (const args of [[], ["a"], ["/a", "b"], ["/a", "/b", "c"], ["a", "../.."], ["", "x"], ["/a/b", "../../.."], ["x/", "./y/"]]) pathCase("resolve", args)
      for (const args of [["/a/b", "/a/b/c"], ["/a/b/c", "/a"], ["/a/b", "/a/c"], ["a", "b"], ["/a", "/a"], ["", ""], ["/data/orandea/test/aaa", "/data/orandea/impl/bbb"], ["/", "/x/y"], ["x", ""]]) pathCase("relative", args)
      for (const o of [{ root: "/", dir: "/home/u", base: "f.txt", ext: ".txt", name: "f" }, { root: "", dir: "", base: "", ext: ".js", name: "index" }, { root: "/", dir: "", base: "", ext: "", name: "x" }, { root: "", dir: "a", base: "b", ext: "", name: "" }, { root: "", dir: "", base: "", ext: "js", name: "n" }]) pathCase("format", [o])
      for (const s of ["file:///a/b", "file:///a%20b/c", "file:///a%2Fb", "file:///a%2fb", "http://x/y", "file://host/a", "file:///%E2%82%AC", "file:///a/../b", "file:///"]) pathCase("fromFileUrl", [s])
      for (const s of ["/a/b", "/a b/c#d?e", "rel/x", "/trail/", "/€/%", "/a\\b", "/tab\there", "/new\nline"]) pathCase("toFileUrl", [s])
      for (const args of [["/root", "a/b"], ["/root", "../x"], ["/root", "/abs"], ["/root", "a/../../x"], ["/root", ""], ["/root", "."], ["/root", ".."], ["rel", "a"], ["/root", "a/../b"]]) pathCase("resolveWithin", args)
      pathCase("sep", [])
    } finally {
      process.cwd = realCwd
    }

    // ---- PlatformError ---------------------------------------------------
    const perr = (id, e) => add("platformError/" + id, "platformError", e, { message: (e.kind === "bad" ? PlatformError.badArgument(e) : PlatformError.systemError({ ...e, _tag: e.tag })).message, tag: e.kind === "bad" ? "BadArgument" : e.tag })
    perr("bad", { kind: "bad", module: "Path", method: "fromFileUrl" })
    perr("badDesc", { kind: "bad", module: "Path", method: "fromFileUrl", description: "URL must be of scheme file" })
    perr("badEmptyDesc", { kind: "bad", module: "M", method: "m", description: "" })
    for (const tag of ["AlreadyExists", "BadResource", "Busy", "DirectoryNotEmpty", "InvalidData", "NotFound", "PermissionDenied", "TimedOut", "UnexpectedEof", "Unknown", "WouldBlock", "WriteZero"]) {
      perr("sys/" + tag, { kind: "sys", tag, module: "FileSystem", method: "readFile", pathOrDescriptor: "/x", description: "boom" })
    }
    perr("sysBare", { kind: "sys", tag: "NotFound", module: "FileSystem", method: "stat" })
    perr("sysPathOnly", { kind: "sys", tag: "Busy", module: "FileSystem", method: "open", pathOrDescriptor: "/tmp/a b" })
    perr("sysDescOnly", { kind: "sys", tag: "Unknown", module: "UserDirectories", method: "home", description: "Failed to read the environment" })

    // ---- CommandLine -----------------------------------------------------
    const word = (w) => typeof w === "string" ? w : Redacted.make(w.secret)
    const wordJson = (w) => Redacted.isRedacted(w) ? { secret: Redacted.value(w) } : w
    const res = (r, f = (x) => x) => r._tag === "Success" ? { ok: f(r.success) } : { err: r.failure.message, reason: r.failure.reason }
    const words = ["", "a", "abc_@+:,./-", "a b", "it's", "back\\slash", "$HOME", "a\"b", "tab\there", "new\nline", "‘curly’", "--%", "if", "!", "{", "fi", "*", "~", "a=b", "é", "C:\\Program Files\\x", "trail\\", "q\\\"", "\u0001ctl", "\u2028", "\u007f"]
    const formats = ["posix", "powershell", "windows"]
    for (const fmt of formats) {
      for (const w of words) add("quote/" + fmt + "/" + JSON.stringify(w), "quote", { w, fmt }, res(CommandLine.quote(w, { format: fmt })))
      add("quote/" + fmt + "/nul", "quote", { w: "a\u0000b", fmt }, res(CommandLine.quote("a\u0000b", { format: fmt })))
      const joins = [[], ["echo"], ["echo", "a b", "c"], ["if", "then"], ["prog name", "x"], ["a\"b", "c"], ["git", "--%", "x"], ["--%", "x"], ["p", "", "\""], ["p", "a\u0000"], ["fish", "it's", "\\"], ["C:\\Program Files\\app.exe", "arg with space", "trail\\"], ["!", "{"]]
      for (const ws of joins) add("join/" + fmt + "/" + JSON.stringify(ws), "join", { ws, fmt }, res(CommandLine.join(ws, { format: fmt })))
      const displays = [[], ["echo", "hi"], ["echo", { secret: "pw" }], ["a\nb", "t\tc", "\u0001", "\u2028"], ["if", "x y"], [{ secret: "s" }]]
      for (const ws of displays) add("display/" + fmt + "/" + JSON.stringify(ws), "display", { ws, fmt }, CommandLine.display(ws.map(word), { format: fmt }))
    }
    const tpl = (id, strings, values = []) => {
      const r = CommandLine.template(strings, ...values.map(word))
      add("template/" + id, "template", { strings, values }, res(r, (ws) => ws.map(wordJson)))
    }
    tpl("simple", ["echo hello world"])
    tpl("value", ["echo ", ""], ["a b"])
    tpl("valueJoined", ["--name=", " x"], ["v"])
    tpl("twoValues", ["cp ", " ", ""], ["src file", "dst"])
    tpl("secretAlone", ["login ", ""], [{ secret: "pw" }])
    tpl("secretJoined", ["login --pw=", ""], [{ secret: "pw" }])
    tpl("single", ["echo 'a b' c"])
    tpl("double", ["echo \"a \\\"b\\\" \\$x\" c"])
    tpl("emptyQuotes", ["echo '' \"\""])
    tpl("escapedSpace", ["echo a\\ b"])
    tpl("trailingBackslash", ["echo a\\"])
    tpl("lineContinuation", ["echo a\\\nb"])
    tpl("pipe", ["ls | wc"])
    tpl("redirect", ["echo a > f"])
    tpl("semicolon", ["a; b"])
    tpl("backtick", ["echo `date`"])
    tpl("dollarVar", ["echo $HOME"])
    tpl("dollarBrace", ["echo ${X}"])
    tpl("dollarAlone", ["echo $ x"])
    tpl("glob", ["ls *.txt"])
    tpl("globQ", ["ls a?"])
    tpl("comment", ["echo a #c"])
    tpl("hashInside", ["echo a#c"])
    tpl("tilde", ["ls ~/x"])
    tpl("tildeInside", ["ls a~"])
    tpl("leadingEq", ["echo =x"])
    tpl("assignment", ["FOO=bar cmd"])
    tpl("assignmentArg", ["cmd FOO=bar"])
    tpl("brace", ["echo {a,b}"])
    tpl("braceRange", ["echo {1..3}"])
    tpl("braceLiteral", ["echo {a}"])
    tpl("unterminatedSingle", ["echo 'abc"])
    tpl("unterminatedDouble", ["echo ", " \"x"], ["v"])
    tpl("quotedDollar", ["echo \"$x\""])
    tpl("quotedBacktick", ["echo \"`x`\""])
    tpl("quotedValue", ["echo \"pre ", " post\""], ["mid"])
    tpl("tabs", ["a\tb\nc"])
    tpl("empty", [""])
    tpl("onlyValue", ["", ""], ["prog"])
    tpl("valueEmpty", ["echo ", ""], [""])
    tpl("partIndex", ["echo ", " | x"], ["v"])

    // ---- ChildProcess ----------------------------------------------------
    const cmdView = (c) => c._tag === "StandardCommand"
      ? {
        tag: "Standard",
        command: c.command,
        args: c.args.map(wordJson),
        cwd: c.options.cwd ?? null,
        env: Object.entries(c.options.env ?? {}).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)),
        extendEnv: c.options.extendEnv ?? true
      }
      : { tag: "Piped", left: cmdView(c.left), right: cmdView(c.right), from: c.options.from ?? "stdout" }
    const build = (steps) => {
      let c
      for (const s of steps) {
        switch (s[0]) {
          case "make": c = ChildProcess.make(s[1], s[2] ?? [], s[3] ?? {}); break
          case "prefix": c = ChildProcess.prefix(c, s[1], s[2] ?? []); break
          case "setCwd": c = ChildProcess.setCwd(c, s[1]); break
          case "setEnv": c = ChildProcess.setEnv(c, s[1]); break
          case "pipeTo": c = ChildProcess.pipeTo(c, build(s[1]), s[2] === undefined ? undefined : { from: s[2] }); break
        }
      }
      return c
    }
    const cmd = (id, steps) => add("cmd/" + id, "cmd", { steps }, cmdView(build(steps)))
    cmd("make", [["make", "ls"]])
    cmd("makeArgs", [["make", "ls", ["-la", "/tmp"]]])
    cmd("makeOptions", [["make", "node", ["x.js"], { cwd: "/srv", env: { B: "2", A: "1" }, extendEnv: false }]])
    cmd("prefix", [["make", "ls", ["-l"]], ["prefix", "sudo", ["-u", "root"]]])
    cmd("prefixTwice", [["make", "x"], ["prefix", "time"], ["prefix", "nice", ["-n", "5"]]])
    cmd("setCwd", [["make", "pwd"], ["setCwd", "/a"], ["setCwd", "/b"]])
    cmd("setEnv", [["make", "env"], ["setEnv", { A: "1", B: "2" }], ["setEnv", { B: "3", C: "4" }]])
    cmd("setEnvOverOptions", [["make", "env", [], { env: { A: "0", Z: "9" } }], ["setEnv", { A: "1" }]])
    cmd("pipe", [["make", "ls"], ["pipeTo", [["make", "wc", ["-l"]]]]])
    cmd("pipeStderr", [["make", "a"], ["pipeTo", [["make", "b"]], "stderr"]])
    cmd("pipeAll", [["make", "a"], ["pipeTo", [["make", "b"]], "all"]])
    cmd("pipeThenCwd", [["make", "a"], ["pipeTo", [["make", "b"]]], ["setCwd", "/w"]])
    cmd("pipeThenEnv", [["make", "a", [], { env: { X: "1" } }], ["pipeTo", [["make", "b"]]], ["setEnv", { Y: "2" }]])
    cmd("pipeThenPrefix", [["make", "a"], ["pipeTo", [["make", "b"]]], ["prefix", "sudo"]])
    cmd("pipeChain", [["make", "a"], ["pipeTo", [["make", "b"]]], ["pipeTo", [["make", "c"]], "stderr"]])
    for (const s of ["fd3", "fd0", "fd2", "fd10", "fd", "fd-1", "fd03", "FD3", "fd3x", "stdin", "fd99999"]) add("fdParse/" + s, "fdParse", { s }, ChildProcess.parseFdName(s) ?? null)
    for (const n of [0, 3, 42]) add("fdName/" + n, "fdName", { n }, ChildProcess.fdName(n))

    // ---- UserDirectories -------------------------------------------------
    const envs = {
      none: {},
      home: { HOME: "/home/u" },
      homeSlash: { HOME: "/home/u//" },
      homeEmpty: { HOME: "" },
      xdg: { HOME: "/home/u", XDG_CONFIG_HOME: "/xdg/config", XDG_DATA_HOME: "/xdg/data", XDG_CACHE_HOME: "/xdg/cache/", XDG_STATE_HOME: "/xdg/state" },
      xdgRelative: { HOME: "/home/u", XDG_CONFIG_HOME: "rel/config", XDG_CACHE_HOME: "rel" },
      xdgNoHome: { XDG_CONFIG_HOME: "/xdg/config" },
      win: { USERPROFILE: "C:\\Users\\u" },
      winTrailing: { USERPROFILE: "C:\\Users\\u\\" },
      winAppData: { USERPROFILE: "C:\\Users\\u", APPDATA: "D:\\Roaming", LOCALAPPDATA: "D:\\Local" },
      winAppDataRelative: { USERPROFILE: "C:\\Users\\u", APPDATA: "Roaming" },
      winAppDataNoHome: { APPDATA: "D:\\Roaming" },
      winSlash: { USERPROFILE: "/c/Users/u", XDG_CONFIG_HOME: "C:/xdg" },
      winXdgBackslash: { USERPROFILE: "C:\\Users\\u", XDG_DATA_HOME: "\\\\server\\share" }
    }
    for (const platform of ["linux", "darwin", "win32", "freebsd"]) {
      for (const [envName, env] of Object.entries(envs)) {
        const dirs = UserDirectories.make({ platform })
        const provide = (e) => Effect.provide(e, ConfigProvider.layer(ConfigProvider.fromEnv({ env })))
        for (const kind of ["home", "config", "data", "cache", "state"]) {
          const e = kind === "home" ? dirs.home : dirs[kind]("my-app")
          add("userDirs/" + platform + "/" + envName + "/" + kind, "userDirs", { platform, env, kind, app: "my-app" }, exitJson(Effect.runSyncExit(provide(e))))
        }
      }
    }

    // ---- TestTerminal ----------------------------------------------------
    const Queue = await load("Queue")
    const readAll = (t) => Effect.scoped(Effect.gen(function*() {
      const q = yield* t.readInput
      const got = []
      while (true) {
        const next = yield* Effect.option(Queue.take(q))
        if (Option.isNone(next)) return got
        const v = next.value
        got.push({ input: Option.getOrNull(v.input), name: v.key.name, ctrl: v.key.ctrl, meta: v.key.meta, shift: v.key.shift })
      }
    }))
    const runTerm = (opts, steps) => Effect.runPromise(Effect.scoped(Effect.gen(function*() {
      const t = yield* TestTerminal.make(opts)
      const results = []
      for (const s of steps) {
        switch (s[0]) {
          case "text": yield* t.inputText(s[1]); break
          case "key": yield* t.inputKey(s[1], s[2]); break
          case "end": yield* t.endInput; break
          case "display": yield* t.display(s[1]); break
          case "columns": results.push(yield* t.columns); break
          case "rows": results.push(yield* t.rows); break
          case "readLine": {
            const exit = yield* Effect.exit(t.readLine)
            results.push(Exit.isSuccess(exit) ? { line: exit.value } : { quit: true })
            break
          }
          case "readAll": results.push(yield* readAll(t)); break
        }
      }
      return { results, output: Array.from(yield* t.output) }
    })))
    const term = async (id, opts, steps) => add("terminal/" + id, "terminal", { opts, steps }, await runTerm(opts, steps))
    await term("defaults", {}, [["columns"], ["rows"]])
    await term("size", { columns: 120, rows: 40 }, [["columns"], ["rows"]])
    await term("display", {}, [["display", "a"], ["display", ""], ["display", "b\n"]])
    await term("lineClosed", {}, [["text", "hello\n"], ["readLine"]])
    await term("lineReturn", {}, [["text", "ab\rcd\n"], ["readLine"], ["readLine"]])
    await term("partialClosed", {}, [["text", "abc"], ["readLine"]])
    await term("emptyClosed", {}, [["readLine"]])
    await term("twoLines", {}, [["text", "one\ntwo\n"], ["readLine"], ["readLine"], ["readLine"]])
    await term("escape", {}, [["text", "ab"], ["key", "escape"], ["text", "cd\n"], ["readLine"], ["readLine"]])
    await term("ctrlC", {}, [["text", "x"], ["key", "c", { ctrl: true }], ["readLine"], ["readLine"]])
    await term("ctrlD", {}, [["key", "d", { ctrl: true }], ["readLine"]])
    await term("plainC", {}, [["key", "c"], ["key", "enter"], ["readLine"]])
    await term("namedKey", {}, [["text", "a"], ["key", "left"], ["text", "b\n"], ["readLine"]])
    await term("openThenEnd", { open: true }, [["text", "ab\n"], ["readLine"], ["text", "rest"], ["end"], ["readLine"]])
    await term("openQuit", { open: true }, [["text", "q"], ["key", "escape"], ["readLine"]])
    await term("readAllClosed", {}, [["text", "a\nb"], ["key", "tab", { shift: true }], ["key", "x", { meta: true }], ["readAll"]])
    await term("readAllStopsAtQuit", {}, [["text", "ab"], ["key", "c", { ctrl: true }], ["text", "z"], ["readAll"], ["readAll"]])
    await term("readAllEmpty", {}, [["readAll"]])
    await term("readAllUnicode", {}, [["text", "é😀"], ["readAll"]])

    // ---- FileSystem.makeNoop ---------------------------------------------
    const noop = FileSystem.makeNoop({})
    const noopCall = (method, p) => {
      switch (method) {
        case "access": return noop.access(p)
        case "chmod": return noop.chmod(p, 0o644)
        case "chown": return noop.chown(p, 1, 1)
        case "copy": return noop.copy(p, "/dst")
        case "copyFile": return noop.copyFile(p, "/dst")
        case "exists": return noop.exists(p)
        case "link": return noop.link(p, "/dst")
        case "lstat": return Effect.as(noop.lstat(p), null)
        case "makeDirectory": return noop.makeDirectory(p)
        case "makeTempDirectory": return noop.makeTempDirectory()
        case "makeTempFile": return noop.makeTempFile()
        case "readDirectory": return noop.readDirectory(p)
        case "readFile": return Effect.as(noop.readFile(p), null)
        case "readFileString": return noop.readFileString(p)
        case "readLink": return noop.readLink(p)
        case "realPath": return noop.realPath(p)
        case "remove": return noop.remove(p)
        case "rename": return noop.rename(p, "/dst")
        case "stat": return Effect.as(noop.stat(p), null)
        case "symlink": return noop.symlink(p, "/dst")
        case "truncate": return noop.truncate(p)
        case "utimes": return noop.utimes(p, 0, 0)
        case "writeFile": return noop.writeFile(p, new Uint8Array([1]))
        case "writeFileString": return noop.writeFileString(p, "x")
      }
    }
    for (const method of ["access", "chmod", "chown", "copy", "copyFile", "exists", "link", "lstat", "makeDirectory", "makeTempDirectory", "makeTempFile", "readDirectory", "readFile", "readFileString", "readLink", "realPath", "remove", "rename", "stat", "symlink", "truncate", "utimes", "writeFile", "writeFileString"]) {
      add("fsNoop/" + method, "fsNoop", { method, path: "/some/file.txt" }, exitJson(Effect.runSyncExit(noopCall(method, "/some/file.txt"))))
    }

    // ---- KeyValueStore.layerFileSystem -------------------------------------
    // An in-memory FileSystem (makeNoop with the methods the store uses).
    const memFs = () => {
      const files = new Map()
      const dirs = new Set()
      const notFound = (method, p) => PlatformError.systemError({ _tag: "NotFound", module: "FileSystem", method, pathOrDescriptor: p })
      const fs = FileSystem.makeNoop({
        exists: (p) => Effect.sync(() => files.has(p) || dirs.has(p)),
        makeDirectory: (p) => Effect.sync(() => { dirs.add(p) }),
        readFile: (p) => files.has(p) ? Effect.succeed(files.get(p)) : Effect.fail(notFound("readFile", p)),
        writeFile: (p, b) => Effect.sync(() => { files.set(p, new Uint8Array(b)) }),
        writeFileString: (p, s) => Effect.sync(() => { files.set(p, new TextEncoder().encode(s)) }),
        remove: (p, o) => Effect.sync(() => {
          if (o?.recursive) {
            for (const k of [...files.keys()]) if (k.startsWith(p + "/")) files.delete(k)
            dirs.delete(p)
          }
          files.delete(p)
        }),
        readDirectory: (p) => Effect.sync(() => [...files.keys()].filter((k) => k.startsWith(p + "/")).map((k) => k.slice(p.length + 1)))
      })
      return { fs, files }
    }
    const kvOp = (kv, o) => {
      const a = o.args ?? []
      const wrap = (e) => Effect.catch(e, (err) => Effect.succeed({ kvError: err.message }))
      switch (o.o) {
        case "get": return wrap(Effect.map(kv.get(a[0]), (v) => v ?? null))
        case "getBytes": return wrap(Effect.map(kv.getUint8Array(a[0]), (v) => v === undefined ? null : Array.from(v)))
        case "set": return wrap(Effect.as(kv.set(a[0], a[1]), null))
        case "setBytes": return wrap(Effect.as(kv.set(a[0], new Uint8Array(a[1])), null))
        case "remove": return wrap(Effect.as(kv.remove(a[0]), null))
        case "has": return wrap(kv.has(a[0]))
        case "size": return wrap(kv.size)
        case "keys": return wrap(Effect.map(kv.keys, (ks) => [...ks].sort()))
        case "clear": return wrap(Effect.as(kv.clear, null))
      }
      throw new Error("unknown kv op " + o.o)
    }
    const runKvFs = (ops) => {
      const { fs, files } = memFs()
      return Effect.runPromise(Effect.gen(function*() {
        const kv = yield* KeyValueStore.KeyValueStore
        const results = []
        for (const o of ops) results.push(yield* kvOp(kv, o))
        const dump = [...files.entries()].map(([k, v]) => [k, Array.from(v)]).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
        return { results, files: dump }
      }).pipe(Effect.provide(KeyValueStore.layerFileSystem("/kv").pipe(Layer.provide(Layer.succeed(FileSystem.FileSystem)(fs)), Layer.provide(Path.layer)))))
    }
    const kvfs = async (id, ops) => add("kvfs/" + id, "kvfs", { ops }, await runKvFs(ops))
    await kvfs("basic", [{ o: "set", args: ["a", "1"] }, { o: "get", args: ["a"] }, { o: "has", args: ["a"] }, { o: "has", args: ["b"] }, { o: "get", args: ["b"] }, { o: "size" }])
    await kvfs("encoding", [
      { o: "set", args: ["a b", "x"] }, { o: "set", args: ["a/b", "x"] }, { o: "set", args: ["!*'()~-_.", "x"] }, { o: "set", args: [".hidden", "x"] },
      { o: "set", args: ["é€😀", "x"] }, { o: "set", args: ["%41", "x"] }, { o: "set", args: ["#?&=+", "x"] }, { o: "set", args: ["...", "x"] },
      { o: "keys" }, { o: "size" }
    ])
    await kvfs("invalidKeys", [{ o: "set", args: ["", "x"] }, { o: "get", args: ["."] }, { o: "remove", args: [".."] }, { o: "has", args: [""] }])
    await kvfs("bytes", [{ o: "setBytes", args: ["bin", [0, 1, 255, 128]] }, { o: "getBytes", args: ["bin"] }, { o: "set", args: ["s", "héllo"] }, { o: "getBytes", args: ["s"] }])
    await kvfs("overwriteRemove", [{ o: "set", args: ["k", "1"] }, { o: "set", args: ["k", "22"] }, { o: "get", args: ["k"] }, { o: "remove", args: ["k"] }, { o: "remove", args: ["k"] }, { o: "get", args: ["k"] }, { o: "size" }])
    await kvfs("clear", [{ o: "set", args: ["a", "1"] }, { o: "set", args: ["b", "2"] }, { o: "clear" }, { o: "size" }, { o: "keys" }, { o: "set", args: ["c", "3"] }, { o: "keys" }])
    await kvfs("emptyValue", [{ o: "set", args: ["e", ""] }, { o: "get", args: ["e"] }, { o: "has", args: ["e"] }])

    return out
  }
}