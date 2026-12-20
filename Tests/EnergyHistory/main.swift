import Foundation

// Impossible POWER readings. History only in a temp file: doesn't touch the real energy.json.

var failures = 0
func check<T: Equatable>(_ name: String, _ got: T, _ want: T) {
    let ok = got == want
    if !ok { failures += 1 }
    print("\(ok ? "ok  " : "FAIL") \(name)\(ok ? "" : ": got \(String(describing: got)), want \(String(describing: want))")")
}
func rounded(_ v: Double?) -> Double? { v.map { ($0 * 100).rounded() / 100 } }

let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
var fileCount = 0

/// A monitor from a file in the same format as the real one: seconds since 2001. hoursAgo — so the hours don't fall outside 30 days.
func monitor(_ hours: [(hoursAgo: Double, totals: [String: Double], n: Int)]) -> (EnergyMonitor, URL) {
    fileCount += 1
    let url = dir.appendingPathComponent("energy-\(fileCount).json")
    let rows: [[String: Any]] = hours.map {
        ["t": Date().addingTimeInterval(-$0.hoursAgo * 3600).timeIntervalSinceReferenceDate, "totals": $0.totals, "n": $0.n]
    }
    try! JSONSerialization.data(withJSONObject: rows).write(to: url)
    return (EnergyMonitor(url: url), url)
}
/// pid −1 has no path, so the process name itself becomes the app.
func reading(_ cmd: String, _ power: Double) -> (pid: Int32, cmd: String, power: Double) { (-1, cmd, power) }

// What was on a real Mac: an hour with 228990593.5 next to normal ones
let realHours: [(hoursAgo: Double, totals: [String: Double], n: Int)] = [
    (5, ["macOS": 3835.3], 30),
    (4, ["macOS": 228990593.5, "Safari": 120], 12),
    (3, ["macOS": 346.5], 1),
]

do {
    let (m, _) = monitor(realHours)
    let avg = m.averages(.month)
    check("the corrupt hour leaves the average", rounded(avg["macOS"]), 97.25)
    check("the same hour's honest app still counts", rounded(avg["Safari"]), 2.79)
    let top = m.top(.month)
    check("top ranks the real order", top.map(\.name), ["macOS", "Safari"])
    check("the corrupt hour leaves the shares", rounded(top.first?.share), 0.97)
}

do {
    let (m, url) = monitor(realHours)
    m.save()
    let again = EnergyMonitor(url: url)
    check("saving writes the healed history", rounded(again.averages(.month)["macOS"]), 97.25)
    let text = String(decoding: try! Data(contentsOf: url), as: UTF8.self)
    check("the corrupt value is gone from the file", text.contains("228990593"), false)
    check("the honest value stays in the file", text.contains("Safari"), true)
}

do {
    let (m, _) = monitor([(3, ["Render": 8000], 1), (2, ["Render": 10_000], 1)])
    check("high saved hours still count", m.averages(.month)["Render"], 9000)
    let (over, _) = monitor([(1, ["Bad": 10_000.5], 1)])
    check("a saved hour over the ceiling is dropped", over.averages(.month)["Bad"], nil)
}

do {
    let (m, _) = monitor([(2, ["Long": 150_000], 30), (1, ["Negative": -5], 3)])
    let avg = m.averages(.month)
    check("the ceiling is per sample, not per hour", rounded(avg["Long"]), 4545.45)
    check("a negative total is dropped", avg["Negative"], nil)
}

do {
    let (m, _) = monitor([])
    m.ingest([reading("Render", 9500), reading("Edge", EnergyMonitor.maxPower), reading("Busy", 346.5)])
    check("high live readings still count", m.apps.map(\.name), ["Edge", "Render", "Busy"])
    check("high live readings keep their value", m.apps.map(\.impact), [10_000, 9500, 346.5])

    let (bad, _) = monitor([])
    bad.ingest([reading("Spike", 228_990_593), reading("Over", 10_000.1), reading("Inf", .infinity), reading("Nan", .nan), reading("Neg", -1), reading("Fine", 12)])
    check("impossible readings never reach the apps", bad.apps.map(\.name), ["Fine"])
    check("impossible readings never reach the averages", bad.averages(.month), ["Fine": 12])
    check("or the sparkline", bad.apps.first?.history, [12])
}

do {
    let (m, _) = monitor([])
    m.ingest([reading("WindowServer", 41), reading("WindowServer", 228_990_593)])
    check("a bad process doesn't sink its app", m.apps.first?.impact, 41)
    check("and it stays out of the process list", m.apps.first?.processes.map(\.impact), [41])
}

do {
    // With inf in the sums JSONEncoder fails, and save() would silently write nothing
    let (m, url) = monitor([])
    m.ingest([reading("Inf", .infinity), reading("Fine", 12)])
    m.save()
    let again = EnergyMonitor(url: url)
    check("an infinite reading can't break saving", again.averages(.month)["Fine"], 12)
}

do {
    // With the corrupted hour the average was 715674, and "more than usual" never fired
    let (m, _) = monitor(realHours)
    for _ in 0..<5 { m.ingest([reading("macOS", 50)]) }
    m.ingest([reading("macOS", 1000)])
    check("a real spike is flagged as hot", m.apps.first?.hot, true)
    m.ingest([reading("macOS", 60)])
    check("a normal reading isn't", m.apps.first?.hot, false)
    m.ingest([reading("macOS", 60), reading("macOS", 228_990_593)])
    check("a corrupt reading isn't a spike either", m.apps.first?.hot, false)
    check("and the live value stays honest", m.apps.first?.impact, 60)
}

do {
    // Live samples with the Power tab open — only for the current list
    let (m, _) = monitor([])
    m.ingest([reading("Lynx", 30)], record: false)
    check("a live sample shows in the list", m.apps.map(\.name), ["Lynx"])
    check("but stays out of the history", m.averages(.month).isEmpty, true)
    m.ingest([reading("Lynx", 2)])
    check("only scheduled samples make the averages", m.averages(.month)["Lynx"], 2)
}

do {
    // The popover is open only while the app works hardest, so against its own background average it always looked busy
    func row(_ path: String?) -> AppEnergy {
        AppEnergy(name: "App", bundlePath: path, impact: 13, processes: [], history: [1, 1, 1, 1, 1, 13], average: 2)
    }
    check("another app this far above its average is flagged", row("/Applications/Other.app").hot, true)
    check("the app doesn't flag itself", row(Bundle.main.bundlePath).hot, false)
}

// Battery history. Only in temp files: doesn't touch the real history.json.
/// Samples in the same format as the real file. a: nil — written before 1.2.6, which didn't record the power source.
func history(_ rows: [(hoursAgo: Double, p: Int, c: Bool, w: Double?, a: Bool?)]) -> (HistoryStore, URL) {
    fileCount += 1
    let url = dir.appendingPathComponent("history-\(fileCount).json")
    let json: [[String: Any]] = rows.map {
        var r: [String: Any] = ["t": Date().addingTimeInterval(-$0.hoursAgo * 3600).timeIntervalSinceReferenceDate, "p": $0.p, "c": $0.c]
        if let w = $0.w { r["w"] = w }
        if let a = $0.a { r["a"] = a }
        return r
    }
    try! JSONSerialization.data(withJSONObject: json).write(to: url)
    return (HistoryStore(url: url), url)
}
do {
    // Two hours on battery from 80 to 60, then ten hours resting on the adapter at the limit
    var rows: [(hoursAgo: Double, p: Int, c: Bool, w: Double?, a: Bool?)] = []
    for i in 0...8 { rows.append((hoursAgo: 20 - Double(i) * 0.25, p: 80 - i * 5 / 2, c: false, w: -9, a: nil)) }
    rows.append((hoursAgo: 17.9, p: 62, c: true, w: 51, a: nil))
    rows.append((hoursAgo: 17, p: 80, c: true, w: 51, a: nil))
    for i in 0...40 { rows.append((hoursAgo: 16.9 - Double(i) * 0.25, p: 80, c: false, w: 0, a: nil)) }
    let (old, url) = history(rows)
    check("older samples: hours resting on the adapter don't water the drain down", rounded(old.drainPerHour(.day)), 10)
    check("older samples: what the charger was asked for isn't kept as a reading", old.samples.filter(\.c).map(\.w), [nil, nil])
    check("older samples: a drain reading stays", old.samples.first?.w, -9)
    old.save()
    check("and the file is cleaned on save", HistoryStore(url: url).samples.filter(\.c).compactMap(\.w), [])

    // The same day written by 1.2.6: the power source is recorded, so the wattage isn't needed to tell
    let (new, _) = history(rows.map { (hoursAgo: $0.hoursAgo, p: $0.p, c: $0.c, w: $0.c ? 20 : ($0.w == 0 ? -0.9 : $0.w), a: $0.w != -9) })
    check("new samples: the recorded power source decides", rounded(new.drainPerHour(.day)), 10)
    check("new samples: a charging reading is real and stays", new.samples.filter(\.c).map(\.w), [20, 20])
}
do {
    func snap(ac: Bool, charging: Bool = false) -> BatterySnapshot {
        BatterySnapshot(percent: 60, isCharging: charging, onAC: ac, fullyCharged: false, minutes: nil, watts: ac ? 0 : -8,
                        adapterWatts: nil, cycles: 0, designCycles: 1000, designCapacity: 1000, fullCapacity: 1000,
                        temperature: nil, systemWatts: 8, inputWatts: 0, lowPower: false)
    }
    let (h, _) = history([])
    h.record(snap(ac: false))
    h.record(snap(ac: false))
    check("the same state within 5 min is one point", h.samples.count, 1)
    h.record(snap(ac: true))
    check("plugging in writes a point even if charging doesn't start", h.samples.map(\.a), [false, true])
}

print(failures == 0 ? "All passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
