import Foundation
import MetricKit
import Observation

/// Daily time-at-each-signal-bar histogram from MetricKit: the only public API that reports signal bars.
/// Reports are generated and delivered on the device and never leave it.
@MainActor
@Observable
final class SignalHistory: NSObject {
    struct Report: Codable, Hashable {
        struct Level: Codable, Hashable, Identifiable {
            var bars: Int
            var count: Int
            var id: Int { bars }
        }
        var start: Date
        var end: Date
        var levels: [Level]
        var total: Int { levels.map(\.count).reduce(0, +) }
    }

    private(set) var latest: Report?
    @ObservationIgnored private let key = "signalReport"

    func start() {
        latest = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Report.self, from: $0) }
        MXMetricManager.shared.add(self)
        ingest(Self.reports(from: MXMetricManager.shared.pastPayloads))
    }

    private func ingest(_ reports: [Report]) {
        guard let newest = reports.max(by: { $0.end < $1.end }), newest.end > (latest?.end ?? .distantPast) else { return }
        latest = newest
        UserDefaults.standard.set(try? JSONEncoder().encode(newest), forKey: key)
    }

    private nonisolated static func reports(from payloads: [MXMetricPayload]) -> [Report] {
        payloads.compactMap { payload in
            guard let histogram = payload.cellularConditionMetrics?.histogrammedCellularConditionTime else { return nil }
            var counts: [Int: Int] = [:]
            let buckets = histogram.bucketEnumerator
            while let bucket = buckets.nextObject() as? MXHistogramBucket<MXUnitSignalBars> {
                counts[Int(bucket.bucketStart.value.rounded()), default: 0] += bucket.bucketCount
            }
            guard !counts.isEmpty else { return nil }
            return Report(start: payload.timeStampBegin, end: payload.timeStampEnd,
                          levels: counts.map { .init(bars: $0.key, count: $0.value) }.sorted { $0.bars < $1.bars })
        }
    }
}

extension SignalHistory: MXMetricManagerSubscriber {
    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        let reports = Self.reports(from: payloads)
        Task { @MainActor in self.ingest(reports) }
    }
}
