import CoreLocation

struct Leg {
    let name: String?
    let bearing: Double
    let way: OSMWay
}

struct CrossingInfo {
    var count = 0
    var marked = 0
    var signals = 0
    var button = 0
    var audible = 0
    var vibration = 0
    var tactile = 0
    var island = 0
}

struct Intersection: Identifiable {
    let id: Int64              // smallest node id in the cluster
    let coord: CLLocationCoordinate2D
    let legs: [Leg]
    let isRoundabout: Bool
    let hasSignals: Bool
    let allWayStop: Bool
    let stopStreets: [String]  // streets that have a stop sign
    let yieldStreets: [String]
    let crossings: CrossingInfo
}

enum IntersectionBuilder {
    static let clusterRadius = 25.0   // meters: divided roads make several junction nodes per intersection

    static func build(_ area: OSMArea) -> [Intersection] {
        // Map every node to the ways that use it.
        var waysAt: [Int64: [Int]] = [:]
        for (wi, w) in area.ways.enumerated() {
            for n in Set(w.nodeIDs) { waysAt[n, default: []].append(wi) }
        }

        // Raw junction nodes: shared by 2+ ways and with 3+ legs.
        var junctions: [Int64] = []
        for (n, ws) in waysAt where ws.count >= 2 {
            if legs(at: n, area: area, waysAt: waysAt).count >= 3 { junctions.append(n) }
        }

        // Cluster nearby junction nodes into one intersection. A grid of ~110 m cells keeps this fast for whole cities.
        func cell(_ c: CLLocationCoordinate2D) -> Int64 { Int64((c.latitude * 1000).rounded(.down)) * 1_000_000 + Int64((c.longitude * 1000).rounded(.down)) }
        var grid: [Int64: [Int64]] = [:]
        for n in junctions { if let c = area.nodes[n]?.coord { grid[cell(c), default: []].append(n) } }
        func neighbors(_ c: CLLocationCoordinate2D) -> [Int64] {
            let la = Int64((c.latitude * 1000).rounded(.down)), lo = Int64((c.longitude * 1000).rounded(.down))
            var out: [Int64] = []
            for dl in -1...1 { for dn in -1...1 { out += grid[(la + Int64(dl)) * 1_000_000 + lo + Int64(dn)] ?? [] } }
            return out
        }

        var used = Set<Int64>()
        var result: [Intersection] = []
        for n in junctions.sorted() where !used.contains(n) {
            guard let seed = area.nodes[n] else { continue }
            var members = [n]
            used.insert(n)
            var i = 0
            while i < members.count {
                let c = area.nodes[members[i]]!.coord
                for m in neighbors(c) where !used.contains(m) {
                    if let mn = area.nodes[m], Geo.distance(c, mn.coord) <= clusterRadius,
                       Geo.distance(seed.coord, mn.coord) <= clusterRadius * 1.6 {
                        members.append(m); used.insert(m)
                    }
                }
                i += 1
            }
            if let x = makeIntersection(members, area: area, waysAt: waysAt) { result.append(x) }
        }
        return result
    }

    /// Legs leaving node n. Each leg follows its way for about 15 m (past crosswalk nodes) to get a stable bearing.
    /// Returns the leg and the node ids it passed through.
    static func legs(at n: Int64, area: OSMArea, waysAt: [Int64: [Int]]) -> [(Leg, [Int64])] {
        guard let node = area.nodes[n] else { return [] }
        var out: [(Leg, [Int64])] = []
        for wi in waysAt[n] ?? [] {
            let w = area.ways[wi]
            for (i, id) in w.nodeIDs.enumerated() where id == n {
                for step in [-1, 1] {
                    var j = i + step
                    var path: [Int64] = []
                    var end: CLLocationCoordinate2D?
                    while j >= 0 && j < w.nodeIDs.count {
                        let other = w.nodeIDs[j]
                        if other == n { break }
                        guard let on = area.nodes[other] else { break }
                        path.append(other)
                        end = on.coord
                        if Geo.distance(node.coord, on.coord) >= 15 { break }
                        j += step
                    }
                    if let end {
                        out.append((Leg(name: w.name, bearing: Geo.bearing(node.coord, end), way: w), path))
                    }
                }
            }
        }
        return out
    }

    static func makeIntersection(_ members: [Int64], area: OSMArea, waysAt: [Int64: [Int]]) -> Intersection? {
        let coords = members.compactMap { area.nodes[$0]?.coord }
        let center = CLLocationCoordinate2D(
            latitude: coords.map(\.latitude).reduce(0, +) / Double(coords.count),
            longitude: coords.map(\.longitude).reduce(0, +) / Double(coords.count))
        let memberSet = Set(members)

        // External legs only, merged when they are the same street in the same direction.
        var legsOut: [Leg] = []
        for m in members {
            for (leg, path) in legs(at: m, area: area, waysAt: waysAt) {
                if path.contains(where: { memberSet.contains($0) }) { continue }   // internal link of a divided road
                let dup = legsOut.contains { $0.name == leg.name && abs(Geo.delta($0.bearing, leg.bearing)) < 35 }
                if !dup { legsOut.append(leg) }
            }
        }
        guard legsOut.count >= 3 else { return nil }

        let roundabout = members.contains { m in (waysAt[m] ?? []).contains { area.ways[$0].isRoundabout } }

        // Look at tagged nodes near the intersection: signals, stop and yield signs, crosswalks.
        var signals = false, allStop = false
        var stops = Set<String>(), yields = Set<String>()
        var cross = CrossingInfo()
        let nearbyWayIdx = Set(members.flatMap { waysAt[$0] ?? [] })
        for wi in nearbyWayIdx {
            let w = area.ways[wi]
            for id in w.nodeIDs {
                guard let nd = area.nodes[id], !nd.tags.isEmpty else { continue }
                let d = Geo.distance(nd.coord, center)
                guard d <= 35 else { continue }
                let hw = nd.tags["highway"] ?? ""
                if hw == "traffic_signals" && d <= 30 { signals = true }
                if hw == "stop" {
                    if nd.tags["stop"] == "all" { allStop = true }
                    stops.insert(w.name ?? "a side road")
                }
                if hw == "give_way" { yields.insert(w.name ?? "a side road") }
                if hw == "crossing" || nd.tags["crossing"] != nil {
                    cross.count += 1
                    let c = nd.tags["crossing"] ?? ""
                    let markings = nd.tags["crossing:markings"] ?? ""
                    if ["marked", "zebra", "traffic_signals", "uncontrolled"].contains(c) || nd.tags["crossing_ref"] == "zebra"
                        || (!markings.isEmpty && markings != "no") { cross.marked += 1 }
                    if c == "traffic_signals" || nd.tags["crossing:signals"] == "yes" { cross.signals += 1 }
                    if nd.tags["button_operated"] == "yes" { cross.button += 1 }
                    if nd.tags["traffic_signals:sound"] == "yes" || nd.tags["traffic_signals:sound"] == "walk" { cross.audible += 1 }
                    if nd.tags["traffic_signals:vibration"] == "yes" { cross.vibration += 1 }
                    if nd.tags["tactile_paving"] == "yes" { cross.tactile += 1 }
                    if nd.tags["crossing:island"] == "yes" || nd.tags["traffic_calming"] == "island" { cross.island += 1 }
                }
            }
        }
        // A crossing node can sit on two ways; that's fine for yes/no summaries.

        return Intersection(id: members.min()!, coord: center, legs: legsOut, isRoundabout: roundabout,
                            hasSignals: signals || cross.signals > 0, allWayStop: allStop,
                            stopStreets: stops.sorted(), yieldStreets: yields.sorted(), crossings: cross)
    }
}
