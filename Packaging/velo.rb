cask "velo" do
  version "@VERSION@"
  sha256 "@SHA256@"

  url "https://github.com/rispika/Velo/releases/download/v#{version}/Velo-#{version}-universal.dmg"
  name "Velo"
  desc "Window tiling, gestures, and app switching for macOS"
  homepage "https://github.com/rispika/Velo"

  depends_on macos: ">= :sonoma"

  app "Velo.app"

  zap trash: "~/Library/Preferences/com.velo.app.plist"
end
