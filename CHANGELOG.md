# Changelog

All notable changes to Simphony will be documented in this file.

## [0.4.0] - 2027-01-01

### Added
- Standalone Swift Package support (`Package.swift`) without requiring a generated `.xcodeproj` or `.xcworkspace`.
- `SwiftPackageInspector` resolving Swift Testing targets and source files offline via `swift package describe --type json`, respecting custom `path:`, `sources:`, and `exclude:` rules, custom `.swiftpm/xcode/xcshareddata/xcschemes/*.xcscheme` schemes, and `.xctestplan` files.
- Automatic Xcode testable scheme inference for Swift packages (`<PackageName>` for single-product packages and `<PackageName>-Package` for zero- or multi-product packages, ignoring macro and plugin products).
- `--package` CLI flag, `project.package` in `simphony.yml`, automatic `Package.swift` detection when running in a standalone package directory, and optional `--scheme` inference across `simphony plan`, `simphony test`, and `simphony doctor`.
- `xcodebuild` package orchestration (`-workspace <packageDir>`) supporting build reuse, `-enumerate-tests`, bounded parallel simulator execution, unified `xcresults/combined.xcresult`, and combined `--coverage`.
- Standalone Swift Package fixture (`Fixtures/SwiftPackage`), end-to-end validation script (`scripts/validate-swift-package.sh`), and CI integration.

## [0.3.0] - 2026-12-20

### Added
- `--source-packages-path` option and `execution.sourcePackagesPath` in `simphony.yml` to clone Swift packages into a fixed directory and reuse the checkouts across runs (default: a fresh directory per run).
- `scripts/validate-package-reuse.sh`, an end-to-end scenario that fails if Swift packages are fetched again after `build-for-testing`.

### Fixed
- Pass `-clonedSourcePackagesDirPath` (with `-skipPackageUpdates`) to `-enumerate-tests` and `test-without-building`, so they reuse the packages cloned by `build-for-testing` instead of resolving and cloning them again under `DerivedData/SourcePackages` (doubling time and disk use, and failing on flaky network/SSH access after a successful build).
- `--dry-run` now prints the same package directory as a real run.

## [0.2.2] - 2026-12-18

### Fixed
- Treat Quick (`QuickSpec`) dynamic selectors and scanned `XCTestCase` inventory entries (including entries ending in `()`, `@objc`-aliased test classes, and single-word/slash-containing specs) as non-Swift-Testing warnings instead of blocking correlation errors.
- Validate Swift Testing inventory identifiers using `SwiftParser` with backtick-aware delimiter parsing (supporting emoji and Swift 6.2 raw identifiers) while preserving strict correlation errors for uncorrelated Swift Testing tests and explicit nested `@Suite` scopes.

## [0.2.1] - 2026-12-18

### Changed
- Lower the minimum iOS deployment target in `Package.swift` from iOS 16 to iOS 15.
- Add Swift Package Index manifest (`.spi.yml`), README badges, and project roadmap (`ROADMAP.md`).

## [0.2.0] - 2026-12-17

### Added
- Automatic `.xcresult` consolidation (`XCResultMerger`) producing `xcresults/combined.xcresult` across all executed runtimes (via `xcrun xcresulttool merge` for two or more runtimes, or direct copy for a single runtime) while preserving per-runtime bundles.
- Combined multi-runtime code coverage (`--coverage`, `--coverage-format json,cobertura`, and `coverage:` in `simphony.yml`) using a single instrumented `build-for-testing -enableCodeCoverage YES` build reused across simulators.
- Exact line-level coverage aggregation (`CoverageCollector`, `CoverageModels`) derived from `xccov view --archive --json` (`stdout`) to union exclusive lines and sum shared line execution counts without averaging percentages or triggering `xccov --report` overload/SPM target duplication bugs.
- Cobertura XML formatter (`CoberturaReportFormatter`) writing `coverage/cobertura.xml`, alongside `coverage/combined.json` and per-runtime `coverage/runtimes/<runtime>.json` reports published transactionally.
- Per-runtime coverage availability checks (`xcresulttool get content-availability`) with explicit partial-coverage reporting (`coverage.isPartial`, `missingRuntimes`, warnings, and console banner).
- Optional additive `combinedXCResultPath` and `coverage` summary fields in `SimphonyReport` (`report.json`, keeping `schemaVersion = 1`) and `ConsoleReportFormatter` coverage summary output.
- Automatic cleanup of stale `xcresults/` and `coverage/` directories at run start under `OutputDirectoryLock`.

## [0.1.3] - 2026-12-17

### Fixed
- Improve indirect `.runtime(...)` trait detection (constants, transitive aliases, delegating helpers, `Trait` extensions, and compound expressions across target files) with scoped owner resolution, argument-label/arity matching, and function-local shadowing, reducing false positives for standard Swift Testing traits and overloaded helpers.
- Support both `Destinations compatible/incompatible with` and `Available/Ineligible destinations for` headers in `xcodebuild -showdestinations`, preserve empty eligible simulator sets without silent fallback, and emit an explicit warning when destination eligibility cannot be determined.
- Acquire `OutputDirectoryLock` in `simphony plan` before writing `plan.json` to prevent overwriting an active `simphony test` run's validated plan.
- Publish `report.json` and `junit.xml` atomically via POSIX `rename` for both initial creation and overwrites.
- Eliminate launch-vs-cancellation and pipe-drain race conditions in `SystemProcessRunner`.

### Changed
- Document the direct-only literal `.runtime(...)` CLI discovery contract in `README.md`.

## [0.1.2] - 2026-12-16

### Fixed
- Consult authoritative `xcodebuild -enumerate-tests` inventory before aborting `simphony test` on discovery errors or missing runtimes, avoiding false failures for tests excluded by `#if` or Xcode test plans.
- Scope discovery diagnostics to test/suite identifiers so `--only-testing`, `--skip-testing`, and test-plan exclusions are not contaminated by unrelated tests.
- Detect scheduled tests skipped by Simphony's own `.runtime(...)` trait (e.g. indirect `ConditionTrait` constants) as execution errors instead of silently succeeding, while preserving deliberate skips.
- Query `xcodebuild -showdestinations` to filter simulator selection to scheme-eligible destinations (respecting deployment targets and supporting deterministic iPad-only fallback).
- Run unconstrained tests only once on the latest-patch runtime when explicit `--default-runtime` is combined with multiple `--runtime` filters.
- Avoid duplicate rebuilds of the primary destination under `--no-reuse-build`, re-enumerate rebuilt artifacts, and trigger fallback rebuilds only when test execution failed before producing results.
- Prevent concurrent artifact collisions with an exclusive advisory lock (`flock`) on `<output>/.simphony.lock` and per-run temporary directories.
- Reconcile `xcresult` bidirectionally without crashing on duplicate identifiers and surface unexpected executed tests as warnings (and errors if they fail).
- Stage and publish `report.json` and `junit.xml` transactionally and preserve exit code precedence on reporting failures.
- Handle Swift `Task` cancellation and `SIGINT` cleanly by terminating child subprocesses and exiting with code `130`.
- Distinguish multiple missing runtime constraints in JUnit XML identities and emit an infrastructure `<error>` testcase on global failures with zero test records.

### Changed
- Surface discovery and execution warnings in `SimphonyReport` (`report.json`) and `ConsoleReportFormatter`.
- Improve CLI ergonomics: activate `--verbose` logging, respect `--report` console suppression, respect YAML `report.output` in `simphony plan`, shell-quote and display full steps in `--dry-run`, add `--no-reuse-build`, and validate `-enumerate-tests` / simulator availability / configuration exit codes in `simphony doctor`.
- Pin the verified commit SHA across `verify` and `release` jobs in `.github/workflows/release.yml`.

## [0.1.1] - 2026-12-16

### Fixed
- Treat non-Swift-Testing (`XCTest`) inventory entries (such as Objective-C base classes like `FBSnapshotTestCase` linked into Swift Testing bundles) as warnings instead of blocking errors during test correlation.

### Changed
- Upgraded GitHub Actions workflows to Node.js 24 action versions (`actions/checkout@v7`, `actions/upload-artifact@v7`, `actions/download-artifact@v8`).

## [0.1.0] - 2026-12-16

### Added
- `SimphonyModel`: pure Swift 6 runtime model (`RuntimePlatform`, `OSVersion`, `RuntimeVersion`, `RuntimeEnvironment`, `RuntimeConstraint`) with prefix matching and `AND` intersection semantics.
- `Simphony`: public Swift Testing `ConditionTrait` extension `.runtime(...)` supporting recursive `@Suite` inheritance, `Cmd+U` skipping without SPI, and reexported model types.
- `SimphonyCore` Discovery: `ProjectResolver` (`tuist/XcodeProj` supporting `.xcodeproj`, `.xcworkspace`, Tuist workspaces, `.xctestplan`, and Xcode 16 synchronized groups), `SwiftSyntaxScanner`, `TraitResolver`, `XcodeInventoryParser`, `TestCorrelator`, and `DiscoveryService`.
- `SimphonyCore` Planning & Configuration: `simphony.yml` loader (`CLI > YAML > defaults`), `SimctlClient`, deterministic `SimulatorSelector`, `ExecutionPlanner` (`latest-patch`, `--runtime` filtering, implicit/explicit defaults, `--missing-runtime fail|skip`), `PlanMatrixFormatter`, and deterministic exit code precedence.
- `SimphonyCore` Execution & Reporting: `XcodebuildExecutor` (`build-for-testing`, authoritative `-enumerate-tests`, bounded parallel `test-without-building` with `-only-testing @<response-file>` and isolated mutable artifacts), `XCResultParser`, `SimphonyReport` (`report.json`), `JUnitReportFormatter` (`junit.xml`), and `ConsoleReportFormatter`.
- `SimphonyCLI`: `simphony test`, `simphony plan`, `simphony doctor`, and `simphony --version`, linking with zero dependency on `Testing`.
