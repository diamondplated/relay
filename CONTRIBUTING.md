# Contributing

Issues and pull requests are welcome. A few things keep Relay what it is:

- **Nothing readable on disk.** Message content, media and contacts stay in memory.
  Anything that has to persist goes through the sealed Keychain store in
  `App/Sources/RelayCore/SessionVault.swift`. A change that writes content anywhere
  else (a cache, a temp file, a log, preferences) won't be merged.
- **The helper talks only to Google.** New hosts in `helper/transport.go` need a reason
  from libgm's own endpoints.
- **Security problems go through private reporting**, not issues; see `SECURITY.md`.

Before opening a pull request:

```bash
swift test --package-path App
test -z "$(gofmt -l helper)" && go -C helper vet ./... && go -C helper test -race ./...
./build-app.sh && dist/Relay.app/Contents/MacOS/Relay --self-test
```

Use `Relay --demo` for screenshots: it shows made-up people only. By contributing you
agree your work is released under the GNU AGPL v3.
