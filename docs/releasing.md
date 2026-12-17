# Releasing Simphony

This guide describes how to publish a new release of Simphony across **GitHub Releases**, **mise**, and **Homebrew**.

## 1. Prepare the Release

1. Update the CLI version in `CLI/Sources/SimphonyCLI/SimphonyCLI.swift` (and update the version assertion in `CLI/Tests/SimphonyCLITests/SimphonyCLITests.swift`).
2. Add a dated section for the new version in `CHANGELOG.md` (for example, `## [0.1.0] - 2026-12-16`). The release workflow extracts release notes directly from this section.
3. Run the verification suite locally:
   ```bash
   swift test
   swift test --package-path CLI
   mise exec -- swiftformat --lint .
   mise exec -- swiftlint lint --strict
   ```
4. Optionally test packaging locally:
   ```bash
   ./scripts/package-release.sh 0.1.0 --output dist --arch-mode host
   # Or universal (arm64 + x86_64):
   ./scripts/package-release.sh 0.1.0 --output dist --arch-mode universal
   ```

## 2. Tag and Publish (GitHub Releases)

Create and push an annotated tag matching `v<semver>`:

```bash
git tag -a v0.1.0 -m "Release v0.1.0"
git push origin main --tags
```

Pushing `v*` triggers `.github/workflows/release.yml`, which automatically:
1. Runs both Swift test suites (`Simphony` library + `CLI`).
2. Builds `arm64`, `x86_64`, and universal (`lipo`) macOS release binaries.
3. Verifies zero `Testing` framework or symbol linkage (`otool -L` and `nm -u`) and checks `simphony --version` matches the tag.
4. Publishes a GitHub Release attaching:
   - `simphony-<version>-macos-arm64.tar.gz`
   - `simphony-<version>-macos-x86_64.tar.gz`
   - `simphony-<version>-macos-universal.tar.gz`
   - `checksums.txt`
5. Renders `simphony.rb` with the exact SHA-256 and uploads it as the `homebrew-formula` artifact.

## 3. Homebrew Tap Setup

To enable `brew install dogo/tap/simphony` with automatic updates on every release:

1. Create a public GitHub repository named `dogo/homebrew-tap`.
2. Create a fine-grained Personal Access Token (PAT) with `Contents: Read and write` permission on `dogo/homebrew-tap`.
3. Add the token as a repository secret named `HOMEBREW_TAP_TOKEN` in `dogo/Simphony` (*Settings → Secrets and variables → Actions*).
4. *(Optional)* Set the repository variable `HOMEBREW_TAP_REPO` if your tap uses a different `<owner>/<repo>` name (default: `dogo/homebrew-tap`).

Once configured, the `update-homebrew-tap` job in `.github/workflows/release.yml` automatically updates `Formula/simphony.rb` in `dogo/homebrew-tap` on every `v*` tag.

## 4. `mise` Distribution

### Out of the box (no registry PR required)

Because the GitHub Release publishes `simphony-<version>-macos-arm64.tar.gz`, `simphony-<version>-macos-x86_64.tar.gz`, and `checksums.txt`, `mise` works immediately via its built-in `github:` backend:

```toml
# mise.toml
[tools]
"github:dogo/Simphony" = "0.1.0"
```

Or via CLI:

```bash
mise use -g github:dogo/Simphony@0.1.0
```

### Optional: Registering bare `simphony` in the `mise` registry

To allow `simphony = "0.1.0"` (without the `github:` prefix) in `mise.toml`, submit a PR to [`jdx/mise`](https://github.com/jdx/mise) adding `registry/simphony.toml`:

```toml
backends = ["github:dogo/Simphony"]
description = "Orchestrate your Swift Testing tests across Apple simulator runtimes"
test = ["simphony --version", "{{version}}"]
```
