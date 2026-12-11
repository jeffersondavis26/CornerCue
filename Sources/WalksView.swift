import SwiftUI

/// Walk history, totals, badges, and sharing.
struct WalksView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var log: WalkLog
    @AppStorage("theme") private var themeName = Theme.standard.rawValue
    private var theme: Theme { Theme(rawValue: themeName) ?? .standard }
    @State private var sharing: ShareItem?
    @State private var deleting: WalkRecord?

    struct ShareItem: Identifiable { let id = UUID(); let walk: WalkRecord? }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section("Totals") {
                        Text("Lifetime: \(WalkLog.milesPhrase(log.totalMiles)), \(log.walks.count) walk\(log.walks.count == 1 ? "" : "s")")
                        Text("This week: \(WalkLog.milesPhrase(log.weekMiles))")
                        Text("Corners approached: \(log.totalCorners)")
                        Text("Best streak: \(log.bestStreak) day\(log.bestStreak == 1 ? "" : "s")")
                        Button("Share My Totals") { sharing = ShareItem(walk: nil) }.disabled(log.walks.isEmpty)
                    }

                    Section("Recent walks") {
                        if log.walks.isEmpty { Text("No walks yet. Press Start Walking, and your walk is logged when you stop.") }
                        ForEach(log.walks.sorted { $0.start > $1.start }.prefix(30)) { w in
                            Button { sharing = ShareItem(walk: w) } label: {
                                VStack(alignment: .leading) {
                                    Text("\(WalkLog.milesPhrase(w.miles)), \(WalkLog.durationPhrase(w.duration))").font(.headline)
                                    Text(w.start.formatted(date: .abbreviated, time: .shortened) + (w.destination.map { ", to \($0)" } ?? ""))
                                        .font(.subheadline)
                                }
                            }
                            .accessibilityHint("Double tap to share")
                            .accessibilityAction(named: "Delete") { deleting = w }
                            .swipeActions { Button("Delete", role: .destructive) { deleting = w } }
                        }
                    }

                    Section("Badges, \(log.earned().count) of \(WalkLog.all.count)") {
                        let earned = Set(log.earned().map(\.id))
                        ForEach(WalkLog.all) { b in
                            HStack(spacing: 14) {
                                Image(systemName: earned.contains(b.id) ? b.symbol : "lock.fill").font(.title2).frame(width: 36)
                                VStack(alignment: .leading) {
                                    Text(b.title).font(.headline)
                                    Text(b.detail).font(.subheadline)
                                }
                            }
                            .opacity(earned.contains(b.id) ? 1 : 0.55)
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("\(b.title), \(earned.contains(b.id) ? "earned" : "not yet earned"). \(b.detail)")
                        }
                    }
                }
                .themedRow(theme)
            }
            .themedForm(theme)
            .navigationTitle("My Walks")
            .toolbar { Button("Done") { dismiss() } }
            .sheet(item: $sharing) { ShareCardSheet(walk: $0.walk) }
            .confirmationDialog("Delete this walk?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Delete", role: .destructive) { if let w = deleting { log.delete(w) }; deleting = nil }
            }
        }
    }
}

/// Shows the card and the share button (Facebook, Instagram, X, Messages and others in the share sheet).
struct ShareCardSheet: View {
    let walk: WalkRecord?
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var log: WalkLog
    @State private var image: UIImage?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let image {
                    let caption = ShareCard.caption(walk: walk, log: log)
                    Image(uiImage: image).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel("Share card. \(caption)")
                    ShareLink(item: Image(uiImage: image), message: Text(caption),
                              preview: SharePreview("CornerCue walk", image: Image(uiImage: image))) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .font(.title2.bold()).frame(maxWidth: .infinity, minHeight: 64)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityHint("Opens the share sheet for Facebook, Instagram, X, Messages and more")
                    Text("The post text describes the picture, so blind followers know what it shows.")
                        .font(.footnote).multilineTextAlignment(.center)
                } else {
                    ProgressView("Making your card…")
                }
            }
            .padding()
            .navigationTitle("Share")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .task { image = await ShareCard.render(walk: walk, log: log) }
        }
    }
}
