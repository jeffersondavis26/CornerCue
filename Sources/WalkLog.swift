import CoreLocation
import Foundation

/// One finished walk.
struct WalkRecord: Codable, Identifiable {
    let id: UUID
    let start: Date
    var end: Date
    var meters: Double
    var corners: Int
    var lats: [Double] = []      // route, about every 10 m
    var lons: [Double] = []
    var destination: String?

    var miles: Double { meters / 1609.34 }
    var duration: TimeInterval { end.timeIntervalSince(start) }
    var coords: [CLLocationCoordinate2D] { zip(lats, lons).map { .init(latitude: $0, longitude: $1) } }
}

/// Achievement badges.
struct Badge: Identifiable, Hashable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
}

/// Keeps a log of walks and works out totals and badges. Stored only on this phone.
@MainActor
final class WalkLog: ObservableObject {
    @Published private(set) var walks: [WalkRecord] = []
    @Published private(set) var current: WalkRecord?
    private var last: CLLocation?
    private var lastSaved = Date.distantPast

    private let url: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("walks.json")
    }()

    init() {
        if let d = try? Data(contentsOf: url), let w = try? JSONDecoder().decode([WalkRecord].self, from: d) { walks = w }
    }

    // MARK: Recording

    func begin() {
        current = WalkRecord(id: UUID(), start: Date(), end: Date(), meters: 0, corners: 0)
        last = nil
    }

    /// Adds distance from a good GPS fix. Ignores jitter and anything faster than a brisk walk (buses, cars).
    func track(_ loc: CLLocation) {
        guard var w = current, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 25 else { return }
        defer { current = w }
        guard let prev = last else {
            last = loc
            w.lats.append(loc.coordinate.latitude); w.lons.append(loc.coordinate.longitude)
            return
        }
        let d = loc.distance(from: prev)
        let dt = loc.timestamp.timeIntervalSince(prev.timestamp)
        guard d >= max(5, loc.horizontalAccuracy / 2) else { return }   // not moved enough yet
        last = loc
        if dt > 0, d / dt > 3.5 { return }                               // faster than 7.8 mph: not walking
        w.meters += d
        w.end = loc.timestamp
        if let pl = w.lats.last, let po = w.lons.last,
           Geo.flatDistance(.init(latitude: pl, longitude: po), loc.coordinate) >= 10 {
            w.lats.append(loc.coordinate.latitude); w.lons.append(loc.coordinate.longitude)
        }
        if Date().timeIntervalSince(lastSaved) > 60 { lastSaved = Date(); saveCurrent(w) }   // survive a crash
    }

    func countCorner() { current?.corners += 1 }
    func setDestination(_ name: String) { current?.destination = name }

    /// Ends the walk. Returns it and any new badges, or nil if it was too short to keep.
    func finish() -> (WalkRecord, [Badge])? {
        guard var w = current else { return nil }
        current = nil
        w.end = max(w.end, w.start)
        walks.removeAll { $0.id == w.id }
        guard w.meters >= 30 else { save(); return nil }
        let before = Set(earned().map(\.id))
        walks.append(w)
        save()
        let new = earned().filter { !before.contains($0.id) }
        return (w, new)
    }

    private func saveCurrent(_ w: WalkRecord) {
        walks.removeAll { $0.id == w.id }
        if w.meters >= 30 { walks.append(w) }
        save()
    }

    func delete(_ w: WalkRecord) { walks.removeAll { $0.id == w.id }; save() }

    private func save() {
        if let d = try? JSONEncoder().encode(walks) { try? d.write(to: url, options: .atomic) }
    }

    // MARK: Totals

    var totalMiles: Double { walks.reduce(0) { $0 + $1.miles } }
    var totalCorners: Int { walks.reduce(0) { $0 + $1.corners } }
    var weekMiles: Double {
        let start = Calendar.current.dateInterval(of: .weekOfYear, for: Date())?.start ?? Date()
        return walks.filter { $0.start >= start }.reduce(0) { $0 + $1.miles }
    }

    /// Longest run of consecutive days with a walk.
    var bestStreak: Int {
        let cal = Calendar.current
        let days = Set(walks.map { cal.startOfDay(for: $0.start) }).sorted()
        var best = 0, run = 0
        var prev: Date?
        for d in days {
            run = (prev.flatMap { cal.dateComponents([.day], from: $0, to: d).day } == 1) ? run + 1 : 1
            best = max(best, run); prev = d
        }
        return best
    }

    // MARK: Badges

    static let all: [Badge] = [
        Badge(id: "first", title: "First Steps", detail: "Finished your first walk", symbol: "figure.walk"),
        Badge(id: "walk1", title: "One-Mile Walk", detail: "Walked a mile in one walk", symbol: "1.circle.fill"),
        Badge(id: "walk3", title: "Three-Mile Walk", detail: "Walked 3 miles in one walk", symbol: "3.circle.fill"),
        Badge(id: "total10", title: "10 Miles", detail: "10 miles walked in all", symbol: "star.fill"),
        Badge(id: "total26", title: "Marathon", detail: "26.2 miles walked in all", symbol: "medal.fill"),
        Badge(id: "total50", title: "50 Miles", detail: "50 miles walked in all", symbol: "rosette"),
        Badge(id: "total100", title: "Century", detail: "100 miles walked in all", symbol: "trophy.fill"),
        Badge(id: "total500", title: "500 Miles", detail: "500 miles walked in all", symbol: "crown.fill"),
        Badge(id: "corners100", title: "100 Corners", detail: "Approached 100 corners", symbol: "signpost.right.fill"),
        Badge(id: "corners1000", title: "1,000 Corners", detail: "Approached 1,000 corners", symbol: "map.fill"),
        Badge(id: "streak3", title: "3-Day Streak", detail: "Walked 3 days in a row", symbol: "flame"),
        Badge(id: "streak7", title: "7-Day Streak", detail: "Walked 7 days in a row", symbol: "flame.fill"),
        Badge(id: "streak30", title: "30-Day Streak", detail: "Walked 30 days in a row", symbol: "bolt.fill"),
        Badge(id: "arrive", title: "Arrived", detail: "Reached a saved place with directions", symbol: "mappin.and.ellipse"),
    ]

    func earned() -> [Badge] {
        let longest = walks.map(\.miles).max() ?? 0
        let total = totalMiles, corners = totalCorners, streak = bestStreak
        let checks: [String: Bool] = [
            "first": !walks.isEmpty, "walk1": longest >= 1, "walk3": longest >= 3,
            "total10": total >= 10, "total26": total >= 26.2, "total50": total >= 50, "total100": total >= 100, "total500": total >= 500,
            "corners100": corners >= 100, "corners1000": corners >= 1000,
            "streak3": streak >= 3, "streak7": streak >= 7, "streak30": streak >= 30,
            "arrive": walks.contains { $0.destination != nil },
        ]
        return Self.all.filter { checks[$0.id] == true }
    }

    static func milesPhrase(_ m: Double) -> String {
        m < 0.1 ? String(format: "%.2f miles", m) : String(format: "%.1f miles", m).replacingOccurrences(of: "1.0 miles", with: "1 mile")
    }

    static func durationPhrase(_ t: TimeInterval) -> String {
        let mins = Int((t / 60).rounded())
        return mins < 60 ? "\(mins) minute\(mins == 1 ? "" : "s")" : "\(mins / 60) hour\(mins / 60 == 1 ? "" : "s") \(mins % 60) minutes"
    }
}
