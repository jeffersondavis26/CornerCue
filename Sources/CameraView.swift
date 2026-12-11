import SwiftUI

/// Camera helper screen. Big text for low vision; everything is also spoken.
struct CameraView: View {
    @ObservedObject private var camera = AppModel.shared.camera
    @AppStorage("theme") private var themeName = Theme.standard.rawValue
    private var theme: Theme { Theme(rawValue: themeName) ?? .standard }

    var body: some View {
        ScrollView {
        VStack(spacing: 16) {
            Text("Camera")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)

            Text(camera.status)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 120)
                .accessibilityHidden(true)   // already spoken

            VStack(spacing: 10) {
                ForEach(CameraMode.allCases) { m in
                    Button {
                        camera.mode = m
                        AppModel.shared.session.say(m.name, interrupt: true)
                    } label: {
                        HStack {
                            Text(m.name).font(.title3.bold()).fixedSize(horizontal: false, vertical: true).padding(.vertical, 8)
                            Spacer()
                            if m == camera.mode { Image(systemName: "checkmark").font(.title3.bold()) }
                        }
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity, minHeight: 54)
                    }
                    .buttonStyle(ThemedButtonStyle(theme: theme))
                    .accessibilityAddTraits(m == camera.mode ? .isSelected : [])
                }
            }

            Button { camera.stop() } label: {
                Text("Stop Camera").font(.title.bold()).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, minHeight: 100)
            }
            .buttonStyle(ThemedButtonStyle(theme: theme, fill: .red))

            Text("The camera can miss things or be wrong. It never tells you when it is safe to cross.")
                .font(.footnote)
                .multilineTextAlignment(.center)
        }
        .padding()
        }
        .foregroundStyle(theme.foreground)
        .background(theme.background.ignoresSafeArea())
        .preferredColorScheme(theme.colorScheme)
        .accessibilityAction(.magicTap) { camera.stop() }
    }
}
