import Charts
import FanWire
import SwiftUI

struct CurveEditor: View {
    @ObservedObject var monitor: FanMonitor
    let done: () -> Void
    @State private var coolC: String
    @State private var hotC: String
    @State private var coolRPM: String
    @State private var hotRPM: String

    init(monitor: FanMonitor, done: @escaping () -> Void) {
        self.monitor = monitor
        self.done = done
        let curve = SavedCurve.preferred(for: monitor.status)
        _coolC = State(initialValue: Self.input(curve.coolC))
        _hotC = State(initialValue: Self.input(curve.hotC))
        _coolRPM = State(initialValue: Self.input(curve.coolRPM))
        _hotRPM = State(initialValue: Self.input(curve.hotRPM))
    }

    private static func input(_ value: Double) -> String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...6)))
    }

    private var draft: CustomCurve? {
        guard let cool = curveNumber(coolC),
              let hot = curveNumber(hotC),
              let low = curveNumber(coolRPM),
              let high = curveNumber(hotRPM) else { return nil }
        let curve = CustomCurve(coolC: cool, hotC: hot, coolRPM: low, hotRPM: high)
        return curve.isValid ? curve : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(action: done) { Image(systemName: "chevron.left") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Back to readings")
                Text("Custom GPU curve").font(.headline)
            }
            if let draft {
                let upperRPM = max(draft.hotRPM, monitor.status?.maximum ?? 4000)
                Chart {
                    LineMark(x: .value("GPU °C", 15.0), y: .value("RPM", draft.coolRPM))
                    LineMark(x: .value("GPU °C", draft.coolC), y: .value("RPM", draft.coolRPM))
                        .symbol(.circle)
                    LineMark(x: .value("GPU °C", draft.hotC), y: .value("RPM", draft.hotRPM))
                        .symbol(.circle)
                    LineMark(x: .value("GPU °C", 100.0), y: .value("RPM", draft.hotRPM))
                }
                .chartYAxis { AxisMarks(values: [0.0, (upperRPM / 2).rounded(), upperRPM]) }
                .chartXScale(domain: 15...100)
                .chartYScale(domain: 0...upperRPM)
                .chartXAxisLabel("GPU °C")
                .chartYAxisLabel("RPM")
                .frame(height: 117)
                .accessibilityHidden(true)
            }
            Grid(alignment: .leading, horizontalSpacing: 9, verticalSpacing: 8) {
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Text("GPU °C")
                    Text("Fan RPM")
                }.font(.caption).foregroundStyle(.secondary)
                GridRow {
                    Text("Cool point")
                    field("Cool temperature", $coolC)
                    field("Cool speed", $coolRPM)
                }
                GridRow {
                    Text("Hot point")
                    field("Hot temperature", $hotC)
                    field("Hot speed", $hotRPM)
                }
            }
            .font(.callout)
            if draft == nil {
                Text("Use 15–100 °C and 500–10,000 RPM. Set a higher hot temperature and an equal or higher hot speed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let low = monitor.status?.minimum, let high = monitor.status?.maximum {
                Text("Fan range on this Mac: " + reading(low) + "–" + reading(high) + " RPM.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Label {
                Text("The thermal safety floor stays active and can raise the fan speed above this curve.")
            } icon: {
                Image(systemName: "shield.lefthalf.filled")
            }
            .font(.caption).foregroundStyle(.secondary)
            HStack {
                if !monitor.canControl && !monitor.working {
                    Text("Control unavailable").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Apply Custom Curve") {
                    if let draft { monitor.select(.custom, curve: draft, onSuccess: done) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft == nil || !monitor.canControl)
            }
        }
    }

    private func field(_ label: String, _ value: Binding<String>) -> some View {
        TextField(label, text: value).labelsHidden().textFieldStyle(.roundedBorder)
            .accessibilityLabel(label)
    }
}
