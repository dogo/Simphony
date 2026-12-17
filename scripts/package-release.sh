#!/usr/bin/env bash
set -euo pipefail

# Package Simphony CLI release archives (arm64, x86_64, universal),
# verify zero Testing framework linkage, compute SHA-256 checksums,
# and render Formula/simphony.rb.
#
# Usage:
#   scripts/package-release.sh <version> [--output <dir>] [--arch-mode universal|host]
#
# Examples:
#   scripts/package-release.sh 0.1.0
#   scripts/package-release.sh 0.1.0 --output dist --arch-mode host

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <version> [--output <dir>] [--arch-mode universal|host]" >&2
  exit 1
fi

RAW_VERSION="$1"
shift
VERSION="${RAW_VERSION#v}"
TAG="v${VERSION}"
OUTPUT_DIR="dist"
ARCH_MODE="universal"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --output)
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --arch-mode)
      ARCH_MODE="$2"
      shift 2
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="${REPO_ROOT}/${OUTPUT_DIR}"
STAGE_ROOT="${DIST_DIR}/staging"
rm -rf "${STAGE_ROOT}"
mkdir -p "${DIST_DIR}" "${STAGE_ROOT}"

verify_binary() {
  local bin_path="$1"
  local label="$2"

  echo "==> Verifying ${label} binary (${bin_path})"
  if otool -L "${bin_path}" | grep -qi testing; then
    echo "ERROR: ${label} binary unexpectedly links Testing framework" >&2
    exit 1
  fi
  if nm -u "${bin_path}" | grep -qi testing; then
    echo "ERROR: ${label} binary unexpectedly references Testing symbols" >&2
    exit 1
  fi
}

package_archive() {
  local bin_path="$1"
  local archive_name="$2"
  local stage_dir="${STAGE_ROOT}/${archive_name}"

  mkdir -p "${stage_dir}"
  cp "${bin_path}" "${stage_dir}/simphony"
  chmod +x "${stage_dir}/simphony"
  cp "${REPO_ROOT}/LICENSE" "${stage_dir}/LICENSE"
  cp "${REPO_ROOT}/README.md" "${stage_dir}/README.md"

  tar -czf "${DIST_DIR}/${archive_name}.tar.gz" -C "${stage_dir}" simphony LICENSE README.md
  echo "==> Packaged ${DIST_DIR}/${archive_name}.tar.gz"
}

ARCHIVES=()

if [[ "${ARCH_MODE}" == "host" ]]; then
  HOST_ARCH="$(uname -m)"
  echo "==> Building Simphony CLI (${HOST_ARCH})..."
  swift build --package-path "${REPO_ROOT}/CLI" -c release --product simphony
  HOST_BIN="${REPO_ROOT}/CLI/.build/release/simphony"
  verify_binary "${HOST_BIN}" "${HOST_ARCH}"

  REPORTED_VERSION="$("${HOST_BIN}" --version | tr -d '[:space:]')"
  if [[ "${REPORTED_VERSION}" != "${VERSION}" ]]; then
    echo "ERROR: Binary version '${REPORTED_VERSION}' does not match release version '${VERSION}'" >&2
    exit 1
  fi

  ARCHIVE_NAME="simphony-${VERSION}-macos-${HOST_ARCH}"
  package_archive "${HOST_BIN}" "${ARCHIVE_NAME}"
  ARCHIVES+=("${ARCHIVE_NAME}.tar.gz")
elif [[ "${ARCH_MODE}" == "universal" ]]; then
  echo "==> Building Simphony CLI (arm64)..."
  swift build --package-path "${REPO_ROOT}/CLI" -c release --arch arm64 --product simphony
  ARM64_BIN="$(swift build --package-path "${REPO_ROOT}/CLI" -c release --arch arm64 --show-bin-path)/simphony"
  verify_binary "${ARM64_BIN}" "arm64"

  echo "==> Building Simphony CLI (x86_64)..."
  swift build --package-path "${REPO_ROOT}/CLI" -c release --arch x86_64 --product simphony
  X86_BIN="$(swift build --package-path "${REPO_ROOT}/CLI" -c release --arch x86_64 --show-bin-path)/simphony"
  verify_binary "${X86_BIN}" "x86_64"

  UNIVERSAL_BIN="${STAGE_ROOT}/simphony-universal"
  lipo -create -output "${UNIVERSAL_BIN}" "${ARM64_BIN}" "${X86_BIN}"
  verify_binary "${UNIVERSAL_BIN}" "universal"

  REPORTED_VERSION="$("${UNIVERSAL_BIN}" --version | tr -d '[:space:]')"
  if [[ "${REPORTED_VERSION}" != "${VERSION}" ]]; then
    echo "ERROR: Binary version '${REPORTED_VERSION}' does not match release version '${VERSION}'" >&2
    exit 1
  fi

  package_archive "${ARM64_BIN}" "simphony-${VERSION}-macos-arm64"
  package_archive "${X86_BIN}" "simphony-${VERSION}-macos-x86_64"
  package_archive "${UNIVERSAL_BIN}" "simphony-${VERSION}-macos-universal"

  ARCHIVES+=(
    "simphony-${VERSION}-macos-arm64.tar.gz"
    "simphony-${VERSION}-macos-x86_64.tar.gz"
    "simphony-${VERSION}-macos-universal.tar.gz"
  )
else
  echo "Invalid --arch-mode '${ARCH_MODE}'. Expected 'universal' or 'host'." >&2
  exit 1
fi

echo "==> Generating checksums.txt"
(
  cd "${DIST_DIR}"
  shasum -a 256 "${ARCHIVES[@]}" > checksums.txt
)
cat "${DIST_DIR}/checksums.txt"

if [[ "${ARCH_MODE}" == "universal" ]]; then
  UNIVERSAL_SHA="$(shasum -a 256 "${DIST_DIR}/simphony-${VERSION}-macos-universal.tar.gz" | awk '{print $1}')"
  FORMULA_OUT="${DIST_DIR}/simphony.rb"
  cat > "${FORMULA_OUT}" <<EOF
class Simphony < Formula
  desc "Orchestrate your Swift Testing tests across Apple simulator runtimes"
  homepage "https://github.com/dogo/Simphony"
  url "https://github.com/dogo/Simphony/releases/download/${TAG}/simphony-${VERSION}-macos-universal.tar.gz"
  sha256 "${UNIVERSAL_SHA}"
  license "MIT"

  depends_on :macos
  depends_on macos: :sonoma

  def install
    bin.install "simphony"
  end

  test do
    assert_match "${VERSION}", shell_output("#{bin}/simphony --version")
  end
end
EOF
  echo "==> Rendered Homebrew formula at ${FORMULA_OUT}"
fi

rm -rf "${STAGE_ROOT}"
echo "==> Release packaging complete in ${DIST_DIR}"
