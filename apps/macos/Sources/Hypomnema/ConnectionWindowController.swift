import AppKit
import HypomnemaKit
import SwiftUI

/// The Connection window: the server's address and a sign-in, once (OpenClaw `docs/platforms/mac/remote.md:17-22`,
/// the Connection window; Hypomnema signs in with `POST /session`, `api/openapi.yaml`).
final class ConnectionWindowController: NSWindowController {
    init(
        server: URL?, signedIn: Bool, signIn: @escaping @MainActor (StoredSession) -> Void,
        signOut: @escaping @MainActor () -> Void
    ) {
        let view = ConnectionView(
            address: server.map(Self.display) ?? "", signedInTo: signedIn ? server.map(Self.display) : nil,
            signIn: signIn, signOut: signOut)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Connect to Hypomnema"
        window.styleMask = [.titled, .closable]
        window.setAccessibilityIdentifier("connection-window")
        window.center()
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not used")
    }

    private static func display(_ origin: URL) -> String {
        var text = origin.absoluteString
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }
}

private struct ConnectionView: View {
    @State var address: String
    @State var signedInTo: String?
    @State private var username = ""
    @State private var password = ""
    @State private var problem: String?
    @State private var busy = false
    let signIn: @MainActor (StoredSession) -> Void
    let signOut: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Hypomnema").font(.title2.bold())
            if let signedInTo {
                Text("Signed in to \(signedInTo).").foregroundStyle(.secondary)
                Button("Sign out") {
                    signOut()
                    self.signedInTo = nil
                }
                .accessibilityIdentifier("sign-out")
            }
            Form {
                TextField("Server", text: $address, prompt: Text("https://hypomnema.example.com"))
                    .accessibilityIdentifier("server")
                TextField("User name", text: $username)
                    .textContentType(.username)
                    .accessibilityIdentifier("username")
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .accessibilityIdentifier("password")
            }
            if let problem {
                Text(problem)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("problem")
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Sign in", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || address.isEmpty || username.isEmpty || password.isEmpty)
                    .accessibilityIdentifier("sign-in")
            }
        }
        .padding(24)
        .frame(width: 440)
    }

    private func submit() {
        problem = nil
        let origin: URL
        do {
            origin = try ServerAddress.origin(address)
        } catch {
            problem = String(describing: error)
            return
        }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let session = try await SessionClient(origin: origin).signIn(username: username, password: password)
                password = ""
                signIn(session)
            } catch let failure as SessionClient.Failure {
                problem = failure.description
            } catch {
                problem = "Could not reach \(origin.host ?? "the server"): \(error.localizedDescription)"
            }
        }
    }
}
