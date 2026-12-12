class ColimaMenu < Formula
  desc "Menu bar app for Colima"
  homepage "https://github.com/wolfm/colima-menu"
  url "https://github.com/wolfm/colima-menu.git", using: :git, tag: "v0.1.1"
  head "https://github.com/wolfm/colima-menu.git", using: :git, branch: "main"

  depends_on :macos

  def install
    system "./build.sh"
    prefix.install "build/ColimaMenu.app"
  end

  service do
    run [opt_prefix/"ColimaMenu.app/Contents/MacOS/ColimaMenu"]
  end
end
