import CoreLocation
import Foundation

/// Shared app state, so Siri shortcuts and the screen use the same walk session and places.
@MainActor
final class AppModel {
    static let shared = AppModel()
    let session = WalkSession()
    let areas = AreaStore()
    let places = PlaceStore()
    let log = WalkLog()
    let camera = CameraAssist()
    let share = ShareCenter()

    private init() {
        session.store = areas; session.log = log
        Task { await areas.upgradeIfNeeded() }
    }

    /// Current position: from the walk if running, else a quick fix.
    func currentCoordinate() async -> CLLocationCoordinate2D? {
        if let l = session.location, Date().timeIntervalSince(l.timestamp) < 30, l.horizontalAccuracy <= 30 { return l.coordinate }
        let manager = CLLocationManager()
        manager.requestWhenInUseAuthorization()
        let deadline = Date().addingTimeInterval(15)
        var best: CLLocation?
        do {
            for try await update in CLLocationUpdate.liveUpdates() {
                if let l = update.location {
                    if best == nil || l.horizontalAccuracy < best!.horizontalAccuracy { best = l }
                    if l.horizontalAccuracy <= 20 { break }
                }
                if Date() > deadline { break }
            }
        } catch {}
        return best?.coordinate
    }

    /// Saves where you are standing under a name, and says so.
    func saveHere(as name: String) async -> String {
        guard let c = await currentCoordinate() else { return "I couldn't find your location." }
        var address: String?
        if let pm = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.latitude, longitude: c.longitude)).first {
            address = [pm.subThoroughfare, pm.thoroughfare].compactMap { $0 }.joined(separator: " ")
        }
        let p = places.add(name: name, coord: c, address: address)
        return "Saved \(p.name)" + (address.map { $0.isEmpty ? "." : ", near \($0)." } ?? ".")
    }
}
