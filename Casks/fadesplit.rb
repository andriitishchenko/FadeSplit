cask "fadesplit" do
  version "1.0.1"
  # Set by `make pkg` together with the version.
  sha256 "3802e77219b92bf6f0ca09216016523a77a0e7c7088aa929b28cde4fb88317f8"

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
