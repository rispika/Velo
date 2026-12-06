# Security Policy

## Supported Versions

Security fixes are applied to the latest `1.x` release line. Older versions are not maintained.

## Reporting a Vulnerability

Please **do not** open a public issue for security vulnerabilities.

- Report privately via [GitHub Private Vulnerability Reporting](https://github.com/rispika/Velo/security/advisories/new) ("Report a vulnerability").
- If private advisories are unavailable to you, contact the maintainer (`@rispika`) directly via GitHub profile contact channels before disclosing any details publicly.

Include a description of the issue, reproduction steps, and the affected version. We aim to acknowledge reports within 7 days and will coordinate disclosure with you.

## Privacy Model

Velo is built on a strict local-first principle:

- **100% local execution.** Velo makes no network calls and sends no remote telemetry, analytics, or crash reports. Local diagnostic counters shown in Settings (such as tap-callback latency and memory usage) never leave your Mac.
- **Accessibility API** *(required)* is used strictly for reading/updating window geometry and focus state, global shortcuts, and local gesture/event routing.
- **Screen Recording permission** *(optional)* is used strictly for local GPU thumbnail previews (Dock Preview and Command-Tab Plus). If not granted, Velo falls back to standard app icons. Screen content is never transmitted off-device.
- No account, no licensing server, no update check-in — the app works fully offline.

Because Velo uses Accessibility (and optionally Screen Recording) permissions, the privacy surface is intentional and minimal. If you believe any code path violates this model, that itself is a security issue — please report it as above.
