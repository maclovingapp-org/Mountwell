import AppKit
import MountwellCore
import SwiftUI

/// The selected connection: its map header, what it's doing, space readouts and actions.
struct ConnectionDetail: View {
    let config: ConnectionConfig
    @Environment(AppModel.self) private var model

    var body: some View {
        let status = model.status(for: config.id)
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                MapHeader(config: config, status: status)
                if let problem = status.problem, status.state != .paused {
                    ProblemCard(problem: problem, config: config)
                }
                if model.finderEnabled[config.id] == false {
                    FinderOffCard()
                }
                readouts(status)
                ActivityCard(status: status)
                actions(status)
            }
            .padding(DS.Space.xl)
            .frame(maxWidth: 720, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func readouts(_ status: ConnectionStatus) -> some View {
        MWCard {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: DS.Space.xxl) { readoutItems(status) }
                VStack(alignment: .leading, spacing: DS.Space.l) { readoutItems(status) }
            }
        }
    }

    @ViewBuilder
    private func readoutItems(_ status: ConnectionStatus) -> some View {
        ElevationReadout(label: "Downloaded on this Mac", bytes: status.cachedBytes)
        ElevationReadout(label: "Seen on the server so far", bytes: status.knownBytes > 0 ? status.knownBytes : nil)
        if let available = status.space?.availableBytes {
            ElevationReadout(label: "Free on the server", bytes: available)
        }
    }

    private func actions(_ status: ConnectionStatus) -> some View {
        HStack(spacing: DS.Space.s) {
            Button { model.showInFinder(config.id) } label: { MWLabel("Show in Finder", glyph: .finder, tone: DS.Palette.onForest) }
                .buttonStyle(MWButtonStyle(kind: .primary))
                .help("Open this connection's folder in Finder")
            Button { model.togglePause(config.id) } label: {
                status.state == .paused ? MWLabel("Resume", glyph: .play) : MWLabel("Pause", glyph: .pause)
            }
            .buttonStyle(MWButtonStyle(kind: .secondary))
            Button { model.editor = .init(existing: config, kind: config.kind) } label: { MWLabel("Edit…", glyph: .pencil) }
                .buttonStyle(MWButtonStyle(kind: .secondary))
            Spacer()
            Button { RemoveFlow.run(config, model: model) } label: { MWLabel("Remove…", glyph: .trash, tone: DS.Palette.blocked) }
                .buttonStyle(MWButtonStyle(kind: .destructive))
        }
    }
}

/// The header: the connection's own terrain, its name and where it points, and its trail marker.
struct MapHeader: View {
    let config: ConnectionConfig
    let status: ConnectionStatus

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(spacing: DS.Space.m) {
                KindBadge(kind: config.kind, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(config.name).mwText(.display).lineLimit(1).accessibilityAddTraits(.isHeader)
                    Text("\(config.kind.longName) · \(config.locationSummary)").mwText(.callout, DS.Palette.inkSecondary).lineLimit(1).truncationMode(.middle)
                }
            }
            HStack(spacing: DS.Space.s) {
                TrailMarker(state: status.state, size: 12)
                Text(status.state.title).mwText(.bodyStrong, status.state.tone)
                Text(StatusText.short(status)).mwText(.body, DS.Palette.inkSecondary).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
        }
        .padding(DS.Space.l + 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                DS.Palette.surface.color
                ContourField(seed: config.id.seed, opacity: 0.26, rings: 9)
                    .mask(LinearGradient(colors: [.clear, .black.opacity(0.35), .black], startPoint: .leading, endPoint: .trailing))
            }
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous).strokeBorder(DS.Palette.hairline.color))
    }
}

private struct ProblemCard: View {
    let problem: ConnectionStatus.Problem
    let config: ConnectionConfig
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            GlyphView(.warning, size: 16, tone: DS.Palette.blocked)
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text(StatusText.problemTitle(problem.code)).mwText(.headline)
                Text(problem.explanation).mwText(.body, DS.Palette.inkSecondary).fixedSize(horizontal: false, vertical: true)
                Text("Nothing on the server is changed while this is unresolved. Changes made here wait and upload once it works again.")
                    .mwText(.caption, DS.Palette.inkTertiary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: DS.Space.s) {
                    if problem.retryable {
                        Button { model.retry(config.id) } label: { MWLabel("Try Again", glyph: .retry) }
                            .buttonStyle(MWButtonStyle(kind: .secondary))
                    }
                    if problem.needsSettings {
                        Button { model.editor = .init(existing: config, kind: config.kind) } label: { MWLabel("Check Sign-in Details", glyph: .pencil) }
                            .buttonStyle(MWButtonStyle(kind: .secondary))
                    }
                }
                .padding(.top, DS.Space.xxs)
            }
            Spacer(minLength: 0)
        }
        .padding(DS.Space.l)
        .background(DS.Palette.blockedWash.color, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(DS.Palette.blocked.color.opacity(0.35)))
        .accessibilityElement(children: .contain)
    }
}

private struct FinderOffCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            GlyphView(.info, size: 16, tone: DS.Palette.working)
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text("Turned off in Finder").mwText(.headline)
                Text("This location is switched off, so Finder doesn't show it. Turn Mountwell on under File Providers in System Settings.")
                    .mwText(.body, DS.Palette.inkSecondary).fixedSize(horizontal: false, vertical: true)
                Button { model.openFinderSettings() } label: { Text("Open System Settings") }
                    .buttonStyle(MWButtonStyle(kind: .secondary))
            }
            Spacer(minLength: 0)
        }
        .padding(DS.Space.l)
        .background(DS.Palette.workingWash.color, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
    }
}

struct ActivityCard: View {
    let status: ConnectionStatus

    var body: some View {
        MWCard {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                MWSectionTitle(title: "Activity")
                let transfers = status.activities.filter { $0.kind == .upload || $0.kind == .download }
                if transfers.isEmpty {
                    Text(status.state == .paused ? "Paused. Nothing uploads or downloads until you resume." : "Nothing transferring right now.")
                        .mwText(.body, DS.Palette.inkTertiary)
                } else {
                    ForEach(transfers) { activity in
                        ActivityRow(activity: activity)
                    }
                }
            }
        }
    }
}

struct ActivityRow: View {
    let activity: ConnectionStatus.Activity
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs + 1) {
            HStack(spacing: DS.Space.s) {
                GlyphView(activity.kind == .upload ? .arrowUp : .arrowDown, size: 12, tone: DS.Palette.working)
                Text(activity.name).mwText(compact ? .callout : .body).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: DS.Space.s)
                if activity.bytesTotal > 0 {
                    Text("\(ByteFormat.string(activity.bytesDone)) of \(ByteFormat.string(activity.bytesTotal))")
                        .mwText(.caption, DS.Palette.inkSecondary)
                }
            }
            MWProgressBar(fraction: activity.fraction)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(activity.kind == .upload ? "Uploading" : "Downloading") \(activity.name)")
        .accessibilityValue(activity.fraction.map { "\(Int($0 * 100)) percent" } ?? "Starting")
    }
}

/// Removing a connection: asks first, and asks what to do with changes that haven't uploaded yet.
@MainActor
enum RemoveFlow {
    static func run(_ config: ConnectionConfig, model: AppModel) {
        Task {
            let pending = await model.pendingUploads(for: config.id)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Remove “\(config.name)” from this Mac?"
            if pending > 0 {
                alert.informativeText = "\(pending == 1 ? "1 file hasn't" : "\(pending) files haven't") finished uploading. Keep them in a folder on this Mac, or discard them. Files already on the server stay there."
                alert.addButton(withTitle: "Remove and Keep Unsent Files")
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Remove and Discard Them")
            } else {
                alert.informativeText = "It disappears from Finder and its downloaded copies are deleted from this Mac. Everything on the server stays where it is."
                alert.addButton(withTitle: "Remove")
                alert.addButton(withTitle: "Cancel")
            }
            let response = alert.runModal()
            let keep: Bool
            switch (pending > 0, response) {
            case (true, .alertFirstButtonReturn): keep = true
            case (true, .alertThirdButtonReturn): keep = false
            case (false, .alertFirstButtonReturn): keep = false
            default: return
            }
            do {
                if let folder = try await model.remove(config, keepUnsentFiles: keep) {
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                }
            } catch {
                let failure = NSAlert()
                failure.messageText = "Mountwell couldn't remove “\(config.name)”."
                failure.informativeText = "Try again in a moment. If it keeps failing, restart your Mac and try again."
                failure.runModal()
            }
        }
    }
}
