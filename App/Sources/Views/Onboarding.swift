import MaclovingOnboarding
import MountwellCore
import SwiftUI

/// First-run onboarding, built with the shared Macloving template and styled to Mountwell's look.
/// Three pages: what Mountwell does, where it shows up in Finder (and the one switch to check), how to start.
@MainActor
enum Onboarding {
    static var style: OnboardingStyle {
        var style = OnboardingStyle()
        style.titleFont = Font(DS.nsFont(.display, scale: 1.15))
        style.messageFont = Font(DS.nsFont(.body, scale: 1.1))
        style.itemTitleFont = Font(DS.nsFont(.headline))
        style.bodyFont = Font(DS.nsFont(.body))
        style.noteFont = Font(DS.nsFont(.callout))
        style.keyFont = Font(DS.nsFont(.title))
        style.primaryText = DS.Palette.ink.color
        style.secondaryText = DS.Palette.inkSecondary.color
        style.accent = DS.Palette.forest.color
        style.groupBackground = DS.Palette.surface.color
        style.separator = DS.Palette.hairline.color
        style.cornerRadius = DS.Radius.card
        style.background = AnyView(DS.Palette.canvas.color)
        style.primaryButton = OnboardingButtonStyle(MWButtonStyle(kind: .primary))
        style.secondaryButton = OnboardingButtonStyle(MWButtonStyle(kind: .secondary))
        return style
    }

    @OnboardingBuilder
    static func pages(model: AppModel) -> [OnboardingPage] {
        OnboardingPage.welcome(
            title: "Welcome to Mountwell",
            message: "Mountwell puts S3 buckets, SFTP servers and WebDAV shares in Finder. Files download when you open them, and your changes upload when you save."
        ) {
            OnboardingCardIllustration()
        }
        OnboardingPage.custom(
            id: "finder",
            title: "Find it in Finder",
            message: "Each connection becomes a location in Finder's sidebar, under Locations."
        ) {
            FinderStepView().environment(model)
        }
        OnboardingPage.done(
            title: "Add your first connection",
            message: "Mountwell lives in the menu bar. Open it there to see transfers, try again after a problem, or pause a connection.",
            finishTitle: "Add a Connection"
        ) {
            OnboardingPanelIllustration()
        }
    }

    static func showIfNeeded(model: AppModel, openConnections: @escaping () -> Void) {
        MaclovingOnboarding.showIfNeeded(style: style, pages: { pages(model: model) }) { outcome in
            if outcome == .completed { addFirst(model: model, openConnections: openConnections) }
        }
    }

    static func show(model: AppModel, openConnections: (() -> Void)? = nil) {
        MaclovingOnboarding.show(style: style, pages: { pages(model: model) }) { outcome in
            if outcome == .completed, let openConnections { addFirst(model: model, openConnections: openConnections) }
        }
    }

    private static func addFirst(model: AppModel, openConnections: () -> Void) {
        openConnections()
        if model.connections.isEmpty { model.editor = .init(existing: nil, kind: .s3) }
    }
}

/// The one thing to check: the Finder extension is allowed. Live status, and the button to the right pane.
private struct FinderStepView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            row(glyph: .finder, title: "Open files from the sidebar",
                detail: "Files show with a cloud badge until you open them. Opening one downloads it; saving uploads your change.")
            row(glyph: .pin, title: "Keep what you need offline",
                detail: "Control-click a file or folder and choose Keep Downloaded. Remove Download frees the space again.")
            HStack(alignment: .center, spacing: DS.Space.m) {
                TrailMarker(state: statusState, size: 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mountwell in Finder: \(statusText)").mwText(.bodyStrong)
                    Text("macOS can ask once to allow Mountwell's Finder extension. If a location doesn't appear, turn Mountwell on under File Providers.")
                        .mwText(.callout, DS.Palette.inkSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: DS.Space.s)
                Button("Open System Settings") { model.openFinderSettings() }
                    .buttonStyle(MWButtonStyle(kind: .secondary))
            }
            .padding(DS.Space.m)
            .background(DS.Palette.surface.color, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(DS.Palette.hairline.color))
            .accessibilityElement(children: .contain)
        }
        .task {
            // The status updates by itself while the page is open.
            while !Task.isCancelled {
                await model.refreshFinderStates()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var statusState: ConnectionStatus.State {
        if model.finderEnabled.isEmpty { return .paused }
        return model.finderEnabled.values.contains(false) ? .blocked : .clear
    }

    private var statusText: String {
        if model.finderEnabled.isEmpty { return "shows after you add a connection" }
        return model.finderEnabled.values.contains(false) ? "turned off" : "on"
    }

    private func row(glyph: Glyph, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            GlyphView(glyph, size: 18, tone: DS.Palette.forest).frame(width: 28, height: 28)
                .background(DS.Palette.sage.color.opacity(0.55), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).mwText(.headline)
                Text(detail).mwText(.callout, DS.Palette.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A live piece of the real interface: a trail card with sample content.
private struct OnboardingCardIllustration: View {
    var body: some View {
        let sample = ConnectionConfig(id: UUID(uuidString: "6F1C2A10-1D3B-4C55-8E21-0A9B7C6D5E41")!, name: "Studio Archive", kind: .s3,
                                      address: "https://s3.eu-central-1.example-storage.com", username: "", bucket: "studio-archive")
        let status = ConnectionStatus(state: .clear, lastSyncedAt: Date().addingTimeInterval(-60), cachedBytes: 3_400_000_000)
        TrailCard(config: sample, status: status, selected: true) {}
            .frame(width: 320)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A piece of the menu bar panel with sample transfers.
private struct OnboardingPanelIllustration: View {
    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                TrailMarker(state: .working, size: 10)
                Text("Home NAS").mwText(.bodyStrong)
                Spacer()
                Text("Uploading 1 file").mwText(.caption, DS.Palette.inkSecondary)
            }
            ActivityRow(activity: .init(id: "x", kind: .upload, name: "Holiday photos.zip", bytesDone: 410_000_000, bytesTotal: 640_000_000), compact: true)
        }
        .padding(DS.Space.m)
        .frame(width: 320)
        .background(DS.Palette.surface.color, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(DS.Palette.hairline.color))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
