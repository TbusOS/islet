import AppKit
import IsletKit
import SwiftUI

/// Rough form for adding a host (step 1; the full flow comes in step 5): address, port, user, hc path, and a private key.
/// The user picks the key with "Choose Private Key…" (sandboxed, the app can read only files the user selected); it's then saved in Keychain.
struct HostForm: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = "mac mini"
    @State private var host = ""
    @State private var port = "22"
    @State private var user = ""
    @State private var hcPath = ""
    @State private var key: Data?
    @State private var keyInfo = L("None selected")
    @State private var error = ""

    private var ready: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && !user.isEmpty && Int(port) != nil && key != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Add Host · SSH"))
                .font(Theme.ui(15, .semibold))
                .foregroundStyle(Theme.t1)
            Text(L("That Mac needs Remote Login turned on and hc installed"))
                .font(Theme.ui(12))
                .foregroundStyle(Theme.t3)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                row(L("Name"), $name, "mac mini")
                row(L("Address"), $host, L("100.64.x.x or host name"))
                row(L("Port"), $port, "22")
                row(L("User"), $user, L("User name on that Mac"))
                row(L("hc path"), $hcPath, user.isEmpty ? L("/Users/<user>/.local/bin/hc") : "/Users/\(user)/.local/bin/hc")
                GridRow {
                    Text(L("Private key")).font(Theme.ui(12)).foregroundStyle(Theme.t2)
                    HStack(spacing: 10) {
                        Button(L("Choose Private Key…")) { pickKey() }
                            .buttonStyle(SecondaryButtonStyle())
                        Text(keyInfo)
                            .font(Theme.ui(12))
                            .foregroundStyle(key == nil ? Theme.t3 : Theme.t1)
                            .lineLimit(1)
                    }
                }
            }

            Text(L("The private key is stored only in this Mac's Keychain (islet's own item) and isn't copied anywhere else. The host fingerprint is saved on first connection; if it ever doesn't match, islet won't connect."))
                .font(Theme.ui(11))
                .foregroundStyle(Theme.t3)
                .fixedSize(horizontal: false, vertical: true)

            if !error.isEmpty {
                Text(error).font(Theme.ui(12)).foregroundStyle(Theme.danger)
            }

            HStack {
                Spacer()
                Button(L("Cancel")) { dismiss() }
                    .buttonStyle(PlainTextButtonStyle())
                    .keyboardShortcut(.escape, modifiers: [])
                Button(L("Connect")) { connect() }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!ready)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(Theme.solid)
    }

    private func row(_ label: String, _ text: Binding<String>, _ placeholder: String) -> some View {
        GridRow {
            Text(label).font(Theme.ui(12)).foregroundStyle(Theme.t2)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .font(Theme.ui(13))
                .frame(width: 320)
        }
    }

    /// Opens ~/.ssh (in the sandbox NSHomeDirectory is the container, so the real home comes from the user record)
    private func pickKey() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.message = L("Choose an SSH private key (for example ~/.ssh/id_ed25519, not the .pub file)")
        panel.prompt = L("Choose This Key")
        if let pw = getpwuid(getuid()) {
            panel.directoryURL = URL(fileURLWithPath: String(cString: pw.pointee.pw_dir)).appendingPathComponent(".ssh")
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            _ = try OpenSSHKey.parse(data)
            key = data
            keyInfo = L("%@ · format OK", url.lastPathComponent)
            error = ""
            AppLog.write("用户选了私钥文件 \(url.lastPathComponent)（内容不记日志）")
        } catch {
            key = nil
            keyInfo = L("None selected")
            self.error = L("This file can't be used: %@", error)
        }
    }

    private func connect() {
        guard let key, let p = Int(port) else { return }
        let u = user.trimmingCharacters(in: .whitespaces)
        let path = hcPath.trimmingCharacters(in: .whitespaces)
        let cfg = HostConfig(
            name: name.isEmpty ? "mac mini" : name,
            ssh: SSHTarget(host: host.trimmingCharacters(in: .whitespaces), port: p, user: u),
            hcPath: path.isEmpty ? "/Users/\(u)/.local/bin/hc" : path)
        model.connect(cfg, key: key)
        dismiss()
    }
}
