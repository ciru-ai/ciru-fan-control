import Foundation

public enum Preset: String, Codable, CaseIterable {
    case auto, balanced, sustained, max, custom

    public var title: String {
        switch self {
        case .auto: return "Apple Auto"
        case .balanced: return "Quiet / Balanced"
        case .sustained: return "Sustained AI"
        case .max: return "Max"
        case .custom: return "Custom"
        }
    }
}

/// A two-point GPU temperature curve. The controller also applies its fixed thermal floor.
public struct CustomCurve: Codable, Equatable {
    public var coolC, hotC, coolRPM, hotRPM: Double

    public init(coolC: Double = 42, hotC: Double = 66, coolRPM: Double = 1500, hotRPM: Double = 3600) {
        self.coolC = coolC
        self.hotC = hotC
        self.coolRPM = coolRPM
        self.hotRPM = hotRPM
    }

    public var isValid: Bool {
        (15...100).contains(coolC) && (15...100).contains(hotC) && coolC < hotC
            && (500...10000).contains(coolRPM) && (500...10000).contains(hotRPM) && coolRPM <= hotRPM
    }
}

public struct Status: Codable {
    public var model = ""
    public var chip = ""
    public var driver = ""
    public var message = ""
    public var supported = false
    public var preset: Preset = .auto
    public var curve = CustomCurve()
    public var fan0, fan1, fan0Target, fan1Target, fan0Mode, fan1Mode, minimum, maximum: Double?
    public var gpu, soc, intake, rear, watts, target, command: Double?
    public init() {}
}

public enum Action: String, Codable {
    case status, select, release
}

public struct FanRequest: Codable {
    public var action: Action
    public var preset: Preset?
    public var curve: CustomCurve?

    public init(_ action: Action, preset: Preset? = nil, curve: CustomCurve? = nil) {
        self.action = action
        self.preset = preset
        self.curve = curve
    }
}

public struct FanReply: Codable {
    public var status: Status?
    public var error: String?

    public init(status: Status? = nil, error: String? = nil) {
        self.status = status
        self.error = error
    }
}

@objc public protocol FanXPC {
    func request(_ data: Data, withReply reply: @escaping (Data) -> Void)
}
