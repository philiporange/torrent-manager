/**
 Add/edit server form.

 Core RPC fields only (the web client's advanced HTTP/SSH/mount options stay
 server-side). Editing sends a partial update. The footer Test button reports
 connection results inline.
 */

import SwiftUI

struct ServerFormView: View {
    @Environment(\.dismiss) private var dismiss

    let server: TorrentServer?

    @State private var name = ""
    @State private var serverType = "rtorrent"
    @State private var host = ""
    @State private var portText = ""
    @State private var username = ""
    @State private var password = ""
    @State private var rpcPath = ""
    @State private var useSSL = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var testResult: String?
    @State private var isTesting = false

    private let types = ["rtorrent", "transmission"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Connection") {
                    TextField("Name", text: $name)
                    Picker("Type", selection: $serverType) {
                        ForEach(types, id: \.self) { Text($0) }
                    }
                    TextField("Host", text: $host)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    TextField("Port", text: $portText)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                    Toggle("Use SSL", isOn: $useSSL)
                }
                Section("Credentials (optional)") {
                    TextField("Username", text: $username)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    SecureField("Password", text: $password)
                    TextField("RPC Path (e.g. /RPC2)", text: $rpcPath)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                Section {
                    Button {
                        Task { await test() }
                    } label: {
                        HStack {
                            if isTesting {
                                ProgressView()
                            } else {
                                Text("Test Connection")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(isTesting || isSaving)
                    if let testResult {
                        Text(testResult)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle(server == nil ? "Add Server" : "Edit Server")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { await save() }
                    }
                    .disabled(isSaving || !isValid)
                }
            }
            .onAppear(perform: populate)
        }
    }

    // MARK: - State

    private var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !host.trimmingCharacters(in: .whitespaces).isEmpty
            && Int(portText) != nil
    }

    private func populate() {
        guard let server else { return }
        name = server.name
        serverType = server.server_type
        host = server.host
        portText = String(server.port)
        username = server.username ?? ""
        password = server.password ?? ""
        rpcPath = server.rpc_path ?? ""
        useSSL = server.use_ssl ?? false
    }

    // MARK: - Actions

    private func save() async {
        guard let port = Int(portText) else { return }
        isSaving = true
        errorMessage = nil
        let trimmedUser = username.trimmingCharacters(in: .whitespaces)
        let trimmedPath = rpcPath.trimmingCharacters(in: .whitespaces)
        do {
            if let server {
                try await APIClient.shared.updateServer(id: server.id, body: UpdateServerBody(
                    name: name,
                    host: host,
                    port: port,
                    username: trimmedUser.isEmpty ? nil : trimmedUser,
                    password: password.isEmpty ? nil : password,
                    rpc_path: trimmedPath.isEmpty ? nil : trimmedPath,
                    use_ssl: useSSL
                ))
            } else {
                try await APIClient.shared.addServer(AddServerBody(
                    name: name,
                    server_type: serverType,
                    host: host,
                    port: port,
                    username: trimmedUser.isEmpty ? nil : trimmedUser,
                    password: password.isEmpty ? nil : password,
                    rpc_path: trimmedPath.isEmpty ? nil : trimmedPath,
                    use_ssl: useSSL
                ))
            }
            await TorrentsManager.shared.refreshServersOnly()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
        isSaving = false
    }

    /// Tests after saving new servers, or directly when editing an existing one.
    private func test() async {
        isTesting = true
        testResult = nil
        do {
            if let server {
                let result = try await APIClient.shared.testServer(id: server.id)
                testResult = result.message
            } else {
                testResult = "Save the server first, then test the connection."
            }
        } catch {
            testResult = error.localizedDescription
        }
        isTesting = false
    }
}
