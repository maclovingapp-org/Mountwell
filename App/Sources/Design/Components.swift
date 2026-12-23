import MountwellCore
import SwiftUI

// MARK: - Buttons

enum MWButtonKind { case primary, secondary, quiet, destructive }

struct MWButtonStyle: ButtonStyle {
    var kind: MWButtonKind = .secondary
    var compact = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.mwTextScale) private var scale

    func makeBody(configuration: Configuration) -> some View {
        MWButtonBody(configuration: configuration, kind: kind, compact: compact, isEnabled: isEnabled)
    }
}

private struct MWButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let kind: MWButtonKind
    let compact: Bool
    let isEnabled: Bool
    @State private var hovering = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        configuration.label
            .mwText(.bodyStrong, foreground)
            .padding(.horizontal, compact ? DS.Space.s : DS.Space.m)
            .frame(minHeight: compact ? DS.Size.smallControlHeight : DS.Size.controlHeight)
            .background(background, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            .overlay {
                if kind == .secondary || contrast == .increased && kind != .quiet {
                    RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
                        .strokeBorder(DS.Palette.controlStroke.color, lineWidth: DS.Size.hairline)
                }
            }
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            .onHover { hovering = $0 }
            .mwAnimation(DS.Motion.quick, value: configuration.isPressed)
    }

    private var foreground: DS.Tone {
        switch kind {
        case .primary: return DS.Palette.onForest
        case .destructive: return DS.Palette.blocked
        default: return DS.Palette.ink
        }
    }

    private var background: Color {
        let pressed = configuration.isPressed
        switch kind {
        case .primary:
            return DS.Palette.forest.color.opacity(pressed ? 0.82 : (hovering ? 0.92 : 1))
        case .secondary:
            return (pressed ? DS.Palette.sunken : DS.Palette.surfaceRaised).color
        case .quiet, .destructive:
            return pressed ? DS.Palette.sunken.color : (hovering ? DS.Palette.sunken.color.opacity(0.7) : .clear)
        }
    }
}

/// A button with a glyph and a label.
struct MWLabel: View {
    let title: String
    let glyph: Glyph?
    var tone: DS.Tone? = nil

    init(_ title: String, glyph: Glyph? = nil, tone: DS.Tone? = nil) {
        self.title = title
        self.glyph = glyph
        self.tone = tone
    }

    var body: some View {
        HStack(spacing: DS.Space.xs + 2) {
            if let glyph { GlyphView(glyph, size: 13, tone: tone ?? DS.Palette.ink) }
            Text(title)
        }
    }
}

/// An icon-only button with a VoiceOver label and a help tag.
struct MWIconButton: View {
    let glyph: Glyph
    let label: String
    var tone: DS.Tone = DS.Palette.inkSecondary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            GlyphView(glyph, size: 14, tone: tone)
                .frame(width: 26, height: 26)
        }
        .buttonStyle(MWButtonStyle(kind: .quiet, compact: true))
        .help(label)
        .accessibilityLabel(label)
    }
}

// MARK: - Fields

struct MWField<Content: View>: View {
    let label: String
    var note: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs + 1) {
            Text(label).mwText(.label, DS.Palette.inkSecondary)
            content
            if let note {
                Text(note).mwText(.caption, DS.Palette.inkTertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The text box look: sunken, hairline, a 2-point focus ring.
struct MWTextBox: ViewModifier {
    let focused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .mwText(.body)
            .padding(.horizontal, DS.Space.s + 2)
            .frame(height: DS.Size.controlHeight)
            .background(DS.Palette.surfaceRaised.color, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
                    .strokeBorder(focused ? DS.Palette.focus.color : DS.Palette.controlStroke.color,
                                  lineWidth: focused ? DS.Size.focusRing : DS.Size.hairline)
            }
    }
}

struct MWTextField: View {
    let placeholder: String
    @Binding var text: String
    var secure = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if secure {
                SecureField("", text: $text, prompt: Text(placeholder).foregroundStyle(DS.Palette.inkTertiary.color))
            } else {
                TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(DS.Palette.inkTertiary.color))
            }
        }
        .focused($focused)
        .modifier(MWTextBox(focused: focused))
        .autocorrectionDisabled()
    }
}

// MARK: - Toggle and choice

struct MWSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
                configuration.label
                Spacer(minLength: DS.Space.m)
                Capsule()
                    .fill(configuration.isOn ? DS.Palette.forest.color : DS.Palette.sunken.color)
                    .overlay(Capsule().strokeBorder(DS.Palette.controlStroke.color, lineWidth: configuration.isOn ? 0 : 1))
                    .frame(width: 34, height: 20)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(DS.Palette.surfaceRaised.color).frame(width: 16, height: 16).padding(2)
                            .shadow(color: .black.opacity(0.15), radius: 0.5, y: 0.5)
                    }
                    .mwAnimation(DS.Motion.quick, value: configuration.isOn)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// A row of choices, like a segmented control, in the app's look.
struct MWSegmented<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    var accessibilityLabel: String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, title in
                let selected = value == selection
                Button { selection = value } label: {
                    Text(title)
                        .mwText(.callout, selected ? DS.Palette.ink : DS.Palette.inkSecondary)
                        .padding(.horizontal, DS.Space.s + 2)
                        .frame(minHeight: DS.Size.smallControlHeight + 2)
                        .background(selected ? DS.Palette.surfaceRaised.color : .clear,
                                    in: RoundedRectangle(cornerRadius: DS.Radius.control - 2, style: .continuous))
                        .overlay {
                            if selected {
                                RoundedRectangle(cornerRadius: DS.Radius.control - 2, style: .continuous)
                                    .strokeBorder(DS.Palette.controlStroke.color, lineWidth: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(DS.Palette.sunken.color, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}

// MARK: - Trail markers (status)

extension ConnectionStatus.State {
    var tone: DS.Tone {
        switch self {
        case .clear: return DS.Palette.clear
        case .working: return DS.Palette.working
        case .blocked: return DS.Palette.blocked
        case .paused: return DS.Palette.paused
        }
    }

    var title: String {
        switch self {
        case .clear: return "Up to date"
        case .working: return "Syncing"
        case .blocked: return "Needs attention"
        case .paused: return "Paused"
        }
    }
}

/// A trail blaze: each state has its own shape as well as its own colour.
/// Clear: a filled disc. Working: a diamond. Blocked: a bar across a square. Paused: two bars.
struct TrailMarker: View {
    let state: ConnectionStatus.State
    var size: CGFloat = DS.Size.marker

    var body: some View {
        Canvas { context, canvas in
            let r = CGRect(origin: .zero, size: canvas)
            let color = state.tone.color
            switch state {
            case .clear:
                context.fill(Path(ellipseIn: r.insetBy(dx: 0.5, dy: 0.5)), with: .color(color))
            case .working:
                var p = Path()
                p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
                p.addLine(to: CGPoint(x: r.midX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.midY)); p.closeSubpath()
                context.fill(p, with: .color(color))
            case .blocked:
                context.fill(Path(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerRadius: DS.Radius.marker), with: .color(color))
                var bar = Path()
                bar.move(to: CGPoint(x: r.minX + r.width * 0.25, y: r.midY)); bar.addLine(to: CGPoint(x: r.maxX - r.width * 0.25, y: r.midY))
                context.stroke(bar, with: .color(DS.Palette.surface.color), style: StrokeStyle(lineWidth: max(1.5, r.height * 0.16), lineCap: .round))
            case .paused:
                let w = r.width * 0.3
                context.fill(Path(roundedRect: CGRect(x: r.minX + r.width * 0.12, y: r.minY, width: w, height: r.height), cornerRadius: 1.5), with: .color(color))
                context.fill(Path(roundedRect: CGRect(x: r.maxX - r.width * 0.12 - w, y: r.minY, width: w, height: r.height), cornerRadius: 1.5), with: .color(color))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Elevation readout

/// "1.2 GB" set like an altimeter reading, with a short label and tick marks.
struct ElevationReadout: View {
    let label: String
    let bytes: Int64?
    var placeholder = "Not known yet"

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                if let bytes {
                    let parts = ByteFormat.parts(bytes)
                    Text(parts.value).mwText(.readout)
                    Text(parts.unit).mwText(.readoutUnit, DS.Palette.inkSecondary)
                } else {
                    Text(placeholder).mwText(.callout, DS.Palette.inkTertiary)
                }
            }
            Ticks().frame(height: 4)
            Text(label).mwText(.caption, DS.Palette.inkSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(bytes.map(ByteFormat.string) ?? placeholder)
    }

    private struct Ticks: View {
        var body: some View {
            Canvas { context, size in
                var p = Path()
                var x: CGFloat = 0.5
                var i = 0
                while x < size.width {
                    p.move(to: CGPoint(x: x, y: size.height))
                    p.addLine(to: CGPoint(x: x, y: i % 4 == 0 ? 0 : size.height * 0.5))
                    x += 5
                    i += 1
                }
                context.stroke(p, with: .color(DS.Palette.contour.color.opacity(0.55)), lineWidth: 1)
            }
            .frame(maxWidth: 72, alignment: .leading)
            .accessibilityHidden(true)
        }
    }
}

// MARK: - Contour art

/// Fine topographic contour lines, generated from a seed so each connection has its own terrain.
struct ContourField: View {
    let seed: UInt64
    var lineTone: DS.Tone = DS.Palette.contour
    var opacity: Double = 0.32
    var rings = 7

    var body: some View {
        Canvas { context, size in
            var rng = SeededRandom(seed: seed)
            let hills = 2
            for h in 0..<hills {
                let cx = size.width * CGFloat(0.55 + rng.next() * 0.4) - (h == 1 ? size.width * 0.45 : 0)
                let cy = size.height * CGFloat(0.2 + rng.next() * 0.6)
                let base = max(size.width, size.height) * CGFloat(0.42 + rng.next() * 0.25) * (h == 1 ? 0.6 : 1)
                let phases = (0..<3).map { _ in rng.next() * .pi * 2 }
                for k in 0..<rings {
                    let r = base * (1 - CGFloat(k) / CGFloat(rings + 1))
                    var p = Path()
                    let steps = 96
                    for i in 0...steps {
                        let t = Double(i) / Double(steps) * 2 * .pi
                        let wobble = 1 + 0.09 * sin(2 * t + phases[0]) + 0.06 * sin(3 * t + phases[1] + Double(k) * 0.3) + 0.03 * sin(5 * t + phases[2])
                        let pt = CGPoint(x: cx + CGFloat(cos(t) * wobble) * r, y: cy + CGFloat(sin(t) * wobble) * r * 0.7)
                        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                    }
                    let index = k % 4 == 0
                    context.stroke(p, with: .color(lineTone.color.opacity(opacity * (index ? 1.4 : 1))), lineWidth: index ? 1.1 : 0.7)
                }
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
    mutating func next() -> Double {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Double(state % 10_000) / 10_000
    }
}

extension UUID {
    var seed: UInt64 {
        withUnsafeBytes(of: uuid) { $0.load(as: UInt64.self) }
    }
}

extension RemoteKind {
    /// A fixed terrain for each kind's tile.
    var seed: UInt64 {
        switch self {
        case .s3: return 0x5EED_0053
        case .sftp: return 0x5EED_5F7B
        case .webdav: return 0x5EED_DA70
        }
    }

    var glyph: Glyph {
        switch self {
        case .s3: return .bucket
        case .sftp: return .key
        case .webdav: return .globe
        }
    }
}

// MARK: - Containers

struct MWCard<Content: View>: View {
    var padding: CGFloat = DS.Space.l
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DS.Palette.surface.color, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(DS.Palette.hairline.color, lineWidth: 1))
    }
}

struct MWSectionTitle: View {
    let title: String
    var body: some View {
        Text(title).mwText(.label, DS.Palette.inkSecondary).accessibilityAddTraits(.isHeader)
    }
}

/// A thin progress bar for transfers.
struct MWProgressBar: View {
    let fraction: Double?
    var tone: DS.Tone = DS.Palette.working

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(DS.Palette.sunken.color)
                if let fraction {
                    Capsule().fill(tone.color).frame(width: max(4, geo.size.width * fraction))
                }
            }
        }
        .frame(height: 4)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue(fraction.map { "\(Int($0 * 100)) percent" } ?? "In progress")
    }
}
