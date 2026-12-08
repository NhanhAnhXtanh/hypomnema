import Foundation
import HypomnemaAPI
import OpenAPIRuntime

/// The node a computer was paired as, with the token its Node connects with. The token goes to the Node's process and
/// is never shown.
public struct PairedNode: Equatable, Sendable {
    public let id: String
    public let name: String
    public let token: String
}

/// Pairs the computer the app runs on as a node of the control plane it is signed in to, through the Client API as the
/// owner (issue #2363; the architect's answer 2 on #2266, after OpenClaw's administrator-minted enrollment,
/// `docs/gateway/pairing.md:81-103`): a new node taking only the work that names it (`CreateNode` with `named_only`),
/// or, when a node of the computer's name is there already, as after a reinstall, a new token for it
/// (`CreateNodeToken`), since node names are unique.
public struct NodePairing: Sendable {
    /// What the token made for a node that was there already is called, as `hypomnema nodes token list` shows it.
    public static let tokenName = "mac-app"
    /// The longest node name the control plane takes.
    public static let maxName = 64

    private let client: Client

    public init(session: StoredSession, transport: (any ClientTransport)? = nil) {
        client = APIClient.make(
            origin: session.origin, transport: transport ?? APIClient.defaultTransport(),
            cookie: session.cookieHeader)
    }

    /// The name a computer pairs under: its own, as the owner named it, trimmed to what the control plane takes.
    public static func nodeName(computerName: String) -> String {
        let name = computerName.trimmingCharacters(in: .whitespacesAndNewlines)
        return String((name.isEmpty ? "Mac" : name).prefix(maxName))
    }

    public func pair(name: String) async throws -> PairedNode {
        if let existing = try await node(named: name) {
            switch try await client.createNodeToken(
                path: .init(nodeId: existing.id), body: .json(.init(name: Self.tokenName)))
            {
            case .created(let created):
                let token = try created.body.json
                return PairedNode(id: existing.id, name: existing.name, token: token.token)
            case .default(let statusCode, let response):
                throw SessionClient.Failure.rejected(APIClient.message(response, statusCode: statusCode))
            }
        }
        switch try await client.createNode(body: .json(.init(name: name, namedOnly: true))) {
        case .created(let created):
            let body = try created.body.json
            guard let token = body.token else { throw SessionClient.Failure.rejected("The server sent no token.") }
            return PairedNode(id: body.node.id, name: body.node.name, token: token)
        case .default(let statusCode, let response):
            throw SessionClient.Failure.rejected(APIClient.message(response, statusCode: statusCode))
        }
    }

    private func node(named name: String) async throws -> Components.Schemas.Node? {
        switch try await client.listNodes() {
        case .ok(let ok):
            return try ok.body.json.data.first { $0.name == name }
        case .default(let statusCode, let response):
            throw SessionClient.Failure.rejected(APIClient.message(response, statusCode: statusCode))
        }
    }
}
