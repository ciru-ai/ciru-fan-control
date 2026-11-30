import AppKit
import Combine
import FanCore
import FanWire
import ServiceManagement

// Only launchd registration and telemetry run locally. Fan control goes through the helper.
// Accessed exclusively on FanMonitor.worker, including the service object.
private final class HardwareReader: @unchecked Sendable {
    lazy var service = SMAppService.daemon(plistName: "ai.ciru.fancontrol.helper.plist")
    private lazy var controller = FanController()
    private var lastCheck = Date.distantPast
    private var conflict: String?

    func readStatus() -> Status { controller.status() }

    // The daemon repeats its own guard before acquiring control. This UI check also
    // prevents offering registration over an existing installation.
    func legacyConflict(force: Bool = false) -> String? {
        if !force, Date().timeIntervalSince(lastCheck) < 10 { return conflict }
        if FileManager.default.fileExists(atPath: "/Library/LaunchDaemons/ai.ciru.fan-ctrl.plist") {
            conflict = "The existing ciru-fan-ctrl service is installed."
            lastCheck = Date()
            return conflict
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = ["print", "system/ai.ciru.fan-ctrl"]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
            switch task.terminationStatus {
            case 0: conflict = "The existing ciru-fan-ctrl service controls this Mac."
            case 113: conflict = nil // launchctl: service not found
            default: conflict = "Couldn’t check for an existing fan service."
            }
        } catch {
            conflict = "Couldn’t check for an existing fan service."
        }
        lastCheck = Date()
        return conflict
    }
}

@MainActor
final class FanMonitor: ObservableObject {
    @Published private(set) var status: Status?
    @Published private(set) var registration = SMAppService.Status.notRegistered
    @Published private(set) var connected = false
    @Published private(set) var working = false
    @Published private(set) var legacy: String?
    @Published private(set) var linkError: String?
    @Published var actionError: String?

    private let reader = HardwareReader()
    private let worker = DispatchQueue(label: "ai.ciru.fancontrol.monitor", qos: .utility)
    private let client = FanClient()
    private var timer: Timer?
    private var pollID: UInt = 0
    private var polling = false

    let isRelease: Bool

    init(channel: String? = Bundle.main.object(forInfoDictionaryKey: "CiruDistributionChannel") as? String) {
        isRelease = channel == "release"
    }

    var canControl: Bool {
        isRelease && connected && registration == .enabled && legacy == nil && status?.supported == true && !working
    }

    var canReturnToAuto: Bool {
        // A pending restore already reports the Auto preset. The helper can safely
        // release its own control even when current sensor verification fails.
        isRelease && !working && connected && registration == .enabled && status != nil
    }

    func openPanel() {
        refresh()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func closePanel() {
        timer?.invalidate()
        timer = nil
    }

    func terminate() {
        closePanel()
        // Invalidating releases this connection's UI lease, including on system quit.
        client.close()
    }

    func refresh() {
        guard !working, !polling else { return }
        polling = true
        pollID &+= 1
        let id = pollID
        worker.async { [reader] in
            let registration = reader.service.status
            let conflict = reader.legacyConflict()
            DispatchQueue.main.async {
                guard id == self.pollID else { return }
                self.registration = registration
                self.legacy = conflict
                if registration == .enabled {
                    self.pollHelper(id)
                } else {
                    self.linkError = nil
                    self.pollLocal(id)
                }
            }
        }
    }

    private func pollHelper(_ id: UInt) {
        client.send(FanRequest(.status)) { reply in
            DispatchQueue.main.async {
                guard id == self.pollID else { return }
                if let status = reply.status, reply.error == nil {
                    self.status = status
                    self.connected = true
                    self.linkError = nil
                    self.polling = false
                } else {
                    self.linkError = reply.error ?? "The helper returned no readings."
                    self.pollLocal(id)
                }
            }
        }
    }

    private func pollLocal(_ id: UInt) {
        connected = false
        worker.async { [reader] in
            let sample = reader.readStatus()
            DispatchQueue.main.async {
                guard id == self.pollID else { return }
                self.status = sample
                self.polling = false
            }
        }
    }

    func retry() {
        actionError = nil
        refresh()
    }

    private func startAction() {
        pollID &+= 1 // Drop a pre-action reading if its reply arrives after selection.
        polling = false
        actionError = nil
        working = true
    }

    private func finishAction(_ error: String? = nil) {
        actionError = error
        working = false
        refresh()
    }

    func select(_ preset: Preset, curve: CustomCurve? = nil, onSuccess: (() -> Void)? = nil) {
        guard preset == .auto ? canReturnToAuto : canControl,
              preset != .custom || curve?.isValid == true else { return }
        startAction()
        client.send(FanRequest(.select, preset: preset, curve: curve)) { reply in
            DispatchQueue.main.async {
                if let sample = reply.status { self.status = sample }
                if let error = reply.error {
                    self.finishAction(error)
                    return
                }
                guard let sample = reply.status, sample.preset == preset else {
                    self.finishAction("The helper didn’t confirm the requested profile.")
                    return
                }
                if preset == .custom { SavedCurve.save(sample.curve) }
                self.finishAction()
                onSuccess?()
            }
        }
    }

    func register() {
        guard isRelease, !working, legacy == nil, registration == .notRegistered, status?.supported == true else { return }
        startAction()
        worker.async { [reader] in
            let conflict = reader.legacyConflict(force: true)
            do {
                if conflict == nil { try reader.service.register() }
                DispatchQueue.main.async { self.finishAction(conflict) }
            } catch {
                let message = reader.service.status == .requiresApproval ? nil : error.localizedDescription
                DispatchQueue.main.async { self.finishAction(message) }
            }
        }
    }

    func uninstall() {
        guard !working, registration == .enabled || registration == .requiresApproval else { return }
        startAction()
        if registration == .requiresApproval {
            // An unapproved daemon cannot be running.
            unregister()
            return
        }
        // An explicit uninstall also ends a CLI-selected profile. Wait for the
        // daemon to acknowledge Apple Auto before asking launchd to remove it.
        client.send(FanRequest(.select, preset: .auto)) { reply in
            DispatchQueue.main.async {
                if let error = reply.error {
                    self.finishAction("Couldn’t confirm Apple Auto. " + error)
                } else if reply.status?.preset == .auto {
                    self.unregister()
                } else {
                    self.finishAction("The helper didn’t confirm Apple Auto. Try removing it again.")
                }
            }
        }
    }

    private func unregister() {
        worker.async { [reader] in
            do {
                try reader.service.unregister()
                DispatchQueue.main.async {
                    self.connected = false
                    self.client.close()
                    self.finishAction()
                }
            } catch {
                DispatchQueue.main.async { self.finishAction(error.localizedDescription) }
            }
        }
    }

    func openApprovalSettings() {
        guard isRelease else { return }
        SMAppService.openSystemSettingsLoginItems()
    }
}
