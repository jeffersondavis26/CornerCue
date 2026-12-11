import Foundation

/// Turns an intersection into a short spoken description, relative to the walker.
enum Describer {
    enum Traffic: Int { case quiet = 1, moderate, busy }

    static func describe(_ x: Intersection, distance: Double, heading: Double, currentStreet: String?) -> String {
        var parts: [String] = []

        // Cross streets: every street name at the corner except the one you're on.
        let names = orderedUnique(x.legs.map { $0.name ?? "unnamed road" })
        var cross = names.filter { $0 != currentStreet }
        if cross.isEmpty { cross = names }
        parts.append("\(list(cross)), \(Geo.feetPhrase(distance))")

        parts.append(shape(x, heading: heading))

        // Control.
        if x.hasSignals { parts.append("Traffic signals") }
        else if x.allWayStop { parts.append("All-way stop") }
        else {
            if !x.stopStreets.isEmpty { parts.append("Stop sign on \(list(x.stopStreets))") }
            if !x.yieldStreets.isEmpty { parts.append("Yield sign on \(list(x.yieldStreets))") }
        }

        if let c = crossingPhrase(x.crossings) { parts.append(c) }

        // Cross street size and the traffic estimate from road type.
        let crossLegs = x.legs.filter { ($0.name ?? "unnamed road") != currentStreet }
        let legsForSize = crossLegs.isEmpty ? x.legs : crossLegs
        if let big = legsForSize.max(by: { score($0.way) < score($1.way) }) {
            var size: [String] = []
            if let lanes = Int(big.way.tags["lanes"] ?? "") { size.append(lanes == 1 ? "1 lane" : "\(lanes) lanes") }
            if let mph = mph(big.way.tags["maxspeed"]) { size.append("\(mph) miles per hour") }
            if !size.isEmpty { parts.append("\(big.name ?? "Cross street"): \(size.joined(separator: ", "))") }
        }
        parts.append(trafficPhrase(traffic(legsForSize)))

        let text = parts.joined(separator: ". ") + "."
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    static func shape(_ x: Intersection, heading: Double) -> String {
        if x.isRoundabout { return "Roundabout" }
        let n = x.legs.count
        // Directions of the other streets, relative to your walking direction.
        var dirs: [String] = []
        for leg in x.legs {
            let rel = Geo.delta(heading, leg.bearing)
            let d: String
            switch abs(rel) {
            case ..<30: d = "ahead"
            case 150...: continue   // the street you came from
            default: d = rel > 0 ? "right" : "left"
            }
            dirs.append(d)
        }
        let hasAhead = dirs.contains("ahead"), left = dirs.contains("left"), right = dirs.contains("right")
        var kind: String
        switch n {
        case 3:
            if !hasAhead && left && right { kind = "T intersection, street ends, turn left or right" }
            else if hasAhead && left && !right { kind = "T intersection, road goes left" }
            else if hasAhead && right && !left { kind = "T intersection, road goes right" }
            else { kind = "Y intersection, three way" }
        case 4: kind = hasAhead && left && right ? "Four-way" : "Four-way, angled"
        default: kind = "\(n)-way intersection, complex"
        }
        return kind
    }

    /// Only what is known; nothing is said about missing details.
    static func crossingPhrase(_ c: CrossingInfo) -> String? {
        if c.count == 0 { return nil }
        var f: [String] = []
        f.append(c.marked > 0 ? "Marked crosswalk" : "Crosswalk")
        if c.signals > 0 { f.append("walk signal") }
        if c.button > 0 { f.append("push button") }
        if c.audible > 0 { f.append("audible signal") }
        if c.vibration > 0 { f.append("vibrating button") }
        if c.tactile > 0 { f.append("tactile paving") }
        if c.island > 0 { f.append("median island") }
        return f.joined(separator: ", ")
    }

    static func score(_ w: OSMWay) -> Int {
        switch w.highway {
        case "trunk", "trunk_link", "primary", "primary_link", "motorway_link": return 3
        case "secondary", "secondary_link": return (Int(w.tags["lanes"] ?? "") ?? 2) >= 3 ? 3 : 2
        case "tertiary", "tertiary_link": return 2
        default: return 1
        }
    }

    static func traffic(_ legs: [Leg]) -> Traffic {
        var best = 1
        for l in legs {
            var s = score(l.way)
            if let m = mph(l.way.tags["maxspeed"]), m >= 40 { s += 1 }
            if let lanes = Int(l.way.tags["lanes"] ?? ""), lanes >= 4 { s += 1 }
            best = max(best, s)
        }
        return Traffic(rawValue: min(3, best)) ?? .quiet
    }

    static func trafficPhrase(_ t: Traffic) -> String {
        switch t {
        case .quiet: return "Road type suggests light traffic"
        case .moderate: return "Road type suggests moderate traffic"
        case .busy: return "Road type suggests busy traffic"
        }
    }

    static func mph(_ s: String?) -> Int? {
        guard let s, let n = Int(s.filter(\.isNumber)) else { return nil }
        return s.contains("mph") ? n : Int((Double(n) * 0.621371).rounded())
    }

    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        default: return items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }

    static func orderedUnique(_ a: [String]) -> [String] {
        var seen = Set<String>()
        return a.filter { seen.insert($0).inserted }
    }
}
