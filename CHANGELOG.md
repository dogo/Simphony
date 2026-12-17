# Changelog

All notable changes to Simphony will be documented in this file.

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
