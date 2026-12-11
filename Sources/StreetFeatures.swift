import AudioToolbox
import CoreLocation
import Foundation

/// Where a driveway, parking entrance or alley meets the street.
struct Driveway {
    let id: Int64
    let coord: CLLocationCoordinate2D
    let kind: String     // "Driveway", "Parking entrance", "Alley", "Drive-through"
    let busy: Bool       // businesses and alleys; plain house driveways are not busy
}

struct BusStop {
    let id: Int64
    let coord: CLLocationCoordinate2D
    let name: String?
    let routes: String?
    let shelter: Bool
    let bench: Bool

    func details() -> String {
        var s: [String] = []
        if let name { s.append(name) }
        if let routes, !routes.isEmpty {
            let list = routes.split(whereSeparator: { $0 == ";" || $0 == "," }).map { $0.trimmingCharacters(in: .whitespaces) }
            s.append((list.count == 1 ? "Route " : "Routes ") + Describer.list(list))
        }
        let extras = [shelter ? "shelter" : nil, bench ? "bench" : nil].compactMap { $0 }
        if !extras.isEmpty { s.append(extras.joined(separator: " and ").prefix(1).uppercased() + extras.joined(separator: " and ").dropFirst()) }
        return s.map { $0 + "." }.joined(separator: " ")
    }
}

/// A mapped crosswalk: the straight line across the street.
struct CrossingLine {
    let id: Int64
    let a: CLLocationCoordinate2D
    let b: CLLocationCoordinate2D
    var length: Double { Geo.distance(a, b) }
}

/// Keeping straight while crossing.
struct VeerState {
    var target: Double?
    var start: CLLocationCoordinate2D?
    var length = 0.0
    var began = Date.distantPast
    var mapped = false
    var off = 0
    var lastAlert = Date.distantPast
    var lastID: Int64?
    var lastCoord: CLLocationCoordinate2D?
}

enum StreetFeatures {
    static func driveways(in area: OSMArea, avoiding corners: [Intersection]) -> [Driveway] {
        var roadNodes = Set<Int64>()
        for w in area.ways { roadNodes.formUnion(w.nodeIDs) }
        var out: [Driveway] = []
        for w in area.serviceWays {
            let s = w.tags["service"] ?? ""
            if w.tags["access"] == "no" { continue }
            let kind: String, busy: Bool
            switch s {
            case "driveway": kind = "Driveway"; busy = false
            case "parking_aisle", "": kind = "Parking entrance"; busy = true
            case "alley": kind = "Alley"; busy = true
            case "drive-through": kind = "Drive-through"; busy = true
            default: kind = "Driveway"; busy = false
            }
            for id in Set(w.nodeIDs) where roadNodes.contains(id) {
                guard let c = area.nodes[id]?.coord else { continue }
                if corners.contains(where: { Geo.distance($0.coord, c) < 20 }) { continue }
                if let i = out.firstIndex(where: { Geo.distance($0.coord, c) < 10 }) {
                    if busy && !out[i].busy { out[i] = Driveway(id: out[i].id, coord: out[i].coord, kind: kind, busy: true) }
                    continue
                }
                out.append(Driveway(id: id, coord: c, kind: kind, busy: busy))
            }
        }
        return out
    }

    static func busStops(in area: OSMArea) -> [BusStop] {
        area.nodes.values.filter { $0.tags["highway"] == "bus_stop" }.map { n in
            BusStop(id: n.id, coord: n.coord, name: n.tags["name"], routes: n.tags["route_ref"],
                    shelter: n.tags["shelter"] == "yes", bench: n.tags["bench"] == "yes")
        }
    }

    static func crossings(in area: OSMArea) -> [CrossingLine] {
        area.crossingWays.compactMap { w in
            guard let f = w.nodeIDs.first, let l = w.nodeIDs.last, f != l,
                  let a = area.nodes[f]?.coord, let b = area.nodes[l]?.coord else { return nil }
            let line = CrossingLine(id: w.id, a: a, b: b)
            return line.length >= 4 && line.length <= 60 ? line : nil
        }
    }
}

extension WalkSession {
    func loadFeatures(_ a: OSMArea) {
        driveways = StreetFeatures.driveways(in: a, avoiding: intersections)
        busStops = StreetFeatures.busStops(in: a)
        crossingLines = StreetFeatures.crossings(in: a)
    }

    /// Driveways and bus stops just ahead. Called when nothing more important was said.
    func alongTheWay(_ loc: CLLocation, _ h: Double) {
        if veer.target != nil { return }
        announcedDrives = announcedDrives.filter { id in driveways.first { $0.id == id }.map { Geo.distance($0.coord, loc.coordinate) < 60 } ?? false }
        announcedStops = announcedStops.filter { id in busStops.first { $0.id == id }.map { Geo.distance($0.coord, loc.coordinate) < 80 } ?? false }

        func ahead(_ c: CLLocationCoordinate2D, max: Double, side: Double) -> (along: Double, lateral: Double)? {
            let d = Geo.distance(loc.coordinate, c)
            guard d < max + side else { return nil }
            let rel = Geo.delta(h, Geo.bearing(loc.coordinate, c)) * .pi / 180
            let along = d * cos(rel), lat = d * sin(rel)
            guard along > 3, along <= max, abs(lat) <= side else { return nil }
            return (along, lat)
        }

        if UserDefaults.standard.object(forKey: "busStops") as? Bool ?? true {
            var best: (BusStop, Double, Double)?
            for b in busStops where !announcedStops.contains(b.id) {
                if let (al, lat) = ahead(b.coord, max: 40, side: 22), best == nil || al < best!.1 { best = (b, al, lat) }
            }
            if let (b, al, lat) = best {
                announcedStops.insert(b.id)
                let side = abs(lat) < 4 ? "ahead" : lat > 0 ? "on your right" : "on your left"
                say("Bus stop \(side), \(Geo.feetPhrase(al)). \(b.details())")
                return
            }
        }

        let mode = UserDefaults.standard.string(forKey: "driveways") ?? "busy"
        guard mode != "off" else { return }
        var best: (Driveway, Double)?
        for d in driveways where (mode == "all" || d.busy) && !announcedDrives.contains(d.id) {
            if let (al, _) = ahead(d.coord, max: 25, side: 15), best == nil || al < best!.1 { best = (d, al) }
        }
        if let (d, al) = best {
            announcedDrives.insert(d.id)
            say("\(d.kind) ahead, \(Geo.feetPhrase(al)).")
        }
    }

    /// While crossing a street, warns when you angle away from the far side. Returns true if it spoke.
    func checkVeer(_ loc: CLLocation) -> Bool {
        guard UserDefaults.standard.object(forKey: "veer") as? Bool ?? true else { veer = VeerState(); return false }
        // Only a real walking course is good enough; the compass in a pocket is not.
        guard loc.speed >= 0.5, loc.course >= 0, loc.courseAccuracy >= 0, loc.courseAccuracy < 25 else { return false }
        let course = loc.course
        let here = loc.coordinate
        let now = Date()

        if let last = veer.lastCoord, Geo.distance(last, here) > 35 { veer.lastID = nil; veer.lastCoord = nil }

        guard let target = veer.target, let start = veer.start else {
            // Start: at the near end of a mapped crosswalk, heading across it.
            let reach = max(6, min(12, loc.horizontalAccuracy))
            for c in crossingLines where c.id != veer.lastID {
                for (end, other) in [(c.a, c.b), (c.b, c.a)] where Geo.distance(here, end) <= reach {
                    let dir = Geo.bearing(end, other)
                    if abs(Geo.delta(dir, course)) <= 30 {
                        veer = VeerState(target: dir, start: here, length: c.length, began: now, mapped: true,
                                         lastAlert: veer.lastAlert, lastID: c.id, lastCoord: end)
                        return false
                    }
                }
            }
            // No mapped crosswalk: at a corner, heading straight along one of its streets.
            if let x = intersections.first(where: { $0.id != veer.lastID && Geo.distance($0.coord, here) <= 12 && !$0.isRoundabout }),
               let leg = x.legs.min(by: { abs(Geo.delta($0.bearing, course)) < abs(Geo.delta($1.bearing, course)) }),
               abs(Geo.delta(leg.bearing, course)) <= 20 {
                veer = VeerState(target: leg.bearing, start: here, length: 28, began: now, mapped: false,
                                 lastAlert: veer.lastAlert, lastID: x.id, lastCoord: x.coord)
            }
            return false
        }

        let dev = Geo.delta(target, course)
        let done = Geo.distance(start, here) > veer.length + 6 || now.timeIntervalSince(veer.began) > 60
        let turned = abs(dev) > (veer.mapped ? 70 : 50)
        if done || turned {
            let keep = (veer.lastAlert, veer.lastID, veer.lastCoord)
            veer = VeerState()
            (veer.lastAlert, veer.lastID, veer.lastCoord) = keep
            return false
        }
        veer.off = abs(dev) >= 15 ? veer.off + 1 : 0
        guard veer.off >= 2, now.timeIntervalSince(veer.lastAlert) > 4 else { return false }
        veer.lastAlert = now
        veer.off = 0
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        say(dev > 0 ? "Drifting right." : "Drifting left.", interrupt: true)
        return true
    }

    /// For "nearest bus stop".
    func nearestBusStop() {
        guard let loc = location else { return say("I don't have your location yet.", interrupt: true) }
        guard let b = busStops.min(by: { Geo.distance($0.coord, loc.coordinate) < Geo.distance($1.coord, loc.coordinate) }),
              Geo.distance(b.coord, loc.coordinate) < 800 else {
            return say("No bus stops on the map near you.", interrupt: true)
        }
        let d = Geo.distance(loc.coordinate, b.coord)
        let brg = Geo.bearing(loc.coordinate, b.coord)
        var dir: String
        if let h = heading ?? compass {
            let rel = Geo.delta(h, brg)
            dir = abs(rel) < 30 ? "ahead" : abs(rel) > 150 ? "behind you" : rel > 0 ? "to your right" : "to your left"
        } else { dir = "to the " + Router.cardinal(brg) }
        say("Nearest bus stop, \(Geo.feetPhrase(d)) \(dir). \(b.details())", interrupt: true)
    }

    /// Distance and minutes left on the current route, if any.
    func routeRemaining() -> (name: String, meters: Double)? {
        guard let r = route else { return nil }
        return (r.destination.name, max(0, r.length - routeAlong))
    }
}
