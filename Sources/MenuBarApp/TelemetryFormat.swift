import Foundation

func hardwareMode(_ first: Double?, _ second: Double?) -> String {
    switch (first, second) {
    case (0, 0): return "Apple Auto"
    case (1, 1): return "Manual"
    case (0, 1), (1, 0): return "Mixed"
    default: return "Unknown"
    }
}

func reading(_ value: Double?, decimals: Int = 0) -> String {
    guard let value, value.isFinite else { return "—" }
    return value.formatted(.number.precision(.fractionLength(decimals)))
}

func curveNumber(_ text: String, locale: Locale = .current) -> Double? {
    let scanner = Scanner(string: text.trimmingCharacters(in: .whitespacesAndNewlines))
    scanner.locale = locale
    guard let value = scanner.scanDouble(), scanner.isAtEnd, value.isFinite else { return nil }
    return value
}
