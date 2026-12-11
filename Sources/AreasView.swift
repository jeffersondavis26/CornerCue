import CoreLocation
import SwiftUI

/// Download neighborhoods ahead of time so walking never waits on the map server.
struct AreasView: View {
    @EnvironmentObject var store: AreaStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("theme") private var themeName = Theme.standard.rawValue
    private var theme: Theme { Theme(rawValue: themeName) ?? .standard }
    @State private var radiusMiles = 1.0
    @State private var address = ""
    @State private var message = ""
    @State private var pendingDelete: SavedArea?

    private let sizes: [(String, Double)] = [("Half mile", 0.5), ("1 mile", 1), ("2 miles", 2)]

    var body: some View {
        NavigationStack {
            Form {
                Group {
                Section {
                    Picker("Area size", selection: $radiusMiles) {
                        ForEach(sizes, id: \.1) { Text($0.0).tag($0.1) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Area size, distance around the center")
                    Button("Download Area Around Me") { Task { await downloadAroundMe() } }
                        .font(.headline)
                } header: {
                    Text("New area")
                } footer: {
                    Text("Bigger areas take longer to download. 1 mile covers most neighborhoods.")
                }
                .disabled(store.downloading != nil)

                Section("Or by address") {
                    TextField("Address, place or city", text: $address)
                        .textContentType(.fullStreetAddress)
                        .submitLabel(.search)
                        .onSubmit { Task { await downloadAddress() } }
                    Button("Download Area Around Address") { Task { await downloadAddress() } }
                        .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .disabled(store.downloading != nil)

                if !message.isEmpty || store.downloading != nil {
                    Section {
                        if let name = store.downloading {
                            HStack {
                                ProgressView()
                                Text("Downloading \(name). This can take a minute.")
                            }
                            .accessibilityElement(children: .combine)
                        }
                        if !message.isEmpty { Text(message) }
                    }
                }

                Section("Saved areas") {
                    if store.chosenAreas.isEmpty {
                        Text("No saved areas yet.")
                    }
                    ForEach(store.chosenAreas) { a in
                        VStack(alignment: .leading) {
                            Text(a.name).font(.headline)
                            Text("\(a.radiusPhrase) around, saved \(a.date.formatted(date: .abbreviated, time: .omitted))")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAction(named: "Delete") { pendingDelete = a }
                        .swipeActions { Button("Delete", role: .destructive) { pendingDelete = a } }
                    }
                }

                Section {
                    Text(store.cachedAreas.isEmpty ? "None yet." :
                         "\(store.cachedAreas.count) places, \(ByteCountFormatter.string(fromByteCount: Int64(store.cachedAreas.map(\.bytes).reduce(0, +)), countStyle: .file)).")
                    if !store.cachedAreas.isEmpty {
                        Button("Clear Cached Places", role: .destructive) { store.clearCache(); announce("Cached places cleared.") }
                    }
                } header: {
                    Text("Cached while walking")
                } footer: {
                    Text("When you walk outside your saved areas, CornerCue keeps the streets it downloads. Kept for 60 days, up to 40 places.")
                }
                }
                .themedRow(theme)
            }
            .themedForm(theme)
            .navigationTitle("Saved Areas")
            .toolbar { Button("Done") { dismiss() } }
            .confirmationDialog("Delete \(pendingDelete?.name ?? "area")?", isPresented: Binding(
                get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    if let a = pendingDelete { store.delete(a); announce("Deleted \(a.name).") }
                    pendingDelete = nil
                }
            }
        }
    }

    private func downloadAroundMe() async {
        CLLocationManager().requestWhenInUseAuthorization()
        announce("Finding your location.")
        guard let loc = await currentLocation() else {
            announce("Couldn't find your location. Check that location access is on for CornerCue.")
            return
        }
        let name = await placeName(loc) ?? "Area around me"
        await download(name: name, center: loc.coordinate)
    }

    private func downloadAddress() async {
        let text = address.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        announce("Looking up \(text).")
        guard let place = try? await CLGeocoder().geocodeAddressString(text).first, let loc = place.location else {
            announce("Couldn't find that address. Try adding the city.")
            return
        }
        let name = [place.name, place.locality].compactMap { $0 }.joined(separator: ", ")
        await download(name: name.isEmpty ? text : name, center: loc.coordinate)
        address = ""
    }

    private func download(name: String, center: CLLocationCoordinate2D) async {
        announce("Downloading \(name). This can take a minute.")
        // The free servers are often busy for a minute or two, so keep trying with growing waits.
        let waits = [0, 15, 30, 60]
        for (attempt, wait) in waits.enumerated() {
            if wait > 0 {
                announce("Map server busy. Trying again in \(wait) seconds. Attempt \(attempt + 1) of \(waits.count).")
                try? await Task.sleep(for: .seconds(wait))
            }
            do {
                _ = try await store.download(name: name, center: center, radius: radiusMiles * 1609.34)
                announce("Saved \(name). It's ready to use, even with a weak connection.")
                return
            } catch {}
        }
        announce("Download failed. The free map server is busy. Try again later, or pick a smaller size.")
    }

    private func currentLocation() async -> CLLocation? {
        do {
            for try await update in CLLocationUpdate.liveUpdates() {
                if let loc = update.location, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy < 100 { return loc }
            }
        } catch {}
        return nil
    }

    private func placeName(_ loc: CLLocation) async -> String? {
        guard let p = try? await CLGeocoder().reverseGeocodeLocation(loc).first else { return nil }
        let parts = [p.subLocality ?? p.thoroughfare, p.locality].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func announce(_ text: String) {
        message = text
        UIAccessibility.post(notification: .announcement, argument: text)
    }
}
