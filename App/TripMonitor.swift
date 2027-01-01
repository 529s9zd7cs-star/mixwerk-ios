import Foundation
import UserNotifications

/// Mitteilungen zu einer gestarteten Route: „fährt in 2 Min“, Umstieg, Aussteigen, Verspätungen.
/// Gleiche Regeln wie helpers/tripNotify in der Web-App, aber direkt am iPhone statt über einen Server.
@MainActor
final class TripMonitor {
    struct Leg: Decodable {
        var line: String
        var headsign: String
        var fromName: String
        var toName: String
        var track: String?
        var dep: String
        var arr: String
        var delayMin: Double?
        var liveSource: String?
        var lastStopTime: String?
        var twoBeforeTime: String?
        var fromStopId: String?
        var notifiedDelay: Double?
    }
    struct Trip: Decodable {
        var tripId: String
        var arrival: String
        var legs: [Leg]
    }
    private struct Event { let id: String; let at: Date; let title: String; let body: String }

    private let location: LocationService
    private let center = UNUserNotificationCenter.current()
    private var trip: Trip?
    private var done: Set<String> = []
    private var planned: [String: Date] = [:]
    private var timer: Timer?
    private var refreshing = false

    init(location: LocationService) { self.location = location }

    func start(_ t: Trip) async -> Bool {
        await clearAll()
        var t = t
        for i in t.legs.indices { t.legs[i].notifiedDelay = t.legs[i].delayMin ?? 0 }
        trip = t
        done = []
        planned = [:]
        location.trip(true)
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.tick() }
        }
        await tick()
        return trip != nil && !planned.isEmpty
    }

    func stop(_ tripId: String) async {
        guard trip == nil || trip?.tripId == tripId else { return }
        await clearAll()
    }

    private func clearAll() async {
        timer?.invalidate()
        timer = nil
        trip = nil
        refreshing = false
        location.trip(false)
        let ids = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("trip-") }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    func tick() async {
        guard let current = trip, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let id = current.tripId
        let now = Date()
        let maxOffset = current.legs.map(Self.offset).max() ?? 0
        if let end = Self.date(current.arrival), now > end.addingTimeInterval(max(0, maxOffset) + 600) {
            await clearAll()
            return
        }
        let late = await refreshLive(now)
        // In der Zwischenzeit beendet oder durch eine neue Route ersetzt?
        guard trip?.tripId == id, let t = trip else { return }
        for e in late { post(e, trip: id, after: nil) }
        schedule(Self.events(t.legs, now: Date()), trip: id)
    }

    private func schedule(_ events: [Event], trip id: String) {
        let now = Date()
        for (k, at) in planned where at <= now { done.insert(k) }
        for e in events where !done.contains(e.id) {
            let wait = e.at.timeIntervalSince(now)
            if wait > 1 {
                if let p = planned[e.id], abs(p.timeIntervalSince(e.at)) < 1 { continue }
                planned[e.id] = e.at
                post(e, trip: id, after: wait)
            } else {
                done.insert(e.id)
                center.removePendingNotificationRequests(withIdentifiers: ["trip-\(id)-\(e.id)"])
                if wait > -180 { post(e, trip: id, after: nil) } // ältere, verpasste Ereignisse still überspringen
            }
        }
    }

    private func post(_ e: Event, trip id: String, after: TimeInterval?) {
        let c = UNMutableNotificationContent()
        c.title = e.title
        c.body = e.body
        c.sound = .default
        c.threadIdentifier = "trip-\(id)"
        let trigger = after.map { UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false) }
        center.add(UNNotificationRequest(identifier: "trip-\(id)-\(e.id)", content: c, trigger: trigger))
    }

    // MARK: Ereignisse

    private static func offset(_ l: Leg) -> TimeInterval {
        l.liveSource == "wienerlinien" ? (l.delayMin ?? 0) * 60 : 0
    }
    private static func time(_ s: String?, _ l: Leg) -> Date? { s.flatMap(date)?.addingTimeInterval(offset(l)) }

    private static func whereText(_ l: Leg) -> String {
        "Richtung \(l.headsign) · ab \(l.fromName)" + (l.track.map { $0.isEmpty ? "" : " · Steig \($0)" } ?? "")
    }
    private static func delayText(_ l: Leg) -> String {
        guard let d = l.delayMin else { return "" }
        return d > 0 ? " · +\(Int(d)) Min Verspätung" : " · pünktlich"
    }

    private static func events(_ legs: [Leg], now: Date) -> [Event] {
        var ev: [Event] = []
        for (k, l) in legs.enumerated() {
            guard let dep = time(l.dep, l), let arr = time(l.arr, l) else { continue }
            let prevArr = k > 0 ? time(legs[k - 1].arr, legs[k - 1]) : nil
            if let p = prevArr {
                let m = max(0, Int((dep.timeIntervalSince(max(now, p)) / 60).rounded()))
                ev.append(Event(id: "xfer-\(k)", at: p, title: "Umstieg: \(l.line) in \(m) Min",
                                body: "\(whereText(l)) · Abfahrt \(hm.string(from: dep))\(delayText(l))"))
            }
            if prevArr == nil || dep.timeIntervalSince(prevArr!) > 240 {
                ev.append(Event(id: "dep-\(k)", at: dep.addingTimeInterval(-120), title: "\(l.line) fährt in 2 Min",
                                body: whereText(l) + delayText(l)))
            }
            let exitAt = time(l.lastStopTime, l) ?? arr.addingTimeInterval(-60)
            let next = k + 1 < legs.count ? legs[k + 1] : nil
            if let two = time(l.twoBeforeTime, l) {
                let at = max(dep.addingTimeInterval(30), two)
                if at < exitAt.addingTimeInterval(-30) {
                    ev.append(Event(id: "two-\(k)", at: at, title: "Noch 2 Stationen bis \(l.toName)",
                                    body: next.map { "\(l.line) · gleich aussteigen, danach \($0.line) Richtung \($0.headsign)" }
                                        ?? "\(l.line) · gleich aussteigen"))
                }
            }
            ev.append(Event(id: "exit-\(k)", at: max(dep.addingTimeInterval(30), exitAt), title: "Nächste Station: \(l.toName)",
                            body: next.map { "Bitte aussteigen · danach \($0.line) Richtung \($0.headsign)" }
                                ?? "Bitte aussteigen – dann bist du fast am Ziel."))
        }
        return ev
    }

    // MARK: Echtzeit der Wiener Linien (Datenquelle: Stadt Wien – data.wien.gv.at, CC BY 4.0)

    private func refreshLive(_ now: Date) async -> [Event] {
        guard let id = trip?.tripId, let count = trip?.legs.count else { return [] }
        var out: [Event] = []
        for i in 0..<count {
            guard trip?.tripId == id, let l = trip?.legs[i], l.liveSource != "feed",
                  let diva = Self.diva(l.fromStopId), let sched = Self.date(l.dep) else { continue }
            let dep = sched.addingTimeInterval(Self.offset(l))
            guard dep > now.addingTimeInterval(60), dep < now.addingTimeInterval(2400) else { continue }
            guard let delay = await Self.liveDelay(diva: diva, line: l.line, sched: sched) else { continue }
            guard trip?.tripId == id else { return [] }
            trip!.legs[i].delayMin = delay
            trip!.legs[i].liveSource = "wienerlinien"
            if abs(delay - (l.notifiedDelay ?? 0)) >= 2 {
                trip!.legs[i].notifiedDelay = delay
                let n = trip!.legs[i]
                let eff = sched.addingTimeInterval(Self.offset(n))
                out.append(Event(id: "delay-\(l.line)-\(Int(delay))-\(Int(sched.timeIntervalSince1970))", at: now,
                                 title: delay > 0 ? "\(l.line): jetzt +\(Int(delay)) Min Verspätung" : "\(l.line) ist wieder pünktlich",
                                 body: "\(Self.whereText(n)) · Abfahrt ca. \(Self.hm.string(from: eff))"))
            }
        }
        return out
    }

    /// Haltestellen-ID „…at:49:1320…“ → Wiener-Linien-DIVA „60201320“
    private static func diva(_ stopId: String?) -> String? {
        guard let s = stopId, let r = s.range(of: #"at:49:\d{1,4}(?=:|$)"#, options: .regularExpression) else { return nil }
        let n = s[r].dropFirst("at:49:".count)
        return "6020" + String(repeating: "0", count: 4 - n.count) + n
    }

    private static func liveDelay(diva: String, line: String, sched: Date) async -> Double? {
        guard let url = URL(string: "https://www.wienerlinien.at/ogd_realtime/monitor?diva=\(diva)") else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let monitors = (root["data"] as? [String: Any])?["monitors"] as? [[String: Any]] else { return nil }
        var best: (diff: TimeInterval, delay: Double)?
        for m in monitors {
            for ln in m["lines"] as? [[String: Any]] ?? [] {
                for d in (ln["departures"] as? [String: Any])?["departure"] as? [[String: Any]] ?? [] {
                    let name = (d["vehicle"] as? [String: Any])?["name"] as? String ?? ln["name"] as? String ?? ""
                    guard name.uppercased() == line.uppercased(), let t = d["departureTime"] as? [String: Any],
                          let plan = (t["timePlanned"] as? String).flatMap(date),
                          let real = (t["timeReal"] as? String).flatMap(date) else { continue }
                    let diff = abs(plan.timeIntervalSince(sched))
                    if best == nil || diff < best!.diff { best = (diff, (real.timeIntervalSince(plan) / 60).rounded()) }
                }
            }
        }
        guard let b = best, b.diff <= 150 else { return nil }
        return b.delay
    }

    // MARK: Zeiten

    private static let hm: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_AT")
        f.timeZone = TimeZone(identifier: "Europe/Vienna")
        f.dateFormat = "HH:mm"
        return f
    }()
    private static let parsers: [DateFormatter] = ["yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX", "yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ss.SSSZ", "yyyy-MM-dd'T'HH:mmXXXXX"].map {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = $0
        return f
    }
    static func date(_ s: String) -> Date? {
        for p in parsers { if let d = p.date(from: s) { return d } }
        return nil
    }
}
