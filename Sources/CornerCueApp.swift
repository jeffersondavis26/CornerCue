import SwiftUI

@main
struct CornerCueApp: App {
    @ObservedObject private var session = AppModel.shared.session
    @ObservedObject private var store = AppModel.shared.areas
    @ObservedObject private var places = AppModel.shared.places
    @ObservedObject private var log = AppModel.shared.log

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .environmentObject(store)
                .environmentObject(places)
                .environmentObject(log)
        }
    }
}

/// Shows the safety notice until it is agreed to, then the app.
struct RootView: View {
    @AppStorage("legalAccepted") private var accepted = 0
    var body: some View {
        if accepted >= Legal.version { ContentView() } else { LegalView(asking: true) }
    }
}

struct ContentView: View {
    @EnvironmentObject var session: WalkSession
    @EnvironmentObject var store: AreaStore
    @AppStorage("theme") private var themeName = Theme.standard.rawValue
    @State private var showAreas = false
    @State private var showSettings = false
    @State private var showColors = false
    @State private var showPlaces = false
    @State private var showWalks = false
    @ObservedObject private var camera = AppModel.shared.camera
    @ObservedObject private var share = AppModel.shared.share
    @StateObject private var voice = VoiceCommands()

    @Environment(\.dynamicTypeSize) private var typeSize
    private var theme: Theme { Theme(rawValue: themeName) ?? .standard }
    /// With large text, buttons go one per row so their words fit.
    private var row: AnyLayout { typeSize >= .xxLarge ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(spacing: 16)) }

    var body: some View {
        ScrollView {
        VStack(spacing: 18) {
            Text("CornerCue")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)

            Button(action: session.toggle) {
                Text(session.isWalking ? "Stop Walking" : "Start Walking")
                    .font(.title.bold())
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
            .buttonStyle(ThemedButtonStyle(theme: theme, fill: session.isWalking ? .red : .green))

            row {
                bigButton("What's Ahead", height: 70, action: session.whatsAhead)
                bigButton("Repeat", height: 70, action: session.repeatLast)
            }

            if let r = session.route {
                row {
                    bigButton("Next Step", height: 60, action: session.routeStatus)
                        .accessibilityHint("Distance left and the next instruction")
                    bigButton("Stop Directions", height: 60, action: session.stopDirections)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Directions to \(r.destination.name)")
            }

            row {
                bigButton("Places", height: 60) { showPlaces = true }
                    .accessibilityHint("Saved places like home. Get directions or save where you are.")
                bigButton(voice.isListening ? "Listening…" : "Speak", height: 60) { voice.listen() }
                    .accessibilityHint("Say a command, like take me home")
            }

            row {
                bigButton("Camera", height: 60) { camera.start() }
                    .accessibilityHint("Describes walk signals, crosswalks, signs, cars and obstacles in front of you")
                bigButton("My Walks", height: 60) { showWalks = true }
                    .accessibilityHint("Distance log, badges, and sharing")
            }
            row {
                bigButton("Settings", height: 60) { showSettings = true }
                bigButton("Colors", height: 60) { showColors = true }
                    .accessibilityLabel("Colors, \(theme.name)")
                    .accessibilityHint("Choose high contrast colors")
            }
            row {
                bigButton("Saved Areas (\(store.chosenAreas.count))", height: 60) { showAreas = true }
                    .accessibilityLabel("Saved areas, \(store.chosenAreas.count) saved")
                bigButton("Share Location", height: 60) { share.shareLocation() }
                    .accessibilityHint("Makes a message with where you are and where you're going, for you to send")
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(session.status).font(.body)
                if let s = session.currentStreet { Text("On \(s)").font(.headline) }
                if !session.lastAnnouncement.isEmpty {
                    Text(session.lastAnnouncement).font(.body)
                        .accessibilityLabel("Last announcement: \(session.lastAnnouncement)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            #if DEBUG
            if !UserDefaults.standard.bool(forKey: "screenshots") {
                Text(session.debugText).font(.caption.monospaced())
            }
            #endif

            Text("CornerCue gives information only. It will not tell you when to cross. That decision is always yours. Map data © OpenStreetMap contributors.")
                .font(.footnote)
                .opacity(theme.isStandard ? 0.6 : 1)
        }
        .padding()
        }
        .foregroundStyle(theme.foreground)
        .background(theme.background.ignoresSafeArea())
        .preferredColorScheme(theme.colorScheme)
        .sheet(isPresented: $showAreas) { AreasView() }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showColors) { ColorsView() }
        .sheet(isPresented: $showPlaces) { PlacesView() }
        .sheet(isPresented: $showWalks) { WalksView() }
        .sheet(item: $share.item) { ActivityView(text: $0.text) }
        .fullScreenCover(isPresented: Binding(get: { camera.running }, set: { if !$0 { camera.stop() } })) { CameraView() }
    }

    private func bigButton(_ title: String, height: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.title3.bold())
                .multilineTextAlignment(.center)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: height)
        }
        .buttonStyle(ThemedButtonStyle(theme: theme))
    }
}

/// Pick a color theme. Each choice is shown in its own colors.
struct ColorsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("theme") private var themeName = Theme.standard.rawValue
    private var theme: Theme { Theme(rawValue: themeName) ?? .standard }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    ForEach(Theme.allCases) { t in
                        Button {
                            themeName = t.rawValue
                            UIAccessibility.post(notification: .announcement, argument: "\(t.name) selected")
                        } label: {
                            HStack {
                                Text(t.name).font(.title2.bold())
                                Spacer()
                                if t == theme { Image(systemName: "checkmark").font(.title2.bold()) }
                            }
                            .padding(.horizontal, 20)
                            .frame(maxWidth: .infinity, minHeight: 70)
                            .foregroundStyle(t.isStandard ? Color.primary : t.foreground)
                            .background(RoundedRectangle(cornerRadius: 16).fill(t.isStandard ? Color(.secondarySystemBackground) : t.background))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(t == theme ? theme.foreground : Color.gray, lineWidth: t == theme ? 5 : 2))
                        }
                        .accessibilityLabel(t.name)
                        .accessibilityAddTraits(t == theme ? .isSelected : [])
                    }
                }
                .padding()
            }
            .navigationTitle("Colors")
            .toolbar { Button("Done") { dismiss() } }
            .foregroundStyle(theme.foreground)
            .background(theme.background.ignoresSafeArea())
            .preferredColorScheme(theme.colorScheme)
        }
    }
}
