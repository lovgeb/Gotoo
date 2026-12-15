# Contributing to Gotoo

Thank you for your interest in contributing to **Gotoo**!

## Local Development

### Prerequisites
- macOS 15+ (Apple Silicon or Intel)
- Xcode / Swift 6 toolchain (`swift --version`)
- Go 1.27.4+ (only if modifying `Tools/gotoo-tsnet`)

### Build & Test

```bash
swift build
swift test
```

### Build `.app` Bundle

```bash
./scripts/build-app.sh release
```

## Guidelines
- Keep code pure Swift 6 / AppKit with minimal external dependencies.
- Never commit API keys, certificates, personal paths (`/Users/<name>/...`), or real host/IP credentials.
- Security-sensitive changes (file operations, archive extraction, shell/PTY invocation, network redirects, MCP root containment) must include unit tests.
- Report security issues privately via [Security Policy](SECURITY.md) rather than public PRs/Issues.

## License
By contributing, you agree that your contributions will be licensed under the [MIT License](LICENSE).
