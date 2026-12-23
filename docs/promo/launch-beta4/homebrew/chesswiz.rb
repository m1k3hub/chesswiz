cask "chesswiz" do
  version "1.0.0-beta.7"
  sha256 "efbd43f833d71d38bbf29286e3326c2b6f433dcd5a80105e79744f9c8c5acebe"

  url "https://github.com/m1k3hub/chesswiz/releases/download/v#{version}/Chesswiz-1.0-beta7-macos-universal.dmg",
      verified: "github.com/m1k3hub/chesswiz/"
  name "Chesswiz"
  desc "Free offline chess database, unlimited Stockfish Game Review, and study assistant"
  homepage "https://chesswizapp.com/"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :big_sur"

  app "Chesswiz.app"

  zap trash: [
    "~/.chesswiz",
    "~/Library/Application Support/Chesswiz",
    "~/Library/Preferences/org.chesswiz.Chesswiz.plist",
  ]
end
