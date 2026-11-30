# Run Sustained AI automatically at startup

This is the always-on setup for a supported **Apple M5 Mac Studio**. macOS starts the bundled CLI as a system LaunchDaemon. It selects **Sustained AI** on each launch and adjusts both fans once per second using power and temperature. You can close Terminal, quit the menu-bar app, or log out. The preview app can still display live telemetry.

If your Studio already runs the original `ai.ciru.fan-ctrl` service, it already has this behavior. Use one fan controller at a time. If you installed the app-managed helper, choose **⋯ → Remove Helper…** before using this standalone setup.

## Try the curve first

Download the DMG and its `.sha256` file from the [preview release](https://github.com/ciru-ai/ciru-fan-control/releases/tag/v0.1.0-preview.1). In the download directory, verify the image before running the controller as administrator.

```sh
shasum -a 256 -c Ciru-Fan-Control-0.1.0-arm64-preview.dmg.sha256
```

After the check prints **OK**, drag the app into **Applications**. Open Terminal and start the controller.

```sh
fan="/Applications/Ciru Fan Control.app/Contents/MacOS/ciru-fan-ctrl"
"$fan" --status
sudo "$fan" --daemon
```

The last command stays in the foreground. In a second Terminal window, run `"/Applications/Ciru Fan Control.app/Contents/MacOS/ciru-fan-ctrl" --status`. With Sustained AI controlling the hardware, both fans should show `md=1`. Press **Control-C** in the first window and check again for `md=0` on both fans. If hardware checks fail or another controller owns the fans, resolve that before enabling startup.

## Enable at startup

On a fresh installation, paste this block into Terminal. It installs a root-owned copy of the CLI and a system job. It starts the controller immediately and again when macOS boots.

```sh
(
  set -eu
  fan="/Applications/Ciru Fan Control.app/Contents/MacOS/ciru-fan-ctrl"
  label=ai.ciru.fancontrol.headless
  job="/Library/LaunchDaemons/$label.plist"
  bin="/Library/Ciru Fan Control/ciru-fan-ctrl"

  if [ -e "$job" ] || [ -e "${bin%/*}" ] || /bin/launchctl print "system/$label" >/dev/null 2>&1; then
    echo "An existing standalone installation was found. Follow the removal steps before reinstalling." >&2
    exit 1
  fi
  /usr/bin/codesign --verify --strict -R='identifier "ai.ciru.fancontrol.cli"' "$fan"
  stage=$(mktemp -d)
  trap 'rm -f "$stage/job.plist"; rmdir "$stage"' EXIT
  cat > "$stage/job.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>ai.ciru.fancontrol.headless</string>
  <key>ProgramArguments</key><array>
    <string>/Library/Ciru Fan Control/ciru-fan-ctrl</string>
    <string>--daemon</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>AbandonProcessGroup</key><true/>
  <key>StandardErrorPath</key><string>/var/log/ai.ciru.fancontrol.headless.log</string>
</dict></plist>
PLIST
  /usr/bin/plutil -lint "$stage/job.plist"
  sudo /bin/mkdir -m 0755 "${bin%/*}"
  sudo /usr/bin/install -o root -g wheel -m 0755 "$fan" "$bin"
  /usr/bin/codesign --verify --strict -R='identifier "ai.ciru.fancontrol.cli"' "$bin"
  sudo /usr/bin/install -o root -g wheel -m 0644 "$stage/job.plist" "$job"
  sudo /bin/launchctl enable "system/$label"
  sudo /bin/launchctl bootstrap system "$job"
)
```

## Check it now and after reboot

```sh
sudo launchctl print system/ai.ciru.fancontrol.headless
"/Library/Ciru Fan Control/ciru-fan-ctrl" --status
```

Look for **state = running** in the first command and **md=1 on both fans** in the second. With direct SMC telemetry, `Controller profile unknown` is expected. The standalone process selects Sustained AI through its `--daemon` argument. A sensor or write fault can return the fans to Apple Auto while the process is still running. For startup errors, check `sudo tail -n 30 /var/log/ai.ciru.fancontrol.headless.log`.

## Return to Apple Auto or upgrade

Unload the standalone job, then check both fan modes.

```sh
sudo launchctl bootout system/ai.ciru.fancontrol.headless
"/Library/Ciru Fan Control/ciru-fan-ctrl" --status
```

Allow a moment for shutdown and confirm **md=0 on both fans**. Leave the binary in place until you confirm restoration. Removing the installed files prevents startup at the next boot. If installation stopped before the job loaded, check fan modes with the CLI inside Applications before removing the files that were created.

```sh
sudo rm "/Library/LaunchDaemons/ai.ciru.fancontrol.headless.plist"
sudo rm "/Library/Ciru Fan Control/ciru-fan-ctrl"
sudo rmdir "/Library/Ciru Fan Control"
```

For an upgrade, remove the old job first, replace the app in Applications, and repeat the startup setup. The CLI inside the app and the root-owned copy are separate files.

This configuration uses the preview’s standalone controller. Physical actuation, reboot, and sleep/wake with this setup still need qualification on a dedicated Studio. [Hardware verification scope](../README.md#verification-scope)
