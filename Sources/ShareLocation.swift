import CoreLocation
import SwiftUI
import UIKit

/// Builds a "here's where I am" message for the person to send. Nothing is sent automatically.
@MainActor
final class ShareCenter: ObservableObject {
    struct Item: Identifiable { let id = UUID(); let text: String }
    @Published var item: Item?

    func shareLocation() {
        Task {
            let model = AppModel.shared
            let s = model.session
            s.say("Getting your location.", interrupt: true)
            guard let c = await model.currentCoordinate() else { return s.say("I couldn't find your location.", interrupt: true) }
            var lines = ["I'm walking with CornerCue."]
            var place: String?
            if let x = s.intersections.min(by: { Geo.distance($0.coord, c) < Geo.distance($1.coord, c) }), Geo.distance(x.coord, c) < 60 {
                let names = Describer.orderedUnique(x.legs.compactMap(\.name))
                if names.count >= 2 { place = "near \(Describer.list(Array(names.prefix(2))))" }
            }
            if place == nil, let pm = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.latitude, longitude: c.longitude)).first {
                let addr = [pm.subThoroughfare, pm.thoroughfare].compactMap { $0 }.joined(separator: " ")
                if !addr.isEmpty { place = "near \(addr)" }
            }
            if let place { lines.append("I'm \(place).") }
            lines.append(String(format: "Map: https://maps.apple.com/?ll=%.6f,%.6f&q=My%%20location", c.latitude, c.longitude))
            if let (name, meters) = s.routeRemaining() {
                let minutes = max(1, Int((meters / 1.2 / 60).rounded()))
                lines.append("Heading to \(name), \(Router.distancePhrase(meters)) away, about \(minutes) minute\(minutes == 1 ? "" : "s").")
            }
            item = Item(text: lines.joined(separator: " "))
        }
    }
}

/// The system share sheet (Messages, Mail, WhatsApp...).
struct ActivityView: UIViewControllerRepresentable {
    let text: String
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
