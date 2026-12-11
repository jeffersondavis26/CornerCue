import AppIntents
import CoreLocation

/// A saved place, for Siri.
struct PlaceEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Place"
    static let defaultQuery = PlaceQuery()
    let id: UUID
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
    init(_ p: Place) { id = p.id; name = p.name }
}

struct PlaceQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [UUID]) async throws -> [PlaceEntity] {
        AppModel.shared.places.places.filter { identifiers.contains($0.id) }.map(PlaceEntity.init)
    }
    @MainActor func entities(matching string: String) async throws -> [PlaceEntity] {
        let q = PlaceStore.normalize(string)
        return AppModel.shared.places.places.filter { PlaceStore.normalize($0.name).contains(q) }.map(PlaceEntity.init)
    }
    @MainActor func suggestedEntities() async throws -> [PlaceEntity] {
        AppModel.shared.places.places.map(PlaceEntity.init)
    }
}

struct TakeMeToIntent: AppIntent {
    static let title: LocalizedStringResource = "Take Me To a Place"
    static let description = IntentDescription("Walking directions to a saved place, corner by corner.")
    static let openAppWhenRun = true

    @Parameter(title: "Place", requestValueDialog: "Which place?")
    var place: PlaceEntity

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let p = AppModel.shared.places.places.first(where: { $0.id == place.id }) else {
            return .result(dialog: "I couldn't find that place.")
        }
        AppModel.shared.session.navigate(to: p)
        return .result(dialog: "Starting directions to \(p.name).")
    }
}

struct TakeMeHomeIntent: AppIntent {
    static let title: LocalizedStringResource = "Take Me Home"
    static let description = IntentDescription("Walking directions to the place you saved as Home.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let p = AppModel.shared.places.find("home") else {
            return .result(dialog: "You haven't saved Home yet. At home, open CornerCue and say: save this place as home.")
        }
        AppModel.shared.session.navigate(to: p)
        return .result(dialog: "Starting directions home.")
    }
}

struct SaveThisPlaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Save This Place"
    static let description = IntentDescription("Saves where you are standing under a name.")
    static let openAppWhenRun = true

    @Parameter(title: "Name", requestValueDialog: "What should I call this place?")
    var name: String

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let result = await AppModel.shared.saveHere(as: name)
        return .result(dialog: "\(result)")
    }
}

struct StopDirectionsIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Directions"
    static let openAppWhenRun = false

    @MainActor func perform() async throws -> some IntentResult {
        AppModel.shared.session.stopDirections()
        return .result()
    }
}

struct WhereAmIIntent: AppIntent {
    static let title: LocalizedStringResource = "Where Am I"
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        if !AppModel.shared.session.isWalking { AppModel.shared.session.start() }
        try? await Task.sleep(for: .seconds(3))
        AppModel.shared.session.whereAmI()
        return .result()
    }
}

struct ShareLocationIntent: AppIntent {
    static let title: LocalizedStringResource = "Share My Location"
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        AppModel.shared.share.shareLocation()
        return .result()
    }
}

struct CornerCueShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TakeMeHomeIntent(), phrases: [
            "Take me home with \(.applicationName)",
            "\(.applicationName) take me home",
            "Walk me home with \(.applicationName)",
        ], shortTitle: "Take Me Home", systemImageName: "house")
        AppShortcut(intent: TakeMeToIntent(), phrases: [
            "Take me to \(\.$place) with \(.applicationName)",
            "\(.applicationName) take me to \(\.$place)",
            "Directions to \(\.$place) in \(.applicationName)",
            "Take me to a place with \(.applicationName)",
        ], shortTitle: "Take Me To", systemImageName: "figure.walk")
        AppShortcut(intent: SaveThisPlaceIntent(), phrases: [
            "Save this place in \(.applicationName)",
            "\(.applicationName) save this place",
        ], shortTitle: "Save This Place", systemImageName: "mappin")
        AppShortcut(intent: StopDirectionsIntent(), phrases: [
            "Stop directions in \(.applicationName)",
            "\(.applicationName) stop directions",
        ], shortTitle: "Stop Directions", systemImageName: "xmark")
        AppShortcut(intent: WhereAmIIntent(), phrases: [
            "Where am I with \(.applicationName)",
            "\(.applicationName) where am I",
        ], shortTitle: "Where Am I", systemImageName: "location")
        AppShortcut(intent: ShareLocationIntent(), phrases: [
            "Share my location with \(.applicationName)",
            "Send my location with \(.applicationName)",
        ], shortTitle: "Share My Location", systemImageName: "square.and.arrow.up")
    }
}
