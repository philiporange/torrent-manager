/**
 Add torrent sheet.

 Three input paths mirroring the web client: paste a magnet URI or HTTP(S)
 .torrent URL, or pick a local .torrent file. A single server picker chooses
 the target; the sheet reports success inline and dismisses itself.
 */

import SwiftUI

struct AddTorrentView: View {
    @Environment(\.dismiss) private var dismiss

    let servers: [TorrentServer]

    @State private var uri = ""
    @State private var serverId: String?
    @State private var isSubmitting = false
    @State private var statusMessage: String?
    @State private var isError = false
    @State private var showFilePicker = false

    private var selectedServerId: String? {
        serverId ?? servers.first(where: { $0.is_default == true })?.id ?? servers.first?.id
    }

    private var hasUriInput: Bool {
        !uri.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Target Server") {
                    Picker("Server", selection: $serverId) {
                        ForEach(servers) { server in
                            Text("\(server.name) (\(server.server_type))").tag(String?.some(server.id))
                        }
                    }
                    .pickerStyle(.menu)
                }
                Section("Magnet or URL") {
                    TextField("magnet:?xt=… or https://…", text: $uri, axis: .vertical)
                        .lineLimit(1...4)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    Button {
                        addUri()
                    } label: {
                        if isSubmitting && hasUriInput {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            Text("Add").frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(isSubmitting || !hasUriInput || selectedServerId == nil)
                }
                Section("Torrent File") {
                    Button {
                        showFilePicker = true
                    } label: {
                        Label("Choose .torrent File", systemImage: "folder")
                    }
                    .disabled(isSubmitting || selectedServerId == nil)
                }
                if let statusMessage {
                    Section {
                        Text(statusMessage)
                            .foregroundStyle(isError ? .red : .green)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle("Add Torrent")
            .inlineTitle()
            // The picker has no tag for nil, so seed it with the server the
            // sheet would post to anyway — otherwise it renders blank.
            .onAppear { if serverId == nil { serverId = selectedServerId } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [torrentFileType],
                          allowsMultipleSelection: false) { result in
                Task {
                    guard case .success(let urls) = result, let url = urls.first else { return }
                    await uploadFile(url)
                }
            }
        }
    }

    // MARK: - Actions

    private func addUri() {
        let value = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let serverId = selectedServerId else { return }
        isSubmitting = true
        statusMessage = nil
        Task {
            do {
                try await APIClient.shared.addTorrent(uri: value, serverId: serverId)
                statusMessage = "Added successfully"
                isError = false
                await TorrentsManager.shared.refresh()
                await dismissAfterSuccess()
            } catch {
                statusMessage = error.localizedDescription
                isError = true
                isSubmitting = false
            }
        }
    }

    private func uploadFile(_ url: URL) async {
        guard let serverId = selectedServerId else { return }
        isSubmitting = true
        statusMessage = nil
        do {
            let secured = url.startAccessingSecurityScopedResource()
            defer { if secured { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            try await APIClient.shared.uploadTorrent(data: data, filename: url.lastPathComponent,
                                                     serverId: serverId)
            statusMessage = "Uploaded successfully"
            isError = false
            await TorrentsManager.shared.refresh()
            await dismissAfterSuccess()
        } catch {
            statusMessage = error.localizedDescription
            isError = true
            isSubmitting = false
        }
    }

    private func dismissAfterSuccess() async {
        try? await Task.sleep(for: .seconds(0.8))
        isSubmitting = false
        dismiss()
    }
}
