import Darwin
import Foundation
import WaneCore

let arguments = CommandLine.arguments.dropFirst()
if arguments.contains("--help") || arguments.contains("-h") {
    print("""
    usage: wane [--json]

    Asks the Claude, Codex and Antigravity CLIs for their limits and prints what is left.
    Exit status 0 when at least one provider answered.
    """)
    exit(0)
}
if arguments.contains("--version") { print("wane \(Wane.version)"); exit(0) }
if let unknown = arguments.first(where: { $0 != "--json" }) {
    FileHandle.standardError.write(Data("wane: unknown option \(unknown)\n".utf8))
    exit(2)
}

// Ctrl-C: the CLIs run in their own process groups, so stop them before leaving.
signal(SIGINT, SIG_IGN)
let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
interrupt.setEventHandler {
    Task {
        await ChildRegistry.shared.terminateAll(grace: 0.5)
        exit(130)
    }
}
interrupt.resume()

let snapshot = await Snapshot.fetch([ClaudeProvider(), CodexProvider(), GeminiProvider()])
if arguments.contains("--json") {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    print(String(decoding: try encoder.encode(snapshot), as: UTF8.self))
} else {
    snapshot.lines(style: TextStyle(), now: Date()).forEach { print($0) }
}
exit(snapshot.readings.isEmpty ? 1 : 0)
