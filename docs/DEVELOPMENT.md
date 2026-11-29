# Developing ShotShelf

Install Xcode Command Line Tools, then build from the repository root.

## Build and tests

Requires Apple Command Line Tools and macOS 13 or newer. The script builds for the current Mac’s architecture.

```sh
./scripts/build.sh
dist/ShotShelf.app/Contents/MacOS/ShotShelf --self-test
```

Tests create disposable synthetic images and libraries, exercising import, deduplication, text/tag search, persistence, Apple Vision OCR, screenshot classification, PNG collage export, AI response/error parsing, watcher stability, initial permission recovery, and index backup recovery.

An optional network test sends only a generated test card to your logged-in Claude:

```sh
dist/ShotShelf.app/Contents/MacOS/ShotShelf --self-test --ai-smoke
```

Vision requires access to normal macOS graphics services; restrictive shell sandboxes may prevent OCR tests. The app itself runs as a normal local Mac app. Apple folder-access prompts may recur after ad-hoc-signed rebuilds.

## Signing and permission persistence

The default build is ad-hoc signed for local development. Its code identity changes when the binary changes, so macOS may require Screen Recording permission again after an update. Restarting an unchanged app does not require rebuilding it.

For updates, consistently sign with the same installed code-signing identity and keep the bundle identifier and installation path unchanged:

```sh
SHOTSHELF_SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/package.sh
```

For local-only development, an ignored `.local/signing-identity` file can hold the certificate’s 40-character SHA-1 fingerprint. The build reuses it automatically unless the environment explicitly overrides it. Keep its private key in Keychain; do not regenerate the certificate for each build. Local certificates are not valid for Apple notarization.

Use the actual identity reported by `security find-identity -v -p codesigning`. No certificate or private key belongs in this repository. A missing configured identity fails the build rather than falling back to ad-hoc signing. The installer rejects a certificate-signed → ad-hoc downgrade. Switching from an ad-hoc build to certificate signing can require one more permission grant; this is not a guarantee against future macOS permission prompts. The published ZIPs use ad-hoc signing. Developer ID signing and notarization are separate steps for distribution.

See [Apple's code identity explanation](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements).

## Releasing

Push a version tag (for example `git tag v0.3.0 && git push --tags`). The GitHub Actions workflow builds and tests Apple Silicon and Intel zips, uses the tag version in the app, and attaches them to a draft release for review before publication. `./scripts/package.sh` creates the same zip locally.
