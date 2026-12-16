import Foundation
import Testing
@testable import WaneCore

@Test func onlyTransientFailuresShowRetryHints() {
    let now = Date(timeIntervalSince1970: 1000)
    for error in [FetchError.exited, .timedOut] {
        #expect(error.retryHint(next: now.addingTimeInterval(61), now: now) == "Temporarily unavailable · retry in 2 min")
        #expect(error.retryHint(next: now.addingTimeInterval(1), now: now) == "Temporarily unavailable · retry in 1 min")
        #expect(error.retryHint(next: now, now: now) == "Temporarily unavailable · retry shortly")
    }
    for error in [FetchError.guardTripped, .signedOut, .accountMissing, .notInstalled, .outdated, .malformed, .noWindows] {
        #expect(error.retryHint(next: now, now: now) == nil)
    }
}
