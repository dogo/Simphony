# Simphony

> Orchestrate your Swift Testing tests across Apple simulator runtimes.

Simphony brings declarative, Robolectric-style runtime selection to Swift Testing on iOS. Declare which iOS simulator runtimes a `@Suite` or `@Test` should run on using a standard Swift Testing `ConditionTrait`, and let the `simphony` CLI discover tests, build once, orchestrate execution across simulators, and produce consolidated JSON, JUnit XML, and console reports.

## Features

- **Pure public Swift Testing API:** `@Test(.runtime(.iOS(18), .iOS(26)))` and `@Suite(.runtime(...))` built on `ConditionTrait.enabled(if:)` with zero SPI.
- **Works inside Xcode (`Cmd+U`):** Incompatible tests are automatically skipped when running directly in Xcode, independent of the CLI.
- **Prefix version matching:** Supports major (`.iOS(18)`), minor (`.iOS(18, 2)`), and exact patch (`.iOS(18, 2, 1)`) using integer components.
- **Recursive inheritance & `AND` composition:** Versions inside one trait act as `OR`; nested suites and child tests compose as `AND`.
- **Single build reuse & bounded parallelism:** Runs `xcodebuild build-for-testing` once, enumerates authoritative test identifiers via `-enumerate-tests`, and runs `test-without-building` across simulators in parallel with isolated mutable artifacts.
- **Project support:** Works with `.xcodeproj`, `.xcworkspace`, CocoaPods workspaces, and generated Tuist workspaces (including Xcode 16 synchronized filesystem groups and `.xctestplan` files).
- **Consolidated reports:** Produces `plan.json`, `report.json`, `junit.xml` (encoding runtime in test identity), console summaries, per-runtime logs, and preserves original `.xcresult` bundles.

## Requirements

- macOS 14+
- Swift 6.0+
- Xcode with Swift Testing and the target iOS Simulator runtimes installed

## Installation

Add `Simphony` to your Swift Package or Xcode project and link the `Simphony` library product **only** to your test targets:

```swift
dependencies: [
    .package(url: "https://github.com/dogo/Simphony.git", from: "0.1.0"),
]
```

To build the CLI locally:

```bash
swift build --package-path CLI -c release --product simphony
```

The binary is built at `CLI/.build/release/simphony`. The root `Package.swift` exposes only `Simphony` and `SimphonyModel` with **zero external dependencies**, so consumer apps never pull `swift-syntax` or CLI dependencies into their `Package.resolved`.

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

### 2. Inspect your environment

```bash
simphony doctor
```

### 3. Preview the execution matrix without building

```bash
simphony plan \
  --workspace App.xcworkspace \
  --scheme AppTests
```

`simphony plan` runs static discovery (`SwiftSyntax` + `XcodeProj`) without compiling or launching tests and explicitly labels the plan as `PROVISIONAL`.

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
  --report json,junit
```

## Configuration (`simphony.yml`)

Place a `simphony.yml` file at the repository root. Precedence is **CLI flags > `simphony.yml` > defaults**:

```yaml
version: 1
project:
  workspace: App.xcworkspace
  scheme: AppTests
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
report:
  formats: [json, junit]
  output: .simphony/results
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
└── xcresults/
    ├── ios-18.5.xcresult
    └── ios-26.2.xcresult
```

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

## License

MIT — see [LICENSE](LICENSE).
