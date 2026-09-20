# The Homebrew cask for Ties. This file is the source of truth; publishing a release means copying
# it to the tap repository as Casks/ties.rb with `version` and `sha256` filled in. docs/release.md
# has the steps. `sha256` stays as a placeholder here because the DMG it describes does not exist
# until the release workflow has built it.
cask "ties" do
  version "0.3.0"
  sha256 "REPLACE_ON_RELEASE"

  url "https://github.com/1-800-CASUALME/ties/releases/download/v#{version}/Ties.dmg"
  name "Ties"
  desc "Turns your Mac's address book into a network you can ask questions of"
  homepage "https://github.com/1-800-CASUALME/ties"

  livecheck do
    url :url
    strategy :github_latest
  end

  # Ties reads Contacts and, optionally, the Messages and Mail stores, which needs macOS 15.
  depends_on macos: ">= :sequoia"

  app "Ties.app"

  # `brew uninstall --zap ties` is the "leave nothing behind" uninstall, so this takes the database
  # with it. A plain `brew uninstall` removes only the app and leaves the data alone.
  zap trash: [
    "~/Library/Application Support/Ties",
    "~/Library/Preferences/com.asim.ties.plist",
    "~/Library/Saved Application State/com.asim.ties.savedState",
  ]
end
