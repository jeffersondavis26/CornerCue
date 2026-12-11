import CoreLocation

/// Raw OpenStreetMap data for the area around the walker.
struct OSMNode {
    let id: Int64
    let coord: CLLocationCoordinate2D
    let tags: [String: String]
}

struct OSMWay {
    let id: Int64
    let nodeIDs: [Int64]
    let tags: [String: String]

    var highway: String { tags["highway"] ?? "" }
    var name: String? { tags["name"] ?? tags["ref"] }
    var isRoundabout: Bool { tags["junction"] == "roundabout" || tags["junction"] == "circular" }
}

struct OSMArea {
    var nodes: [Int64: OSMNode] = [:]
    var ways: [OSMWay] = []
    /// Driveways, parking lot entrances and alleys: kept apart so they don't count as intersections.
    var serviceWays: [OSMWay] = []
    /// Mapped crosswalk lines (footway=crossing), for keeping straight while crossing.
    var crossingWays: [OSMWay] = []
}

/// Downloads streets from the free Overpass API (OpenStreetMap).
enum OSMService {
    static let endpoints = [
        "https://overpass-api.de/api/interpreter",
        "https://overpass.private.coffee/api/interpreter",
    ]

    static var roadSet: Set<String> { Set(roadTypes.split(separator: "|").map(String.init)) }
    static let roadTypes = "motorway_link|trunk|trunk_link|primary|primary_link|secondary|secondary_link|tertiary|tertiary_link|unclassified|residential|living_street|service|pedestrian"

    static func fetch(around c: CLLocationCoordinate2D, radius: Int) async throws -> OSMArea {
        try parse(try await fetchRaw(around: c, radius: radius, timeout: 60))
    }

    /// Raw Overpass JSON for all streets within `radius` meters. Tries each server in turn.
    static func fetchRaw(around c: CLLocationCoordinate2D, radius: Int, timeout: Int) async throws -> Data {
        try await run(filter: "(around:\(radius),\(c.latitude),\(c.longitude))", timeout: timeout)
    }

    /// Raw Overpass JSON for all streets in a box (south, west, north, east).
    static func fetchRaw(south: Double, west: Double, north: Double, east: Double, timeout: Int) async throws -> Data {
        try await run(filter: "(\(south),\(west),\(north),\(east))", timeout: timeout)
    }

    private static func run(filter f: String, timeout: Int) async throws -> Data {
        let query = """
        [out:json][timeout:\(timeout)];
        way\(f)["highway"~"^(\(roadTypes))$"]->.r;
        .r out body;
        .r >;
        out body qt;
        way\(f)["footway"="crossing"]->.c;
        .c out body;
        .c >;
        out body qt;
        node\(f)["railway"~"^(level_crossing|crossing|tram_level_crossing|tram_crossing)$"];
        out body qt;
        node\(f)["highway"="bus_stop"];
        out body qt;
        """
        var lastError: Error = URLError(.badServerResponse)
        for endpoint in endpoints {
            do {
                var req = URLRequest(url: URL(string: endpoint)!)
                req.httpMethod = "POST"
                req.setValue("CornerCue/1.0 (iOS pedestrian accessibility app)", forHTTPHeaderField: "User-Agent")
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                req.httpBody = "data=\(query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")".data(using: .utf8)
                req.timeoutInterval = TimeInterval(timeout + 20)
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200, data.first == UInt8(ascii: "{") else {
                    throw URLError(.badServerResponse)
                }
                return data
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    static func parse(_ data: Data) throws -> OSMArea {
        struct Element: Decodable {
            let type: String
            let id: Int64
            let lat: Double?
            let lon: Double?
            let nodes: [Int64]?
            let tags: [String: String]?
        }
        struct Response: Decodable { let elements: [Element] }

        let resp = try JSONDecoder().decode(Response.self, from: data)
        var area = OSMArea()
        for e in resp.elements {
            if e.type == "node", let lat = e.lat, let lon = e.lon {
                area.nodes[e.id] = OSMNode(id: e.id, coord: .init(latitude: lat, longitude: lon), tags: e.tags ?? [:])
            } else if e.type == "way", let n = e.nodes {
                let w = OSMWay(id: e.id, nodeIDs: n, tags: e.tags ?? [:])
                if w.tags["footway"] == "crossing" { area.crossingWays.append(w); continue }
                guard OSMService.roadSet.contains(w.highway) else { continue }
                // Driveways, parking aisles and unnamed service roads are not real intersections for a walker.
                if w.highway == "service" {
                    let s = w.tags["service"] ?? ""
                    if s == "driveway" || s == "parking_aisle" || s == "drive-through" || w.name == nil { area.serviceWays.append(w); continue }
                }
                area.ways.append(w)
            }
        }
        return area
    }
}
