cask "glide" do
  version "0.5.4"
  sha256 "ecbffd0df1cf351226947757d2f06f9af456a7b9074e22e1c2fbb6c735ec57c2"

  url "https://github.com/achalaggarwal/Glide/releases/download/v#{version}/Glide-#{version}-macOS.zip"
  name "Glide"
  desc "Use a Siri Remote as a trackpad and shortcut controller"
  homepage "https://github.com/achalaggarwal/Glide"

  depends_on macos: :sonoma

  app "Glide.app"

  uninstall quit: "local.glide.remote"

  zap trash: [
    "~/Library/Application Support/Glide/settings.json",
    "~/Library/Preferences/local.glide.remote.plist",
  ]

  caveats <<~EOS
    Manage optional microphone support in Glide’s Microphone tab.
    After upgrading, choose Quit & Update… to match the helper to the app.
    To remove microphone support, choose Uninstall… before uninstalling Glide.
  EOS
end
