class Ocoreai < Formula
  desc "Native AI agent for Apple Silicon — local inference, open models"
  homepage "https://github.com/uingei/ocoreai"
  url "https://github.com/uingei/ocoreai/releases/download/v0.1.19/ocoreai-0.1.19.dmg"
  sha256 "206b174c1979d0e8853092bdba38ff26c485985b9f50d2421512a6ea9f97720b"
  license "MIT"

  depends_on macos: :sonoma
  depends_on arch: :arm64_current

  def install
    # Mount the DMG and copy the app bundle
    system "hdiutil", "attach", "-readonly", "-nobrowse",
           "-mountpoint", "mnt", staged_path
    system "cp", "-R", "mnt/ocoreai.app", "#{appdir}"
    system "hdiutil", "detach", "mnt", "-force"
  end

  def caveats
    <<~EOS
      ocoreai is a GUI application. Launch it from:
        #{appdir}/ocoreai.app

      First launch: the app is ad-hoc signed and not notarised.
      If Gatekeeper refuses, right-click the app → Open → Open.

      Models download on first run from the built-in recommended list.
      Config lives at ~/.ocoreai/config.yaml
    EOS
  end

  test do
    # Verify the app bundle exists and is executable
    assert_predicate "#{appdir}/ocoreai.app/Contents/MacOS/ocoreai", :executable?
  end
end