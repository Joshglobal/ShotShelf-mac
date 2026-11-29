<h1><img src="Resources/AppIcon.png" width="44" height="44" align="absmiddle" alt=""> ShotShelf</h1>

ShotShelf keeps recent Mac screenshots in a small tray you can drag from. Days later, find the same screenshot by searching for a word inside it.

## Install on macOS 13 or later

| Your Mac | Download ShotShelf 0.2.11 |
| --- | --- |
| Apple Silicon (M-series chip) | [Download for Apple Silicon](https://github.com/Joshglobal/ShotShelf-mac/releases/download/v0.2.11/ShotShelf-0.2.11-arm64.zip) |
| Intel processor | [Download for Intel](https://github.com/Joshglobal/ShotShelf-mac/releases/download/v0.2.11/ShotShelf-0.2.11-x86_64.zip) |

Check **Apple menu → About This Mac** if you’re unsure which to choose. Unzip the download, drag **ShotShelf.app** to **Applications**, then open it. ShotShelf lives in the menu bar.

Version 0.2.11 is ad-hoc signed and has no Apple notarization. After an update, macOS may ask you to grant Screen Recording access again. If macOS blocks the first launch, follow Apple’s **Open Anyway** steps in **System Settings → Privacy & Security**. [Apple’s guide](https://support.apple.com/102445) · [All releases](https://github.com/Joshglobal/ShotShelf-mac/releases)

![ShotShelf library showing five workshop images, the selected poster, and its recognized text](docs/images/library.png)

## Try your first capture

1. Press **⌘⇧4** and drag to take a screenshot. ShotShelf picks up new image files saved in your screenshot folder. If it misses one, check that **ShotShelf Settings → Choose folder** matches **⌘⇧5 → Options → Save to**.
2. Drag the thumbnail from the tray into Finder or another app. Swipe up to browse older shots. Swipe down to return to the newest row, then swipe down again to hide the tray. Hover over the collapsed tab to bring it back.
3. Open the library from the menu bar and search for a word visible in the screenshot. Turn on **Launch at login** in Settings if you want ShotShelf ready after a restart.

<details>
<summary>See the floating tray</summary>

<img src="docs/images/tray.png" width="198" alt="Recent workshop screenshots packed into a narrow floating tray">

</details>

## Capture shortcuts

| Action | Default shortcut |
| --- | --- |
| Take a screenshot with the macOS area selector | Command + Shift + 4 |
| Capture the entire display under the pointer with ShotShelf | Control + Shift + 3 |
| Choose an area and remember its dimensions | Control + Shift + 4 |
| Capture that same area again | Control + Shift + 5 |
| Show or hide the tray | Command + Shift + 2 |

The three ShotShelf capture commands also have buttons at the top of the library. Clipboard-only captures don’t create a file for the tray. Change the ShotShelf shortcuts in **Settings → Capture shortcuts**. Grant Screen Recording access when prompted to use ShotShelf’s capture tools.

## Work with your screenshots

- **Browse and organize.** Hide the details pane for a wider gallery. To select a range, click the first image and Shift-click the last. Release Shift and click any selected image to exclude it. Right-click the selection to add it to a folder, edit tags, or create a PNG collage. Drag existing images from Finder into the library to import them.
- **Annotate.** Select a screenshot and click **Annotate** to add a text label, rectangle, arrow, blur, or other mark. Use opaque **Solid fill** to cover sensitive text. **Save Copy** keeps the original.
- **Keep a reference on top.** Choose **Float on Screen** to keep an image visible while you work. Swipe left on a tray thumbnail to remove it from the tray while keeping it searchable.
- **Record a silent MP4.** Click **Record video** and choose an area, or a specific window on macOS 15 or later. Use **Balanced · 720p** for sharing or **Product · Original size** for a detailed demo. Stop the recording from the menu bar.

## Privacy and storage

Text recognition runs on your Mac using Apple Vision. Capturing, searching, annotating, and recording work without an AI account. Under **Organize → Ask AI**, choosing **Suggest tags and a note** or **Ask** sends the selected image, its notes, and recent questions and answers to Anthropic through your Claude Code account. If you covered sensitive information, select the saved, redacted copy first.

**Local agent access is off by default starting with 0.2.11.** Enable it in **Settings → Allow local agent access** to use the CLI. While automation is enabled, other programs running under your Mac account with access to ShotShelf’s automation folder can request captures using its Screen Recording permission and search recognized screenshot text. [Agent interface](AGENT_INTERFACE.md)

ShotShelf stores its library in `~/Library/Application Support/ShotShelf/`. Back up the whole folder to preserve images, notes, tags, and collections. **Move library copy to Trash** keeps the original capture in its source folder. To restore the library copy and its metadata, choose **Undo Move to Trash** from the ShotShelf menu during the same session.

## For developers

Build with Xcode Command Line Tools. The command-line interface can capture or record a specific window from another local app or agent. [Build, test, and signing guide](docs/DEVELOPMENT.md) · [Agent interface](AGENT_INTERFACE.md) · [MIT license](LICENSE)
