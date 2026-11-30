import Darwin
import Foundation
import WaneCore

let arguments = Array(CommandLine.arguments.dropFirst())
let usage = """
usage: wane [--json]
       wane --resume <claude|codex|gemini>

Asks the Claude, Codex and Antigravity CLIs for their limits and prints what is left.
A provider whose CLI reported model usage for a quota check stays paused until resumed.
Exit status 0 when at least one provider answered.
"""

if arguments.contains("--help") || arguments.contains("-h") { print(usage); exit(0) }
if arguments == ["--version"] { print("wane \(Wane.version)"); exit(0) }

let store = StateStore.standard
if arguments.first == "--resume" {
    guard arguments.count == 2, let provider = Provider(rawValue: arguments[1]) else {
        FileHandle.standardError.write(Data("\(usage)\n".utf8)); exit(2)
    }
    var state = store.load()
    state.paused.remove(provider)
    try store.save(state)
    print("\(provider.name) resumed.")
    exit(0)
}
guard arguments.allSatisfy({ $0 == "--json" }) else {
    FileHandle.standardError.write(Data("\(usage)\n".utf8)); exit(2)
}

// Ctrl-C: the CLIs run in their own process groups and would not get the signal; kill them now.
signal(SIGINT, SIG_IGN)
let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
interrupt.setEventHandler { @Sendable in
    ChildRegistry.shared.killAll()
    exit(130)
}
interrupt.resume()

let pausedBefore = store.load().paused
let (snapshot, paused) = await Snapshot.fetch([ClaudeProvider(), CodexProvider(), GeminiProvider()], paused: pausedBefore)
if paused != pausedBefore {
    // Reload first: the app may have written readings or its notification ledger meanwhile.
    var latest = store.load()
    latest.paused.formUnion(paused)
    try? store.save(latest)
}
if arguments.contains("--json") {
    let encoder = JSONEncoder.waneCLI
    print(String(decoding: try encoder.encode(snapshot), as: UTF8.self))
} else {
    snapshot.lines(style: TextStyle(), now: Date()).forEach { print($0) }
    for provider in paused.sorted(by: { $0.rawValue < $1.rawValue }) {
        print("\(provider.name) is paused. After checking its CLI settings: wane --resume \(provider.rawValue)")
    }
}
exit(snapshot.readings.isEmpty ? 1 : 0)
