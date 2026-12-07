import AppKit
import SharedModels
import SwiftUI

struct PasskeyAccountsView: View {
    let address: URL?
    let openNetworkSettings: () -> Void
    @State private var directory: AccountDirectory?
    @State private var name = ""
    @State private var role: AccountRole = .viewer
    @State private var message = ""
    @State private var busy = false
    @State private var removal: AccountSummary?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let url = directory?.passkeyURL {
                Text(url).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    TextField("Account name", text: $name)
                    Picker("Role", selection: $role) {
                        Text("Playback").tag(AccountRole.viewer)
                        Text("Administrator").tag(AccountRole.administrator)
                    }
                    Button("Copy invitation") {
                        let input = AccessAccountRequest(name: name, role: role)
                        Task { await createInvitation(input) }
                    }
                    .disabled(busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } else {
                Text("Turn on HTTPS in Network Access to create passkey invitations.")
                Button("Open Network Settings", action: openNetworkSettings)
                    .disabled(address == nil)
            }

            List(directory?.accounts ?? []) { row in
                HStack {
                    VStack(alignment: .leading) {
                        Text(row.account.name).fontWeight(.medium)
                        Text("\(row.passkeyCount) passkey\(row.passkeyCount == 1 ? "" : "s")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Access for \(row.account.name)", selection: Binding(get: { row.account.role }, set: { newRole in
                        guard newRole != row.account.role else { return }
                        Task { await changeRole(row.id, to: newRole) }
                    })) {
                        Text("Playback").tag(AccountRole.viewer)
                        Text("Administrator").tag(AccountRole.administrator)
                    }
                    .labelsHidden()
                    .frame(width: 132)
                    .disabled(busy)
                    Button("Copy new invite") { Task { await reissue(row.id) } }
                        .disabled(busy || directory?.passkeyURL == nil)
                    Button(role: .destructive) { removal = row } label: { Image(systemName: "trash") }
                        .accessibilityLabel("Remove \(row.account.name)")
                        .disabled(busy)
                }
                .buttonStyle(.borderless)
            }
            if !message.isEmpty { Text(message).font(.callout).textSelection(.enabled) }
            Button("Refresh") { Task { await load() } }.disabled(busy)
        }
        .padding()
        .frame(minWidth: 470, minHeight: 280)
        .task(id: address) { await load() }
        .alert("Remove account?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
               presenting: removal) { row in
            Button("Remove", role: .destructive) { Task { await remove(row.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text("\(row.account.name)’s invitations, sessions and passkeys will stop working.")
        }
    }

    private func load() async {
        do { directory = try await readDirectory() }
        catch { message = error.localizedDescription }
    }

    private func readDirectory() async throws -> AccountDirectory {
        try JSONCoding.decoder().decode(AccountDirectory.self, from: await response(""))
    }

    private func createInvitation(_ input: AccessAccountRequest) async {
        await change {
            let data = try await response("", method: "POST", body: JSONCoding.encoder().encode(input))
            name = ""
            try copyInvitation(data)
        }
    }

    private func reissue(_ id: UUID) async {
        await change { try copyInvitation(await response("/\(id.uuidString)/invite", method: "POST")) }
    }

    private func changeRole(_ id: UUID, to role: AccountRole) async {
        await change {
            _ = try await response("/\(id.uuidString)", method: "PATCH", body: JSONCoding.encoder().encode(AccountRoleRequest(role: role)))
            message = "Account access updated."
        }
    }

    private func remove(_ id: UUID) async {
        await change {
            _ = try await response("/\(id.uuidString)", method: "DELETE")
            message = "Account removed."
        }
    }

    private func change(_ operation: () async throws -> Void) async {
        busy = true
        defer { busy = false }
        do {
            try await operation()
            directory = try await readDirectory()
        } catch { message = error.localizedDescription }
    }

    private func copyInvitation(_ data: Data) throws {
        let invitation = try JSONCoding.decoder().decode(AccountInvitation.self, from: data)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(invitation.url, forType: .string)
        message = "One-time invitation copied. It expires in 30 minutes."
    }

    private func response(_ path: String, method: String = "GET", body: Data? = nil) async throws -> Data {
        guard let address, let url = URL(string: "/api/v1/access/accounts" + path, relativeTo: address) else {
            throw PlatformError.missing("Start the Highlighter server to manage accounts.")
        }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, result) = try await URLSession.shared.data(for: request)
        guard let result = result as? HTTPURLResponse, (200..<300).contains(result.statusCode) else {
            struct Failure: Decodable { let reason: String }
            let reason = (try? JSONDecoder().decode(Failure.self, from: data))?.reason
            throw PlatformError.invalid(reason ?? "Could not update Highlighter accounts.")
        }
        return data
    }
}
