import SwiftUI

struct SourceLabel: View {
    var name: String
    var icon: String?
    var lang: String?
    var body: some View {
        HStack(spacing: 10) {
            RemoteImage(icon, side: 26, placeholder: "square.stack").frame(width: 26, height: 26).clipShape(.rect(cornerRadius: Theme.radius(6)))
            Text(name).lineLimit(1)
            Spacer(minLength: 8)
            if let lang, !lang.isEmpty { Text(lang.uppercased()).font(.caption).foregroundStyle(Theme.muted) }
        }
    }
}

/// Address and login for a server the user runs. Nothing is saved until the server has answered.
struct ServerForm: View {
    var title: String
    var placeholder: String
    var needsLogin: Bool
    var connect: @MainActor (String, String, String) async throws -> Void
    @State private var base = ""
    @State private var user = ""
    @State private var pass = ""
    @State private var error: String?
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                TextField(placeholder, text: $base).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField(needsLogin ? "Username" : "Username (if set)", text: $user).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField(needsLogin ? "Password" : "Password (if set)", text: $pass)
                if let error { Text(error).foregroundStyle(Theme.accent) }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "Connecting" : "Connect") {
                        busy = true
                        error = nil
                        var b = base.trimmingCharacters(in: .whitespaces)
                        if !b.lowercased().hasPrefix("http") { b = "http://" + b }
                        while b.hasSuffix("/") { b.removeLast() }
                        Task {
                            do { try await connect(b, user, pass); dismiss() } catch { self.error = error.localizedDescription }
                            busy = false
                        }
                    }
                    .disabled(busy || base.isEmpty || (needsLogin && user.isEmpty))
                }
            }
        }
    }
}
