import Foundation
import FanWire

enum SavedCurve {
    private static let key = "lastAppliedCustomCurve"

    // The helper remembers the last curve in memory. A fresh helper starts in
    // Apple Auto with the default anchors; use the user's saved editor values then.
    static func preferred(for status: Status?, in defaults: UserDefaults = .standard) -> CustomCurve {
        if let status, status.curve.isValid, status.preset == .custom || status.curve != CustomCurve() {
            return status.curve
        }
        guard let data = defaults.data(forKey: key),
              let curve = try? JSONDecoder().decode(CustomCurve.self, from: data),
              curve.isValid else { return CustomCurve() }
        return curve
    }

    static func save(_ curve: CustomCurve, in defaults: UserDefaults = .standard) {
        guard curve.isValid, let data = try? JSONEncoder().encode(curve) else { return }
        defaults.set(data, forKey: key)
    }
}
