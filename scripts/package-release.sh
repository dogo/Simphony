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
DERIVED_DATA_PATH="${SIMPHONY_RELEASE_DERIVED_DATA:-${REPO_ROOT}/DerivedData/cli}"
SOURCE_PACKAGES_PATH="${SIMPHONY_RELEASE_SOURCE_PACKAGES:-${REPO_ROOT}/DerivedData/cli-source-packages}"
rm -rf "${STAGE_ROOT}"
mkdir -p "${DIST_DIR}" "${STAGE_ROOT}"

verify_binary() {
  local bin_path="$1"
  local label="$2"
  local expected_archs="$3"

  echo "==> Verifying ${label} binary (${bin_path})"
  local actual_archs
  actual_archs="$(lipo -archs "${bin_path}" | tr ' ' '\n' | sort | xargs)"
  local normalized_expected
  normalized_expected="$(printf '%s\n' "${expected_archs}" | tr ' ' '\n' | sort | xargs)"
  if [[ "${actual_archs}" != "${normalized_expected}" ]]; then
    echo "ERROR: ${label} binary architectures '${actual_archs}' do not match expected '${normalized_expected}'" >&2
    exit 1
  fi
  if otool -L "${bin_path}" | grep -qi testing; then
    echo "ERROR: ${label} binary unexpectedly links Testing framework" >&2
    exit 1
  fi
  if nm -u "${bin_path}" | grep -qi testing; then
    echo "ERROR: ${label} binary unexpectedly references Testing symbols" >&2
    exit 1
  fi
  if otool -l "${bin_path}" | grep -qi __llvm_prf; then
    echo "ERROR: ${label} binary unexpectedly includes code coverage instrumentation" >&2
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
  (
    cd "${REPO_ROOT}/CLI"
    xcodebuild \
      -scheme SimphonyCLI \
      -configuration Release \
      -destination 'platform=macOS' \
      -derivedDataPath "${DERIVED_DATA_PATH}" \
      -clonedSourcePackagesDirPath "${SOURCE_PACKAGES_PATH}" \
      CLANG_COVERAGE_MAPPING=NO \
      CLANG_ENABLE_CODE_COVERAGE=NO \
      COMPILATION_CACHE_ENABLE_CACHING=YES \
      build
  )
  HOST_BIN="${DERIVED_DATA_PATH}/Build/Products/Release/simphony"
  verify_binary "${HOST_BIN}" "${HOST_ARCH}" "${HOST_ARCH}"

  REPORTED_VERSION="$("${HOST_BIN}" --version | tr -d '[:space:]')"
  if [[ "${REPORTED_VERSION}" != "${VERSION}" ]]; then
    echo "ERROR: Binary version '${REPORTED_VERSION}' does not match release version '${VERSION}'" >&2
    exit 1
  fi

  ARCHIVE_NAME="simphony-${VERSION}-macos-${HOST_ARCH}"
  package_archive "${HOST_BIN}" "${ARCHIVE_NAME}"
  ARCHIVES+=("${ARCHIVE_NAME}.tar.gz")
elif [[ "${ARCH_MODE}" == "universal" ]]; then
  echo "==> Building universal Simphony CLI (arm64 + x86_64)..."
  (
    cd "${REPO_ROOT}/CLI"
    xcodebuild \
      -scheme SimphonyCLI \
      -configuration Release \
      -destination 'platform=macOS' \
      ARCHS="arm64 x86_64" \
      ONLY_ACTIVE_ARCH=NO \
      -derivedDataPath "${DERIVED_DATA_PATH}" \
      -clonedSourcePackagesDirPath "${SOURCE_PACKAGES_PATH}" \
      CLANG_COVERAGE_MAPPING=NO \
      CLANG_ENABLE_CODE_COVERAGE=NO \
      COMPILATION_CACHE_ENABLE_CACHING=YES \
      build
  )
  BUILT_BIN="${DERIVED_DATA_PATH}/Build/Products/Release/simphony"
  UNIVERSAL_BIN="${STAGE_ROOT}/simphony-universal"
  ARM64_BIN="${STAGE_ROOT}/simphony-arm64"
  X86_BIN="${STAGE_ROOT}/simphony-x86_64"

  cp "${BUILT_BIN}" "${UNIVERSAL_BIN}"
  verify_binary "${UNIVERSAL_BIN}" "universal" "arm64 x86_64"

  lipo -thin arm64 "${UNIVERSAL_BIN}" -output "${ARM64_BIN}"
  verify_binary "${ARM64_BIN}" "arm64" "arm64"

  lipo -thin x86_64 "${UNIVERSAL_BIN}" -output "${X86_BIN}"
  verify_binary "${X86_BIN}" "x86_64" "x86_64"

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
