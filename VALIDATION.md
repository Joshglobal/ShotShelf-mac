# Checking ShotShelf

Build on macOS from the repository root. The self-test exercises screenshot ingestion, OCR, search and library persistence. The automation suite starts an isolated host with synthetic windows and checks the CLI without capturing your desktop.

```sh
./scripts/build.sh
app=dist/ShotShelf.app/Contents/MacOS/ShotShelf
"$app" --self-test
python3 tests/automation.py "$app"
```

## Check capture permissions before a release

1. Start the build with a new library and fresh preferences. In Settings, confirm **Allow local agent access** is off. Take a screenshot from the library and verify it opens from the gallery.
2. Run the matching CLI against this app. Window discovery and capture should fail while access is off. Ordinary screenshots should still appear in the library.
3. Enable access. Discover a disposable test window and capture it. Verify the returned PNG opens and matches the selected window.
4. Disable access while the app is open. Retry the capture and verify no new file appears. Reopen the app and verify access remains off.
5. For a downloadable release, repeat first launch on each supported architecture and check the signing and Screen Recording prompts.

See the [agent command examples](AGENT_INTERFACE.md) and [build and signing guide](docs/DEVELOPMENT.md).

## 0.2.11 verification

On Apple Silicon, a locally signed test host exercised the app’s repeat-area command, local agent controller, normal CLI and native macOS capture backend against a disposable window and library.

| Local agent access | Result |
| --- | --- |
| Off at startup | Repeat-area capture saved a readable 128 × 96 PNG. Agent capture was refused. |
| On | Scoped discovery and capture returned a readable 600 × 424 PNG of the test window. |
| Switched off again | The same agent capture command was refused. The library still contained exactly two images. |

The app self-tests and synthetic automation suite also passed. The synthetic suite verifies that re-enabling access requires fresh window discovery. The native check invoked the capture and access handlers directly. Physical shortcut delivery, the Settings toggle gesture and Intel execution were outside that check.
