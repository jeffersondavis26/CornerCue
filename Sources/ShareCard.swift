import MapKit
import SwiftUI

/// A square, bold, high-contrast achievement card for social media.
struct ShareCardView: View {
    let walk: WalkRecord?
    let totalMiles: Double
    let walks: Int
    let weekMiles: Double
    let badges: [Badge]
    let map: UIImage?

    static let yellow = Color(red: 1, green: 0.83, blue: 0)

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Text("CORNERCUE").font(.system(size: 38, weight: .black)).tracking(4)
                Spacer()
                Text((walk?.start ?? Date()).formatted(date: .abbreviated, time: .omitted))
                    .font(.system(size: 30, weight: .semibold))
            }
            if let map {
                Image(uiImage: map).resizable().scaledToFill()
                    .frame(width: 984, height: 380).clipped()
                    .overlay(RoundedRectangle(cornerRadius: 28).stroke(Self.yellow, lineWidth: 6))
                    .clipShape(RoundedRectangle(cornerRadius: 28))
            }
            if let walk {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(String(format: "%.1f", walk.miles)).font(.system(size: map == nil ? 260 : 170, weight: .black))
                    Text(walk.miles == 1 ? "MILE" : "MILES").font(.system(size: 64, weight: .heavy))
                }
                .minimumScaleFactor(0.5).lineLimit(1)
                HStack(spacing: 40) {
                    stat(WalkLog.durationPhrase(walk.duration), "TIME")
                    stat("\(walk.corners)", "CORNERS")
                    if let d = walk.destination { stat(d, "ARRIVED AT") }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(String(format: "%.1f", totalMiles)).font(.system(size: 260, weight: .black))
                    Text("MILES").font(.system(size: 64, weight: .heavy))
                }
                .minimumScaleFactor(0.5).lineLimit(1)
            }
            Spacer(minLength: 0)
            if !badges.isEmpty {
                HStack(spacing: 18) {
                    ForEach(badges.prefix(4)) { b in
                        HStack(spacing: 10) {
                            Image(systemName: b.symbol).font(.system(size: 32, weight: .bold))
                            Text(b.title).font(.system(size: 26, weight: .bold)).lineLimit(1)
                        }
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .background(Capsule().stroke(Self.yellow, lineWidth: 4))
                    }
                }
                .minimumScaleFactor(0.6)
            }
            HStack {
                stat(String(format: "%.1f mi", totalMiles), "LIFETIME")
                Spacer()
                stat("\(walks)", "WALKS")
                Spacer()
                stat(String(format: "%.1f mi", weekMiles), "THIS WEEK")
            }
            .padding(24)
            .background(RoundedRectangle(cornerRadius: 24).fill(Self.yellow))
            .foregroundStyle(.black)
            Text("Walking corner by corner with CornerCue").font(.system(size: 26, weight: .medium)).opacity(0.85)
        }
        .padding(48)
        .frame(width: 1080, height: 1080, alignment: .topLeading)
        .foregroundStyle(Self.yellow)
        .background(Color.black)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 44, weight: .black)).lineLimit(1).minimumScaleFactor(0.5)
            Text(label).font(.system(size: 22, weight: .bold)).tracking(2)
        }
    }
}

enum ShareCard {
    /// Renders the card to an image, with an optional route map.
    @MainActor
    static func render(walk: WalkRecord?, log: WalkLog, newBadges: [Badge]? = nil) async -> UIImage? {
        var map: UIImage?
        if let walk, UserDefaults.standard.object(forKey: "shareMap") as? Bool ?? true {
            map = await mapImage(walk.coords)
        }
        let badges = newBadges ?? Array(log.earned().reversed())
        let view = ShareCardView(walk: walk, totalMiles: log.totalMiles, walks: log.walks.count,
                                 weekMiles: log.weekMiles, badges: badges, map: map)
        let r = ImageRenderer(content: view)
        r.scale = 1
        return r.uiImage
    }

    /// Words for the post, which also describe the image for people using screen readers.
    @MainActor
    static func caption(walk: WalkRecord?, log: WalkLog) -> String {
        var s: String
        if let w = walk {
            s = "I walked \(WalkLog.milesPhrase(w.miles)) in \(WalkLog.durationPhrase(w.duration)) with CornerCue, approaching \(w.corners) corner\(w.corners == 1 ? "" : "s")"
            s += w.destination.map { " on my way to \($0)." } ?? "."
        } else {
            s = "I've walked \(WalkLog.milesPhrase(log.totalMiles)) on \(log.walks.count) walks with CornerCue."
        }
        if let b = log.earned().last { s += " Latest badge: \(b.title)." }
        s += " #CornerCue #BlindWalking #Accessibility"
        return s
    }

    /// Dark map with the route in yellow. The first and last 150 meters are cut off so home isn't shown.
    static func mapImage(_ coords: [CLLocationCoordinate2D]) async -> UIImage? {
        let trimmed = trim(coords, meters: 150)
        guard trimmed.count >= 2 else { return nil }
        let lats = trimmed.map(\.latitude), lons = trimmed.map(\.longitude)
        let center = CLLocationCoordinate2D(latitude: (lats.min()! + lats.max()!) / 2, longitude: (lons.min()! + lons.max()!) / 2)
        let size = CGSize(width: 984, height: 380)
        var span = MKCoordinateSpan(latitudeDelta: max(0.002, (lats.max()! - lats.min()!) * 1.4),
                                    longitudeDelta: max(0.002, (lons.max()! - lons.min()!) * 1.4))
        // Keep the card's wide shape.
        let k = cos(center.latitude * .pi / 180)
        let aspect = Double(size.width / size.height)
        if span.longitudeDelta * k < span.latitudeDelta * aspect { span.longitudeDelta = span.latitudeDelta * aspect / k }
        else { span.latitudeDelta = span.longitudeDelta * k / aspect }
        let opts = MKMapSnapshotter.Options()
        opts.region = MKCoordinateRegion(center: center, span: span)
        opts.size = size
        opts.scale = 1
        opts.preferredConfiguration = MKStandardMapConfiguration(emphasisStyle: .muted)
        opts.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        guard let snap = try? await MKMapSnapshotter(options: opts).start() else { return nil }
        return UIGraphicsImageRenderer(size: size).image { ctx in
            snap.image.draw(at: .zero)
            let path = UIBezierPath()
            for (i, c) in trimmed.enumerated() {
                let p = snap.point(for: c)
                i == 0 ? path.move(to: p) : path.addLine(to: p)
            }
            path.lineWidth = 12; path.lineCapStyle = .round; path.lineJoinStyle = .round
            UIColor(red: 1, green: 0.83, blue: 0, alpha: 1).setStroke()
            path.stroke()
        }
    }

    static func trim(_ c: [CLLocationCoordinate2D], meters: Double) -> [CLLocationCoordinate2D] {
        guard c.count >= 2 else { return [] }
        var total = 0.0
        for i in 1..<c.count { total += Geo.flatDistance(c[i - 1], c[i]) }
        guard total > meters * 2 + 50 else { return [] }   // too short to show without revealing the ends
        var out: [CLLocationCoordinate2D] = []
        var along = 0.0
        for i in 0..<c.count {
            if i > 0 { along += Geo.flatDistance(c[i - 1], c[i]) }
            if along >= meters && along <= total - meters { out.append(c[i]) }
        }
        return out
    }
}
