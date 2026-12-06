import Foundation

/// One round of answers from every provider asked.
public struct Snapshot: Codable, Sendable, Equatable {
    public var readings: [Reading]
    public var errors: [Provider: FetchError]

    public init(readings: [Reading] = [], errors: [Provider: FetchError] = [:]) {
        self.readings = readings
        self.errors = errors
    }

    static func fetch(_ providers: [any UsageProvider]) async -> Snapshot {
        await withTaskGroup(of: (Provider, Result<Reading, FetchError>).self) { group in
            for provider in providers { group.addTask { (provider.provider, await provider.fetch()) } }
            var snapshot = Snapshot()
            for await (provider, result) in group {
                switch result {
                case .success(let reading): snapshot.readings.append(reading)
                case .failure(let error): snapshot.errors[provider] = error
                }
            }
            snapshot.readings.sort { Provider.allCases.firstIndex(of: $0.provider)! < Provider.allCases.firstIndex(of: $1.provider)! }
            return snapshot
        }
    }

    /// Aligned lines for the `wane` CLI (SPEC §8).
    public func lines(style: TextStyle, now: Date) -> [String] {
        var rows: [[String]] = []
        for provider in Provider.allCases {
            if let reading = readings.first(where: { $0.provider == provider }) {
                for window in reading.windows {
                    let detail = style.subline(window, now: now)
                    rows.append([provider.name, TextStyle.label(kind: window.kind, duration: window.duration),
                                 TextStyle.percent(window.remaining), detail.prefix(1).lowercased() + detail.dropFirst()])
                }
                if let balance = reading.balance {
                    rows.append([provider.name, "USD", TextStyle.money(balance.usd), "balance"])
                    if balance.diem > 0 { rows.append([provider.name, "DIEM", TextStyle.diem(balance.diem), "daily allowance"]) }
                }
            } else if let error = errors[provider] {
                rows.append([provider.name, "-", "-", error.message(for: provider)])
            }
        }
        let widths = (0..<3).map { column in rows.map { $0[column].count }.max() ?? 0 }
        return rows.map { row in
            let name = row[0].padding(toLength: widths[0], withPad: " ", startingAt: 0)
            let label = row[1].padding(toLength: widths[1], withPad: " ", startingAt: 0)
            let percent = String(repeating: " ", count: widths[2] - row[2].count) + row[2]
            return "\(name)  \(label)  \(percent)  \(row[3])"
        }
    }
}

extension Provider: CodingKeyRepresentable {}
