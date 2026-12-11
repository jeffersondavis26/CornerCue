import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("theme") private var themeName = Theme.standard.rawValue
    private var theme: Theme { Theme(rawValue: themeName) ?? .standard }
    @AppStorage("vibration") private var vibration = true
    @AppStorage("chime") private var chime = true
    @AppStorage("veer") private var veer = true
    @AppStorage("driveways") private var driveways = "busy"
    @AppStorage("busStops") private var busStops = true
    @AppStorage("listen") private var listen = true
    @AppStorage("shareMap") private var shareMap = true
    @AppStorage("routeStyle") private var routeStyle = RouteStyle.safer.rawValue

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink("Safety Notice") { LegalView(asking: false) }
                } footer: {
                    Text(Legal.short)
                }
                Group {
                Section {
                    Toggle("Vibrate before each corner", isOn: $vibration)
                } header: {
                    Text("Vibration")
                } footer: {
                    Text("Works with the phone in your pocket and the screen locked.")
                }

                Section("Learn the patterns") {
                    ForEach(Cues.Pattern.allCases, id: \.self) { p in
                        Button("Play: \(p.label)") { Cues.shared.vibrate(p) }
                    }
                }

                Section {
                    Toggle("Direction chime", isOn: $chime)
                    Button("Test: chime on your left") { Cues.shared.chime(azimuth: -70, distance: 20) }
                    Button("Test: chime straight ahead") { Cues.shared.chime(azimuth: 0, distance: 20) }
                    Button("Test: chime on your right") { Cues.shared.chime(azimuth: 70, distance: 20) }
                } header: {
                    Text("Headphones")
                } footer: {
                    Text("With AirPods or other headphones, a chime plays from the direction of the corner before it is announced.")
                }

                Section {
                    Picker("Route style", selection: $routeStyle) {
                        ForEach(RouteStyle.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Directions")
                } footer: {
                    Text("Prefer signals and crosswalks avoids crossing busy roads without traffic signals, even if the walk is a little longer.")
                }

                Section {
                    Toggle("Show route map on share cards", isOn: $shareMap)
                } header: {
                    Text("Sharing")
                } footer: {
                    Text("The first and last 500 feet of the route are always left off the map, so your home isn't shown. Short walks show no map.")
                }

                Section("Along the way") {
                    Toggle("Veer alerts while crossing", isOn: $veer)
                    Text("While you cross a street, says \"Drifting left\" or \"Drifting right\" if you angle away from the other side. Uses your walking direction from GPS, so it works best walking steadily.")
                        .font(.footnote)
                    Picker("Driveway alerts", selection: $driveways) {
                        Text("Off").tag("off")
                        Text("Parking lots and alleys").tag("busy")
                        Text("All driveways").tag("all")
                    }
                    Toggle("Bus stops", isOn: $busStops)
                }
                Section {
                    Toggle("Listen for traffic", isOn: $listen)
                } header: {
                    Text("Microphone")
                } footer: {
                    Text("While walking, the microphone listens for cars, sirens and trains, and each corner announcement says how much traffic it hears. Sound is analyzed on the phone and never recorded or sent anywhere. Quiet cars, such as electric cars, may not be heard. Takes effect next time you start walking.")
                }
                }
                .themedRow(theme)
            }
            .themedForm(theme)
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
