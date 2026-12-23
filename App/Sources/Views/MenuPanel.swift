import MountwellCore
import SwiftUI

/// The menu bar panel: each connection's state, what's moving, problems with a retry, and pause.
struct MenuPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(DS.Palette.hairline.color).frame(height: 1)
            if model.connections.isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    Text("No connections yet").mwText(.headline)
                    Text("Add a bucket, a server or a share and it appears in Finder.").mwText(.callout, DS.Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { open(add: true) } label: { MWLabel("Add Connection", glyph: .plus, tone: DS.Palette.onForest) }
                        .buttonStyle(MWButtonStyle(kind: .primary))
                }
                .padding(DS.Space.l)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.connections) { config in
                            PanelRow(config: config, status: model.status(for: config.id))
                            if config.id != model.connections.last?.id {
                                Rectangle().fill(DS.Palette.hairline.color).frame(height: 1).padding(.leading, 38)
                            }
                        }
                    }
                }
                .frame(maxHeight: 380)
                .fixedSize(horizontal: false, vertical: true)
            }
            Rectangle().fill(DS.Palette.hairline.color).frame(height: 1)
            footer
        }
        .frame(width: DS.Size.panelWidth)
        .background(DS.Palette.canvas.color)
        .environment(\.mwTextScale, TextSize(rawValue: model.settings.textSizeStep)?.scale ?? 1)
    }

    private var header: some View {
        HStack(spacing: DS.Space.s + 2) {
            TrailMarker(state: model.overallState, size: 12)
            VStack(alignment: .leading, spacing: 1) {
                Text("Mountwell").mwText(.headline)
                Text(overallText).mwText(.caption, DS.Palette.inkSecondary)
            }
            Spacer()
            Text("\(ByteFormat.string(model.totalCachedBytes)) on this Mac").mwText(.caption, DS.Palette.inkTertiary)
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.m)
        .accessibilityElement(children: .combine)
    }

    private var overallText: String {
        let statuses = model.connections.map { model.status(for: $0.id) }
        let blocked = statuses.filter { $0.state == .blocked }.count
        let transfers = statuses.reduce(0) { $0 + $1.activities.filter { $0.kind == .upload || $0.kind == .download }.count }
        if blocked > 0 { return blocked == 1 ? "1 connection needs attention" : "\(blocked) connections need attention" }
        if transfers > 0 { return transfers == 1 ? "1 transfer in progress" : "\(transfers) transfers in progress" }
        if model.connections.isEmpty { return "Not set up yet" }
        return "Everything is up to date"
    }

    private var footer: some View {
        HStack(spacing: DS.Space.xs) {
            Button { open(add: false) } label: { Text("Open Mountwell") }
                .buttonStyle(MWButtonStyle(kind: .quiet, compact: true))
            Spacer()
            MWIconButton(glyph: .gear, label: "Settings") {
                NSApp.activate()
                openSettings()
            }
            Button { NSApp.terminate(nil) } label: { Text("Quit") }
                .buttonStyle(MWButtonStyle(kind: .quiet, compact: true))
        }
        .padding(.horizontal, DS.Space.s)
        .padding(.vertical, DS.Space.s)
    }

    private func open(add: Bool) {
        openWindow(id: "connections")
        NSApp.activate()
        if add { model.editor = .init(existing: nil, kind: .s3) }
    }
}

private struct PanelRow: View {
    let config: ConnectionConfig
    let status: ConnectionStatus
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(alignment: .center, spacing: DS.Space.s + 2) {
                TrailMarker(state: status.state, size: 10).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(config.name).mwText(.bodyStrong).lineLimit(1)
                    Text(StatusText.short(status)).mwText(.caption, status.state == .blocked ? DS.Palette.blocked : DS.Palette.inkSecondary).lineLimit(1)
                }
                Spacer(minLength: DS.Space.xs)
                if status.problem?.retryable == true, status.state == .blocked {
                    MWIconButton(glyph: .retry, label: "Try \(config.name) again") { model.retry(config.id) }
                }
                MWIconButton(glyph: status.state == .paused ? .play : .pause,
                             label: status.state == .paused ? "Resume \(config.name)" : "Pause \(config.name)") {
                    model.togglePause(config.id)
                }
                MWIconButton(glyph: .finder, label: "Show \(config.name) in Finder") { model.showInFinder(config.id) }
            }
            if let problem = status.problem, status.state == .blocked {
                Text(problem.explanation).mwText(.caption, DS.Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 26)
            }
            ForEach(status.activities.filter { $0.kind == .upload || $0.kind == .download }.prefix(2)) { activity in
                ActivityRow(activity: activity, compact: true).padding(.leading, 26)
            }
        }
        .padding(.horizontal, DS.Space.l - 4)
        .padding(.vertical, DS.Space.s + 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(config.name), \(status.state.title)")
    }
}
