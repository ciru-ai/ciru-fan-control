import FanWire

struct Sensors {
    var gpu, soc, intake, rear, watts, minimum, maximum: Float

    // Keep the arithmetic in Float to match roundf in the original C controller.
    private func line(_ x: Float, _ lo: Float, _ hi: Float, _ from: Float, _ to: Float) -> Float {
        if x <= lo { return from }
        if x >= hi { return to }
        // Apple clang contracts the C interpolation into an arm64 FMADD.
        return from.addingProduct(to - from, (x - lo) / (hi - lo))
    }

    func target(for preset: Preset, curve: CustomCurve) -> (rpm: Double, driver: String) {
        var candidates: [(String, Float)]
        switch preset {
        case .auto, .sustained:
            candidates = [
                ("Rear TB5", line(rear, 40, 52, 1300, 2500)),
                ("Intake", line(intake, 36, 46, 1300, 3200)),
                ("GPU die", gpu <= 52 ? line(gpu, 42, 52, 1300, 2600)
                                      : line(gpu, 52, 66, 2600, maximum)),
                ("SoC die", line(soc, 54, 70, 1600, maximum)),
                ("System power", watts <= 35 ? 0 : line(watts, 35, 115, 2200, maximum))
            ]
        case .max:
            candidates = [("Max", maximum)]
        case .balanced, .custom:
            // Independent thermal floors still reach the proven hot endpoints.
            candidates = [
                ("Rear TB5", line(rear, 40, 52, minimum, 2500)),
                ("Intake", line(intake, 36, 46, minimum, 3200)),
                ("GPU die", line(gpu, 50, 66, minimum, maximum)),
                ("SoC die", line(soc, 54, 70, minimum, maximum))
            ]
            if preset == .custom {
                candidates.append(("Custom GPU", line(gpu, Float(curve.coolC), Float(curve.hotC),
                                                      Float(curve.coolRPM), Float(curve.hotRPM))))
            } else {
                candidates.append(("Balanced", line(watts, 45, 115, 1250, maximum)))
            }
        }
        var best = candidates[0]
        for candidate in candidates.dropFirst() where candidate.1 > best.1 { best = candidate }
        let bounded = min(maximum, max(minimum, best.1))
        let rounded = (bounded / 25).rounded() * 25
        return (Double(min(maximum, max(minimum, rounded))), best.0)
    }
}

struct Ramp {
    var command: Double?
    private var holdTicks = 0

    mutating func next(_ target: Double, minimum: Double, maximum: Double) -> Double {
        var result = target
        if let previous = command {
            if target >= previous {
                if target >= 2800 { holdTicks = 20 }
            } else if holdTicks > 0 {
                holdTicks -= 1
                result = previous
            } else {
                result = max(target, previous - 100)
            }
        }
        result = min(maximum, max(minimum, result))
        command = result
        return result
    }
}
