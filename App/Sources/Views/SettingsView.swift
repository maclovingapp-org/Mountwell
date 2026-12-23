import MountwellCore
import SwiftUI

/// Settings, in the app's own look.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    private static let cacheOptions: [(Int64, String)] = [
        (2_000_000_000, "2 GB"), (5_000_000_000, "5 GB"), (10_000_000_000, "10 GB"),
        (25_000_000_000, "25 GB"), (50_000_000_000, "50 GB"), (100_000_000_000, "100 GB"),
    ]
    private static let intervalOptions: [(TimeInterval, String)] = [(60, "1 minute"), (300, "5 minutes"), (900, "15 minutes")]

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: DS.Space.l) {
            section("Downloaded files") {
                MWSegmented(options: Self.cacheOptions, selection: $model.settings.cacheLimitBytes, accessibilityLabel: "Keep downloaded files up to")
                    .onChange(of: model.settings.cacheLimitBytes) { model.saveSettings() }
                Text("When downloaded files pass this size, Mountwell removes the ones used least recently from this Mac. They stay on the server and download again when opened. Files and folders set to Keep Downloaded always stay.")
                    .mwText(.callout, DS.Palette.inkSecondary).fixedSize(horizontal: false, vertical: true)
                Text("Now: \(ByteFormat.string(model.totalCachedBytes)) downloaded.").mwText(.caption, DS.Palette.inkTertiary)
            }
            section("Checking for changes") {
                MWSegmented(options: Self.intervalOptions, selection: $model.settings.refreshInterval, accessibilityLabel: "Check folders you've opened every")
                    .onChange(of: model.settings.refreshInterval) { model.saveSettings() }
                Text("Folders you've opened recently are checked this often. A folder is also checked whenever Finder shows it.")
                    .mwText(.callout, DS.Palette.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
            section("General") {
                Toggle(isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) })) {
                    Text("Open Mountwell at login").mwText(.body)
                }
                .toggleStyle(MWSwitchStyle())
                .disabled(model.fixtureMode)
                HStack {
                    Text("Text size").mwText(.body)
                    Spacer()
                    MWSegmented(options: TextSize.allCases.map { ($0.rawValue, $0.title) }, selection: $model.settings.textSizeStep, accessibilityLabel: "Text size")
                        .onChange(of: model.settings.textSizeStep) { model.saveSettings() }
                }
                HStack {
                    Text("Welcome").mwText(.body)
                    Spacer()
                    Button("Show the Welcome Again") { Onboarding.show(model: model) }
                        .buttonStyle(MWButtonStyle(kind: .secondary))
                }
            }
        }
        .padding(DS.Space.xl)
        .frame(width: 540, alignment: .topLeading)
        .background(DS.Palette.canvas.color)
        .environment(\.mwTextScale, TextSize(rawValue: model.settings.textSizeStep)?.scale ?? 1)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        MWCard {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                MWSectionTitle(title: title)
                content()
            }
        }
    }
}
