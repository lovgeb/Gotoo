# AGENTS.md

Repository instructions for contributors and coding agents working on **Gotoo**.

## Repository Constraints

- Keep `Package.swift` free of third-party SwiftPM runtime dependencies (system `sqlite3` only).
- Do not disable core linter safety rules, skip pre-commit hooks, or mask command failures with `|| true`, `continue-on-error: true`, or unchecked stderr redirection.
- Never commit secrets, certificates, personal home paths (`/Users/<name>/...`), or real host credentials.

## Local Pre-Commit Setup

Install `pre-commit` once after cloning so every `git commit` validates staged files in strict mode:

```bash
pre-commit install
```

Run all hooks across the entire repository:

```bash
pre-commit run --all-files
```

## Exact Lint & Format Commands (Matching `.github/workflows/lint.yml`)

### Swift (macOS / Swift 6 toolchain + SwiftLint)

```bash
swiftlint lint --strict --config .swiftlint.yml Package.swift Sources Tests scripts/generate-icon.swift
swift format lint --strict --configuration .swift-format --recursive Package.swift Sources Tests scripts/generate-icon.swift
```

To auto-format Swift files in place before committing:

```bash
swift format --in-place --configuration .swift-format --recursive Package.swift Sources Tests scripts/generate-icon.swift
```

### Go (`Tools/gotoo-tsnet/`)

```bash
(cd Tools/gotoo-tsnet && unformatted="$(gofmt -l .)" && [ -z "$unformatted" ])
(cd Tools/gotoo-tsnet && go vet ./...)
(cd Tools/gotoo-tsnet && golangci-lint run --config ../../.golangci.yml ./...)
```

### Bash (`scripts/`)

```bash
shellcheck -x --severity=warning scripts/*.sh
```

### Pre-Commit Config Validation

```bash
pre-commit validate-config .pre-commit-config.yaml
```
