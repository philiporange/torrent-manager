/**
 Settings: account info, API key management, and logout.

 The app itself authenticates with an API key created at login; this screen can
 mint additional keys for scripts and revoke any of them. A newly created key
 is displayed once with a copy button, since the server never shows it again.
 */

import SwiftUI

struct SettingsView: View {
    @ObservedObject private var downloads = FileDownloadManager.shared
    @State private var user: User?
    @State private var apiKeys: [ApiKey] = []
    @State private var isLoading = true
    @State private var showCreateKey = false
    @State private var createdKey: String?
    @State private var toast: Toast?

    var body: some View {
        NavigationStack {
            Form {
                accountSection
                downloadsSection
                apiKeySection
                logoutSection
            }
            .navigationTitle("Settings")
            .task { await load() }
            .refreshable { await load() }
            .toast($toast)
            .sheet(isPresented: $showCreateKey) {
                CreateKeySheet { name in
                    Task { await createKey(named: name) }
                }
            }
        }
    }

    // MARK: - Sections

    private var accountSection: some View {
        Section("Account") {
            LabeledRow(label: "Username", value: user?.username ?? "…")
            if let components = URLComponents(url: APIConfig.baseURL, resolvingAgainstBaseURL: false) {
                LabeledRow(label: "Server", value: components.host ?? "")
                if let port = components.port {
                    LabeledRow(label: "Port", value: String(port))
                }
            }
            if user?.is_admin == true {
                LabeledRow(label: "Role", value: "admin")
            }
        }
    }

    private var downloadsSection: some View {
        Section {
            NavigationLink {
                DownloadsView()
            } label: {
                HStack {
                    Label("Downloads", systemImage: "arrow.down.circle")
                    Spacer()
                    Text(downloads.saved.isEmpty
                         ? "None"
                         : "\(downloads.saved.count) · \(formatBytes(downloads.totalSavedBytes))")
                        .foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("Files saved to this device, ready to share or open in another app.")
        }
    }

    private var apiKeySection: some View {
        Section {
            if let createdKey {
                VStack(alignment: .leading, spacing: 8) {
                    Text(createdKey)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(2)
                    Button {
                        copyToPasteboard(createdKey)
                        toast = Toast(message: "Copied", isError: false)
                    } label: {
                        Label("Copy Key", systemImage: "doc.on.doc")
                            .font(.caption.weight(.medium))
                    }
                }
                .padding(.vertical, 4)
            }
            if apiKeys.isEmpty && !isLoading {
                Text("No API keys")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(apiKeys) { key in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(key.name)
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            if key.revoked {
                                Text("revoked")
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                        }
                        Text(key.prefix + "…")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        if let expires = formatDateISO(key.expires_at) {
                            Text("Expires \(expires)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if !key.revoked {
                            Button(role: .destructive) {
                                Task { await revoke(key) }
                            } label: {
                                Label("Revoke", systemImage: "xmark")
                            }
                        }
                    }
                }
            }
        } header: {
            Text("API Keys")
        } footer: {
            Text("This app signs in with an API key minted at login. Create more for scripts and CLI use.")
        }
    }

    private var logoutSection: some View {
        Section {
            Button(role: .destructive) {
                Task { await APIClient.shared.logout() }
            } label: {
                Text("Sign Out")
                    .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - Actions

    private func load() async {
        do {
            user = try? await APIClient.shared.me()
            apiKeys = try await APIClient.shared.listApiKeys()
        } catch {
            toast = Toast(message: error.localizedDescription, isError: true)
        }
        isLoading = false
    }

    private func createKey(named name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        do {
            let created = try await APIClient.shared.createApiKey(name: trimmed)
            createdKey = created.api_key
            apiKeys = try await APIClient.shared.listApiKeys()
        } catch {
            toast = Toast(message: error.localizedDescription, isError: true)
        }
    }

    private func revoke(_ key: ApiKey) async {
        do {
            try await APIClient.shared.revokeApiKey(prefix: key.prefix)
            apiKeys = try await APIClient.shared.listApiKeys()
            if createdKey?.hasPrefix(key.prefix) == true { createdKey = nil }
        } catch {
            toast = Toast(message: error.localizedDescription, isError: true)
        }
    }
}

// MARK: - Create Key Sheet

/// Minimal sheet collecting a name for a new API key.
struct CreateKeySheet: View {
    @Environment(\.dismiss) private var dismiss
    let onCreate: (String) -> Void

    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                    .autocorrectionDisabled()
            }
            .navigationTitle("New API Key")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        onCreate(name)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .frame(minWidth: 280, minHeight: 130)
    }
}
