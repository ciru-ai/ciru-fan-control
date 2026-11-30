# Ciru Fan Control

A native macOS menu-bar app and CLI for the **Apple M5 Mac Studio**. Both blowers can respond to a power spike on the next one-second sample, before the GPU heats up. The dashboard shows actual fan speeds, hardware targets, the sensor driving the curve, and the speed the controller is commanding.

![Control-enabled dashboard showing example readings](docs/dashboard.png)

## Install the preview

1. Download the arm64 DMG and its checksum from [GitHub Releases](https://github.com/ciru-ai/ciru-fan-control/releases). The current preview uses a local build signature. Apple Developer ID signing and notarization are pending. macOS may require an individual approval to open it. [Apple’s guide to opening downloaded apps](https://support.apple.com/en-us/102445)
2. Open the DMG, drag **Ciru Fan Control** to **Applications**, eject the image, and launch the app. Click the fan icon in the menu bar to see telemetry.
3. The preview opens in **read-only telemetry mode**. It shows actual RPM, thermal readings, power, and the Sustained AI reference target. Apple requires notarization for apps containing a LaunchDaemon registered through Service Management. The preview therefore keeps menu-bar fan controls disabled. Opening the app through Gatekeeper does not grant helper approval.

**Want it to control the fans automatically after every restart?** Install the standalone **Sustained AI** controller as a macOS system service. It adjusts both fans once per second and runs with Terminal and the menu-bar app closed. The setup uses the CLI already included in the preview DMG and requires an administrator. [Set up automatic cooling at startup](docs/automatic-cooling.md)

**Using a notarized build.** On a supported Studio, choose **Install Helper…** and approve the background item in **System Settings → General → Login Items & Extensions**. Reopen the menu to select a profile. Click **Apple Auto** to hand both fans back to macOS. Quitting the app releases a profile selected in that app. A CLI-selected profile continues under the registered helper. [Apple’s Service Management documentation](https://developer.apple.com/documentation/servicemanagement/smappservice)

**Compatibility.** The app targets arm64 and macOS 14 or later. Manual control requires either an M5 Ultra Studio reporting `Mac17,15`, or an M5 Max with a Mac Studio product name. Both blowers, overlapping RPM limits, valid feedback, and the required sensor groups must be present. The Ultra has been checked on hardware. M5 Max support has been exercised with fixtures. Other M5 models display the hardware notice. An installed legacy `ai.ciru.fan-ctrl` daemon retains control and the app can still display telemetry.

**Upgrade or remove.** Use the **⋯ → Remove Helper…** command before replacing or trashing the app. The app asks the running helper to release control before unregistering it. Quit the app, then replace it or move it to the Trash. Use the app that originally installed the helper when switching signing identities. A read-only preview with no installed helper can be removed by quitting it and moving it to the Trash.

## Profiles

| Profile | Behavior |
| --- | --- |
| Apple Auto | Returns both fan modes to automatic and checks the readbacks. In read-only mode the dashboard shows the Sustained AI curve as a reference. |
| Quiet / Balanced | Uses a gentler idle curve, with independent floors for intake, rear enclosure, GPU, and SoC temperatures. |
| Sustained AI | Uses the highest demand from the five curves below. A power spike to 115 W requests full speed in one sampling interval. The fans take time to reach that speed. |
| Max | Requests the highest speed supported by both fans. |
| Custom | Lets you set two GPU temperature/RPM points. Fixed thermal floors can override these points. The GPU floor reaches maximum at 66 °C and the SoC floor at 70 °C. |

### Sustained AI curve

| Sensor | Temperature or power → requested speed |
| --- | --- |
| Rear TB5 area | 40–52 °C → 1,300–2,500 RPM |
| Warmest chassis intake | 36–46 °C → 1,300–3,200 RPM |
| Hottest available GPU die | 42–52 °C → 1,300–2,600 RPM, then 52–66 °C → 2,600–maximum |
| Combined SoC die | 54–70 °C → 1,600–maximum RPM |
| System power | Up to 35 W contributes zero. Above 35 W, demand rises from 2,200 RPM to maximum at 115 W. |

The controller clamps the highest demand to the shared fan range and rounds in 25 RPM steps. The first sample initializes the command. A subsequent rising or steady command at or above 2,800 RPM arms a 20-sample hold. Once the hold expires, the command falls by up to 100 RPM per second. This preserves the reference controller’s startup and burst behavior. Missing individual GPU sensors are skipped when another valid GPU reading is available.

## Command line

The CLI is bundled inside the app. Set a shell variable to its path, or symlink it into a directory on your PATH.

```sh
fan="/Applications/Ciru Fan Control.app/Contents/MacOS/ciru-fan-ctrl"
"$fan" --status
"$fan" --preset sustained-ai
"$fan" --preset balanced
"$fan" --preset max
"$fan" --preset custom
"$fan" --auto
```

Status works before helper installation and identifies its telemetry source. Preset and Auto requests use the approved helper. For standalone headless operation, `sudo "$fan" --daemon` runs Sustained AI in the foreground. Terminate that process with **Control-C** or **SIGTERM** to return control. Use a single controller on a given Mac.

## Recovery

The helper serializes fan writes and verifies both modes and targets. A write or readback failure, or five consecutive invalid samples during control, triggers Apple Auto recovery. The helper also handles SIGTERM, SIGINT, SIGHUP, UI disconnection, and sleep. A separate recovery process shares the writer lock and watches for an unexpected controller exit. Failed restoration leaves a recovery marker for retry. Confirmation requires successful readback from both fans. Hardware, firmware, or power failures can prevent software from confirming restoration.

## Build from source

Use an Apple silicon Mac with Xcode 16 or later and its command-line tools selected. The Swift package has no external dependencies.

```sh
git clone https://github.com/ciru-ai/ciru-fan-control.git
cd ciru-fan-control
swift test
Scripts/build-dmg.sh --local
Scripts/verify-dmg.sh dist/*.dmg
```

A local preview uses ad-hoc signatures and requires no signing credentials. To sign with an existing code-signing certificate, set `SIGN_IDENTITY` before building. The standalone controller verifies its recovery executable against its own running code signature. The managed UI and CLI connect through separate system Mach services and verify the signing certificate and identifier of their peers.

For a public Developer ID build, configure a **Developer ID Application** identity and a `notarytool` keychain profile on the signing Mac.

```sh
SIGN_IDENTITY="Developer ID Application: Your Organization (TEAMID)" \
NOTARY_PROFILE="your-notary-profile" Scripts/build-dmg.sh --release
```

Release packaging verifies the Developer ID signature, notarizes and staples the app, then signs, notarizes, staples, and assesses the final disk image before copying it to `dist/`. [Apple’s notarization documentation](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

## Verification scope

On an M5 Ultra Studio, adjacent read-only samples from the CLI and the reference daemon matched down to the reported fan speeds, thermal readings, power, and rounded RPM target. A differential run against the reference C implementation matched all 100,000 generated targets, including 50,000 cases near rounding boundaries. Unit tests cover curve and ramp behavior, hardware gating, SMC codecs, partial writes, invalid sensor streaks, and recovery.

Physical manual actuation, sleep/wake, and the complete graphical helper approval and removal flow still require qualification on a dedicated Studio. The preview carries no benchmark claim about GPU clocks, temperature reduction, or workload throughput.

## License

[MIT](LICENSE) · Copyright © 2026 Ciru
