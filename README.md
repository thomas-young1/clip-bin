<div align="center">
  <img src="icon.png" width="128" alt="">
  <h1>Clip Bin</h1>
  <p>Paste a video link, get an MP4 that's ready to edit.<br>A small Mac app around <a href="https://github.com/yt-dlp/yt-dlp">yt-dlp</a>.</p>
</div>

![Clip Bin](screenshot.png)

Requires an Apple silicon Mac (M1 or newer) and macOS 15 or later.

## Install

1. Download **Clip-Bin.zip** from the [latest release](https://github.com/thomas-young1/clip-bin/releases/latest) and open it.
2. Drag **Clip Bin** into Applications. If you have an older one, replace it; your clips and settings stay.
3. Open it. macOS will say it can't check the app. Click **Done**.
4. Go to System Settings > Privacy & Security, scroll down, and click **Open Anyway** next to Clip Bin.

You only do this once. Clip Bin tells you when there's an update. macOS may ask for folder access again after updating.

## Use

- Paste a link and press Return. Clips save to Movies > Clip Bin.
- 1080p is quick. 4K usually needs converting, so it takes longer and makes bigger files. Audio only gives you a WAV.
- Bins are folders for sorting. Pick a bin first to download into it.
- Projects are folders you already use for an edit. Drag clips onto one in the sidebar to copy them there.
- Space previews a clip. Right-click for the original page and more.

If downloads stop working, try Clip Bin > Settings > Update. If that doesn't fix it, choose Help > Copy Diagnostics and
[open an issue](https://github.com/thomas-young1/clip-bin/issues). Diagnostics include links you recently downloaded.

<details>
<summary><b>Contributing</b></summary>

Building needs [just](https://just.systems/) and Apple's Command Line Tools, not full Xcode.

```sh
just build      # build into dist/
just test       # offline tests
just test live  # tests with real downloads
```

To release, add a section for the new version to `CHANGELOG.md`, commit, then run:

```sh
just release <version>            # test, build, sign and publish
just release <version> --dry-run  # everything except publishing
```

Releasing needs the [GitHub CLI](https://cli.github.com/), signed in.

Bundled programs are pinned in `scripts/versions.sh`. Their licenses are in `Licenses/`.

</details>
