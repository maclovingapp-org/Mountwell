import AppKit
import MaclovingKit
import MountwellCore
import SwiftUI

@main
struct MountwellApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var macloving = Macloving(appSlug: MountwellIdentity.slug)
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Connections", id: "connections") {
            ConnectionsWindow()
                .environment(model)
                .environmentObject(macloving)
                .environment(\.mwTextScale, TextSize(rawValue: model.settings.textSizeStep)?.scale ?? 1)
                .onAppear { appDelegate.model = model }
        }
        .windowStyle(.hiddenTitleBar)
        // At login Mountwell starts quietly in the menu bar; before anything is set up, the window opens.
        .defaultLaunchBehavior(model.connections.isEmpty && !Fixtures.isEnabled ? .presented : .suppressed)
        .defaultSize(width: DS.Size.windowDefault.width, height: DS.Size.windowDefault.height)
        .windowResizability(.contentMinSize)
        .commands {
            MaclovingCommands(macloving: macloving)
            MountwellCommands(model: model)
        }

        Settings {
            SettingsView().environment(model)
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuPanel().environment(model)
        } label: {
            MenuBarLabel(state: model.overallState)
        }
        .menuBarExtraStyle(.window)
    }
}

/// The status item's mark. It also hands SwiftUI's window opener to AppKit code (it's always on screen).
struct MenuBarLabel: View {
    let state: ConnectionStatus.State
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: Glyph.menuBarImage(badge: state == .blocked))
            .accessibilityLabel("Mountwell, \(state.title)")
            .onAppear {
                WindowOpener.shared.openConnections = { openWindow(id: "connections") }
            }
    }
}

@MainActor
final class WindowOpener {
    static let shared = WindowOpener()
    var openConnections: (() -> Void)?

    func showConnections() {
        openConnections?()
        NSApp.activate()
    }
}

/// The menu bar commands for connections. Every action has a menu item and a shortcut.
struct MountwellCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Connection…") {
                openWindow(id: "connections")
                model.editor = .init(existing: nil, kind: .s3)
            }
            .keyboardShortcut("n")
        }
        CommandMenu("Connection") {
            let selected = model.connection(model.selection)
            Button("Show in Finder") { if let id = selected?.id { model.showInFinder(id) } }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(selected == nil)
            Button("Edit Connection…") { if let c = selected { model.editor = .init(existing: c, kind: c.kind) } }
                .keyboardShortcut("e")
                .disabled(selected == nil)
            Divider()
            Button(selected.map { model.isPaused($0.id) } == true ? "Resume" : "Pause") { if let id = selected?.id { model.togglePause(id) } }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(selected == nil)
            Button("Try Again") { if let id = selected?.id { model.retry(id) } }
                .keyboardShortcut("r")
                .disabled(selected.map { model.status(for: $0.id).problem == nil } ?? true)
            Divider()
            Button("Remove Connection…") { if let c = selected { RemoveFlow.run(c, model: model) } }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(selected == nil)
        }
        CommandGroup(after: .windowArrangement) {
            Button("Connections") { openWindow(id: "connections") }
                .keyboardShortcut("1")
        }
        CommandGroup(after: .help) {
            Button("Welcome to Mountwell") {
                Onboarding.show(model: model) { openWindow(id: "connections") }
            }
        }
    }
}

/// Switches between a menu bar app (no Dock icon) and a regular app while one of its windows is open,
/// so the full menu bar is there when you work in a window. Also starts onboarding and debug snapshots.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    private var observers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["MOUNTWELL_MEASURE_LAUNCH"] != nil {
            // How long from process start to the end of launching, for docs/PERFORMANCE.md.
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.size
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
            sysctl(&mib, 4, &info, &size, nil, 0)
            let start = info.kp_proc.p_starttime
            let started = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
            DispatchQueue.main.async {
                FileHandle.standardError.write(Data(String(format: "launch-ms %.0f\n", (Date().timeIntervalSince1970 - started) * 1000).utf8))
            }
        }
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateActivationPolicy() }
            })
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-MountwellSnapshots") {
            // The app is sandboxed, so snapshots go to its own temporary folder:
            // ~/Library/Containers/com.macloving.mountwell/Data/tmp/MountwellSnapshots
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MountwellSnapshots")
            try? FileManager.default.removeItem(at: directory)
            Task { @MainActor in
                Snapshots.write(to: directory, model: AppModel.shared)
                NSApp.terminate(nil)
            }
            return
        }
        #endif
        let model = AppModel.shared
        if !model.fixtureMode {
            Onboarding.showIfNeeded(model: model) { WindowOpener.shared.showConnections() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { WindowOpener.shared.showConnections() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func updateActivationPolicy() {
        let hasWindow = NSApp.windows.contains { window in
            window.isVisible && window.styleMask.contains(.titled) && !(window is NSPanel) && window.level == .normal
        }
        let wanted: NSApplication.ActivationPolicy = hasWindow ? .regular : .accessory
        if NSApp.activationPolicy() != wanted {
            NSApp.setActivationPolicy(wanted)
            if wanted == .regular { NSApp.activate() }
        }
    }
}
