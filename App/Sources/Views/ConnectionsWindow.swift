import MaclovingKit
import MountwellCore
import SwiftUI

/// The main window: every connection as a card on the trail map, and the selected one in detail.
struct ConnectionsWindow: View {
    @Environment(AppModel.self) private var model
    @FocusState private var listFocused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            header
            if let problem = model.storageProblem {
                StorageProblemBanner(text: problem).padding(.horizontal, DS.Space.xl).padding(.bottom, DS.Space.m)
            }
            if model.connections.isEmpty {
                EmptyTrailMap()
            } else {
                HStack(spacing: 0) {
                    cardList
                    Rectangle().fill(DS.Palette.hairline.color).frame(width: 1)
                    if let id = model.selection, let config = model.connection(id) {
                        ConnectionDetail(config: config)
                            .id(id)
                    } else {
                        Text("Choose a connection.").mwText(.body, DS.Palette.inkSecondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: DS.Size.windowMin.width, minHeight: DS.Size.windowMin.height)
        .background(DS.Palette.canvas.color)
        .sheet(item: $model.editor) { request in
            ConnectionEditor(request: request)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: DS.Space.m) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Connections").mwText(.display).accessibilityAddTraits(.isHeader)
                Text(summary).mwText(.callout, DS.Palette.inkSecondary)
            }
            Spacer()
            Button { model.editor = .init(existing: nil, kind: .s3) } label: {
                MWLabel("Add Connection", glyph: .plus, tone: DS.Palette.onForest)
            }
            .buttonStyle(MWButtonStyle(kind: .primary))
            .keyboardShortcut("n", modifiers: .command)
        }
        .padding(.leading, DS.Space.xl)
        .padding(.trailing, DS.Space.xl)
        .padding(.top, 34)
        .padding(.bottom, DS.Space.l)
    }

    private var summary: String {
        let count = model.connections.count
        guard count > 0 else { return "Remote storage that behaves like a drive" }
        let blocked = model.connections.filter { model.status(for: $0.id).state == .blocked }.count
        let base = count == 1 ? "1 connection" : "\(count) connections"
        return blocked > 0 ? "\(base), \(blocked) \(blocked == 1 ? "needs" : "need") attention" : "\(base) in Finder"
    }

    private var cardList: some View {
        ScrollView {
            LazyVStack(spacing: DS.Space.s + 2) {
                ForEach(model.connections) { config in
                    TrailCard(config: config, status: model.status(for: config.id), selected: model.selection == config.id) {
                        model.selection = config.id
                    }
                }
            }
            .padding(DS.Space.l)
        }
        .scrollIndicators(.automatic)
        .frame(width: DS.Size.listWidth)
        .focusable()
        .focused($listFocused)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            guard let index = model.connections.firstIndex(where: { $0.id == model.selection }) else {
                model.selection = model.connections.first?.id
                return
            }
            switch direction {
            case .up: model.selection = model.connections[max(0, index - 1)].id
            case .down: model.selection = model.connections[min(model.connections.count - 1, index + 1)].id
            default: break
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Connections")
    }
}

/// One connection as a place on the map: its own terrain, name, address, trail marker and space readout.
struct TrailCard: View {
    let config: ConnectionConfig
    let status: ConnectionStatus
    let selected: Bool
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                HStack(spacing: DS.Space.s + 2) {
                    KindBadge(kind: config.kind)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(config.name).mwText(.headline).lineLimit(1)
                        Text(config.locationSummary).mwText(.callout, DS.Palette.inkSecondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: DS.Space.s - 2) {
                    TrailMarker(state: status.state, size: 10)
                    Text(StatusText.short(status)).mwText(.caption, DS.Palette.inkSecondary).lineLimit(1)
                    Spacer(minLength: DS.Space.s)
                    Text("\(ByteFormat.string(status.cachedBytes)) here").mwText(.caption, DS.Palette.inkTertiary)
                }
            }
            .padding(DS.Space.m + 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    (selected ? DS.Palette.surfaceRaised : DS.Palette.surface).color
                    ContourField(seed: config.id.seed, opacity: selected ? 0.2 : 0.13, rings: 6)
                        .mask(LinearGradient(colors: [.clear, .black.opacity(0.6), .black], startPoint: .leading, endPoint: .trailing))
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
            }
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .strokeBorder(selected ? DS.Palette.forest.color : (hovering ? DS.Palette.controlStroke.color : DS.Palette.hairline.color),
                                  lineWidth: selected ? 2 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(config.name), \(config.kind.displayName)")
        .accessibilityValue("\(status.state.title). \(StatusText.short(status)). \(ByteFormat.string(status.cachedBytes)) downloaded")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

struct KindBadge: View {
    let kind: RemoteKind
    var size: CGFloat = 30

    var body: some View {
        GlyphView(kind.glyph, size: size * 0.5, tone: DS.Palette.forest)
            .frame(width: size, height: size)
            .background(DS.Palette.sage.color.opacity(0.55), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            .accessibilityHidden(true)
    }
}

@MainActor
enum StatusText {
    static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    /// One short line: what's happening now, or when it last checked.
    static func short(_ status: ConnectionStatus) -> String {
        if status.state == .paused { return "Paused" }
        if let problem = status.problem { return problemTitle(problem.code) }
        let uploads = status.activities.filter { $0.kind == .upload }.count
        let downloads = status.activities.filter { $0.kind == .download }.count
        if uploads > 0 || downloads > 0 {
            var parts: [String] = []
            if uploads > 0 { parts.append(uploads == 1 ? "Uploading 1 file" : "Uploading \(uploads) files") }
            if downloads > 0 { parts.append(downloads == 1 ? "downloading 1 file" : "downloading \(downloads) files") }
            let text = parts.joined(separator: ", ")
            return text.prefix(1).uppercased() + text.dropFirst()
        }
        if !status.activities.isEmpty { return "Checking for changes" }
        if let last = status.lastSyncedAt { return "Up to date, checked \(relative.localizedString(for: last, relativeTo: Date()))" }
        return "Waiting for Finder to open it"
    }

    static func problemTitle(_ code: String) -> String {
        switch code {
        case "unauthorized": return "Sign-in failed"
        case "hostKeyChanged": return "Server identity changed"
        case "unreachable", "timedOut": return "Can't reach the server"
        case "insufficientSpace": return "Server is full"
        case "forbidden": return "Not allowed"
        case "invalidConfiguration": return "Settings incomplete"
        default: return "Something went wrong"
        }
    }
}

private struct StorageProblemBanner: View {
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.s) {
            GlyphView(.warning, size: 14, tone: DS.Palette.blocked)
            Text(text).mwText(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(DS.Space.m)
        .background(DS.Palette.blockedWash.color, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
    }
}

/// No connections yet: what Mountwell does, and the three ways to start.
struct EmptyTrailMap: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.xxxl) {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                Text("Put remote storage in Finder").mwText(.title)
                Text("Add a bucket, a server or a share. It appears in Finder's sidebar like a disk. Files download when you open them, and changes upload when you save.")
                    .mwText(.body, DS.Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 320, alignment: .leading)
            }
            VStack(spacing: DS.Space.s + 2) {
                ForEach(RemoteKind.allCases) { kind in
                    Button { model.editor = .init(existing: nil, kind: kind) } label: {
                        HStack(spacing: DS.Space.m) {
                            KindBadge(kind: kind, size: 34)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(kind.longName).mwText(.headline)
                                Text(blurb(kind)).mwText(.callout, DS.Palette.inkSecondary)
                            }
                            Spacer()
                            GlyphView(.chevronRight, size: 12, tone: DS.Palette.inkTertiary)
                        }
                        .padding(DS.Space.m + 2)
                        .frame(width: 340)
                        .background {
                            ZStack {
                                DS.Palette.surface.color
                                ContourField(seed: kind.seed, opacity: 0.16, rings: 5)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                        }
                        .overlay(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(DS.Palette.hairline.color))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add \(kind.longName)")
                }
            }
        }
        .padding(DS.Space.xxxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func blurb(_ kind: RemoteKind) -> String {
        switch kind {
        case .s3: return "AWS, MinIO, Backblaze, Wasabi, R2"
        case .sftp: return "Any server you can reach with SSH"
        case .webdav: return "Nextcloud, ownCloud, NAS boxes"
        }
    }
}
