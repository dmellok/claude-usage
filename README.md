# ClaudeUsage

A SwiftUI macOS menu-bar app that shows your live Claude usage. It reads the OAuth token Claude Code stores in your Keychain, polls Anthropic's usage endpoint, and optionally republishes the result over MQTT.

## What it shows

- **5-hour window** — current rolling 5h utilisation and reset time.
- **7-day window** — overall, plus per-model splits for Opus and Sonnet.
- **Extra usage** — credits used vs. monthly limit when extra usage is enabled.

The menu-bar icon is configurable (via `@AppStorage("menuBarIcon")`); `sparkle` is the default.

## How it gets data

`UsageService` looks up the `Claude Code-credentials` keychain entry (the same one the `claude` CLI writes), parses the OAuth access token, and calls Anthropic's usage API. If the token is expired, it walks the OAuth refresh flow using the public client ID and writes the new token back to the Keychain.

If you've never run `claude` and signed in on this machine, the app will report *"Keychain entry not found — is Claude Code logged in?"*

## MQTT publishing (optional)

`MQTTClient.swift` is a tiny dependency-free MQTT 3.1.1 publisher built on `Network.framework`. When configured, the app pushes each fetched usage snapshot to a broker so other things on your network (display kiosks, Home Assistant, etc.) can show the same data.

## Building

Requires macOS 14+ (uses `@Observable` and `MenuBarExtra`).

```bash
open ClaudeUsage.xcodeproj
```

Build and run from Xcode. To install the menu-bar app, archive and drag the resulting `.app` into `/Applications`.

## Caveats

- Uses Anthropic's *internal* usage endpoint. The endpoint is unofficial and can change without notice.
- The OAuth client ID is the same one the `claude` CLI uses. Don't ship this app to anyone you don't want using your usage data.
