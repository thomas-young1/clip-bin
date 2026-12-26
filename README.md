# Clip Bin

Paste a video link, get an MP4 that's ready to edit. A small Mac app around [yt-dlp](https://github.com/yt-dlp/yt-dlp).

![Clip Bin](screenshot.png)

**Needs:** a Mac with Apple silicon (M1 or newer) and macOS 15 or later. Nothing else to install.

## Installing

1. Download **Clip-Bin.zip** from the [latest release](https://github.com/thomas-young1/clip-bin/releases/latest) and open it.
2. Drag **Clip Bin** into Applications. If you have an older one, replace it; your clips and settings stay.
3. Open it. macOS will say it can't check the app. Click **Done**.
4. Go to System Settings > Privacy & Security, scroll down, and click **Open Anyway** next to Clip Bin.

You only do this once. After that, Clip Bin tells you when there's a new version. macOS may ask again for access to a
folder after an update.

## Using it

- Paste a link and press Return. Clips save to Movies > Clip Bin.
- 1080p is quick. 4K usually needs converting, so it takes longer and makes bigger files. Audio only gives you a WAV.
- Bins are folders for sorting. Pick a bin first to download into it.
- Projects are folders you already use for an edit. Drag clips onto one in the sidebar to copy them there.
- Space previews a clip. Right-click for the original page and more.

**Downloads stopped working?** Try Clip Bin > Settings > Update. Still stuck? Choose Help > Copy Diagnostics and send
that along. It includes links you recently downloaded.

Only download things you have the right to use.

## Working on it

Needs Apple's Command Line Tools, not full Xcode.

| | |
|---|---|
| `./build.sh` | Build into `dist/` |
| `./test.sh` | Offline tests |
| `./test.sh live` | Real downloads |

**To release:** add a section to `CHANGELOG.md`, commit, then `git tag v1.2.0 && git push origin main v1.2.0`. GitHub
builds, tests, signs and publishes it.

Updates are signed with a private key held in the `SPARKLE_PRIVATE_KEY` repository secret. **If that key is lost,
existing copies can't update.**

Bundled programs are pinned in `scripts/versions.sh`; their licenses are in `Licenses/`.
