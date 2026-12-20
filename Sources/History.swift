import Foundation

struct Sample: Codable, Identifiable {
    var t: Date
    var p: Int
    var c: Bool      // was charging
    var w: Double?   // W: above zero into the battery, below zero out of it; nil — not known
    var a: Bool?     // on the adapter; nil — written before 1.2.6, which didn't record it
    var id: Date { t }

    /// Older samples don't say where the power came from. On battery the Mac always draws from it; resting on the adapter it doesn't.
    var onBattery: Bool { a.map { !$0 } ?? ((w ?? 0) < -0.5) }
}

enum HistoryRange: String, CaseIterable, Identifiable {
    case day = "24H", week = "7D", month = "30D"
    var id: String { rawValue }
    var seconds: TimeInterval {
        switch self { case .day: 86_400; case .week: 7 * 86_400; case .month: 30 * 86_400 }
    }
}

final class HistoryStore {
    private(set) var samples: [Sample] = []
    private let url: URL
    private var lastSaved = Date.distantPast

    init(url: URL = AppData.dir.appendingPathComponent("history.json")) {
        self.url = url
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: url),
           let s = try? JSONDecoder().decode([Sample].self, from: data) { samples = Self.healed(s) }
    }

    /// Before 1.2.6 a charging sample stored what the charger was asked for (up to 58 W on an 8 W brick), not what reached the battery.
    /// The real number is gone, so those samples keep none. The file is cleaned on the next save().
    private static func healed(_ samples: [Sample]) -> [Sample] {
        samples.map { s in
            var s = s
            if s.a == nil, s.c { s.w = nil }
            return s
        }
    }

    /// Write a point every 5 min or when the charging state or the power source changes.
    func record(_ b: BatterySnapshot) {
        let now = Date()
        if let last = samples.last, now.timeIntervalSince(last.t) < 300, last.c == b.isCharging, last.a == b.onAC, abs(last.p - b.percent) < 2 { return }
        samples.append(Sample(t: now, p: b.percent, c: b.isCharging, w: b.watts, a: b.onAC))
        let cutoff = now.addingTimeInterval(-HistoryRange.month.seconds)
        samples.removeAll { $0.t < cutoff }
        if now.timeIntervalSince(lastSaved) > 600 { save() }
    }

    /// For previews/tests — without saving to disk.
    func appendForPreview(_ s: Sample) { samples.append(s) }

    func save() {
        lastSaved = Date()
        if let data = try? JSONEncoder().encode(samples) { try? data.write(to: url, options: .atomic) }
    }

    func range(_ r: HistoryRange) -> [Sample] {
        let cutoff = Date().addingTimeInterval(-r.seconds)
        let s = samples.filter { $0.t >= cutoff }
        // For 30 days, thin out so the chart doesn't get heavy.
        guard s.count > 400 else { return s }
        let step = s.count / 400 + 1
        return s.enumerated().compactMap { $0.offset % step == 0 ? $0.element : nil }
    }

    /// Columns for the dot matrix: the average level in each time slice.
    func buckets(_ r: HistoryRange, count: Int) -> [(level: Int, charging: Bool)?] {
        let span = r.seconds / Double(count)
        let start = Date().addingTimeInterval(-r.seconds)
        var sums = [Double](repeating: 0, count: count), ns = [Int](repeating: 0, count: count), ch = [Int](repeating: 0, count: count)
        for x in samples where x.t >= start {
            let i = min(count - 1, Int(x.t.timeIntervalSince(start) / span))
            sums[i] += Double(x.p); ns[i] += 1; if x.c { ch[i] += 1 }
        }
        var out: [(level: Int, charging: Bool)?] = []
        for i in 0..<count {
            guard ns[i] > 0 else { out.append(nil); continue }
            let avg = sums[i] / Double(ns[i])
            out.append((level: Int(avg.rounded()), charging: ch[i] * 2 > ns[i]))
        }
        return out
    }

    /// How many percent per hour the battery loses on average while the Mac runs on it.
    /// Hours resting on the adapter don't count: the charge doesn't move there, and they would water the figure down.
    func drainPerHour(_ r: HistoryRange) -> Double? {
        // Every sample, not the thinned set the chart draws: over 30 days those are more than an hour apart, and no pair would count
        let cutoff = Date().addingTimeInterval(-r.seconds)
        let s = samples.filter { $0.t >= cutoff }
        var drop = 0.0, time = 0.0
        for (a, b) in zip(s, s.dropFirst()) where !a.c && !b.c && a.onBattery && b.onBattery && b.p <= a.p {
            let dt = b.t.timeIntervalSince(a.t)
            guard dt < 3600 else { continue }   // skip sleep
            drop += Double(a.p - b.p); time += dt
        }
        return time > 1800 ? drop / (time / 3600) : nil
    }
}
