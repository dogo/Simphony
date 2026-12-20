# Simphony Roadmap

This document outlines the planned direction and milestone priorities for Simphony. Items are ordered by priority rather than fixed dates and may evolve based on Apple toolchain changes and community feedback.

> **Current version:** `v0.3.0` — see [CHANGELOG.md](CHANGELOG.md) for released features and fixes.

---

## Shipped

### v0.1.x — Foundation & MVP
- Pure public Swift Testing `.runtime(...)` `ConditionTrait` API with zero SPI and automatic `Cmd+U` skipping in Xcode.
- Major, minor, and patch prefix matching (`.iOS(18)`, `.iOS(18, 2)`, `.iOS(18, 2, 1)`), recursive `@Suite` inheritance, and `AND` intersection semantics.
- Static discovery (`SwiftSyntax` + `tuist/XcodeProj`) correlated with authoritative `xcodebuild -enumerate-tests` inventory across `.xcodeproj`, `.xcworkspace`, CocoaPods, and pre-generated Tuist workspaces (including Xcode 16 synchronized groups and `.xctestplan`).
- Single `build-for-testing` reuse, bounded parallel `test-without-building` execution, advisory output locking, indirect trait diagnostics, and deterministic exit codes.
- `simphony test`, `simphony plan`, and `simphony doctor` commands with `simphony.yml` configuration and console, JSON, and JUnit XML reporting.

### v0.2.0 — Unified Results & Combined Coverage
- Automatic `.xcresult` consolidation into `xcresults/combined.xcresult` while preserving per-runtime bundles.
- Combined multi-runtime line-level code coverage (`--coverage`, `coverage/combined.json`, `coverage/cobertura.xml`, and per-runtime JSON reports) from a single instrumented build.
- Per-runtime coverage availability checks and explicit partial-coverage reporting.
- Swift Package Index metadata and badges.

### v0.3.0 — Shared Swift Package Checkouts
- `build-for-testing`, `-enumerate-tests`, and `test-without-building` share one Swift package checkout directory, so packages are resolved and cloned once per run.
- `--source-packages-path` / `execution.sourcePackagesPath` to reuse package checkouts across runs.
- End-to-end package reuse scenario (`scripts/validate-package-reuse.sh`).

---

## Upcoming

### v0.4 — Standalone Swift Package Support
Make Simphony work seamlessly for library and SDK authors developing standalone Swift packages without requiring a generated `.xcodeproj` or `.xcworkspace`.

- [ ] **Package discovery:** Resolve Swift Testing targets and source files directly from `Package.swift` (via `swift package dump-package` or package manifest inspection).
- [ ] **CLI & config support:** Add package input support (e.g., `--package` / automatic `Package.swift` detection and `project.package` in `simphony.yml`) across `simphony plan`, `simphony test`, and `simphony doctor`.
- [ ] **Build, enumerate, and execute:** Orchestrate `xcodebuild` package schemes with build reuse, `-enumerate-tests`, bounded parallelism, unified `.xcresult`, and `--coverage`.
- [ ] **Integration fixtures & CI:** Add standalone SPM fixture packages tested across multiple iOS simulator runtimes in CI.

### v0.5 — Expressive Runtime Constraints & Selection Policies
Expand how tests declare version compatibility and how the CLI expands constraints into target runtimes.

- [ ] **Version ranges & bounds:** Support expressive version constraints in `SimphonyModel` and `.runtime(...)` (such as minimum/maximum bounds and closed/half-open ranges, e.g. iOS 18+ or `18..<26`), with exact `AND` intersection, static `SwiftSyntax` parsing, and runtime `Cmd+U` evaluation.
- [ ] **`all-matching` selection policy:** Implement `runtime.selection: all-matching` (in `simphony.yml` and CLI flags) alongside `latest-patch`, allowing execution against every installed minor/patch runtime matching a constraint.
- [ ] **Enhanced planning diagnostics:** Surface clearer diagnostics for empty range intersections and expanded runtime resolution in `simphony plan` and `plan.json`.

### v0.6 — Execution & CI Ergonomics
Improve day-to-day developer experience and CI/CD integration for teams running Simphony at scale.

- [ ] **Automatic retries:** Configurable per-runtime retry policy for flaky tests, with retry attempts and flaky-pass indicators recorded in `report.json`, `junit.xml`, and console output.
- [ ] **Markdown report format:** Add a `--report markdown` summary optimized for GitHub Actions Job Summaries and pull request comments (including runtime matrix and coverage highlights).
- [ ] **GitHub Actions integration:** Provide an official reusable action / workflow recipes for installing `simphony`, running multi-runtime matrices, and publishing reports and coverage.
- [ ] **Project scaffolding (`simphony init`):** Generate a starter `simphony.yml` by inspecting local projects/packages, schemes, and installed simulator runtimes.

### v0.7+ — Multi-Platform, Device Matrix & v1.0 Readiness
Broaden platform reach and stabilize schemas and public APIs for `v1.0.0`.

- [ ] **Additional Apple platforms:** Extend `RuntimePlatform` and orchestration beyond iOS to `tvOS`, `watchOS`, `visionOS`, and host `macOS` test runs where applicable.
- [ ] **Device matrix:** Support targeting multiple device form factors per runtime (e.g., iPhone and iPad simulators in the same run) with deterministic reporting identities.
- [ ] **Ephemeral simulator clones (optional):** Opt-in cloned simulators for stricter isolation during high-parallelism CI runs.
- [ ] **v1.0 stability:** Freeze public APIs in `Simphony` / `SimphonyModel`, stabilize `simphony.yml` (`version: 1`) and JSON report/plan schemas, and document compatibility guarantees.

---

## Out of Scope (For Now)

The following items are intentionally deferred or left to dedicated tools to keep Simphony focused, predictable, and zero-dependency for test targets:

- **Custom test macros** (e.g. `@SimphonyTest`) — Swift Testing's native `ConditionTrait` keeps the library macro-free and zero-dependency.
- **XCTest / XCUITest orchestration** — Simphony is designed specifically for Swift Testing traits.
- **Dynamic runtime expressions in static discovery** — `.runtime(...)` CLI discovery remains statically verifiable.
- **Automatic runtime downloads & multi-Xcode orchestration** — better managed by environment/CI tooling (such as `xcodes`, `mise`, or CI runner images).
- **Physical devices, distributed execution, remote caching, Xcode plugins, and web dashboards.**
