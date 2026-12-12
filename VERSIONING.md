# Versioning Velo

Velo follows [Semantic Versioning 2.0.0](https://semver.org/spec/v2.0.0.html).
Stable releases use `MAJOR.MINOR.PATCH` with three decimal integers and no
leading zeros. Choose the smallest bump that covers the changes since the last
release. Advance that component by one, reset lower components to zero and
never skip versions.

| Bump | When to use it | Example |
| --- | --- | --- |
| PATCH (+0.0.1) | An isolated bug fix, small performance or power improvement, UX polish, copy edit or documentation correction | 1.2.0 → 1.2.1 |
| MINOR (+0.1.0) | A backward-compatible feature or wave of features | 1.1.0 → 1.2.0 |
| MAJOR (+1.0.0) | An incompatible architectural change or a breaking change to configuration or supported systems | 1.2.1 → 2.0.0 |

Increment `CFBundleVersion` by exactly one per release, including major
releases. Never reset it. Waves 1–3 ship together as 1.2.0, so the build
advances once from 2 to 3.

## Release checklist

1. Set [VERSION](VERSION), the canonical release version, to one line ending
   in a newline. Omit the tag prefix `v`.
2. Mirror that value in [Info.plist](Info.plist) as
   `CFBundleShortVersionString`. Compare `CFBundleVersion` with the last
   release and increment it. [project.yml](project.yml) points directly to
   this plist through `INFOPLIST_FILE`. It has no separate version settings.
3. Move the unreleased notes in [CHANGELOG.md](CHANGELOG.md) under
   `## [X.Y.Z] - YYYY-MM-DD` and leave an empty `## [Unreleased]` above it.
4. Run [Packaging/check-version.sh](Packaging/check-version.sh) on macOS.
   It checks the version format, plist, positive build number and first
   release heading. Run `Packaging/package.sh` to verify the built app's
   version and build number and produce the universal DMG.
5. Inspect `.build/release/X.Y.Z/` and run `shasum -a 256 -c SHA256SUMS`
   there. [Packaging/velo.rb](Packaging/velo.rb) is a template. Packaging
   substitutes the version and DMG hash and checks the generated Cask with
   `ruby -c`. Keep the placeholders in source control.

[CI](.github/workflows/ci.yml) runs packaging on pull requests. The
[Release workflow](.github/workflows/release.yml) passes the version from
a `vX.Y.Z` tag to the same script. A mismatch with `VERSION` stops packaging
before the build. Manual runs use `VERSION` directly.
