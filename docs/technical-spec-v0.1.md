# Simphony — Technical Specification v0.1

**Status:** v0.1.0 complete — Milestones 1 through 6 implemented and validated on Xcode 27.3 / Swift 6.4.4 (iOS 17.0 and iOS 27.3, including Tuist 4.220.0).

## 1. Runtime Trait

Swift Testing controls test eligibility; Simphony controls the execution destination. The trait must work independently of the CLI, including via `Cmd+U` in Xcode, skipping incompatible tests using public Swift Testing APIs without SPI.

```swift
import Testing
import Simphony

@Suite(.runtime(.iOS(18), .iOS(26)))
struct NavigationTests {
    @Test func testPush() {}
    @Test(.runtime(.iOS(26))) func testLiquidGlass() {}
}
```

Support major, minor, and patch prefix matching: `.iOS(18)` matches `18.x`; `.iOS(18, 2)` matches `18.2.x`; `.iOS(18, 2, 1)` matches `18.2.1` exactly. Represent versions with integer components only — never `Double`.

- Versions within the same trait: union (`OR`).
- Traits across suites and tests: intersection (`AND`), with recursive inheritance for nested suites.
- Empty intersection: configuration/discovery error when statically detectable by the CLI.
- No trait: eligible on any runtime in Xcode; in the CLI, executed once on the default runtime.
- The trait does not replace `@available` and does not change the compile-time SDK.

### Trait Implementation

Use `extension Trait where Self == ConditionTrait` as the public entry point for `.runtime(...)`, constructing a condition with `ConditionTrait.enabled(if:)` and `SimphonyModel` matching, and reexporting required public model types via `public typealias` (zero SPI, zero `@_exported`, zero `unsafeFlags`). **Validated in PoC 1** (Xcode 27.3 / iOS 17.0 and iOS 27.3): true `skipped` status in `.xcresult`, recursive inheritance in nested suites, `AND` intersection (including empty intersection), major/minor/patch matching, and parameterized tests.

## 2. Discovery

Use SwiftSyntax to discover declared runtime constraints, complemented by the Xcode test inventory when available to resolve executable test identifiers. Do not depend on Swift Testing internal APIs.

```mermaid
flowchart TD
    A[Project Resolver] --> B[SwiftSyntax Scanner]
    B --> C[Trait Resolver]
    C --> D[Test Inventory]
    D --> E[Runtime Resolver]
    E --> F[Execution Planner]
```

The scanner identifies `@Test`, `@Suite`, and `.runtime(...)`; the resolver applies inheritance and intersections. The inventory correlates static declarations with executable Xcode identifiers. In the MVP, accept only statically interpretable literal arguments such as `.runtime(.iOS(18), .iOS(26))`. Dynamic expressions such as `RuntimeConfiguration.supportedVersions` or `dynamicVersions()` may work at runtime in the trait, but must emit an explicit error diagnostic in the CLI.

| Project Type | MVP |
|---|---|
| `.xcodeproj` | Yes |
| `.xcworkspace` | Yes |
| Tuist | Yes, pre-generated project |
| CocoaPods | Indirect, via workspace |
| Standalone SPM | Later |

Simphony does not run `tuist generate` or interpret `Project.swift`.

**Project Resolver:** Use `tuist/XcodeProj` to parse projects, workspaces, and schemes, identifying test targets and their Swift source files. Xcode remains authoritative for effective scheme selection, test plans, and build configurations. Support Xcode 16 synchronized filesystem groups, cross-project references, and generated files; unresolved cases must produce explicit diagnostics.

**Inventory:** Use `xcodebuild test-without-building -enumerate-tests -test-enumeration-format json -test-enumeration-style flat -test-enumeration-output-path <path>` after `build-for-testing`. **Validated in PoC 2:**
- Enumeration requires compiled `.xctest` bundles; running before a build exits with code `0` while populating `"errors"` in the JSON output — the parser **must** validate `errors.isEmpty`.
- A single enumeration pass on one simulator after `build-for-testing` is sufficient: all tests appear in `enabledTests`, because `ConditionTrait` is evaluated at execution time rather than enumeration time.
- The canonical identifier `<Target>/<SuitePath...>/<funcName(paramLabels:)>` maps 1:1 with `-only-testing` and `<bundle.name>/<testCase.nodeIdentifier>` in `xcresulttool` (never use `name`, which contains the display name).
- `test` requires a validated inventory; `plan` without building may use a verifiable cached inventory or emit a static plan explicitly marked `provisional`. Ambiguous or uncorrelated identifiers block execution (exit `6`).

## 3. CLI and Orchestration

Commands: `simphony test`, `simphony plan`, `simphony doctor`, `simphony --version`. `plan` generates the execution matrix without building or running tests; `doctor` validates the environment and dependencies.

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

| Flag | Behavior |
|---|---|
| `--project` | Path to `.xcodeproj` |
| `--workspace` | Path to `.xcworkspace`; mutually exclusive with `--project` |
| `--scheme` | Required Xcode scheme |
| `--configuration` | Default `Debug` |
| `--device` | Preferred simulator model |
| `--runtime` | Restricts target runtimes |
| `--default-runtime` | Runtime for tests without `.runtime(...)` |
| `--parallel` | Max concurrent simulator destinations; default `1` |
| `--output` | Output directory for reports and artifacts |
| `--report` | Report formats (`console`, `json`, `junit`) |
| `--only-testing` | Include filter for targets, suites, or tests |
| `--skip-testing` | Exclude filter for targets, suites, or tests |
| `--missing-runtime` | `fail` or `skip`; default `fail` |
| `--verbose` | Verbose diagnostic output |
| `--dry-run` | Print execution plan and commands without executing |

### Configuration

`simphony.yml` at the repository root. Precedence: **CLI flags > YAML > defaults**.

```yaml
version: 1
project:
  workspace: App.xcworkspace
  scheme: AppTests
  configuration: Debug
runtime:
  default: "26.0"
  missing: fail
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

### Runtimes and Simulators

Query `xcrun simctl list runtimes --json`, `xcrun simctl list devices --json`, and `xcrun simctl list devicetypes --json`.

Select the latest installed runtime satisfying each major/minor constraint (`latest-patch`). Example: with `18.0`, `18.2`, `18.5`, `26.0`, and `26.2` installed, `.runtime(.iOS(18), .iOS(26))` runs on `18.5` and `26.2`. An `all-matching` policy is deferred.

Deterministic simulator selection order: requested `--device` model, `preferredDevices` list in order, first compatible iPhone sorted deterministically, or failure. Always pass simulator UUID (`id=<UUID>`) as destination. Never create, delete, or download simulators automatically.

Missing runtime policy: `fail` aborts before building/executing (exit `3`); `skip` continues with available runtimes and records incomplete coverage (exit `8`). Tests without traits execute once on the default runtime.

**Implicit default:** When neither `--default-runtime` nor `runtime.default` is set, select the latest available iOS runtime with a compatible simulator within the `--runtime` filter (if provided). If no usable destination exists for selected unconstrained tests, apply `--missing-runtime`. Do not require a default runtime when no unconstrained tests are selected.

**Runtime filter:** `--runtime` restricts the version universe before destination selection and missing-runtime evaluation. Intersect each test's effective constraints with the filter; discard alternatives with empty intersection as `filteredOut`, not as missing. Example: trait `18 | 26`, filter `26`, iOS 18 not installed — produces neither exit `3` nor exit `8` for iOS 18. An explicit default excluded by `--runtime` also excludes unconstrained tests without silent remapping. If filters exclude all tests, return exit `2` with a diagnostic. Remaining required alternatives that are unavailable follow `--missing-runtime`. Deduplicate destinations selected by overlapping constraints.

### Executor

Use `xcodebuild build-for-testing` and `xcodebuild test-without-building`, grouping by runtime and selecting tests with `-only-testing @<response-file>` (one identifier per line, avoiding `ARG_MAX` limits in large projects; validated in PoC 2). Reuse compiled artifacts when compatible (validated between iOS 27.3 and iOS 17.0 with deployment target 17.0); otherwise build separately.

Sequential execution by default. Optional bounded parallelism across destinations, each with its own simulator, results directory, and isolated mutable artifacts. Do not interfere with Swift Testing's internal concurrency. Assertion failures in one runtime group do not abort other groups.

### Reporting

Console, JSON, and JUnit XML, preserving original `.xcresult` bundles.

```text
.simphony/results/
├── plan.json
├── report.json
├── junit.xml
├── logs/
│   ├── build.log
│   ├── ios-18.5.log
│   └── ios-26.2.log
└── xcresults/
    ├── ios-18.5.xcresult
    └── ios-26.2.xcresult
```

JSON includes `schemaVersion`, test identifier, target, suite, requested constraints, effective runtime, destination, status, duration, and diagnostics. JUnit encodes the runtime in the test identity. Console displays `passed`/`failed`/`skipped` totals and duration per runtime.

| Exit code | Meaning |
|---:|---|
| 0 | Success |
| 1 | Test failure |
| 2 | Invalid configuration or arguments |
| 3 | Runtime or simulator unavailable |
| 4 | Build failure |
| 5 | Infrastructure or execution failure |
| 6 | Discovery or planning failure |
| 7 | Reporting failure |
| 8 | Incomplete coverage due to missing runtime |
| 130 | Interrupted by user |

Deterministic precedence (highest to lowest): `130 > 2 > 6 > 3 > 4 > 5 > 7 > 1 > 8 > 0`. Only consider observed failures; preserve all individual errors in the report. Test failure combined with incomplete coverage returns `1`. Ordering among infrastructure categories is a Simphony convention.

## 4. Architecture

```text
Simphony/
├── Package.swift                 # Zero-dependency library package (SimphonyModel + Simphony)
├── Sources/
│   ├── Simphony/
│   │   └── Traits/
│   └── SimphonyModel/
│       ├── Platform/
│       ├── Runtime/
│       └── Version/
├── Tests/
│   ├── SimphonyModelTests/
│   └── SimphonyTests/
├── CLI/
│   ├── Package.swift             # CLI package (.package(path: "..") + SwiftSyntax, XcodeProj, Yams, ArgumentParser)
│   ├── Sources/
│   │   ├── SimphonyCore/
│   │   │   ├── Configuration/
│   │   │   ├── Discovery/
│   │   │   ├── Planning/
│   │   │   ├── Simulator/
│   │   │   ├── Execution/
│   │   │   └── Reporting/
│   │   └── SimphonyCLI/Commands/
│   └── Tests/
│       ├── SimphonyCoreTests/
│       └── SimphonyCLITests/
└── Fixtures/
    ├── XcodeProject/
    ├── XcodeWorkspace/
    └── TuistProject/
```

```mermaid
flowchart TD
    CLI[SimphonyCLI] --> Core[SimphonyCore]
    Core --> Model[SimphonyModel]
    Lib[Simphony] --> Model
    Consumer[User tests] --> Lib
    Lib --> Testing[Swift Testing]
```

Dependencies: `SimphonyModel` contains `Platform`, `RuntimeVersion`, constraints, matching, and intersections with zero external dependencies and no `import Testing`. `Simphony` depends on `SimphonyModel` and uses the toolchain `Testing` module. `SimphonyCore` depends on `SimphonyModel`, `SwiftSyntax`, `Yams`, and `tuist/XcodeProj`. `SimphonyCLI` depends on `SimphonyCore` and `Swift Argument Parser`. Neither Core nor CLI depends directly or transitively on `Simphony` or `Testing`. The trait library carries no CLI dependencies and reexports required public types so consumers only `import Simphony`. Swift 6, strict concurrency, `Sendable` models, and protocol abstractions for external processes.

## 5. MVP Scope

### Included

- Custom Traits, `Cmd+U` skip, major/minor/patch versions, suite inheritance, and nested suites.
- Static discovery with SwiftSyntax; parameterized tests as a single execution unit.
- `.xcodeproj`, `.xcworkspace`, and pre-generated Tuist projects; iOS simulators.
- `simphony.yml`; `test`, `plan`, and `doctor` commands; sequential and bounded parallel execution.
- Compatible build reuse; JSON, JUnit, console reports, and `.xcresult` preservation; generic CI/CD integration.

### Out of MVP Scope

- XCTest, UI Tests / XCUITest, physical devices.
- macOS, tvOS, watchOS, visionOS, and standalone SPM test projects.
- Custom macros, automatic runtime downloads, automatic simulator creation, multiple Xcode orchestration.
- Version ranges, dynamic runtime expressions in static discovery, automatic retries.
- Distributed testing, remote caching, web dashboards, Xcode plugins, and per-argument selection of parameterized tests.

## 6. Milestones

1. Runtime Library: matching, traits, inheritance, and skip without CLI.
2. Discovery: scanner, inventory, trait resolution, and identifier correlation.
3. Execution Planner: simulators, runtime selection, matrix, and `plan`.
4. Executor: `xcodebuild`, process runner, build reuse, and parallelism.
5. Reporting: `xcresult`, JSON, JUnit, console, and exit codes.
6. Integration & Release: fixtures, Tuist, documentation, distribution, and `v0.1.0`.

## 7. Definition of Done

- [x] Incompatible test skipped via `Cmd+U`.
- [x] Compatible test executed via `Cmd+U`.
- [x] Test with two runtimes executed exactly twice when both are available.
- [x] Test without trait executed once by the CLI.
- [x] Suite inheritance works correctly.
- [x] Constraint intersection works correctly.
- [x] Minor and patch versions are respected.
- [x] Missing runtime produces the expected exit code.
- [x] Non-interpretable declarations produce explicit diagnostics.
- [x] Test failures do not block other runtime groups.
- [x] Parallel runs do not share mutable artifacts.
- [x] Reports distinguish the same test across different runtimes.
- [x] Generated Tuist projects work without Tuist-specific integration.
- [x] `plan` neither builds nor executes tests.
- [x] CLI builds and links without any dependency on `Testing`.
- [x] Implicit default selects the latest compatible destination.
- [x] Runtimes excluded by `--runtime` filter do not trigger incomplete coverage.
- [x] Test failure combined with missing runtime under `skip` returns exit `1`.
- [x] Provisional plans are distinguishable from validated plans.

## 8. Risks and Required Proofs of Concept

| Risk | Priority | Status |
|---|---|---|
| Custom Trait with skip and recursive inheritance via public APIs | Critical | Validated (PoC 1) |
| Correlation across SwiftSyntax, Xcode inventory, and `-only-testing` | Critical | Validated (PoC 2 + Milestone 2) |
| Build reuse across simulator runtimes | High | Validated (iOS 27.3 + iOS 17.0) |
| Accurate discovery of source files belonging to test targets | High | Validated (Milestone 2 — `tuist/XcodeProj` across `.xcodeproj`, `.xcworkspace`, and Tuist) |

SwiftSyntax is the source of truth for declared constraints, not executable test existence; Xcode is the authoritative source of executable tests.

### PoC 1 — ConditionTrait (Validated)

Validated on Xcode 27.3 (Swift 6.4.4) with `Fixtures/XcodeProject/PoC1Fixture.xcodeproj` across **iOS 27.3** (`iPhone 17`) and **iOS 17.0** (`iPhone 15 Pro`), reusing the same `build-for-testing` artifact:
- iOS 27.3: 11 passed (12 runs including parameterized), 9 skipped, 0 failed.
- iOS 17.0: 7 passed, 13 skipped, 0 failed.
- Verified real `skipped` status in `.xcresult`, recursive suite inheritance, `AND` intersection (including empty intersection), major/minor/patch matching, zero SPI, and zero `@_exported`.
- `SimphonyCLI` compiled separately with zero `Testing` symbols or frameworks (`otool -L` and `nm -u`).

### PoC 2 — Xcode Inventory (Validated)

Validated on Xcode 27.3 with `Fixtures/XcodeWorkspace/PoC2Workspace.xcworkspace` (two test targets, nested suites, overloads, parameterized tests, and free function) and `Fixtures/TuistProject/TuistFixture.xcworkspace` (generated via Tuist 4.220.0):
- Running `test-without-building -enumerate-tests -test-enumeration-format json -test-enumeration-style flat` before a build exits with code `0` while populating `"errors"` — requiring `errors.isEmpty` validation and confirming `plan` without build must use a cached inventory or `provisional` plan.
- After `build-for-testing`, a single enumeration lists all tests across all targets regardless of the simulator runtime, and `<Target>/<SuitePath...>/<funcName(paramLabels:)>` matches `-only-testing @<response-file>` and `<bundle.name>/<testCase.nodeIdentifier>` in `xcresulttool` 1:1.
- Filtered runs via `-only-testing @<response-file>` passed with 0 skipped and 0 failed on both the standard workspace and the Tuist-generated workspace across iOS 27.3 and iOS 17.0 reusing the same build.
