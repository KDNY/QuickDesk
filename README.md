<p align="center">
  <img src="docs/image/logo.png" alt="DialPOS Support" width="120">
</p>

# DialPOS Support

Intelligent remote support and AI-powered business management, published by [KDNY](https://www.kdny.net).

Manage connected devices, provide remote technical assistance, and integrate authorized AI agents with your business
operations.

- Website and downloads: <https://desk.dialpos.com>
- DialPOS: <https://dialpos.com>
- Contact support: <https://dialpos.com/contact>

## What is in this repository

| Folder | What it is |
|---|---|
| `QuickDesk/` | The Windows and Mac app (Qt/QML, C++) |
| `quickdesk-android/` | The Android and iPhone app (Flutter) |
| `WebClient/` | Support in the browser |
| `SignalingServer/` | The server: accounts, devices, permissions, connections (Go) |
| `quickdesk-mcp/` | The AI connector (MCP server, Rust) |
| `quickdesk-skill-host/` | Tools that AI agents may use on a device (Rust) |
| `scripts/` | Build, packaging and installation tests |

Folders and code keep the name of the project this one is based on, see [Names that stay](docs/windows-release.md#names-that-stay-on-purpose).

## Guides

- [Windows: versions, updates, tests, release](docs/windows-release.md) and [signing](docs/windows-signing.md)
- [Mac signing](docs/macos-signing.md), [iPhone release](docs/ios-release.md), [Google Play release](docs/android-play-release.md)
- [Connecting AI agents](docs/mcp-integration.md), [commands to a DialPOS tablet](docs/pos-commands.md)
- [Server](docs/signaling-server-deployment.md) and [relay server](docs/turn-server-deployment.md)
- [Reporting a security problem](SECURITY.md)

## Licenses

DialPOS Support is a modified version of [QuickDesk](https://github.com/barry-ran/QuickDesk), Copyright (c) 2026 Barry, used
under the [MIT License](LICENSE). Its remote desktop programs are based on Chromium. All notices are in
[THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES), and in the app under About, Third-Party Licenses.
