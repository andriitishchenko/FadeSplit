cask "fadesplit" do
  version "1.0"
  # Set by `make pkg` together with the version.
  sha256 "d67dfa5a165aad5db9477532c487a3754cc2cf1dd9d1699ab6cdd44d3271109a"

  url "https://github.com/andriitishchenko/FadeSplit/releases/download/v#{version}/FadeSplit-#{version}.pkg"
  name "FadeSplit"
  desc "Splits long music mixes into tracks at the fade-outs"
  homepage "https://github.com/andriitishchenko/FadeSplit"

  auto_updates true
  depends_on macos: :sonoma

  pkg "FadeSplit-#{version}.pkg"

  uninstall quit:    "at.fadesplit",
            pkgutil: "at.fadesplit.pkg"

  zap trash: "~/Library/Preferences/at.fadesplit.plist"
end
