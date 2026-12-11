import SwiftUI

/// The safety notice and terms. The person must agree once before walking or using the camera.
enum Legal {
    static let version = 1
    static var accepted: Bool { UserDefaults.standard.integer(forKey: "legalAccepted") >= version }

    static let short = "CornerCue will not tell you when to cross the street. That decision is always yours."

    static let paragraphs = [
        "CornerCue will not tell you when to cross the street. Deciding when and whether to cross is always your decision, and only yours.",
        "CornerCue gives information only. Map data can be missing, out of date or wrong. GPS can be off by many feet. The camera and microphone can miss things or get them wrong. A walk signal, crosswalk, bus stop or driveway it describes may not be there, and things it does not mention may be.",
        "Always use your own orientation and mobility skills, your cane or guide dog, and your own judgment of traffic. Never use CornerCue in place of them. Stay alert, keep your hearing clear, and follow local traffic laws.",
        "CornerCue is free software provided \"as is\", without warranty of any kind. You use it at your own risk. To the fullest extent allowed by law, the developer is not liable for any injury, death, loss or damage that results from using it or relying on it.",
        "Map data © OpenStreetMap contributors, available under the Open Database License.",
    ]
}

struct LegalView: View {
    /// When true, shows the Agree button and records the agreement.
    var asking: Bool
    @AppStorage("legalAccepted") private var accepted = 0
    @AppStorage("theme") private var themeName = Theme.standard.rawValue
    @AccessibilityFocusState private var titleFocused: Bool
    private var theme: Theme { Theme(rawValue: themeName) ?? .standard }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Safety Notice")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)
                ForEach(Legal.paragraphs.indices, id: \.self) { i in
                    Text(Legal.paragraphs[i])
                        .font(i == 0 ? .title2.bold() : .body)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if asking {
                    Button {
                        accepted = Legal.version
                    } label: {
                        Text("I Understand and Agree")
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, minHeight: 80)
                    }
                    .buttonStyle(ThemedButtonStyle(theme: theme, fill: .green))
                    .accessibilityHint("Agrees that you decide when to cross, and opens CornerCue.")
                }
            }
            .padding()
        }
        .foregroundStyle(theme.foreground)
        .background(theme.background.ignoresSafeArea())
        .onAppear { titleFocused = true }
    }
}
