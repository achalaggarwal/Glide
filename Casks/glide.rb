cask "glide" do
  version "0.5.2"
  sha256 "38f57e86f80b61cf4975334c2432564cb093c4786ec7e146e95baa090c66d55f"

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
