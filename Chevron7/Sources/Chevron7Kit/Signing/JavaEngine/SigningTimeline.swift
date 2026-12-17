// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

/// How long each step of one signature took, for the log: driver probe, certificate
/// read, document preparation and the engine's own phases. It holds step names and
/// durations only, never a name, a file or a secret.
struct SigningTimeline {
    struct Step: Equatable {
        let name: String
        let duration: Duration
    }

    /// Time since an arbitrary fixed origin; monotonic.
    private let elapsed: () -> Duration
    private let start: Duration
    private var last: Duration
    private(set) var steps: [Step] = []

    init(elapsed: @escaping () -> Duration = SigningTimeline.continuousElapsed()) {
        self.elapsed = elapsed
        start = elapsed()
        last = start
    }

    /// Ends the step running since the previous mark under `name`.
    mutating func mark(_ name: String) {
        let now = elapsed()
        steps.append(Step(name: name, duration: now - last))
        last = now
    }

    var total: Duration { last - start }

    /// "drivers 4 ms (reused), certificates 1130 ms, engine 3210 ms, total 4.34 s"
    var summary: String {
        let parts = steps.map { "\($0.name) \(Self.milliseconds($0.duration)) ms" }
        return (parts + ["total \(Self.seconds(total)) s"]).joined(separator: ", ")
    }

    static func continuousElapsed() -> () -> Duration {
        let clock = ContinuousClock()
        let origin = clock.now
        return { origin.duration(to: clock.now) }
    }

    static func milliseconds(_ duration: Duration) -> Int {
        let (seconds, attoseconds) = duration.components
        return Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000)
    }

    static func seconds(_ duration: Duration) -> String {
        String(format: "%.2f", Double(milliseconds(duration)) / 1000)
    }
}
