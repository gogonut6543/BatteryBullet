# Homebrew Tap Cask template (place at Casks/batterybullet.rb in a Homebrew tap).
# Modern Homebrew requires Casks to be installed from a tap rather than a local file path.
cask "batterybullet" do
  version "2.0.0"
  sha256 "5e37872a39fe29abd81699e78cf4a0fe1892838a41c5c0c646988951562a53f4"

  url "https://github.com/gogonut6543/BatteryBullet/releases/download/v#{version}/BatteryBullet-v#{version}-arm64.dmg",
      verified: "github.com/gogonut6543/BatteryBullet/"
  name "BatteryBullet"
  desc "Native Apple Silicon battery longevity, charge control, and power telemetry instrument"
  homepage "https://github.com/gogonut6543/BatteryBullet"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :sonoma"
  depends_on arch: :arm64

  app "BatteryBullet.app"
  binary "#{appdir}/BatteryBullet.app/Contents/MacOS/bb"

  uninstall launchctl: "com.batterybullet.daemon",
            quit:      "com.batterybullet.app",
            script:    {
              executable:   "/bin/sh",
              args:         [
                "-c",
                "if [ -x /Library/PrivilegedHelperTools/batterybulletd ]; then /Library/PrivilegedHelperTools/batterybulletd --restore-hardware || true; fi",
              ],
              sudo:         true,
              must_succeed: false,
            },
            delete:    [
              "/Library/LaunchDaemons/com.batterybullet.daemon.plist",
              "/Library/PrivilegedHelperTools/batterybulletd",
              "/var/run/batterybullet.sock",
            ]

  zap trash:  [
        "~/Library/Application Support/BatteryBullet",
        "~/Library/Preferences/com.batterybullet.app.plist",
      ],
      delete: [
        "/Library/Application Support/BatteryBullet",
        "/var/log/batterybulletd.log",
      ]

  caveats <<~EOS
    BatteryBullet runs live telemetry (and macOS 27 native 80–100% limits) immediately without root privileges.
    To enable sub-80% / exact charge limits, Active Discharge, Cool-Charge fan curves,
    and MagSafe LED control, install the privileged helper daemon from:
      BatteryBullet Settings… -> General -> Install Privileged Helper…
    (Or in Studio Instrument theme: Dashboard -> System & Daemon -> Install Privileged Daemon)
  EOS
end
