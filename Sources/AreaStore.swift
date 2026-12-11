import CoreLocation
import Foundation

/// A map area downloaded ahead of time and kept on the phone.
struct SavedArea: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    let latitude: Double
    let longitude: Double
    let radius: Double          // meters
    let date: Date
    let bytes: Int
    var auto: Bool? = nil        // true = cached automatically while walking, not chosen by the user

    var isAuto: Bool { auto == true }

    var center: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    var fileName: String { "\(id.uuidString).json" }

    var radiusPhrase: String {
        let miles = radius / 1609.34
        return miles < 0.75 ? "half a mile" : miles < 1.5 ? "1 mile" : "\(Int(miles.rounded())) miles"
    }

    /// True when the point is inside the area, with a margin so the edges still have full street data.
    func covers(_ c: CLLocationCoordinate2D) -> Bool {
        Geo.distance(center, c) < radius - 250
    }
}

@MainActor
final class AreaStore: ObservableObject {
    @Published private(set) var areas: [SavedArea] = []
    @Published var downloading: String?     // name of the area being downloaded

    private let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let f = base.appendingPathComponent("Areas", isDirectory: true)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }()
    private var indexURL: URL { folder.appendingPathComponent("index.json") }
    private var cache: (ids: [UUID], area: OSMArea)?

    init() {
        if let d = try? Data(contentsOf: indexURL), let a = try? JSONDecoder().decode([SavedArea].self, from: d) {
            areas = a
        }
        pruneCache()
        saveIndex()
    }

    func area(covering c: CLLocationCoordinate2D) -> SavedArea? {
        areas.first { !$0.isAuto && $0.covers(c) } ?? areas.first { $0.isAuto && $0.covers(c) }
    }

    var chosenAreas: [SavedArea] { areas.filter { !$0.isAuto } }
    var cachedAreas: [SavedArea] { areas.filter(\.isAuto) }

    static let maxCached = 40
    static let cacheDays = 60.0

    /// Keep streets downloaded while walking, so the same place works instantly next time.
    func cacheVisited(_ data: Data, center: CLLocationCoordinate2D, radius: Double, name: String) {
        let area = SavedArea(id: UUID(), name: name, latitude: center.latitude, longitude: center.longitude,
                             radius: radius, date: Date(), bytes: data.count, auto: true)
        guard (try? data.write(to: folder.appendingPathComponent(area.fileName))) != nil else { return }
        areas.append(area)
        pruneCache()
        saveIndex()
        cache = nil
    }

    /// Drop cached areas older than 60 days, and the oldest beyond 40.
    func pruneCache() {
        let cutoff = Date().addingTimeInterval(-Self.cacheDays * 86_400)
        var cached = cachedAreas.sorted { $0.date > $1.date }
        let old = cached.enumerated().filter { $0.offset >= Self.maxCached || $0.element.date < cutoff }.map(\.element)
        for a in old {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(a.fileName))
            areas.removeAll { $0.id == a.id }
        }
        cached.removeAll()
    }

    func clearCache() {
        for a in cachedAreas { try? FileManager.default.removeItem(at: folder.appendingPathComponent(a.fileName)) }
        areas.removeAll(where: \.isAuto)
        saveIndex()
        cache = nil
    }

    /// Downloads streets within `radius` meters of `center` and saves them.
    func download(name: String, center: CLLocationCoordinate2D, radius: Double) async throws -> SavedArea {
        downloading = name
        defer { downloading = nil }
        let data = try await OSMService.fetchRaw(around: center, radius: Int(radius), timeout: 240)
        _ = try OSMService.parse(data)   // make sure it's valid before saving
        let area = SavedArea(id: UUID(), name: name, latitude: center.latitude, longitude: center.longitude,
                             radius: radius, date: Date(), bytes: data.count)
        try data.write(to: folder.appendingPathComponent(area.fileName))
        areas.append(area)
        saveIndex()
        cache = nil
        return area
    }

    /// Map data format. Version 2 added bus stops and crosswalk lines.
    static let dataVersion = 2

    /// Re-downloads saved areas made with older map data, quietly, one at a time.
    func upgradeIfNeeded() async {
        guard UserDefaults.standard.integer(forKey: "mapDataVersion") < Self.dataVersion else { return }
        clearCache()
        var ok = true
        for old in areas where !old.isAuto {
            do {
                var fresh = try await download(name: old.name, center: old.center, radius: old.radius)
                fresh.name = old.name
                delete(old)
            } catch { ok = false }
        }
        if ok { UserDefaults.standard.set(Self.dataVersion, forKey: "mapDataVersion") }
    }

    func delete(_ area: SavedArea) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(area.fileName))
        areas.removeAll { $0.id == area.id }
        saveIndex()
        cache = nil
    }

    func rename(_ area: SavedArea, to name: String) {
        guard let i = areas.firstIndex(of: area) else { return }
        areas[i].name = name
        saveIndex()
    }

    /// All saved areas merged into one map (loaded once, then cached).
    func mergedArea() -> OSMArea {
        let ids = areas.map(\.id)
        if let cache, cache.ids == ids { return cache.area }
        var merged = OSMArea()
        var seenWays = Set<Int64>()
        for a in areas {
            guard let d = try? Data(contentsOf: folder.appendingPathComponent(a.fileName)),
                  let part = try? OSMService.parse(d) else { continue }
            merged.nodes.merge(part.nodes) { old, _ in old }
            for w in part.ways where seenWays.insert(w.id).inserted { merged.ways.append(w) }
            for w in part.serviceWays where seenWays.insert(w.id).inserted { merged.serviceWays.append(w) }
            for w in part.crossingWays where seenWays.insert(w.id).inserted { merged.crossingWays.append(w) }
        }
        cache = (ids, merged)
        return merged
    }

    private func saveIndex() {
        if let d = try? JSONEncoder().encode(areas) { try? d.write(to: indexURL) }
    }
}
