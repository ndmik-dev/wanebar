import Foundation

/// One round of answers from every source asked.
public struct Snapshot: Codable, Sendable, Equatable {
    public var readings: [Reading]
    public var errors: [SourceID: FetchError]
    /// Source names for `wane --json`, present only when extra accounts exist (SPEC §8).
    public var labels: [SourceID: String]?

    public init(readings: [Reading] = [], errors: [SourceID: FetchError] = [:], labels: [SourceID: String]? = nil) {
        self.readings = readings
        self.errors = errors
        self.labels = labels
    }

    /// Readings come back in the fixed provider order, the sources of one provider as given.
    static func fetch(_ providers: [any UsageProvider]) async -> Snapshot {
        var snapshot = Snapshot()
        await providers.fetchAll { source, result in
            switch result {
            case .success(let reading): snapshot.readings.append(reading)
            case .failure(let error): snapshot.errors[source] = error
            }
        }
        let order = providers.map(\.source)
        let rank = { (reading: Reading) in
            (Provider.allCases.firstIndex(of: reading.provider)!, order.firstIndex(of: reading.source) ?? .max)
        }
        snapshot.readings.sort { rank($0) < rank($1) }
        return snapshot
    }

    /// Aligned lines for the `wane` CLI (SPEC §8), one block per source, named as in §2.1.
    public func lines(style: TextStyle, now: Date, accounts: Accounts = Accounts()) -> [String] {
        var rows: [[String]] = []
        for source in accounts.sources {
            let name = accounts.name(source)
            if let reading = readings.first(where: { $0.source == source }) {
                for window in reading.windows {
                    let detail = style.subline(window, now: now, estimated: reading.provider == .krea)
                    rows.append([name, TextStyle.label(kind: window.kind, duration: window.duration),
                                 TextStyle.percent(window.remaining), detail.prefix(1).lowercased() + detail.dropFirst()])
                }
                if let balance = reading.balance {
                    rows.append([name, "USD", TextStyle.money(balance.usd),
                                 balance.asOf.map { TextStyle.estimate($0, now: now).lowercased() } ?? "balance"])
                    if balance.diem > 0 { rows.append([name, "DIEM", TextStyle.diem(balance.diem), "daily allowance"]) }
                }
                if let units = reading.units { rows.append([name, "Units", TextStyle.units(units), "compute units"]) }
            } else if let error = errors[source] {
                rows.append([name, "-", "-", error.message(for: source.provider)])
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
