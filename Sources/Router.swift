import CoreLocation
import Foundation

enum RouteStyle: String, CaseIterable, Identifiable {
    case safer, shortest
    var id: String { rawValue }
    var label: String { self == .safer ? "Prefer signals and crosswalks" : "Shortest route" }
    static var current: RouteStyle { RouteStyle(rawValue: UserDefaults.standard.string(forKey: "routeStyle") ?? "") ?? .safer }
}

struct RouteStep {
    let coord: CLLocationCoordinate2D
    let along: Double              // meters from the start of the route
    var instruction: String        // "Turn left onto 19th Street, then walk 350 feet."
    let intersectionID: Int64?
    let isArrival: Bool
}

struct Route {
    let destination: Place
    let points: [CLLocationCoordinate2D]
    let cumulative: [Double]
    let steps: [RouteStep]
    let firstBearing: Double
    let firstStreet: String
    var length: Double { cumulative.last ?? 0 }

    /// Point at a distance along the route.
    func point(at along: Double) -> CLLocationCoordinate2D {
        Router.point(points, cumulative, along)
    }

    /// Distance from the route and progress along it, preferring the part near `near`.
    func progress(_ c: CLLocationCoordinate2D, near: Double) -> (off: Double, along: Double) {
        var best: (Double, Double)?
        var bestLocal: (Double, Double)?
        for i in 0..<(points.count - 1) {
            let (d, t) = Geo.project(c, points[i], points[i + 1])
            let a = cumulative[i] + t * (cumulative[i + 1] - cumulative[i])
            if best == nil || d < best!.0 { best = (d, a) }
            if a >= near - 50, a <= near + 300, bestLocal == nil || d < bestLocal!.0 { bestLocal = (d, a) }
        }
        if let l = bestLocal, l.0 <= 40 { return l }
        return best ?? (.infinity, 0)
    }
}

/// Plans walking routes on the OpenStreetMap streets already loaded for announcements.
enum Router {
    struct Edge { let to: Int; let way: Int; let len: Double }

    static func plan(area: OSMArea, intersections: [Intersection], from s: CLLocationCoordinate2D,
                     to d: CLLocationCoordinate2D, destination: Place, style: RouteStyle) -> Route? {
        let ways = area.ways.filter {
            $0.highway != "motorway_link" && $0.tags["foot"] != "no" && $0.tags["access"] != "private" && $0.tags["access"] != "no"
        }
        var index: [Int64: Int] = [:]
        var coords: [CLLocationCoordinate2D] = []
        var adj: [[Edge]] = []
        var uses: [Int] = []
        for (wi, w) in ways.enumerated() {
            var prev: Int?
            for id in w.nodeIDs {
                guard let n = area.nodes[id] else { prev = nil; continue }
                let i: Int
                if let k = index[id] { i = k } else {
                    i = coords.count; index[id] = i; coords.append(n.coord); adj.append([]); uses.append(0)
                }
                uses[i] += 1
                if let p = prev, p != i {
                    let l = Geo.flatDistance(coords[p], coords[i])
                    adj[p].append(Edge(to: i, way: wi, len: l))
                    adj[i].append(Edge(to: p, way: wi, len: l))
                }
                prev = i
            }
        }
        guard !coords.isEmpty else { return nil }

        // Which intersection each junction node belongs to.
        var junctionX: [Int: Intersection] = [:]
        for i in 0..<coords.count where uses[i] >= 2 {
            if let x = intersections.min(by: { Geo.flatDistance($0.coord, coords[i]) < Geo.flatDistance($1.coord, coords[i]) }),
               Geo.flatDistance(x.coord, coords[i]) <= 30 { junctionX[i] = x }
        }

        // Snap start and destination to the nearest street segment.
        func snap(_ c: CLLocationCoordinate2D) -> (a: Int, b: Int, way: Int, point: CLLocationCoordinate2D, dist: Double)? {
            var best: (Int, Int, Int, CLLocationCoordinate2D, Double)?
            for a in 0..<adj.count {
                for e in adj[a] where e.to > a {
                    let (dist, t) = Geo.project(c, coords[a], coords[e.to])
                    if best == nil || dist < best!.4 {
                        let p = CLLocationCoordinate2D(latitude: coords[a].latitude + t * (coords[e.to].latitude - coords[a].latitude),
                                                       longitude: coords[a].longitude + t * (coords[e.to].longitude - coords[a].longitude))
                        best = (a, e.to, e.way, p, dist)
                    }
                }
            }
            guard let b = best, b.4 <= 250 else { return nil }
            return (b.0, b.1, b.2, b.3, b.4)
        }
        guard let start = snap(s), let end = snap(d) else { return nil }

        func multiplier(_ w: OSMWay) -> Double {
            guard style == .safer else { return 1 }
            switch Describer.score(w) { case 3: return 1.4; case 2: return 1.15; default: return 1 }
        }
        func penalty(_ node: Int, arriving w: OSMWay) -> Double {
            guard style == .safer, let x = junctionX[node], !x.hasSignals else { return 0 }
            let crossed = x.legs.filter { $0.name != w.name }
            guard let worst = crossed.map({ l -> Int in
                var s = Describer.score(l.way)
                if let m = Describer.mph(l.way.tags["maxspeed"]), m >= 40 { s += 1 }
                return s
            }).max() else { return 0 }
            let stopped = x.allWayStop || crossed.allSatisfy { l in l.name.map { x.stopStreets.contains($0) } ?? false }
            let p: Double = worst >= 3 ? 150 : worst == 2 ? 50 : 0
            return stopped ? p / 3 : p
        }

        // Dijkstra from both ends of the start segment.
        var dist = [Double](repeating: .infinity, count: coords.count)
        var prev = [Int](repeating: -1, count: coords.count)
        var prevWay = [Int](repeating: -1, count: coords.count)
        var heap = Heap()
        for n in [start.a, start.b] {
            dist[n] = Geo.flatDistance(start.point, coords[n]) * multiplier(ways[start.way])
            prevWay[n] = start.way
            heap.push((dist[n], n))
        }
        let targets = Set([end.a, end.b])
        var settled = Set<Int>()
        while let (c, u) = heap.pop() {
            if c > dist[u] { continue }
            settled.insert(u)
            if targets.isSubset(of: settled) { break }
            for e in adj[u] {
                let w = ways[e.way]
                let nc = c + e.len * multiplier(w) + penalty(e.to, arriving: w)
                if nc < dist[e.to] {
                    dist[e.to] = nc; prev[e.to] = u; prevWay[e.to] = e.way
                    heap.push((nc, e.to))
                }
            }
        }
        let finish = [end.a, end.b].min { dist[$0] + Geo.flatDistance(coords[$0], end.point) < dist[$1] + Geo.flatDistance(coords[$1], end.point) }!
        guard dist[finish].isFinite else { return nil }

        var path: [Int] = []
        var n = finish
        while n != -1 { path.append(n); n = prev[n] }
        path.reverse()

        // Polyline: snapped start, street nodes, snapped destination. segWays[k] is the way from point k to k+1.
        var points = [start.point]
        var segWays = [ways[start.way]]
        var nodeOf: [Int?] = [nil]
        let sameSegment = Set([start.a, start.b]) == Set([end.a, end.b])
        if !sameSegment {
            for (k, i) in path.enumerated() {
                points.append(coords[i]); nodeOf.append(i)
                segWays.append(k + 1 < path.count ? ways[prevWay[path[k + 1]]] : ways[end.way])
            }
        }
        points.append(end.point); nodeOf.append(nil)
        var cum: [Double] = [0]
        for k in 1..<points.count { cum.append(cum[k - 1] + Geo.flatDistance(points[k - 1], points[k])) }

        // Steps at junctions: group nodes within 25 m (divided roads), then describe the turn.
        var steps: [RouteStep] = []
        var k = 1
        while k < points.count - 1 {
            guard let i = nodeOf[k], uses[i] >= 2 || junctionX[i] != nil else { k += 1; continue }
            var k2 = k
            while k2 + 1 < points.count - 1, let j = nodeOf[k2 + 1], uses[j] >= 2, cum[k2 + 1] - cum[k] <= 25 { k2 += 1 }
            let inB = Geo.bearing(point(points, cum, cum[k] - 15), points[k])
            let outB = Geo.bearing(points[k2], point(points, cum, cum[k2] + 15))
            let turn = Geo.delta(inB, outB)
            let wayIn = segWays[k - 1], wayOut = segWays[k2]
            let x = (k...k2).compactMap { nodeOf[$0].flatMap { junctionX[$0] } }.first
            let inName = wayIn.name, outName = wayOut.name
            if x != nil || abs(turn) >= 30 || inName != outName {
                let out = outName ?? "the unnamed road"
                let side = turn < 0 ? "left" : "right"
                var text: String
                switch abs(turn) {
                case ..<25:
                    let crossed = Describer.orderedUnique((x?.legs ?? []).compactMap(\.name).filter { $0 != inName && $0 != outName })
                    text = crossed.isEmpty ? "Continue straight on \(out)." : "Cross \(Describer.list(crossed)) and continue straight on \(out)."
                case ..<60: text = inName == outName ? "Follow \(out) bearing \(side)." : "Bear \(side) onto \(out)."
                case ..<140: text = inName == outName ? "Follow \(out) to the \(side)." : "Turn \(side) onto \(out)."
                default: text = "Make a sharp \(side) onto \(out)."
                }
                steps.append(RouteStep(coord: points[k], along: cum[k], instruction: text, intersectionID: x?.id, isArrival: false))
            }
            k = k2 + 1
        }

        // Arrival: which side the place is on.
        let total = cum.last!
        let lastB = Geo.bearing(point(points, cum, total - 15), points[points.count - 1])
        var arrive = "\(destination.name) is straight ahead."
        if Geo.flatDistance(end.point, d) >= 8 {
            let rel = Geo.delta(lastB, Geo.bearing(end.point, d))
            if abs(rel) >= 30 && abs(rel) <= 150 { arrive = "\(destination.name) is on your \(rel < 0 ? "left" : "right")." }
        }
        steps.append(RouteStep(coord: points.last!, along: total, instruction: arrive, intersectionID: nil, isArrival: true))

        // Add "then walk N feet" to each turn.
        for s in 0..<(steps.count - 1) {
            let gap = steps[s + 1].along - steps[s].along
            if gap >= 30 { steps[s].instruction = String(steps[s].instruction.dropLast()) + ", then walk \(distancePhrase(gap))." }
        }

        let firstB = Geo.bearing(points[0], point(points, cum, min(20, total)))
        return Route(destination: destination, points: points, cumulative: cum, steps: steps,
                     firstBearing: firstB, firstStreet: segWays[0].name ?? "the unnamed road")
    }

    static func point(_ pts: [CLLocationCoordinate2D], _ cum: [Double], _ along: Double) -> CLLocationCoordinate2D {
        let a = max(0, min(cum.last ?? 0, along))
        for i in 0..<(pts.count - 1) where cum[i + 1] >= a {
            let span = cum[i + 1] - cum[i]
            let t = span > 0 ? (a - cum[i]) / span : 0
            return .init(latitude: pts[i].latitude + t * (pts[i + 1].latitude - pts[i].latitude),
                         longitude: pts[i].longitude + t * (pts[i + 1].longitude - pts[i].longitude))
        }
        return pts.last!
    }

    static func distancePhrase(_ m: Double) -> String {
        let miles = m / 1609.34
        if miles < 0.2 { return Geo.feetPhrase(m) }
        let r = (miles * 10).rounded() / 10
        return r == 1 ? "1 mile" : String(format: "%.1f miles", r)
    }

    static func cardinal(_ b: Double) -> String {
        ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"][Int((Geo.normalize(b) + 22.5) / 45) % 8]
    }

    /// Small binary min-heap of (cost, node).
    struct Heap {
        private var a: [(Double, Int)] = []
        mutating func push(_ e: (Double, Int)) {
            a.append(e); var i = a.count - 1
            while i > 0 { let p = (i - 1) / 2; if a[p].0 <= a[i].0 { break }; a.swapAt(p, i); i = p }
        }
        mutating func pop() -> (Double, Int)? {
            guard !a.isEmpty else { return nil }
            a.swapAt(0, a.count - 1); let top = a.removeLast(); var i = 0
            while true {
                let l = 2 * i + 1, r = l + 1; var m = i
                if l < a.count, a[l].0 < a[m].0 { m = l }
                if r < a.count, a[r].0 < a[m].0 { m = r }
                if m == i { break }
                a.swapAt(i, m); i = m
            }
            return top
        }
    }
}
