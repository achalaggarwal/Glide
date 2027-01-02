cask "glide" do
  version "0.6.1"
  sha256 "6d80fc1d874e7912f4616f1a4982ebef162fd3a11346b75b4da93bbd19bfb097"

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
