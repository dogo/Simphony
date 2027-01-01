# Simphony

[![CI](https://github.com/dogo/Simphony/actions/workflows/ci.yml/badge.svg)](https://github.com/dogo/Simphony/actions/workflows/ci.yml)
[![Latest Release](https://img.shields.io/github/v/release/dogo/Simphony)](https://github.com/dogo/Simphony/releases)
[![Swift Versions](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fdogo%2FSimphony%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/dogo/Simphony)
[![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fdogo%2FSimphony%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/dogo/Simphony)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

> Orchestrate your Swift Testing tests across Apple simulator runtimes.

Simphony brings declarative, Robolectric-style runtime selection to Swift Testing on iOS. Declare which iOS simulator runtimes a `@Suite` or `@Test` should run on using a standard Swift Testing `ConditionTrait`, and let the `simphony` CLI discover tests, build once, orchestrate execution across simulators, and produce consolidated JSON, JUnit XML, and console reports.

## At a Glance

Annotate tests with `.runtime(...)`:

```swift
import Simphony
import Testing

@Suite(.runtime(.iOS(18), .iOS(26)))
struct NavigationTests {
    @Test func testPush() { /* runs on iOS 18.x and iOS 26.x */ }

    @Test(.runtime(.iOS(26)))
    func testLiquidGlass() { /* narrows suite constraint to iOS 26.x */ }
}
```

Preview the matrix without compiling (`simphony plan`) and run with a single build (`simphony test --parallel 2 --coverage`):

```text
Simphony Test Summary — AppTests (Debug)
================================================================

| Runtime | Device | Passed | Failed | Skipped | Duration |
| --- | --- | ---: | ---: | ---: | ---: |
| iOS 18.5 (18.5) | iPhone 16 | 1 | 0 | 0 | 4.12s |
| iOS 26.2 (26.2) | iPhone 17 | 2 | 0 | 0 | 4.48s |

Code Coverage:
  iOS 18.5 (18.5): 71.40% (1428/2000 lines)
  iOS 26.2 (26.2): 84.15% (1683/2000 lines)
  Combined: 87.60% (1752/2000 lines)

Total: 3 passed, 0 failed, 0 skipped in 4.65s (exit code 0)
Artifacts: .simphony/results
Combined XCResult: .simphony/results/xcresults/combined.xcresult
```

## Features

- **Pure public Swift Testing API:** `@Test(.runtime(.iOS(18), .iOS(26)))` and `@Suite(.runtime(...))` built on `ConditionTrait.enabled(if:)` with zero SPI.
- **Works inside Xcode (`Cmd+U`):** Incompatible tests are automatically skipped when running directly in Xcode, independent of the CLI.
- **Prefix version matching:** Supports major (`.iOS(18)`), minor (`.iOS(18, 2)`), and exact patch (`.iOS(18, 2, 1)`) using integer components.
- **Recursive inheritance & `AND` composition:** Versions inside one trait act as `OR`; nested suites and child tests compose as `AND`.
- **Single build reuse & bounded parallelism:** Runs `xcodebuild build-for-testing` once, enumerates authoritative test identifiers via `-enumerate-tests`, and runs `test-without-building` across simulators in parallel with isolated mutable artifacts.
- **Project & Swift Package support:** Works with standalone Swift packages (`Package.swift` via `--package`, `project.package`, or automatic `Package.swift` detection), `.xcodeproj`, `.xcworkspace`, CocoaPods workspaces, and generated Tuist workspaces (including Xcode 16 synchronized filesystem groups and `.xctestplan` files).
- **Consolidated reports & combined coverage:** Produces `plan.json`, `report.json`, `junit.xml` (encoding runtime in test identity), console summaries, per-runtime logs, a unified `xcresults/combined.xcresult` bundle, and—with `--coverage`—combined line-level code coverage (`coverage/combined.json`, `coverage/cobertura.xml`, and per-runtime JSON reports) with partial-coverage detection.

## Requirements

- macOS 14+
- Swift 6.0+
- Xcode with Swift Testing and the target iOS Simulator runtimes installed

## Installation

### 1. Test Library (Swift Package Manager)

Add `Simphony` to your Swift Package, Xcode project, or Tuist manifest and link the `Simphony` library product **only** to your test targets:

```swift
dependencies: [
    .package(url: "https://github.com/dogo/Simphony.git", from: "0.3.0"),
]
```

The root `Package.swift` exposes only `Simphony` and `SimphonyModel` with **zero external dependencies**, so consumer apps never pull `swift-syntax` or CLI dependencies into their `Package.resolved`.

### 2. CLI (`simphony`)

**mise (recommended):**

```bash
mise use -g github:dogo/Simphony@0.3.0
```

Or in `mise.toml`:

```toml
[tools]
"github:dogo/Simphony" = "0.3.0"
```

**Homebrew:**

```bash
brew install dogo/tap/simphony
```

**GitHub Releases:**

Download the prebuilt macOS archive (`arm64`, `x86_64`, or `universal`) from [GitHub Releases](https://github.com/dogo/Simphony/releases) and place `simphony` in your `PATH`.

**Build from source:**

```bash
swift build --package-path CLI -c release --product simphony
# Binary output: CLI/.build/release/simphony
```

## Usage

### 1. Annotate tests with `.runtime(...)`

```swift
import Simphony
import Testing

@Suite(.runtime(.iOS(18), .iOS(26)))
struct NavigationTests {
    @Test func testPush() {
        // Runs on iOS 18.x and iOS 26.x
    }

    @Test(.runtime(.iOS(26)))
    func testLiquidGlass() {
        // Narrows suite constraint to iOS 26.x only
    }

    @Test(.runtime(.iOS(18, 2)))
    func testSpecificMinor() {
        // Matches iOS 18.2.x only
    }
}

@Test
func testJSONDecoder() {
    // Runs on any simulator in Xcode; runs once on the default runtime via CLI
}
```

> **Static discovery contract:** Write `.runtime(...)` directly on `@Suite` or `@Test` using integer version literals (e.g. `.iOS(18)`, `.iOS(18, 2)`, `.iOS(18, 2, 1)`). Indirect traits (constants, helpers, or extensions wrapping `.runtime(...)`) are not part of the CLI contract — Simphony detects and rejects indirect patterns within the target on a best-effort basis and fails if a scheduled test is skipped by Simphony at runtime, but cannot guarantee full coverage detection for runtime traits hidden in external modules.

### 2. Inspect your environment

```bash
simphony doctor
```

### 3. Preview the execution matrix without building

For an Xcode project or workspace:

```bash
simphony plan \
  --workspace App.xcworkspace \
  --scheme AppTests
```

For a standalone Swift package (auto-detects `Package.swift` in the current directory and infers the default Xcode package scheme when `--scheme` is omitted):

```bash
simphony plan
# or explicitly:
simphony plan --package path/to/MyPackage
```

`simphony plan` runs static discovery (`SwiftSyntax` + `XcodeProj` or `swift package describe`) without compiling or launching tests and explicitly labels the plan as `PROVISIONAL`.

### 4. Execute tests across simulators

```bash
simphony test \
  --workspace App.xcworkspace \
  --scheme AppTests \
  --configuration Debug \
  --device "iPhone 17" \
  --default-runtime 26.0 \
  --parallel 2 \
  --output .simphony/results \
  --report json,junit \
  --coverage \
  --coverage-format json,cobertura
```

Or in a standalone Swift package directory:

```bash
simphony test --parallel 2 --coverage
```

## Configuration (`simphony.yml`)

Place a `simphony.yml` file at the repository root. Precedence is **CLI flags > `simphony.yml` > defaults**:

```yaml
version: 1
project:
  workspace: App.xcworkspace # or project: App.xcodeproj, or package: .
  scheme: AppTests # optional when targeting a Swift package
  configuration: Debug
runtime:
  default: "26.0"
  missing: fail # fail | skip
  selection: latest-patch
simulator:
  preferredDevices:
    - iPhone 17
    - iPhone 16
    - iPhone 15
execution:
  parallelism: 1
  reuseBuild: true
  sourcePackagesPath: .simphony/SourcePackages # optional; --source-packages-path. Reuses Swift package checkouts across runs
report:
  formats: [json, junit]
  output: .simphony/results
coverage:
  enabled: true
  formats:
    - json
    - cobertura
```

## Output Artifacts

```text
.simphony/results/
├── plan.json
├── report.json
├── junit.xml
├── logs/
│   ├── build.log
│   ├── enumerate.log
│   ├── ios-18.5.log
│   └── ios-26.2.log
├── xcresults/
│   ├── ios-18.5.xcresult
│   ├── ios-26.2.xcresult
│   └── combined.xcresult
└── coverage/                 # when --coverage or coverage.enabled is true
    ├── combined.json
    ├── cobertura.xml
    └── runtimes/
        ├── ios-18.5.json
        └── ios-26.2.json
```

> **Coverage semantics for CI:**
> - Global totals (`combined.json` and `cobertura.xml`) are computed by deduplicating canonical source files from `xccov view --archive --json` (unioning executable lines and summing hit counts across runtimes).
> - Target entries in `combined.json` group file-level coverage by target membership; when a file belongs to multiple targets, do not sum target counts to derive the global total.
> - Partial coverage reports (`coverage.isPartial == true`, or non-zero exit code such as `7` on coverage collection errors or unverified rebuild source identity, or `8` under `--missing-runtime skip`) are diagnostic artifacts and should not be treated as a full CI coverage gate.

## Exit Codes

Deterministic precedence: `130 > 2 > 6 > 3 > 4 > 5 > 7 > 1 > 8 > 0`

| Exit code | Meaning |
|---:|---|
| `0` | Success |
| `1` | Test failure |
| `2` | Invalid configuration or arguments (including empty selection after filters) |
| `3` | Required runtime or simulator unavailable (`--missing-runtime fail`) |
| `4` | Build failure (`build-for-testing`) |
| `5` | Infrastructure or execution failure |
| `6` | Discovery, correlation, or planning failure |
| `7` | Reporting failure |
| `8` | Incomplete coverage due to missing runtime (`--missing-runtime skip`) |
| `130` | Interrupted by user |

## Architecture

```mermaid
flowchart TD
    CLI[SimphonyCLI] --> Core[SimphonyCore]
    Core --> Model[SimphonyModel]
    Lib[Simphony] --> Model
    Consumer[User Tests] --> Lib
    Lib --> Testing[Swift Testing]
```

`SimphonyModel` has zero external dependencies and never imports `Testing`, ensuring `SimphonyCLI` compiles and links cleanly without any dependency on the `Testing` framework.

## Documentation

- [Roadmap](ROADMAP.md)
- [Proposal & Overview](docs/proposal.md)
- [Technical Specification v0.1](docs/technical-spec-v0.1.md)
- [Releasing & Distribution Guide](docs/releasing.md)

## License

MIT — see [LICENSE](LICENSE).
