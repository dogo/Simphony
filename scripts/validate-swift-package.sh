#!/usr/bin/env bash
# End-to-end validation for standalone Swift Package support (`Fixtures/SwiftPackage`).
# Verifies `simphony doctor`, zero-flag `Package.swift` auto-detection in `simphony plan`,
# and full `simphony test --coverage` across all installed available iOS simulator runtimes.
#
# Usage: scripts/validate-swift-package.sh [path/to/simphony]   (default: CLI/.build/debug/simphony)
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
default_bin="$repo_root/CLI/.build/debug/simphony"
simphony_input="${1:-$default_bin}"
simphony="$(cd "$(dirname "$simphony_input")" && pwd)/$(basename "$simphony_input")"
[[ -x "$simphony" ]] || { echo "simphony binary not found: $simphony" >&2; exit 2; }

fixture_dir="$repo_root/Fixtures/SwiftPackage"
work="$(mktemp -d "${TMPDIR:-/tmp}/simphony-spm-e2e.XXXXXX")"
trap '[[ -n "${KEEP:-}" ]] && echo "kept: $work" || rm -rf "$work"' EXIT

installed_runtimes="$(xcrun simctl list runtimes available -j | python3 -c '
import json, sys
data = json.load(sys.stdin)
versions = []
for rt in data.get("runtimes", []):
    if not rt.get("isAvailable"):
        continue
    if rt.get("platform") == "iOS" or "iOS" in rt.get("name", ""):
        v = rt.get("version")
        if v and v not in versions:
            versions.append(v)
print(",".join(versions))
')"

if [[ -z "$installed_runtimes" ]]; then
    echo "FAIL: no available iOS simulator runtimes found via simctl" >&2
    exit 1
fi

echo "== Installed iOS runtimes: $installed_runtimes"

echo "== 1. simphony doctor --package Fixtures/SwiftPackage"
"$simphony" doctor --package "$fixture_dir"

echo "== 2. simphony plan (auto-detected Package.swift from fixture directory)"
(cd "$fixture_dir" && "$simphony" plan --runtime "$installed_runtimes" --json > "$work/autodetect-plan.json")
python3 - "$work/autodetect-plan.json" <<'PY'
import json, sys
plan = json.load(open(sys.argv[1]))
assert plan["scheme"] == "SwiftPackageFixture", f"unexpected scheme: {plan['scheme']}"
assert len(plan["groups"]) >= 1, "expected at least one planned runtime group"
PY

echo "== 3. simphony test --package Fixtures/SwiftPackage --parallel 2 --coverage"
out_dir="$work/results"
"$simphony" test \
    --package "$fixture_dir" \
    --runtime "$installed_runtimes" \
    --parallel 2 \
    --coverage \
    --coverage-format json,cobertura \
    --report console,json,junit \
    --output "$out_dir"

for artifact in \
    "$out_dir/plan.json" \
    "$out_dir/report.json" \
    "$out_dir/junit.xml" \
    "$out_dir/xcresults/combined.xcresult" \
    "$out_dir/coverage/combined.json" \
    "$out_dir/coverage/cobertura.xml"; do
    [[ -e "$artifact" ]] || { echo "FAIL: missing expected artifact $artifact" >&2; exit 1; }
done

python3 - "$out_dir/report.json" "$out_dir/coverage/combined.json" <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))
coverage = json.load(open(sys.argv[2]))
assert report["exitCode"] == 0, f"unexpected exitCode: {report['exitCode']}"
assert report["scheme"] == "SwiftPackageFixture", f"unexpected scheme: {report['scheme']}"
assert report["totals"]["passed"] >= 2, f"expected >= 2 passed tests, got {report['totals']}"
assert report["totals"]["failed"] == 0, f"unexpected failures: {report['totals']}"
assert coverage["isPartial"] is False, f"unexpected partial coverage: {coverage}"
assert coverage["executableLines"] > 0, f"expected executable lines in coverage: {coverage}"
assert coverage["coveredLines"] > 0, f"expected covered lines in coverage: {coverage}"
if len(report["runtimes"]) >= 2:
    max_single = max(rt["coveredLines"] for rt in coverage["runtimes"])
    assert coverage["coveredLines"] > max_single, (
        f"expected merged coverage ({coverage['coveredLines']}) > max single runtime ({max_single})"
    )
print(f"Verified report: {report['totals']['passed']} passed across {len(report['runtimes'])} runtime(s), "
      f"coverage {coverage['coveredLines']}/{coverage['executableLines']} lines")
PY

echo "== 4. Multi-product package auto-scheme plan check (root Simphony package)"
"$simphony" plan --package "$repo_root" --runtime "$installed_runtimes" --json > "$work/root-plan.json"
python3 - "$work/root-plan.json" <<'PY'
import json, sys
plan = json.load(open(sys.argv[1]))
assert plan["scheme"] == "Simphony-Package", f"unexpected multi-product scheme: {plan['scheme']}"
PY

echo "PASS: standalone Swift Package validation succeeded"
