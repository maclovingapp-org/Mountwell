import AppKit
import MountwellCore
import MountwellTransports
import SwiftUI

/// Adding or editing a connection. It checks the details against the server before saving.
struct ConnectionEditor: View {
    let request: AppModel.EditorRequest
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var config: ConnectionConfig
    @State private var password = ""
    @State private var privateKey = ""
    @State private var privateKeyName = ""
    @State private var passphrase = ""
    @State private var portText = ""
    @State private var phase: Phase = .editing
    @State private var showProblems = false
    /// The server key confirmed in this sheet, and the server it belongs to.
    @State private var confirmedKey: ConfirmedKey?

    private struct ConfirmedKey {
        var address: String
        var port: Int?
        var key: String
    }

    enum Phase: Equatable {
        case editing
        case checking
        case failed(String)
        /// SFTP first contact: confirm the server's key.
        case confirmHostKey(String)
    }

    init(request: AppModel.EditorRequest) {
        self.request = request
        let base = request.existing ?? ConnectionConfig(name: "", kind: request.kind, address: "")
        _config = State(initialValue: base)
        _portText = State(initialValue: base.port.map(String.init) ?? "")
    }

    private var isNew: Bool { request.existing == nil }
    private var savedSecret: ConnectionSecret? { isNew ? nil : model.secret(for: config.id) }

    private var enteredSecret: ConnectionSecret? {
        switch config.kind {
        case .s3, .webdav:
            return password.isEmpty ? nil : ConnectionSecret(password: password)
        case .sftp:
            if config.sftpAuth == .password { return password.isEmpty ? nil : ConnectionSecret(password: password) }
            return privateKey.isEmpty ? nil : ConnectionSecret(privateKey: privateKey, privateKeyPassphrase: passphrase.isEmpty ? nil : passphrase)
        }
    }

    private var effectiveSecret: ConnectionSecret? { enteredSecret ?? savedSecret }

    private var problems: [String] {
        var c = config
        c.port = config.kind == .sftp ? Int(portText) ?? (portText.isEmpty ? nil : -1) : nil
        var list = c.validationProblems(hasSecret: !(effectiveSecret?.isEmpty ?? true) || config.kind == .webdav && config.username.isEmpty)
        if config.kind == .sftp, !portText.isEmpty, Int(portText) == nil { list.append("The port must be a number.") }
        if model.connections.contains(where: { $0.id != config.id && $0.name.caseInsensitiveCompare(config.name.trimmingCharacters(in: .whitespaces)) == .orderedSame }) {
            list.append("Another connection already has that name.")
        }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(isNew ? "Add a Connection" : "Edit \(request.existing?.name ?? "")").mwText(.title).accessibilityAddTraits(.isHeader)
                Text(isNew ? "It appears in Finder's sidebar once Mountwell can sign in." : "Changes apply as soon as you save.")
                    .mwText(.callout, DS.Palette.inkSecondary)
            }
            .padding([.horizontal, .top], DS.Space.xl)
            .padding(.bottom, DS.Space.l)

            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.l) {
                    if isNew {
                        MWSegmented(options: RemoteKind.allCases.map { ($0, $0.displayName) }, selection: $config.kind, accessibilityLabel: "Kind of storage")
                    }
                    MWField(label: "Name", note: "Shown in Finder's sidebar.") {
                        MWTextField(placeholder: placeholderName, text: $config.name)
                    }
                    fields
                }
                .padding(.horizontal, DS.Space.xl)
                .padding(.bottom, DS.Space.l)
            }
            .frame(maxHeight: 440)

            footer
        }
        .frame(width: 520)
        .background(DS.Palette.canvas.color)
        .disabled(phase == .checking)
    }

    private var placeholderName: String {
        switch config.kind {
        case .s3: return "Studio Archive"
        case .sftp: return "Build Server"
        case .webdav: return "Home NAS"
        }
    }

    @ViewBuilder
    private var fields: some View {
        switch config.kind {
        case .s3:
            MWField(label: "Endpoint", note: "The service's address, for example https://s3.eu-west-1.amazonaws.com or your MinIO server.") {
                MWTextField(placeholder: "https://", text: $config.address)
            }
            HStack(alignment: .top, spacing: DS.Space.m) {
                MWField(label: "Bucket") { MWTextField(placeholder: "my-bucket", text: $config.bucket) }
                MWField(label: "Region") { MWTextField(placeholder: "us-east-1", text: $config.region) }.frame(width: 150)
            }
            MWField(label: "Folder in the bucket", note: "Optional. Leave empty to show the whole bucket.") {
                MWTextField(placeholder: "projects/2026", text: $config.remoteFolder)
            }
            MWField(label: "Access key ID") { MWTextField(placeholder: "AKIA…", text: $config.username) }
            MWField(label: "Secret access key", note: savedNote) { MWTextField(placeholder: savedSecret == nil ? "" : "Saved", text: $password, secure: true) }
            Toggle(isOn: $config.pathStyle) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Path-style addresses").mwText(.body)
                    Text("Needed by MinIO and most self-hosted servers.").mwText(.caption, DS.Palette.inkTertiary)
                }
            }
            .toggleStyle(MWSwitchStyle())
        case .sftp:
            HStack(alignment: .top, spacing: DS.Space.m) {
                MWField(label: "Server") { MWTextField(placeholder: "files.example.com", text: $config.address) }
                MWField(label: "Port") { MWTextField(placeholder: "22", text: $portText) }.frame(width: 90)
            }
            MWField(label: "User name") { MWTextField(placeholder: "", text: $config.username) }
            MWField(label: "Sign in with") {
                MWSegmented(options: [(SFTPAuthMethod.password, "Password"), (.privateKey, "Private key")], selection: $config.sftpAuth, accessibilityLabel: "Sign in with")
            }
            if config.sftpAuth == .password {
                MWField(label: "Password", note: savedNote) { MWTextField(placeholder: savedSecret == nil ? "" : "Saved", text: $password, secure: true) }
            } else {
                MWField(label: "Private key", note: "An OpenSSH Ed25519 or RSA key. Mountwell keeps a copy in your Keychain.") {
                    HStack(spacing: DS.Space.s) {
                        Button("Choose Key File…") { chooseKey() }.buttonStyle(MWButtonStyle(kind: .secondary))
                        Text(privateKeyName.isEmpty ? (savedSecret?.privateKey != nil ? "Saved key" : "No key chosen") : privateKeyName)
                            .mwText(.callout, DS.Palette.inkSecondary).lineLimit(1)
                    }
                }
                MWField(label: "Key passphrase", note: "Only if the key has one.") { MWTextField(placeholder: "", text: $passphrase, secure: true) }
            }
            MWField(label: "Folder on the server", note: "Optional. Leave empty for your home folder.") {
                MWTextField(placeholder: "/srv/files", text: $config.remoteFolder)
            }
        case .webdav:
            MWField(label: "Address", note: "The share's full address, for example https://cloud.example.com/remote.php/dav/files/you/") {
                MWTextField(placeholder: "https://", text: $config.address)
            }
            MWField(label: "User name") { MWTextField(placeholder: "", text: $config.username) }
            MWField(label: "Password", note: savedNote) { MWTextField(placeholder: savedSecret == nil ? "" : "Saved", text: $password, secure: true) }
        }
    }

    private var savedNote: String? {
        savedSecret == nil ? "Kept in your Keychain." : "Leave empty to keep the saved one."
    }

    @ViewBuilder
    private var footer: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            switch phase {
            case .failed(let message):
                feedback(glyph: .warning, tone: DS.Palette.blocked, text: message)
            case .confirmHostKey(let key):
                feedback(glyph: .key, tone: DS.Palette.working,
                         text: "This is the first connection to \(config.address). Its key fingerprint is \(SSHHostKeyInfo.fingerprint(of: key)). Trust it if it matches what the server's owner gave you.")
            case .checking:
                HStack(spacing: DS.Space.s) {
                    ProgressView().controlSize(.small)
                    Text("Checking with the server…").mwText(.callout, DS.Palette.inkSecondary)
                }
            case .editing:
                if showProblems, let first = problems.first {
                    feedback(glyph: .info, tone: DS.Palette.inkSecondary, text: first)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(MWButtonStyle(kind: .secondary))
                    .keyboardShortcut(.cancelAction)
                if case .confirmHostKey(let key) = phase {
                    Button("Trust and Connect") { Task { await save(trusting: key) } }
                        .buttonStyle(MWButtonStyle(kind: .primary))
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(isNew ? "Connect" : "Save") { Task { await check() } }
                        .buttonStyle(MWButtonStyle(kind: .primary))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(DS.Space.xl)
        .background(DS.Palette.surface.color)
        .overlay(alignment: .top) { Rectangle().fill(DS.Palette.hairline.color).frame(height: 1) }
    }

    private func feedback(glyph: Glyph, tone: DS.Tone, text: String) -> some View {
        HStack(alignment: .top, spacing: DS.Space.s) {
            GlyphView(glyph, size: 14, tone: tone)
            Text(text).mwText(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func chooseKey() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Private Key"
        panel.message = "Choose your SSH private key, usually in the .ssh folder in your home folder."
        panel.showsHiddenFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let text = try? String(contentsOf: url, encoding: .utf8), text.contains("PRIVATE KEY") else {
            phase = .failed("That file isn't a private key.")
            return
        }
        privateKey = text
        privateKeyName = url.lastPathComponent
        phase = .editing
    }

    private func normalized() -> ConnectionConfig {
        var c = config
        c.name = c.name.trimmingCharacters(in: .whitespaces)
        c.address = c.address.trimmingCharacters(in: .whitespacesAndNewlines)
        c.port = c.kind == .sftp ? Int(portText) : nil
        if c.kind != .sftp { c.trustedHostKey = nil }
        // A changed SFTP server address means a new server to trust.
        if c.kind == .sftp, let old = request.existing, old.address != c.address || old.port != c.port { c.trustedHostKey = nil }
        if c.kind == .sftp, let confirmedKey, confirmedKey.address == c.address, confirmedKey.port == c.port {
            c.trustedHostKey = confirmedKey.key
        }
        return c
    }

    private func check() async {
        showProblems = true
        guard problems.isEmpty else { return }
        let candidate = normalized()
        let secret = effectiveSecret ?? ConnectionSecret()
        phase = .checking
        do {
            if let newKey = try await model.test(candidate, secret: secret) {
                phase = .confirmHostKey(newKey)
                return
            }
            try await model.save(candidate, secret: enteredSecret)
            dismiss()
        } catch let error as RemoteError {
            phase = .failed(error.explanation)
        } catch {
            phase = .failed("Mountwell couldn't save the connection. Try again.")
        }
    }

    private func save(trusting key: String) async {
        let server = normalized()
        confirmedKey = ConfirmedKey(address: server.address, port: server.port, key: key)
        // Signs in for the first time, now that the server is known.
        await check()
    }
}
