import Foundation

/// Each instance represents one client lease. The daemon releases a menu-bar
/// lease when this connection goes away, including when the app is killed.
public final class FanClient {
    private let queue = DispatchQueue(label: "ai.ciru.fancontrol.client")
    private let service: String
    private var active: NSXPCConnection?
    private var pending: [UUID: (FanReply) -> Void] = [:]

    public init(cli: Bool = false) {
        service = cli ? "ai.ciru.fancontrol.helper.cli" : "ai.ciru.fancontrol.helper"
    }

    public func send(_ request: FanRequest, completion: @escaping (FanReply) -> Void) {
        queue.async { [self] in
            do {
                let bytes = try JSONEncoder().encode(request)
                let connection = try self.connection()
                let id = UUID()
                self.pending[id] = completion
                let proxy = connection.remoteObjectProxyWithErrorHandler { [weak self] error in
                    self?.finish(id, FanReply(error: error.localizedDescription))
                } as? FanXPC
                guard let proxy else {
                    self.finish(id, FanReply(error: "The fan helper is unavailable."))
                    return
                }
                proxy.request(bytes) { [weak self] bytes in
                    let result = bytes.count <= 64 * 1024 ? try? JSONDecoder().decode(FanReply.self, from: bytes) : nil
                    self?.finish(id, result ?? FanReply(error: "The fan helper returned an invalid response."))
                }
                self.queue.asyncAfter(deadline: .now() + 5) { [weak self] in
                    self?.pending.removeValue(forKey: id)?(FanReply(error: "The fan helper timed out. Check status before retrying."))
                }
            } catch {
                completion(FanReply(error: error.localizedDescription))
            }
        }
    }

    private func connection() throws -> NSXPCConnection {
        if let active { return active }
        let requirement = try PeerTrust.requirement(for: ["ai.ciru.fancontrol.cli"])
        let connection = NSXPCConnection(machServiceName: service, options: .privileged)
        connection.setCodeSigningRequirement(requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: FanXPC.self)
        connection.interruptionHandler = { [weak self, weak connection] in
            connection?.invalidate()
            self?.disconnected(connection)
        }
        connection.invalidationHandler = { [weak self, weak connection] in self?.disconnected(connection) }
        active = connection
        connection.resume()
        return connection
    }

    private func finish(_ id: UUID, _ result: FanReply) {
        queue.async { self.pending.removeValue(forKey: id)?(result) }
    }

    private func disconnected(_ connection: NSXPCConnection?) {
        queue.async {
            guard self.active === connection else { return }
            self.active = nil
            self.failPending()
        }
    }

    private func failPending() {
        let callbacks = Array(pending.values)
        pending.removeAll()
        for callback in callbacks { callback(FanReply(error: "The fan helper disconnected.")) }
    }

    public func close() {
        queue.async {
            let connection = self.active
            self.active = nil
            connection?.invalidate()
            self.failPending()
        }
    }

    deinit { active?.invalidate() }
}
