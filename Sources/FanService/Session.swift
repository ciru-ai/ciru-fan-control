import Foundation
import FanCore
import FanWire

protocol ServiceFans {
    var targetsStudioHardware: Bool { get }
    func status() -> Status
    func select(_ preset: Preset, curve: CustomCurve) throws
    func tick()
    func restore() throws
}

extension FanController: ServiceFans {}

protocol RecoveryMonitor {
    func check() throws
}

extension Watchdog: RecoveryMonitor {}

// Accessed only on the main queue, including requests, timer, power, and signals.
final class Session {
    private let controller: ServiceFans
    private let createLock: () throws -> WriterLock
    private let checkOwnership: () throws -> Void
    private let createWatchdog: (WriterLock) throws -> RecoveryMonitor
    private var lock: WriterLock?
    private var watchdog: RecoveryMonitor?
    private var lease = ControlLease()
    private var selection: (Preset, CustomCurve)?
    private var asleep = false
    private var fault: String?
    private var powerMonitoring = false

    init(controller: ServiceFans = FanController(), createLock: @escaping () throws -> WriterLock = { try WriterLock() },
         checkOwnership: @escaping () throws -> Void = LegacyController.check,
         createWatchdog: @escaping (WriterLock) throws -> RecoveryMonitor = Watchdog.init) {
        self.controller = controller
        self.createLock = createLock
        self.checkOwnership = checkOwnership
        self.createWatchdog = createWatchdog
    }

    func enablePowerMonitoring() { powerMonitoring = true }

    private func ownership() throws -> WriterLock {
        if lock == nil { lock = try createLock() }
        try checkOwnership()
        guard let lock else { throw ServiceError("Writer lock unavailable.") }
        return lock
    }

    private func protect(_ lock: WriterLock) throws {
        if let watchdog {
            try watchdog.check()
        } else {
            watchdog = try createWatchdog(lock)
        }
    }

    private func resetSelection() {
        selection = nil
        lease.select(client: nil)
    }

    // The caller has just checked external ownership. A dirty marker survives
    // failure until both fan-mode readbacks in restore() confirm Apple Auto.
    private func restore(_ lock: WriterLock) throws {
        try controller.restore()
        try WriterLock.markClean(fd: lock.fd)
        fault = nil
    }

    private func releaseIfDirty() throws {
        guard let lock, try WriterLock.needsRecovery(fd: lock.fd) else { return }
        try checkOwnership()
        try restore(lock)
    }

    func release(client: UUID) throws {
        guard lease.release(client: client) else { return }
        resetSelection()
        try releaseIfDirty()
    }

    func status() -> Status {
        var result = controller.status()
        do { _ = try ownership() }
        catch {
            result.supported = false
            result.message = error.localizedDescription
            return result
        }
        if let fault { result.message = fault }
        return result
    }

    func select(_ preset: Preset, curve: CustomCurve?, client: UUID?) throws {
        if let curve, preset != .custom || !curve.isValid {
            throw ServiceError("Invalid custom curve.")
        }
        let lock: WriterLock
        do { lock = try ownership() }
        catch {
            // A passive instance can acknowledge removal. Describe the actual
            // owner in status; never write a competing owner's automatic mode.
            guard preset == .auto, error is PassiveOwner else { throw error }
            if let held = self.lock, try WriterLock.needsRecovery(fd: held.fd) {
                throw ServiceError("\(error.localizedDescription) Apple Auto recovery is pending.")
            }
            resetSelection()
            fault = error.localizedDescription
            return
        }
        if preset == .auto {
            resetSelection()
            let sample = controller.status()
            let dirty = try WriterLock.needsRecovery(fd: lock.fd)
            let alreadyAuto = sample.fan0Mode == 0 && sample.fan1Mode == 0
            if !dirty && (alreadyAuto || !controller.targetsStudioHardware) {
                fault = nil
                return
            }
            try protect(lock)
            try lock.markDirty()
            try restore(lock)
            fault = nil
            return
        }
        guard powerMonitoring, !asleep else { throw ServiceError("Power monitoring is unavailable or the Mac is sleeping.") }
        let sample = controller.status()
        guard sample.supported else { throw ServiceError(sample.message) }
        if selection == nil, try WriterLock.needsRecovery(fd: lock.fd) { try restore(lock) }
        let configured = curve ?? sample.curve
        try protect(lock)
        try lock.markDirty()
        do {
            try controller.select(preset, curve: configured)
        } catch {
            resetSelection()
            fault = error.localizedDescription
            throw error
        }
        selection = (preset, configured)
        lease.select(client: client)
        fault = nil
    }

    func tick() {
        guard !asleep else { return }
        do {
            // On launch, recover a dirty marker even without a connected client.
            // A previous watchdog might hold the lock briefly; retry next tick.
            if lock == nil { _ = try ownership() }
            guard let lock, try WriterLock.needsRecovery(fd: lock.fd) else { return }
            try checkOwnership()
            guard selection != nil else {
                try restore(lock)
                return
            }
            do { try protect(lock) }
            catch {
                resetSelection()
                try restore(lock)
                throw error
            }
            controller.tick()
            let sample = controller.status()
            if sample.preset == .auto {
                resetSelection()
                fault = sample.message
                if sample.fan0Mode == 0, sample.fan1Mode == 0 {
                    try WriterLock.markClean(fd: lock.fd)
                }
            }
        } catch {
            // Losing proof of ownership cancels manual control. Recovery checks
            // it again before each retry and never writes over another daemon.
            resetSelection()
            fault = error.localizedDescription
        }
    }

    func sleep() {
        asleep = true
        do { try releaseIfDirty() }
        catch {
            resetSelection()
            fault = error.localizedDescription
        }
    }

    func wake() {
        guard asleep else { return }
        asleep = false
        guard let (preset, curve) = selection else { tick(); return }
        do {
            let lock = try ownership()
            try protect(lock)
            try lock.markDirty()
            try controller.select(preset, curve: curve)
        } catch {
            resetSelection()
            fault = error.localizedDescription
        }
    }

    func shutdown() throws {
        resetSelection()
        try releaseIfDirty()
    }
}
