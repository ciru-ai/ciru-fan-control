// Integration fixture sends only a status request. The installed helper must
// reject a program with the expected identifier signed by a different signer.
import Foundation

let endpoint = CommandLine.arguments[1]
let connection = NSXPCConnection(machServiceName: endpoint, options: .privileged)
connection.remoteObjectInterface = NSXPCInterface(with: FanXPC.self)
connection.invalidationHandler = { exit(0) }
connection.resume()
let proxy = connection.remoteObjectProxyWithErrorHandler { _ in exit(0) } as! FanXPC
proxy.request(try JSONEncoder().encode(FanRequest(.status))) { _ in
    fputs("Unexpected response to a client with a different signature.\n", stderr)
    exit(1)
}
DispatchQueue.global().asyncAfter(deadline: .now() + 6) { exit(2) }
dispatchMain()
