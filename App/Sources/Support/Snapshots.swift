#if DEBUG
import AppKit
import MaclovingOnboarding
import MountwellCore
import SwiftUI

/// Debug-only: renders every main surface with sample data to PNG files, offscreen, in light and dark.
///
///     Mountwell.app/Contents/MacOS/Mountwell -MountwellSnapshots
///     Mountwell.app/Contents/MacOS/Mountwell -MountwellSnapshots -MountwellOnboardingSnapshots YES
///
/// Files land in ~/Library/Containers/com.macloving.mountwell/Data/tmp/MountwellSnapshots (the app is sandboxed);
/// script/snapshots.sh copies them to docs/design-review.
/// Windows are drawn without being put on screen, so this needs no screen access. The onboarding pages use
/// the kit's own snapshot writer, which briefly makes an almost transparent window key (run that one only while
/// nobody else is using the screen).
@MainActor
enum Snapshots {
    static let appearances: [(String, NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]

    static func write(to directory: URL, model: AppModel) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let normal = DS.Size.windowDefault
        let small = DS.Size.windowMin

        // Main window, normal and smallest size, a selected connection that's working and one that's blocked.
        model.selection = Fixtures.archiveID
        window(ConnectionsWindow(), size: normal, name: "01-connections-working", model: model, to: directory)
        window(ConnectionsWindow(), size: small, name: "02-connections-smallest", model: model, to: directory)
        model.selection = Fixtures.buildID
        window(ConnectionsWindow(), size: normal, name: "03-connections-error", model: model, to: directory)
        model.selection = Fixtures.pausedID
        window(ConnectionsWindow(), size: normal, name: "04-connections-paused", model: model, to: directory)
        model.selection = Fixtures.nasID
        model.finderEnabled[Fixtures.nasID] = false
        window(ConnectionsWindow(), size: normal, name: "05-connections-finder-off", model: model, to: directory)
        model.finderEnabled[Fixtures.nasID] = true
        model.selection = Fixtures.archiveID

        // Larger text and increased contrast.
        model.settings.textSizeStep = 2
        window(ConnectionsWindow(), size: normal, name: "06-connections-larger-text", model: model, to: directory)
        model.settings.textSizeStep = 0
        window(ConnectionsWindow(), size: normal, name: "07-connections-high-contrast", model: model, to: directory,
               appearances: [("light", .accessibilityHighContrastAqua), ("dark", .accessibilityHighContrastDarkAqua)])

        // Empty state.
        let saved = model.connections
        model.connections = []
        window(ConnectionsWindow(), size: normal, name: "08-connections-empty", model: model, to: directory)
        view(MenuPanel(), name: "12-menu-panel-empty", model: model, to: directory)
        model.connections = saved

        // Secondary surfaces.
        view(MenuPanel(), name: "10-menu-panel", model: model, to: directory)
        view(SettingsView(), name: "11-settings", model: model, to: directory)
        view(ConnectionEditor(request: .init(existing: nil, kind: .s3)), name: "13-add-s3", model: model, to: directory)
        view(ConnectionEditor(request: .init(existing: nil, kind: .sftp)), name: "14-add-sftp", model: model, to: directory)
        view(ConnectionEditor(request: .init(existing: nil, kind: .webdav)), name: "15-add-webdav", model: model, to: directory)

        // Onboarding pages drawn entirely offscreen (never ordered in, never key), so nobody's screen is touched.
        // Controls draw in their inactive-window colours; the kit's writer below shows active ones.
        if UserDefaults.standard.bool(forKey: "MountwellOnboardingOffscreen") {
            let folder = directory.appendingPathComponent("onboarding-offscreen")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let pages = Onboarding.pages(model: model)
            for index in pages.indices {
                let flow = OnboardingFlow(pages: pages, startAt: index)
                window(MaclovingOnboardingView(flow: flow, style: Onboarding.style), size: CGSize(width: 600, height: 500),
                       name: "\(index + 1)", model: model, to: folder, settle: 1.6)
            }
        }

        if UserDefaults.standard.bool(forKey: "MountwellOnboardingSnapshots") {
            _ = try? MaclovingOnboarding.writeSnapshots(style: Onboarding.style, to: directory.appendingPathComponent("onboarding")) {
                Onboarding.pages(model: model)
            }
        }
    }

    /// A full window with its title bar and traffic lights, drawn offscreen.
    private static func window<V: View>(_ content: V, size: CGSize, name: String, model: AppModel, to directory: URL,
                                        appearances: [(String, NSAppearance.Name)] = Snapshots.appearances,
                                        settle: TimeInterval = 0.25) {
        for (label, appearanceName) in appearances {
            let root = content
                .environment(model)
                .environmentObject(SnapshotKit.macloving)
                .environment(\.mwTextScale, TextSize(rawValue: model.settings.textSizeStep)?.scale ?? 1)
            let host = NSHostingView(rootView: root)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.appearance = NSAppearance(named: appearanceName)
            window.contentView = host
            window.setContentSize(size)
            capture(window.contentView?.superview ?? host, name: "\(name)-\(label)", to: directory, settle: settle)
            window.close()
        }
    }

    /// A view at its own size.
    private static func view<V: View>(_ content: V, name: String, model: AppModel, to directory: URL) {
        for (label, appearanceName) in appearances {
            let host = NSHostingView(rootView: content.environment(model).environmentObject(SnapshotKit.macloving)
                .environment(\.mwTextScale, TextSize(rawValue: model.settings.textSizeStep)?.scale ?? 1))
            host.appearance = NSAppearance(named: appearanceName)
            let fitting = host.fittingSize
            host.frame = CGRect(origin: .zero, size: fitting)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearanceName)
            window.contentView = host
            capture(host, name: "\(name)-\(label)", to: directory)
            window.close()
        }
    }

    private static func capture(_ view: NSView, name: String, to directory: URL, settle: TimeInterval = 0.25) {
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))
        view.layoutSubtreeIfNeeded()
        view.display()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("\(name).png"))
    }
}

import MaclovingKit

@MainActor
enum SnapshotKit {
    static let macloving = Macloving(appSlug: MountwellIdentity.slug)
}
#endif
