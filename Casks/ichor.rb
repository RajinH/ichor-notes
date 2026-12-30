cask "ichor" do
  version "0.3.0"
  sha256 "daa66d22f7931088b8d55cbcf063cba31d80afa7365013905741ea3ffc2980f3"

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
