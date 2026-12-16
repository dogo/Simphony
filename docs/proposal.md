# Simphony — Testing Across Apple Runtimes

## Proposal

Create a library inspired by Robolectric's `@Config(sdk = ...)` for iOS, providing a declarative API integrated with Swift Testing.

```kotlin
@Test
@Config(sdk = [28, 30, 34])
fun testFeature() {}
```

Unlike Robolectric, on iOS the operating system runtime is tied to the simulator in which the test process executes.

## Native Swift Testing

```swift
@Test
@available(iOS 18.0, *)
func testFeature() {}

@Test(.enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 18))
func testFeature() {}
```

These options restrict execution, but they do not select or orchestrate the simulator.

## Proposed API

```swift
import Simphony

@Test(.runtime(.iOS(17), .iOS(18), .iOS(26)))
func testFeature() {}
```

Alternatively, an optional custom macro could offer:

```swift
@SimphonyTest(runtimes: [.iOS(17), .iOS(18), .iOS(26)])
func testFeature() {}
```

## Architecture

1. **Test Trait / Optional Macro:** Declares target runtime versions per suite or test.
2. **CLI:** Discovers tests, groups them by runtime version, and builds the execution plan.
3. **Execution:** Runs `xcodebuild` against the respective simulators using `-destination` and `-only-testing`.
4. **Consolidated Report:** Aggregates results per test and OS runtime version.

```mermaid
flowchart TD
    A[Swift Testing Custom Traits] --> B[Simphony CLI]
    B --> C[iOS 17]
    B --> D[iOS 18]
    B --> E[iOS 26]
    C --> F[Consolidated Report]
    D --> F
    E --> F
```

## Matrix Example

```swift
@Test(.runtime(.iOS(17), .iOS(18)))
func testLegacyNavigation() {}

@Test(.runtime(.iOS(26)))
func testLiquidGlass() {}

@Test(.runtime(.iOS(17), .iOS(18), .iOS(26)))
func testNetworkLayer() {}

@Test
func testJSONDecoder() {}
```

| Test | iOS 17 | iOS 18 | iOS 26 |
|---|---|---|---|
| LegacyNavigation | ✓ | ✓ | — |
| LiquidGlass | — | — | ✓ |
| NetworkLayer | ✓ | ✓ | ✓ |
| JSONDecoder | — | — | ✓ |

In this example, iOS 26 is the default runtime for tests without a `.runtime(...)` annotation.

## Implementation Stack

| Component | Technology |
|---|---|
| Declarative API | Swift Testing Custom Traits |
| Optional macro | SwiftSyntax |
| Test discovery | SwiftSyntax + Xcode test inventory |
| Orchestrator | Swift Argument Parser |
| Simulator discovery | `simctl` |
| Execution | `xcodebuild` |
| Reporting | `xcresulttool` |
| CI integration | GitHub Actions / Concourse |
| Distribution | Swift Package Manager |

Execution can be optimized with `build-for-testing` and `test-without-building`, reusing compiled artifacts across compatible simulator runtimes.

## Comparison with Robolectric

| Capability | Robolectric | Simphony |
|---|---|---|
| Selection by annotation | Yes | Yes |
| Multiple versions per test | Yes | Yes |
| Same process | Yes, via isolated environments | No |
| Real OS runtime | No | Yes, on simulator |
| Installed simulators required | No | Yes |
| Runtime version switching | Yes, via sandbox | No |
| Execution cost | Lower | Higher |

It is important to distinguish the **compile-time SDK version** from the **simulator runtime version**. Testing different compile-time SDKs would also require orchestrating different Xcode installations.

## Initial Recommendation

Start with **Custom Traits + CLI**, without custom macros. In modular iOS projects using Tuist and CI, this allows running only the tests that actually require cross-version compatibility checks instead of repeating the entire test suite across every iOS runtime.
