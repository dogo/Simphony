class Simphony < Formula
  desc "Orchestrate your Swift Testing tests across Apple simulator runtimes"
  homepage "https://github.com/dogo/Simphony"
  url "https://github.com/dogo/Simphony/releases/download/v0.1.0/simphony-0.1.0-macos-universal.tar.gz"
  # Updated automatically by scripts/package-release.sh and .github/workflows/release.yml
  sha256 "REPLACE_WITH_RELEASE_SHA256"
  license "MIT"
  head "https://github.com/dogo/Simphony.git", branch: "main"

  depends_on :macos
  depends_on macos: :sonoma

  def install
    if build.head?
      system "swift", "build", "--package-path", "CLI", "-c", "release", "--disable-sandbox", "--product", "simphony"
      bin.install "CLI/.build/release/simphony"
    else
      bin.install "simphony"
    end
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/simphony --version")
  end
end
