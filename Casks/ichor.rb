cask "ichor" do
  version "0.4.0"
  sha256 "034895953e61bfa9456b31461f2365296862eaa376c30e1094d419f735bdb1c0"

  url "https://github.com/RajinH/ichor-notes/releases/download/v#{version}/Ichor-#{version}-arm64.zip"
  name "Ichor"
  desc "Keyboard-first floating notes with a terminal look"
  homepage "https://github.com/RajinH/ichor-notes"

  depends_on arch: :arm64
  depends_on macos: :sequoia

  app "Ichor.app"

  uninstall quit: "io.github.rajinh.ichor"

  # Notes stay in ~/Library/Application Support/Ichor, even with --zap.
  zap trash: "~/Library/Preferences/io.github.rajinh.ichor.plist"

  caveats <<~EOS
    Ichor isn't notarized, so macOS blocks it the first time you open it.
    Close the warning, then go to System Settings > Privacy & Security
    and click Open Anyway.
  EOS
end
