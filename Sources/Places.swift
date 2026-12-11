import CoreLocation
import Foundation

/// A place the user saved, like Home or a favorite coffee shop.
struct Place: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    var name: String
    let latitude: Double
    let longitude: Double
    var address: String?

    var coord: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

@MainActor
final class PlaceStore: ObservableObject {
    @Published private(set) var places: [Place] = []

    private let url: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("places.json")
    }()

    init() {
        if let d = try? Data(contentsOf: url), let p = try? JSONDecoder().decode([Place].self, from: d) { places = p }
    }

    /// Saves a place. A place with the same name is replaced.
    @discardableResult
    func add(name: String, coord: CLLocationCoordinate2D, address: String? = nil) -> Place {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = Place(id: UUID(), name: clean.isEmpty ? "Saved place" : clean,
                      latitude: coord.latitude, longitude: coord.longitude, address: address)
        places.removeAll { Self.normalize($0.name) == Self.normalize(p.name) }
        places.append(p)
        places.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        save()
        return p
    }

    func delete(_ p: Place) { places.removeAll { $0.id == p.id }; save() }

    func rename(_ p: Place, to name: String) {
        guard let i = places.firstIndex(where: { $0.id == p.id }), !name.isEmpty else { return }
        places[i].name = name
        save()
    }

    /// Finds a place from spoken words: exact name first, then partial matches.
    func find(_ spoken: String) -> Place? {
        let q = Self.normalize(spoken)
        guard !q.isEmpty else { return nil }
        if let p = places.first(where: { Self.normalize($0.name) == q }) { return p }
        return places.first { Self.normalize($0.name).contains(q) || q.contains(Self.normalize($0.name)) }
    }

    static func normalize(_ s: String) -> String {
        var words = s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        while let f = words.first, ["the", "my", "a", "to"].contains(f) { words.removeFirst() }
        return words.joined(separator: " ")
    }

    private func save() {
        if let d = try? JSONEncoder().encode(places) { try? d.write(to: url, options: .atomic) }
        Task { CornerCueShortcuts.updateAppShortcutParameters() }
    }
}
