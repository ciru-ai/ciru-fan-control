import Darwin
import FanCore
import FanService
import FanWire
import Foundation

let usage = """
Usage: ciru-fan-ctrl [--status | --auto | --preset NAME | --daemon]
Presets: auto, balanced, sustained-ai, max, custom
Preset changes use the approved helper from a notarized build.
Configure the custom curve in the menu-bar app.
"""

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

func request(_ command: FanRequest) -> FanReply {
    let client = FanClient(cli: true)
    let received = DispatchSemaphore(value: 0)
    var response = FanReply(error: "Timed out reaching the fan helper.")
    client.send(command) { reply in
        response = reply
        received.signal()
    }
    received.wait()
    client.close()
    return response
}

func rendered(_ s: Status) -> String {
    func value(_ x: Double?, digits: Int = 0) -> String {
        x.map { String(format: "%.*f", digits, $0) } ?? "—"
    }
    let fans = "F0=\(value(s.fan0))/\(value(s.fan0Target))(md=\(value(s.fan0Mode))) F1=\(value(s.fan1))/\(value(s.fan1Target))(md=\(value(s.fan1Mode))) [\(value(s.minimum))..\(value(s.maximum))]"
    let thermal = "GPU=\(value(s.gpu, digits: 1))C CMB=\(value(s.soc, digits: 1))C Intake=\(value(s.intake, digits: 1))C RearTB5=\(value(s.rear, digits: 1))C PWR=\(value(s.watts, digits: 1))W"
    let demand = "CurveTarget=\(value(s.target)) RPM"
    let detail = [s.model, s.chip, s.driver, s.command.map { "Command=\(value($0)) RPM" }, s.message]
        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    return "\(fans) | \(thermal) | \(demand)\n\(detail)"
}

func preset(named name: String) -> Preset? {
    switch name.lowercased() {
    case "apple-auto", "apple auto": return .auto
    case "quiet", "quiet/balanced": return .balanced
    case "sustained-ai", "sustained ai": return .sustained
    default: return Preset(rawValue: name.lowercased())
    }
}

let args = Array(CommandLine.arguments.dropFirst())
switch args {
case [], ["--status"]:
    let managed = request(FanRequest(.status)).status
    print(rendered(managed ?? FanController().status()))
    if let managed {
        print("Telemetry source: signed helper · Helper profile: \(managed.preset.title)")
    } else {
        print("Telemetry source: direct SMC · Controller profile unknown")
    }
case ["--help"], ["-h"]:
    print(usage)
case ["--service"]:
    runFanService(headless: false)
case ["--daemon"]:
    runFanService(headless: true)
case ["--watchdog"]:
    runFanWatchdog()
default:
    let selected: Preset
    if args == ["--auto"] { selected = .auto }
    else if args.count == 2, args[0] == "--preset", let match = preset(named: args[1]) { selected = match }
    else { fail(usage, code: EX_USAGE) }
    let reply = request(FanRequest(.select, preset: selected))
    if let error = reply.error { fail(error) }
    guard let status = reply.status else { fail("The helper did not return fan status.") }
    print(rendered(status))
    print("Helper profile: \(status.preset.title)")
}
