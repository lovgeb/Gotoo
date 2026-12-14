# AGENTS.md

Instructions for developers and coding agents working on **Gotoo**.

## Repository Overview

- **Swift 6.0 / macOS 14+ app** (`Package.swift`):
  - Products: `GotooAI` (library), `GotooCore` (library), `Gotoo` (executable)
  - Test targets: `GotooAITests` (`Tests/GotooAITests/`) and `GotooTests` (`Tests/GotooTests/`)
- **Go 1.24.0 helper** (`Tools/gotoo-tsnet/`):
  - Tailscale `tsnet` helper binary and unit tests (`Tools/gotoo-tsnet/main_test.go`)

## Local Build & Test Commands (CI Parity)

The commands below match `.github/workflows/ci.yml`.

### Swift (macOS)

Build all three products (`GotooAI`, `GotooCore`, `Gotoo`) or just `GotooAI`:

```bash
swift build
swift build --product GotooAI
```

Run each Swift test suite independently:

```bash
swift test --filter GotooAITests
swift test --filter GotooTests
```

Run all Swift tests:

```bash
swift test
```

> **macOS Command Line Tools note**: If you are running without full Xcode selected (macOS Command Line Tools environment), pass the `TestingMacros` plugin path explicitly (as documented in `README.md`):
>
> ```bash
> swift test -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
> ```
>
> You can combine this flag with `--filter GotooAITests` or `--filter GotooTests` to run a single suite.

### Go (`Tools/gotoo-tsnet`, Linux or macOS)

Run the Go unit tests with the race detector and verify macOS cross-compilation:

```bash
cd Tools/gotoo-tsnet
go test -race -v ./...
GOOS=darwin go build ./...
```

## Guidelines

- Keep code pure Swift 6 / AppKit with minimal external dependencies.
- Do not modify or weaken existing tests in `Tests/GotooAITests/`, `Tests/GotooTests/`, or `Tools/gotoo-tsnet/main_test.go` to mask failures.
- Never commit secrets, API keys, certificates, personal home paths (`/Users/<name>/...`), or real host/IP credentials.
- Release packaging, signing, and installation (`./scripts/build-app.sh release`) are manual/local workflows and are not run in CI.
