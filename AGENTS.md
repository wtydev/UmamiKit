# UmamiKit

Swift package that sends analytics events to an Umami server. It is public and has no dependencies.

## Layout

```
Package.swift
Sources/UmamiKit/          the library
Tests/UmamiKitTests/       unit tests
Assets/                    images the README uses
deploy/                    self-hosted Umami server kit (Caddy, Compose, bootstrap script)
README.md, LICENSE, SECURITY.md
```

- Keep the Swift Package Manager layout: library code in `Sources/UmamiKit/`, tests in `Tests/UmamiKitTests/`. Add no other top-level folder.
- Test files are named `<Area>Tests.swift`.
- New written docs go in `docs/`, kebab-case. Scripts go in `scripts/`, except the server kit, which stays in `deploy/`.
- Maintainers: this follows section 8 of the shared standard, `~/dev/apps/standards/project-structure.md`. Read it before you add, move or rename a file.

## Build and test

- `swift build -c release`
- `swift test`
- CI (`.github/workflows/ci.yml`) also builds for the iOS, tvOS, visionOS and watchOS simulators.
