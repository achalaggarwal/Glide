cask "glide" do
  version "0.6.0"
  sha256 "bc4fb1c43009a5af36fca5731588580be597b6f44d3c8b6ace2a20214e5257c9"

  url "https://github.com/achalaggarwal/Glide/releases/download/v#{version}/Glide-#{version}-macOS.zip"
  name "Glide"
  desc "Siri Remote controls, microphone input and offline dictation with TinyASR"
  homepage "https://glide.ach.al/"

  depends_on macos: :sonoma

  app "Glide.app"

  uninstall quit: "local.glide.remote"

  zap trash: [
    "~/Library/Application Support/Glide/settings.json",
    "~/Library/Preferences/local.glide.remote.plist",
  ]

  caveats <<~EOS
    Microphone setup is optional and requires administrator approval.
    If you already use it, choose Microphone → Quit & Update… in Glide.
    For offline English dictation, choose Microphone → Hold Siri → Transcribe.
    The A3592 remote requires Apple silicon and macOS 27.2.1 or later.
    To remove microphone support before uninstalling Glide, choose
    Microphone → Manage Microphone → Uninstall…
  EOS
end
