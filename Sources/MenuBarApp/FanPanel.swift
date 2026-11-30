import SwiftUI
import FanWire

struct FanPanel: View {
    @ObservedObject var monitor: FanMonitor
    @State private var editing = false
    @State private var confirmRemoval = false

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(width: 374)
        .frame(maxHeight: 640)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { monitor.openPanel() }
        .onDisappear { monitor.closePanel() }
        .alert("Remove the fan helper?", isPresented: $confirmRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Remove Helper", role: .destructive) { monitor.uninstall() }
        } message: {
            Text("Removing the helper ends any Ciru fan profile, including one selected from the command line.")
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 9) {
                Image(systemName: "fanblades.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ciru Fan Control").font(.headline)
                    Text(device).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    Button("Refresh Readings") { monitor.retry() }
                    if monitor.registration == .enabled || monitor.registration == .requiresApproval {
                        Button("Remove Helper…") { confirmRemoval = true }.disabled(monitor.working)
                    }
                    Divider()
                    Button("Quit Ciru Fan Control") { NSApp.terminate(nil) }
                        .keyboardShortcut("q")
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Fan control options")
            }
            Divider()
            if editing {
                CurveEditor(monitor: monitor, done: { editing = false })
            } else {
                dashboard
            }
            if let error = monitor.actionError {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: "exclamationmark.circle")
                    Text(error).frame(maxWidth: .infinity, alignment: .leading)
                    Button { monitor.actionError = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss error")
                }
                .font(.caption)
                .foregroundStyle(.primary)
            }
        }
        .padding(16)
    }

    private var device: String {
        guard let sample = monitor.status else { return "Reading hardware…" }
        return [sample.chip, sample.model].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var dashboard: some View {
        let sample = monitor.status
        let selectable = monitor.canControl
        let controlling = monitor.connected && sample?.preset != .auto
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                FanReading(label: "Fan 0", speed: sample?.fan0, target: sample?.fan0Target, maximum: sample?.maximum)
                FanReading(label: "Fan 1", speed: sample?.fan1, target: sample?.fan1Target, maximum: sample?.maximum)
            }
            VStack(spacing: 9) {
                HStack {
                    Text("Thermals").font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "bolt.fill").foregroundStyle(.secondary)
                    Text(reading(sample?.watts, decimals: 1) + " W").monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                HStack(spacing: 8) {
                    temperature("GPU peak", sample?.gpu)
                    temperature("SoC", sample?.soc)
                    temperature("Intake", sample?.intake)
                    temperature("Rear TB5", sample?.rear)
                }
            }
            Divider()
            VStack(spacing: 6) {
                dataRow("Hardware mode", hardwareMode(sample?.fan0Mode, sample?.fan1Mode))
                dataRow(controlling ? "Driving curve" : "Sustained AI reference", sample.flatMap { $0.driver.isEmpty ? nil : $0.driver } ?? "—")
                dataRow(controlling ? "Curve target" : "Reference target", reading(sample?.target) + " RPM")
                dataRow("Commanded", reading(monitor.connected ? sample?.command : nil) + " RPM")
            }
            .font(.callout)
            Divider()
            HStack {
                Menu {
                    ForEach(Preset.allCases.filter { $0 != .custom }, id: \.self) { preset in
                        Button {
                            monitor.select(preset)
                        } label: {
                            if sample?.preset == preset {
                                Label(preset.title, systemImage: "checkmark")
                            } else {
                                Text(preset.title)
                            }
                        }
                    }
                    Divider()
                    Button("Custom Curve…") { editing = true }
                } label: {
                    Text(monitor.connected ? sample?.preset.title ?? "Choose Profile" : "Choose Profile")
                        .frame(maxWidth: .infinity)
                }
                .accessibilityLabel("Fan profile")
                .disabled(!selectable)
                Button("Apple Auto") { monitor.select(.auto) }
                    .help("Return both fans to automatic hardware control")
                    .disabled(!monitor.canReturnToAuto)
            }
            serviceStatus
            if let details = sample?.message, !details.isEmpty, details != "Built for Apple M5 Mac Studio." {
                Text(details).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func temperature(_ label: String, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(reading(value, decimals: 1) + " °C").font(.callout).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func dataRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).monospacedDigit().multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var serviceStatus: some View {
        if !monitor.isRelease {
            statusLine("Read-only preview. Menu-bar fan control requires a notarized release.", icon: "eye")
        }
        if monitor.working {
            HStack { ProgressView().controlSize(.small); Text("Updating fan control…") }.font(.caption)
        } else if let sample = monitor.status, !sample.supported {
            statusLine(sample.message == "Built for Apple M5 Mac Studio." ? "Built for Apple M5 Mac Studio" : "Manual profiles unavailable", icon: "desktopcomputer")
        } else if let conflict = monitor.legacy {
            statusLine("Read-only · " + conflict, icon: "eye")
        } else if monitor.status == nil {
            statusLine("Reading fan and sensor data…", icon: "waveform")
        } else if monitor.isRelease {
            switch monitor.registration {
            case .notRegistered:
                HStack {
                    statusLine("Read-only telemetry", icon: "eye")
                    Spacer()
                    Button("Install Helper…") { monitor.register() }.controlSize(.small)
                }
            case .requiresApproval:
                HStack {
                    statusLine("Administrator approval required", icon: "lock")
                    Spacer()
                    Button("Open Settings") { monitor.openApprovalSettings() }.controlSize(.small)
                }
            case .enabled:
                if monitor.connected {
                    statusLine("Helper connected", icon: "checkmark.circle")
                } else {
                    HStack {
                        statusLine("Helper unavailable · Read-only", icon: "eye")
                        Spacer()
                        Button("Retry") { monitor.retry() }.controlSize(.small)
                    }
                    if let error = monitor.linkError {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                    }
                }
            case .notFound:
                statusLine("Helper missing. Open the complete app bundle to install it.", icon: "shippingbox")
            @unknown default:
                statusLine("Unknown helper status · Read-only", icon: "eye")
            }
        }
    }

    private func statusLine(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon).font(.caption).foregroundStyle(.secondary)
    }
}

private struct FanReading: View {
    let label: String
    let speed: Double?
    let target: Double?
    let maximum: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(reading(speed))
                    .font(.system(size: 26, weight: .medium, design: .rounded))
                    .monospacedDigit()
                Text("RPM").font(.caption2).foregroundStyle(.secondary)
            }
            GeometryReader { bounds in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    if let speed, let maximum, maximum > 0, speed.isFinite, maximum.isFinite {
                        Capsule().fill(Color.accentColor)
                            .frame(width: bounds.size.width * min(1, max(0, speed / maximum)))
                    }
                }
            }
            .frame(height: 3)
            .accessibilityHidden(true)
            Text("Target " + reading(target) + " RPM")
                .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .combine)
    }
}
