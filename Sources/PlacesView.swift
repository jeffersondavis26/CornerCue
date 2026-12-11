import MapKit
import SwiftUI

/// Saved places: get directions, save where you are, or add one by address or name.
struct PlacesView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var places: PlaceStore
    @EnvironmentObject var session: WalkSession
    @AppStorage("theme") private var themeName = Theme.standard.rawValue
    private var theme: Theme { Theme(rawValue: themeName) ?? .standard }

    @State private var naming = false
    @State private var newName = ""
    @State private var saving = false
    @State private var showSearch = false
    @State private var renaming: Place?
    @State private var renameText = ""
    @State private var deleting: Place?

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        Button(saving ? "Finding your location…" : "Save Where I Am") {
                            newName = places.find("home") == nil ? "Home" : ""
                            naming = true
                        }
                        .disabled(saving)
                        Button("Add by Address or Name") { showSearch = true }
                    } footer: {
                        Text("Tip: say \"Hey Siri, take me home with CornerCue\", or use the Speak button.")
                    }

                    Section(places.places.isEmpty ? "No saved places yet" : "Saved places") {
                        ForEach(places.places) { p in
                            Button {
                                session.navigate(to: p)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(p.name).font(.headline)
                                    if let a = p.address, !a.isEmpty { Text(a).font(.subheadline) }
                                }
                            }
                            .accessibilityLabel(label(p))
                            .accessibilityHint("Double tap for walking directions")
                            .accessibilityAction(named: "Rename") { renameText = p.name; renaming = p }
                            .accessibilityAction(named: "Delete") { deleting = p }
                            .swipeActions {
                                Button("Delete", role: .destructive) { deleting = p }
                                Button("Rename") { renameText = p.name; renaming = p }
                            }
                        }
                    }
                }
                .themedRow(theme)
            }
            .themedForm(theme)
            .navigationTitle("Places")
            .toolbar { Button("Done") { dismiss() } }
            .alert("Name this place", isPresented: $naming) {
                TextField("Name, like Home", text: $newName)
                Button("Save") { saveHere() }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $renameText)
                Button("Save") { if let p = renaming { places.rename(p, to: renameText) }; renaming = nil }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
            .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Delete", role: .destructive) { if let p = deleting { places.delete(p) }; deleting = nil }
            }
            .sheet(isPresented: $showSearch) { PlaceSearchView() }
        }
    }

    private func label(_ p: Place) -> String {
        guard let a = p.address, !a.isEmpty else { return p.name }
        return "\(p.name), \(a)"
    }

    private func saveHere() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        saving = true
        Task {
            let result = await AppModel.shared.saveHere(as: name)
            saving = false
            UIAccessibility.post(notification: .announcement, argument: result)
        }
    }
}

/// Search by address or business name with Apple's map search, then save the result.
struct PlaceSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var places: PlaceStore
    @AppStorage("theme") private var themeName = Theme.standard.rawValue
    private var theme: Theme { Theme(rawValue: themeName) ?? .standard }

    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var searching = false
    @State private var message = ""
    @State private var picked: MKMapItem?
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        TextField("Address or place name", text: $query)
                            .submitLabel(.search)
                            .onSubmit(search)
                        Button(searching ? "Searching…" : "Search", action: search).disabled(query.isEmpty || searching)
                    } footer: {
                        Text("You can dictate with the microphone key on the keyboard.")
                    }
                    if !message.isEmpty { Section { Text(message) } }
                    if !results.isEmpty {
                        Section("Results") {
                            ForEach(results, id: \.self) { item in
                                Button {
                                    picked = item
                                    name = item.name ?? ""
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(item.name ?? "Unnamed").font(.headline)
                                        Text(Self.address(item)).font(.subheadline)
                                    }
                                }
                                .accessibilityLabel("\(item.name ?? "Unnamed"), \(Self.address(item))")
                                .accessibilityHint("Double tap to save")
                            }
                        }
                    }
                }
                .themedRow(theme)
            }
            .themedForm(theme)
            .navigationTitle("Add a Place")
            .toolbar { Button("Done") { dismiss() } }
            .alert("Name this place", isPresented: Binding(get: { picked != nil }, set: { if !$0 { picked = nil } })) {
                TextField("Name", text: $name)
                Button("Save") {
                    if let item = picked {
                        let p = places.add(name: name, coord: Self.coordinate(item), address: Self.address(item))
                        UIAccessibility.post(notification: .announcement, argument: "Saved \(p.name)")
                        picked = nil
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) { picked = nil }
            }
        }
    }

    private func search() {
        guard !query.isEmpty else { return }
        searching = true
        message = ""
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = query
        if let l = AppModel.shared.session.location {
            req.region = MKCoordinateRegion(center: l.coordinate, latitudinalMeters: 20_000, longitudinalMeters: 20_000)
        }
        Task {
            let items = (try? await MKLocalSearch(request: req).start().mapItems) ?? []
            results = Array(items.prefix(10))
            searching = false
            message = items.isEmpty ? "Nothing found. Try a fuller address." : "\(results.count) results."
            UIAccessibility.post(notification: .announcement, argument: message)
        }
    }

    static func address(_ item: MKMapItem) -> String {
        if #available(iOS 26.0, *) { return item.address?.shortAddress ?? item.address?.fullAddress ?? "" }
        let pm = item.placemark
        let street = [pm.subThoroughfare, pm.thoroughfare].compactMap { $0 }.joined(separator: " ")
        return [street, pm.locality ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    static func coordinate(_ item: MKMapItem) -> CLLocationCoordinate2D {
        if #available(iOS 26.0, *) { return item.location.coordinate }
        return item.placemark.coordinate
    }
}
