import Darwin
import Foundation
import WaneCore

let arguments = Array(CommandLine.arguments.dropFirst())
let usage = """
usage: wane [--json]
       wane --resume <claude|codex|gemini|opencode|venice>

Asks the Claude, Codex, Antigravity and OpenCode CLIs for their limits, and Venice for
its balance, and prints what is left.
A provider whose CLI may have used the model for a quota check stays paused until resumed.
Exit status 0 when at least one provider answered.
"""

if arguments.contains("--help") || arguments.contains("-h") { print(usage); exit(0) }
if arguments == ["--version"] { print("wane \(Wane.version)"); exit(0) }

let store = StateStore.standard
if arguments.first == "--resume" {
    guard arguments.count == 2, let provider = Provider(rawValue: arguments[1]) else {
        FileHandle.standardError.write(Data("\(usage)\n".utf8)); exit(2)
    }
    try store.update { $0.paused.remove(provider) }
    print("\(provider.name) resumed.")
    exit(0)
}
guard arguments.allSatisfy({ $0 == "--json" }) else {
    FileHandle.standardError.write(Data("\(usage)\n".utf8)); exit(2)
}

// Ctrl-C, kill, a closed terminal: the CLIs run in their own process groups and would not get
// the signal; kill them now.
let stopSources = [SIGINT, SIGTERM, SIGHUP].map { number in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
    source.setEventHandler { @Sendable in
        ChildRegistry.shared.killAll()
        exit(128 + number)
    }
    source.resume()
    return source
}

let pausedBefore = store.load().paused
let accounts = Accounts.load(from: Paths.standard.accountsFile)
let (fetched, paused) = await Snapshot.fetch(accounts.providers(), paused: pausedBefore)
var snapshot = fetched
snapshot.labels = accounts.extra.isEmpty ? nil
    : Dictionary(uniqueKeysWithValues: accounts.sources.filter { accounts.label($0) != nil }.map { ($0, accounts.name($0)) })
let tripped = paused.subtracting(pausedBefore)
if !tripped.isEmpty {
    // Only the new trips: a pause lifted with `--resume` during this run stays lifted.
    do { try store.update { $0.paused.formUnion(tripped) } } catch {
        FileHandle.standardError.write(Data("wane: could not record the pause in state.json\n".utf8))
    }
}
if arguments.contains("--json") {
    let encoder = JSONEncoder.waneCLI
    print(String(decoding: try encoder.encode(snapshot), as: UTF8.self))
} else {
    snapshot.lines(style: TextStyle(), now: Date(), accounts: accounts).forEach { print($0) }
    for provider in paused.sorted(by: { $0.rawValue < $1.rawValue }) {
        print("\(provider.name) is paused. After checking its CLI settings: wane --resume \(provider.rawValue)")
    }
}
exit(snapshot.readings.isEmpty ? 1 : 0)
