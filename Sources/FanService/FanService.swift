import Darwin
import Foundation
import FanWire
import IOKit
import IOKit.pwr_mgt

private final class ClientEndpoint: NSObject, FanXPC {
    let session: Session
    let client: UUID?
    private var disconnected = false

    init(session: Session, menu: Bool) {
        self.session = session
        client = menu ? UUID() : nil
    }

    func invalidate() {
        DispatchQueue.main.async {
            self.disconnected = true
            guard let client = self.client else { return }
            do { try self.session.release(client: client) }
            catch { fputs("Fan lease release: \(error.localizedDescription)\n", stderr) }
        }
    }

    func request(_ data: Data, withReply reply: @escaping (Data) -> Void) {
        DispatchQueue.main.async {
            let result: FanReply
            do {
                guard !self.disconnected, data.count <= 4096 else {
                    throw ServiceError("Invalid or expired fan request.")
                }
                let request = try JSONDecoder().decode(FanRequest.self, from: data)
                switch request.action {
                case .status:
                    guard request.preset == nil, request.curve == nil else { throw ServiceError("Unexpected status options.") }
                case .select:
                    guard let preset = request.preset else { throw ServiceError("Missing preset.") }
                    try self.session.select(preset, curve: request.curve, client: self.client)
                case .release:
                    guard request.preset == nil, request.curve == nil, let client = self.client else {
                        throw ServiceError("Invalid lease release.")
                    }
                    try self.session.release(client: client)
                }
                result = FanReply(status: self.session.status())
            } catch {
                result = FanReply(error: error.localizedDescription)
            }
            reply((try? JSONEncoder().encode(result)) ?? Data())
        }
    }
}

private final class ServiceListener: NSObject, NSXPCListenerDelegate {
    let listener: NSXPCListener
    let session: Session
    let menu: Bool
    let requirement: String

    init(service: String, identifier: String, session: Session, menu: Bool) throws {
        listener = NSXPCListener(machServiceName: service)
        requirement = try PeerTrust.requirement(for: [identifier])
        self.session = session
        self.menu = menu
        super.init()
        listener.delegate = self
        listener.resume()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let endpoint = ClientEndpoint(session: session, menu: menu)
        connection.setCodeSigningRequirement(requirement)
        connection.exportedInterface = NSXPCInterface(with: FanXPC.self)
        connection.exportedObject = endpoint
        connection.invalidationHandler = { endpoint.invalidate() }
        connection.interruptionHandler = { [weak connection] in
            endpoint.invalidate()
            connection?.invalidate()
        }
        connection.resume()
        return true
    }
}

private final class PowerMonitor {
    private let session: Session
    private var port: IONotificationPortRef?
    private var notifier: io_object_t = 0
    private var root: io_connect_t = 0

    init(session: Session) throws {
        self.session = session
        root = IORegisterForSystemPower(Unmanaged.passUnretained(self).toOpaque(), &port, { context, _, message, argument in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.handle(message, token: Int(bitPattern: argument))
        }, &notifier)
        guard root != 0, let port else { throw ServiceError("Cannot subscribe to system sleep notifications.") }
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        session.enablePowerMonitoring()
    }

    private func handle(_ message: UInt32, token: Int) {
        // IOKit's public iokit_common_msg() C macros are not imported by Swift.
        switch message {
        case 0xe0000280: // kIOMessageSystemWillSleep
            session.sleep()
            IOAllowPowerChange(root, token)
        case 0xe0000270: // kIOMessageCanSystemSleep
            IOAllowPowerChange(root, token)
        case 0xe0000300: // kIOMessageSystemHasPoweredOn
            session.wake()
        default: break
        }
    }
}

public func runFanService(headless: Bool) -> Never {
    guard geteuid() == 0 else {
        fputs("The fan controller requires root. Use the registered helper for preset changes.\n", stderr)
        exit(EX_NOPERM)
    }
    let session = Session()
    let signals = terminationSignals {
        do { try session.shutdown(); exit(EXIT_SUCCESS) }
        catch {
            fputs("Fan shutdown: \(error.localizedDescription)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }
    do {
        let power = try PowerMonitor(session: session)
        // First recover any state left by an interrupted previous process.
        session.tick()
        var listeners: [ServiceListener] = []
        if headless {
            try session.select(.sustained, curve: nil, client: nil)
        } else {
            let name = "ai.ciru.fancontrol.helper"
            listeners.append(try ServiceListener(service: name, identifier: "ai.ciru.fancontrol",
                                                 session: session, menu: true))
            listeners.append(try ServiceListener(service: name + ".cli", identifier: "ai.ciru.fancontrol.cli",
                                                 session: session, menu: false))
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(20))
        timer.setEventHandler { session.tick() }
        timer.resume()
        withExtendedLifetime((listeners, timer, signals, power)) { dispatchMain() }
    } catch {
        fputs("Fan service: \(error.localizedDescription)\n", stderr)
        do { try session.shutdown() }
        catch { fputs("Fan shutdown: \(error.localizedDescription)\n", stderr) }
        exit(EXIT_FAILURE)
    }
}


func terminationSignals(queue: DispatchQueue = .main, handler: @escaping () -> Void) -> [DispatchSourceSignal] {
    [SIGTERM, SIGINT, SIGHUP].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
        source.setEventHandler(handler: handler)
        source.resume()
        return source
    }
}
