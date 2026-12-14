# AGENTS.md

Shared instructions and local verification commands for contributors and coding agents working on **Gotoo**.

> Note: `AGENTS.md` is tracked in Git. Keep personal, untracked workspace notes in a gitignored file such as `TODO.md`.

## Repository Targets

- **Swift Package (`Package.swift`)**: Swift 6 / AppKit (macOS 14.0+), zero external Swift dependencies (links system `sqlite3`).
  - Library targets: `GotooAI` (`Sources/GotooAI`), `GotooCore` (`Sources/GotooCore`)
  - Executable target: `Gotoo` (`Sources/GotooApp`)
  - Test targets: `GotooAITests` (`Tests/GotooAITests`), `GotooTests` (`Tests/GotooTests`)
- **Go Helper (`Tools/gotoo-tsnet/`)**: Go 1.24+ module (`gotoo-tsnet`) providing the bundled Tailscale helper binary and unit tests (`Tools/gotoo-tsnet/main_test.go`).
- **Packaging Script (`scripts/build-app.sh`)**: Bash script that builds Swift targets, builds/bundles `gotoo-tsnet`, generates/copies icons, and signs `dist/Gotoo.app`.

## Local Verification Commands

Run the relevant checks below before committing or opening a pull request.

### 1. Swift (`Package.swift`)

Prerequisites: macOS with Xcode or Apple Command Line Tools providing the Swift 6 toolchain (`swift --version`).

```bash
# Build all Swift targets (GotooAI, GotooCore, Gotoo)
swift build

# Run Swift unit tests (GotooAITests, GotooTests) with full Xcode
swift test

# Run Swift unit tests under macOS Command Line Tools (loads TestingMacros plugin)
swift test -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

- **Command Line Tools note**: If you use standalone macOS Command Line Tools without full Xcode, pass the `-plugin-path` flag above so Swift Testing resolves `TestingMacros`. If `/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing` does not exist in your environment, use full Xcode with plain `swift test` or point `-plugin-path` to your toolchain's `testing` host plugin directory.

### 2. Go (`Tools/gotoo-tsnet/`)

Prerequisites: Go 1.24+ (`go version`).

```bash
cd Tools/gotoo-tsnet && go test ./... && go vet ./... && gofmt -l .
```

- **Formatting check**: `gofmt -l .` prints paths of any unformatted `.go` files. Empty output means formatting is clean; non-empty output indicates unformatted files that should be formatted with `gofmt -w .`.

### 3. Shell Scripts (`scripts/build-app.sh`)

```bash
# Syntax check
bash -n scripts/build-app.sh

# Static analysis / lint check
shellcheck scripts/build-app.sh
```

- **`shellcheck` prerequisite**: `shellcheck` is not pre-installed on macOS or minimal Linux environments. Install it (for example, `brew install shellcheck` on macOS or via your system package manager) before running `shellcheck`.

### 4. App Bundle Build (macOS)

```bash
# Build release .app bundle into dist/Gotoo.app
./scripts/build-app.sh release
```

## Guidelines

- Keep the macOS app pure Swift 6 / AppKit with minimal external dependencies.
- Never commit secrets, API keys, certificates, personal home paths (`/Users/<name>/...`), or private host/IP credentials.
- Security-sensitive changes (file operations, archive extraction, shell/PTY invocation, network redirects, MCP root containment) must include unit tests.
