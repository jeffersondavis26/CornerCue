import CoreLocation

enum Geo {
    static let metersPerFoot = 0.3048

    /// Bearing in degrees (0 = north, clockwise) from a to b.
    static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        return normalize(atan2(y, x) * 180 / .pi)
    }

    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    static func normalize(_ d: Double) -> Double {
        let r = d.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }

    /// Signed difference b - a in (-180, 180].
    static func delta(_ a: Double, _ b: Double) -> Double {
        var d = normalize(b - a)
        if d > 180 { d -= 360 }
        return d
    }

    /// Distance in meters from p to segment ab (flat approximation, fine at street scale).
    static func distanceToSegment(_ p: CLLocationCoordinate2D, _ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let k = cos(p.latitude * .pi / 180) * 111_320.0
        let ax = (a.longitude - p.longitude) * k, ay = (a.latitude - p.latitude) * 110_540
        let bx = (b.longitude - p.longitude) * k, by = (b.latitude - p.latitude) * 110_540
        let dx = bx - ax, dy = by - ay
        let len2 = dx * dx + dy * dy
        var t = len2 > 0 ? -(ax * dx + ay * dy) / len2 : 0
        t = max(0, min(1, t))
        let cx = ax + t * dx, cy = ay + t * dy
        return (cx * cx + cy * cy).squareRoot()
    }

    /// Fast flat-earth distance in meters (fine at street scale).
    static func flatDistance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let k = cos(a.latitude * .pi / 180) * 111_320.0
        let dx = (b.longitude - a.longitude) * k, dy = (b.latitude - a.latitude) * 110_540
        return (dx * dx + dy * dy).squareRoot()
    }

    /// Distance from p to segment ab, and how far along ab (0...1) the closest point is.
    static func project(_ p: CLLocationCoordinate2D, _ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> (Double, Double) {
        let k = cos(p.latitude * .pi / 180) * 111_320.0
        let ax = (a.longitude - p.longitude) * k, ay = (a.latitude - p.latitude) * 110_540
        let bx = (b.longitude - p.longitude) * k, by = (b.latitude - p.latitude) * 110_540
        let dx = bx - ax, dy = by - ay
        let len2 = dx * dx + dy * dy
        let t = len2 > 0 ? max(0, min(1, -(ax * dx + ay * dy) / len2)) : 0
        let cx = ax + t * dx, cy = ay + t * dy
        return ((cx * cx + cy * cy).squareRoot(), t)
    }

    static func feetPhrase(_ meters: Double) -> String {
        let feet = meters / metersPerFoot
        let rounded = Int((feet / 10).rounded()) * 10
        return "\(max(10, rounded)) feet"
    }
}
