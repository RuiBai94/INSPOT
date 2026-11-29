# Security Policy

## Supported Versions

| Version | Supported |
| ------- | --------- |
| 1.0.x   | Yes       |

## Local-First Security Architecture

INSPOT is a local-only macOS desktop application with no cloud backend, no user accounts, and no external telemetry.

### Local API & Agent Connect Guarantees

- **Strict Loopback Binding**: `LocalAPIServer` binds strictly to `127.0.0.1` (default port `41597`) and never binds `0.0.0.0` or LAN interfaces.
- **DNS Rebinding & Origin Protection**: All `/api/v1/*` Agent Connect endpoints verify that the HTTP `Host` header is loopback (`127.0.0.1` / `localhost`), reject every browser `Origin` header, and omit permissive CORS headers.
- **Read-Only by Default**: Agent write/import endpoints (`POST /api/v1/assets/import`) are disabled by default (`allowWrite = false`). Enabling write access requires explicit user action in **Settings → Agent Connect** and authenticates via a per-installation 256-bit local token stored with `0600` permissions in `~/Library/Application Support/INSPOT/agent-connect.json`.
- **Client-Side Read-Only Lock**: Any agent configuration may additionally pass `--read-only` (or `INSPO_READ_ONLY=1`) to `inspo-agent mcp` to hide and block write tools at the client boundary.
- **Safe Export Boundaries**: Export operations never mutate the library, avoid overwriting existing files by default, and block protected OS system paths.

## Reporting a Vulnerability

If you discover a security vulnerability in INSPOT or its Agent Connect interface, please report it privately via GitHub's private vulnerability reporting on this repository rather than opening a public issue.
