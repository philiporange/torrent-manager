/**
 New feed form: name, URL, target server, delay before adding detected items,
 and enabled toggle.
 */

import SwiftUI

struct FeedFormView: View {
    @Environment(\.dismiss) private var dismiss

    let servers: [TorrentServer]

    @State private var name = ""
    @State private var url = ""
    @State private var serverId: String?
    @State private var delayHours = 0
    @State private var enabled = true
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var selectedServerId: String? {
        serverId ?? servers.first?.id
    }

    private var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && (url.trimmingCharacters(in: .whitespaces).hasPrefix("http://")
                || url.trimmingCharacters(in: .whitespaces).hasPrefix("https://"))
            && selectedServerId != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Feed") {
                    TextField("Name", text: $name)
                    TextField("URL", text: $url)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    Picker("Server", selection: $serverId) {
                        ForEach(servers) { server in
                            Text(server.name).tag(String?.some(server.id))
                        }
                    }
                    Stepper("Delay: \(delayHours)h", value: $delayHours, in: 0...72)
                    Toggle("Enabled", isOn: $enabled)
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Add Feed")
            .inlineTitle()
            // The picker has no tag for nil, so seed it with the server the
            // form would post to anyway — otherwise it renders blank.
            .onAppear { if serverId == nil { serverId = selectedServerId } }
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
        }
    }

    private func save() async {
        guard let serverId = selectedServerId else { return }
        isSaving = true
        errorMessage = nil
        do {
            try await APIClient.shared.addFeed(RSSFeedBody(
                name: name,
                url: url.trimmingCharacters(in: .whitespaces),
                server_id: serverId,
                delay_hours: delayHours,
                enabled: enabled
            ))
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
        isSaving = false
    }
}
