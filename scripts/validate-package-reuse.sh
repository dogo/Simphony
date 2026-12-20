#!/usr/bin/env bash
# End-to-end check that `simphony test` resolves Swift packages once, in build-for-testing only.
# Builds a throwaway project whose test target depends on a remote package served from a local
# git repo (file://, no network), runs simphony twice with --source-packages-path, and fails if
# -enumerate-tests or test-without-building fetch packages again, or if the second run re-clones.
#
# Usage: scripts/validate-package-reuse.sh [path/to/simphony]   (default: CLI/.build/debug/simphony)
# Needs: tuist, git, Xcode and one iOS simulator.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
simphony="$(cd "$(dirname "${1:-$repo_root/CLI/.build/debug/simphony}")" && pwd)/$(basename "${1:-simphony}")"
[[ -x "$simphony" ]] || { echo "simphony binary not found: $simphony (run swift build in CLI/)" >&2; exit 2; }

work="$(mktemp -d "${TMPDIR:-/tmp}/simphony-package-reuse.XXXXXX")"
trap '[[ -n "${KEEP:-}" ]] && echo "kept: $work" || rm -rf "$work"' EXIT  # KEEP=1 keeps projects and logs

# 1. A tiny package in its own git repo, tagged 1.0.0.
dep="$work/Dep"
mkdir -p "$dep/Sources/Dep"
cat > "$dep/Package.swift" <<'EOF'
// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "Dep", products: [.library(name: "Dep", targets: ["Dep"])], targets: [.target(name: "Dep")])
EOF
echo 'public func depAnswer() -> Int { 42 }' > "$dep/Sources/Dep/Dep.swift"
git -C "$dep" init -q
git -C "$dep" add .
git -C "$dep" -c user.name=simphony -c user.email=simphony@localhost commit -qm init
git -C "$dep" tag 1.0.0

# 2. An app project that depends on it as a remote package.
app="$work/App"
mkdir -p "$app/Sources" "$app/Tests"
echo 'import ProjectDescription
let tuist = Tuist()' > "$app/Tuist.swift"
cat > "$app/Project.swift" <<EOF
import ProjectDescription
let project = Project(
    name: "PackageReuse",
    packages: [.remote(url: "file://$dep", requirement: .exact("1.0.0"))],
    targets: [
        .target(name: "PackageReuseKit", destinations: .iOS, product: .framework, bundleId: "dev.simphony.PackageReuseKit",
                deploymentTargets: .iOS("17.0"), sources: ["Sources/**"], dependencies: [.package(product: "Dep")]),
        .target(name: "PackageReuseTests", destinations: .iOS, product: .unitTests, bundleId: "dev.simphony.PackageReuseTests",
                deploymentTargets: .iOS("17.0"), sources: ["Tests/**"], dependencies: [.target(name: "PackageReuseKit")]),
    ]
)
EOF
echo 'import Dep
public func answer() -> Int { depAnswer() }' > "$app/Sources/Answer.swift"
cat > "$app/Tests/AnswerTests.swift" <<'EOF'
import PackageReuseKit
import Testing

@Test func answerComesFromPackage() {
    #expect(answer() == 42)
}
EOF
(cd "$app" && tuist generate --no-open >/dev/null 2>&1) || { echo "tuist generate failed" >&2; exit 2; }

# 3. Run simphony twice against the same package directory.
cache="$work/SourcePackages"
fail=0
fetched() { grep -lE "Fetching from|Cloning|Creating working copy" "$@" 2>/dev/null || true; }

for run in 1 2; do
    out="$work/out-$run"
    echo "== run $run"
    "$simphony" test --project "$app/PackageReuse.xcodeproj" --scheme PackageReuseTests \
        --output "$out" --source-packages-path "$cache" --report json >/dev/null 2>&1 || {
        echo "FAIL: simphony test exited $? (logs: $out/logs)"; fail=1; break; }

    late=$(fetched "$out"/logs/enumerate*.log "$out"/logs/ios-*.log)
    [[ -z "$late" ]] || { echo "FAIL: packages fetched again after build-for-testing in: $late"; fail=1; }
    if [[ $run == 1 ]]; then
        # Guards the grep itself: if Xcode stops printing these lines, every other check passes vacuously.
        [[ -n "$(fetched "$out/logs/build.log")" ]] \
            || { echo "FAIL: first build.log shows no package fetch; update the patterns in fetched()"; fail=1; }
    else
        [[ -z "$(fetched "$out/logs/build.log")" ]] \
            || { echo "FAIL: second run fetched packages again in build.log"; fail=1; }
    fi
    stray=$(find "$out/tmp" -type d -name SourcePackages 2>/dev/null)
    [[ -z "$stray" ]] || { echo "FAIL: packages cloned outside --source-packages-path: $stray"; fail=1; }
done

[[ -d "$cache/checkouts/Dep" ]] || { echo "FAIL: $cache/checkouts/Dep was not created"; fail=1; }

[[ $fail == 0 ]] || exit 1
echo "PASS: packages resolved once and reused"
