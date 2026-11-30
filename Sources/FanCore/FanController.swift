import FanWire
import Foundation

private struct ControlError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// The helper serializes calls from XPC, the 1 Hz timer, and lifecycle events.
public final class FanController {
    private let io: FanIO
    private let model: String
    private let chip: String
    public let targetsStudioHardware: Bool
    private var preset: Preset = .auto
    private var curve = CustomCurve()
    private var ramp = Ramp()
    private var badSamples = 0
    private var acquired = false
    private var restorePending = false
    private var notice = ""

    public convenience init() {
        self.init(io: SystemSMC(), model: SystemSMC.systemString("hw.model"),
                  chip: SystemSMC.systemString("machdep.cpu.brand_string"),
                  product: SystemSMC.productName)
    }

    init(io: FanIO, model: String, chip: String, product: String) {
        self.io = io
        self.model = model
        self.chip = chip
        let studioProduct = product == "Mac Studio" || product.hasPrefix("Mac Studio (")
        targetsStudioHardware = (chip == "Apple M5 Ultra" && model == "Mac17,15")
            || (chip == "Apple M5 Max" && studioProduct)
    }

    private func finite(_ key: String) -> Double? {
        guard let value = io.read(key), value.isFinite else { return nil }
        return value
    }

    private func temperature(_ key: String, above low: Double, below high: Double) -> Double? {
        guard let value = finite(key), value > low, value < high else { return nil }
        return value
    }

    private func fanRange(_ fan: Int) -> ClosedRange<Double>? {
        guard let low = finite("F\(fan)Mn"), let high = finite("F\(fan)Mx"),
              low > 0, high >= 2000, high > low, high <= 20_000 else { return nil }
        return low...high
    }

    private func feedbackIsValid(actual: Double?, target: Double?, mode: Double?,
                                 range: ClosedRange<Double>) -> Bool {
        guard let actual, let target, let mode, (mode == 0 || mode == 1) else { return false }
        // A running blower can coast above its rated maximum. Apple Auto can report zero.
        let plausibleTachometer = actual >= 0 && actual <= range.upperBound * 1.15
        let plausibleTarget = range.contains(target) || (mode == 0 && target == 0)
        return plausibleTachometer && plausibleTarget && (mode == 0 || actual > 0)
    }

    public func status() -> Status {
        var result = Status()
        result.model = model
        result.chip = chip
        result.curve = curve
        result.preset = preset
        result.command = ramp.command
        result.message = notice
        guard targetsStudioHardware else {
            result.message = "Built for Apple M5 Mac Studio."
            return result
        }
        guard finite("FNum") == 2 else {
            result.message = [notice, "Two Studio fans could not be verified."].filter { !$0.isEmpty }.joined(separator: " ")
            return result
        }

        result.fan0 = finite("F0Ac")
        result.fan1 = finite("F1Ac")
        result.fan0Target = finite("F0Tg")
        result.fan1Target = finite("F1Tg")
        result.fan0Mode = finite("F0md")
        result.fan1Mode = finite("F1md")
        result.soc = temperature("TCMb", above: 0, below: 125)
        result.rear = temperature("TaRR", above: 0, below: 100)
        result.gpu = ["Tg02", "Tg0A", "Tg1D", "Tg2B", "Tg31", "Tg3L", "Tg41", "Tg4f"]
            .compactMap { temperature($0, above: 15, below: 125) }.max()
        result.intake = ["TaFL", "TaFR", "TaRL"]
            .compactMap { temperature($0, above: 10, below: 100) }.max()
        if let watts = finite("PD0R"), (0...1500).contains(watts) { result.watts = watts }
        let first = fanRange(0), second = fanRange(1)
        if let first, let second {
            result.minimum = max(first.lowerBound, second.lowerBound)
            result.maximum = min(first.upperBound, second.upperBound)
        }
        guard let first, let second,
              feedbackIsValid(actual: result.fan0, target: result.fan0Target, mode: result.fan0Mode, range: first),
              feedbackIsValid(actual: result.fan1, target: result.fan1Target, mode: result.fan1Mode, range: second),
              let low = result.minimum, let high = result.maximum, low < high,
              let gpu = result.gpu, let soc = result.soc, let intake = result.intake,
              let rear = result.rear, let watts = result.watts else {
            result.message = [notice, "Fan limits, feedback, or required sensors are unavailable."].filter { !$0.isEmpty }.joined(separator: " ")
            return result
        }
        result.supported = true
        let sensors = Sensors(gpu: Float(gpu), soc: Float(soc), intake: Float(intake), rear: Float(rear),
                              watts: Float(watts), minimum: Float(low), maximum: Float(high))
        (result.target, result.driver) = sensors.target(for: preset, curve: curve)
        return result
    }

    public func select(_ requested: Preset, curve newCurve: CustomCurve) throws {
        if requested == .auto { try restore(); return }
        guard !restorePending else { throw ControlError(message: notice) }
        if requested == .custom && !newCurve.isValid {
            throw ControlError(message: "Choose a valid Custom curve.")
        }
        let initial = status()
        guard initial.supported else {
            if acquired { try relinquish(reason: initial.message) }
            throw ControlError(message: initial.message)
        }
        // Repeating the same request must not consume one-second hold or decay ticks.
        if requested == preset && (requested != .custom || newCurve == curve) { return }
        // Start a fresh ramp when changing profiles.
        if requested != preset { ramp = Ramp() }
        preset = requested
        if requested == .custom { curve = newCurve }
        badSamples = 0
        notice = ""
        try apply(status())
    }

    private func apply(_ sample: Status) throws {
        guard sample.supported, let target = sample.target,
              let minimum = sample.minimum, let maximum = sample.maximum else {
            try relinquish(reason: sample.message)
            throw ControlError(message: sample.message)
        }
        let command = ramp.next(target, minimum: minimum, maximum: maximum)
        // A failed first write can have taken effect before the transport reported its error.
        acquired = true
        let written = io.write("F0md", 1) && io.write("F1md", 1)
            && io.write("F0Tg", command) && io.write("F1Tg", command)
        let confirmed = written && finite("F0md") == 1 && finite("F1md") == 1
            && finite("F0Tg") == command && finite("F1Tg") == command
        guard confirmed else {
            let reason = "SMC fan write or readback failed."
            try relinquish(reason: reason)
            throw ControlError(message: notice)
        }
    }

    public func tick() {
        if restorePending {
            try? relinquish(reason: "Retrying Apple Auto recovery.")
            return
        }
        guard preset != .auto else { return }
        let sample = status()
        guard sample.supported else {
            badSamples += 1
            if badSamples >= 5 { try? relinquish(reason: "Five consecutive invalid SMC samples.") }
            return
        }
        badSamples = 0
        try? apply(sample)
    }

    public func restore() throws { try relinquish(reason: "") }

    private func relinquish(reason: String) throws {
        // Allow an owner to release after telemetry or FNum becomes unreadable.
        // A fresh recovery process must verify the model and fan count.
        guard targetsStudioHardware, acquired || finite("FNum") == 2 else {
            throw ControlError(message: "Built for Apple M5 Mac Studio with two verified fans.")
        }
        preset = .auto
        ramp = Ramp()
        badSamples = 0
        restorePending = true
        let first = io.write("F0md", 0)
        let second = io.write("F1md", 0)
        let mode0 = finite("F0md"), mode1 = finite("F1md")
        guard first, second, mode0 == 0, mode1 == 0 else {
            notice = [reason, "Apple Auto restoration is unconfirmed and will be retried."].filter { !$0.isEmpty }.joined(separator: " ")
            throw ControlError(message: notice)
        }
        acquired = false
        restorePending = false
        notice = [reason, "Apple Auto confirmed on both fans."].filter { !$0.isEmpty }.joined(separator: " ")
    }
}
