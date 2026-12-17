import AppKit

// Usage (see README.md):
//   IslandSpike [--lang en|zh] [--cycle [seconds]] [--reduce-motion on|off] [--sharing-none] [--marker]
//   IslandSpike --probe [--synthetic]       JSON for every screen and computed island frames
//   IslandSpike --render <dir>              offscreen PNGs of every state, en + zh, notch + capsule
//   IslandSpike --capture-test              capture-exclusion check (needs Screen Recording)
//   IslandSpike --windows <pid>             window metadata of a process + frontmost app (0 = frontmost only)
//   IslandSpike --send <command>            send a command to a running island
//   IslandSpike --fs-helper <seconds>       full-screen helper window for the verify script
//   IslandSpike --selftest                  placement and hit-test checks on synthetic displays

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments

func value(after flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count, !args[i + 1].hasPrefix("--") else { return nil }
    return args[i + 1]
}

let lang = Lang(rawValue: value(after: "--lang") ?? "en") ?? .en
let copy = Copy.of(lang)

func printJSON(_ obj: Any) { print(Log.json(obj, pretty: true)) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

if args.contains("--probe") {
    printJSON(Tools.probe(copy: copy, extraSynthetic: args.contains("--synthetic")))
    exit(0)
}
if args.contains("--render") {
    let dir = URL(fileURLWithPath: value(after: "--render") ?? "out")
    do {
        let files = try Tools.render(to: dir)
        printJSON(["written": files])
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("render failed: \(error)\n".utf8))
        exit(1)
    }
}
if args.contains("--windows") {
    printJSON(Tools.windows(pid: Int(value(after: "--windows") ?? "0") ?? 0))
    exit(0)
}
if let cmd = value(after: "--send") {
    Tools.send(cmd)
    exit(0)
}
if args.contains("--selftest") {
    let r = Tools.selftest()
    printJSON(["passed": r.passed, "failed": r.failures.count, "failures": r.failures])
    exit(r.failures.isEmpty ? 0 : 1)
}
if let s = value(after: "--fs-helper") {
    let helper = FullScreenHelper(seconds: Double(s) ?? 4)
    helper.start()
    app.run()
    exit(0)
}

let reduceMotion: Bool? = value(after: "--reduce-motion").map { $0 == "on" }
let controller = IslandController(copy: copy, reduceMotion: reduceMotion, sharingNone: args.contains("--sharing-none"))
controller.start()
if args.contains("--marker") { controller.model.marker = true }
if args.contains("--cycle") {
    controller.startCycle(every: Double(value(after: "--cycle") ?? "2") ?? 2)
}
if args.contains("--capture-test") {
    Task { @MainActor in
        let result = await CaptureTest.run(controller)
        printJSON(result)
        exit((result["pass"] as? Bool) == true ? 0 : ((result["permitted"] as? Bool) == false ? 3 : 1))
    }
}
app.run()
