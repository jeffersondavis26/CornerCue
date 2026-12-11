import CoreLocation

/// A place where your path crosses railroad or tram tracks (OSM railway=level_crossing / crossing).
struct RailCrossing {
    let id: Int64
    let coord: CLLocationCoordinate2D
    let tram: Bool
    var gates = false
    var lights = false
    var bell = false
    var noProtection = false   // mapped as having no gates and no lights

    static let railTags: Set<String> = ["level_crossing", "crossing", "tram_level_crossing", "tram_crossing"]

    /// All rail crossings in the area. Nearby nodes (both sides of a road, sidewalk crossings) merge into one.
    static func find(in area: OSMArea) -> [RailCrossing] {
        var result: [RailCrossing] = []
        for n in area.nodes.values {
            guard let r = n.tags["railway"], railTags.contains(r) else { continue }
            let t = n.tags
            var c = RailCrossing(id: n.id, coord: n.coord, tram: r.hasPrefix("tram") || t["railway:tram"] == "yes")
            let barrier = t["crossing:barrier"] ?? ""
            c.gates = ["yes", "full", "half", "double_half", "gate", "gates"].contains(barrier)
            c.lights = (t["crossing:light"] ?? "no") != "no"
            c.bell = (t["crossing:bell"] ?? "no") != "no"
            c.noProtection = barrier == "no" && t["crossing:light"] == "no"
            if let i = result.firstIndex(where: { Geo.distance($0.coord, c.coord) < 25 }) {
                result[i].gates = result[i].gates || c.gates
                result[i].lights = result[i].lights || c.lights
                result[i].bell = result[i].bell || c.bell
                result[i].noProtection = result[i].noProtection && c.noProtection
            } else {
                result.append(c)
            }
        }
        return result
    }

    func describe(distance: Double) -> String {
        var s = "\(tram ? "Tram tracks" : "Railroad crossing"), \(Geo.feetPhrase(distance))."
        let warns = [gates ? "gates" : nil, lights ? "flashing lights" : nil, bell ? "bell" : nil].compactMap { $0 }
        if !warns.isEmpty {
            s += " " + warns.joined(separator: ", ").capitalizedFirst + "."
        } else if noProtection {
            s += " No gates or lights."
        }
        s += " Listen for trains."
        return s
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
