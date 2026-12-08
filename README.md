# Stillroom

Stillroom is a native Mac app that shows photos, videos, screenshots, and screen recordings that already live on that Mac, alongside opt-in Files & Clean Up tools. The photo library reads media in place without modifying or deleting originals and never uploads files. In the separate Files & Clean Up workspace, user-confirmed cleanup actions move approved items to macOS Trash or Stillroom's 30-day Holding Vault (never permanently deleting or overwriting) and record durable local receipts for Put Back.

This version is the library, local conversion and PDF tools, search, a place map, people and pets, highlights, duplicate groups, a locked Hidden album, iPhone import, WebP export, and Files & Clean Up. The photo library reads files in place, and when you convert, export, or import from a device it writes a new file. Search reads text on the Mac and, if you install the description model, ranks pictures by that description. Faces, pets, labels, and duplicate prints are computed on the Mac. Nothing is uploaded.

Optional Screenshot Actions add a floating preview after macOS saves a new screenshot, with Copy, Annotate, Save a Copy, and dragging into other apps. The editor saves new PNGs with crop, arrows, text, and solid redaction.

## What it indexes

- Screenshots, from the folder in `com.apple.screencapture` (`location`). If that preference is unset, it uses `~/Desktop`.
- Screen recordings in that same folder (video files only).
- `~/Downloads`.
- The Photos library, through PhotoKit, read-only.
- CleanShot X and Shottr, when their preference files name a save folder that exists and is not already a source. CleanShot is read from `exportPath` in `pl.maketheweb.cleanshotx` (and the Setapp and `com.getcleanshot.app` domains). Shottr is read from its container preferences.
- Any folder you add. The choice is stored as a security-scoped bookmark so it still works after a relaunch or a rename.
- A folder you pick while importing from an iPhone. That folder becomes a source.

Pictures and videos are classified as photos, videos, screenshots, or screen recordings. The sidebar shows a count for each source and each media type. The grid sorts newest first. The inspector shows the preview, dates, dimensions, file size, camera details, location, and path, and can reveal the file in Finder or open it.

The index is a SQLite database in `~/Library/Application Support/Stillroom/` on the Mac that is running the app. Thumbnails are cached beside it. Each Mac keeps its own index. There is no account, license, or sync.

## Running it on more than one Mac

Each Mac builds or runs its own copy and keeps its own index. Do not copy `~/Library/Application Support/Stillroom/` between machines. The index only describes files on that Mac.

The straightforward way is to clone the repo on each Mac and build it there, or install the Apple silicon build from the latest GitHub Release (see [Install without Xcode](#install-without-xcode)). An Xcode build matches the chip you built it on, so an Apple silicon build does not run on Intel, and the reverse.

To copy an already built app to another Mac of the same kind:

1. Copy `Stillroom.app` across.
2. The copy is ad-hoc signed (`Sign to Run Locally`). Gatekeeper will refuse a quarantined copy until you clear that and open it once:

```bash
xattr -dr com.apple.quarantine /path/to/Stillroom.app
codesign --force --deep --sign - /path/to/Stillroom.app
```

3. Right-click the app and choose Open the first time, then Open in the dialog. After that it launches normally. There is no developer team and no license check.

## Install without Xcode

Every push to `main` publishes a Release build of `Stillroom.app` for Apple silicon. GitHub's macOS runner is Apple silicon, and the workflow ad-hoc signs the app with `codesign --sign -` so it can launch there. There is no Apple Developer account, so the app has no Developer ID signature and no notarization. An Intel Mac still needs the Xcode build below.

Download [Stillroom.zip](https://github.com/CoderGhost37/photo-mac-app/releases/latest/download/Stillroom.zip) from the [latest release](https://github.com/CoderGhost37/photo-mac-app/releases/latest). The release tag is `build-<run number>`.

1. Unzip `Stillroom.zip`.
2. Move `Stillroom.app` to `/Applications`.
3. macOS quarantines the download and blocks the first launch. Right-click `Stillroom.app`, choose Open, then Open in the dialog. Or clear the quarantine flag:

```bash
xattr -dr com.apple.quarantine /Applications/Stillroom.app
```

The zip does not include the CLIP description model. To rank pictures by a description, run `Scripts/fetch-clip.sh` on a Mac. That script needs Python 3. It installs `coremltools`, PyTorch, and the CLIP Python package into a virtualenv, then compiles the models with `xcrun coremlcompiler`, which ships with Xcode. Without `xcrun`, the script stops after writing `.mlpackage` files and Stillroom does not load them. Library, search-by-text, convert, and the other tools run from the downloaded app without that model and without Xcode.

## Build and run

You need a Mac with macOS 14 or later and Xcode 16.3 or any newer Xcode that includes Swift 6.1 (Xcode 26 is fine). The app runs on Apple silicon and Intel.

```bash
git clone <this-repo>
cd photo-mac-app
open Stillroom.xcodeproj
```

In Xcode, select the **Stillroom** scheme and **My Mac**, then press Run. Signing is set to “Sign to Run Locally” (`CODE_SIGN_IDENTITY = -`), so a paid developer team is not required.

The app is not sandboxed. A build you run yourself can read Desktop and Downloads directly. The first time the Photos library source is on, macOS asks for Photos access. PhotoKit only offers a read/write permission, and Stillroom never writes to the library. Choose **Add Folder…** for any other directory; that grant is remembered on that Mac only.

To put it on another Mac, clone the repo there and build it again, or copy the `.app` as described above. Do not copy the Application Support folder across machines.

Core tests, which do not need Xcode:

```bash
swift test
```

On Linux, install a Swift 6.1+ toolchain and `libsqlite3-dev` first. Apple-only code (PhotoKit, AppKit, ImageIO, AVFoundation, Vision, Core ML, FSEvents, ImageCaptureCore, LocalAuthentication, IOKit) is compiled only where those frameworks exist. WebP encoding uses libwebp and is tested on Linux.

GitHub Actions, on `macos-latest` for branch pushes and pull requests, runs `swift test` and `xcodebuild -project Stillroom.xcodeproj -scheme Stillroom -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build`, then a Release build. It ad-hoc signs that app, zips it with `ditto -c -k --keepParent`, and uploads `Stillroom.zip`. A push to `main` also publishes a GitHub Release tagged `build-<run number>` with the zip attached. Pull requests do not publish a release. See `.github/workflows/macos.yml`.

## Screenshot Actions

Choose **Screenshots → Enable Screenshot Actions**. This is off by default and remembered between launches. While enabled, a camera icon in the menu bar offers capture and recent screenshots even after you close the library window. Stillroom must remain running.

Use your usual macOS screenshot shortcuts, or choose **Take Screenshot…** to open Apple's Screenshot app. Stillroom leaves your shortcuts, capture settings, and floating thumbnail preference unchanged. After macOS finishes saving a new screenshot in its configured screenshot folder, Stillroom shows a small panel without taking focus from your current app. If the native thumbnail is enabled, the panel may appear after that thumbnail disappears. Screenshots sent only to the clipboard, PDF captures, and screen recordings do not open the panel.

- **Copy** places the image on the clipboard. The saved file stays on disk.
- **Annotate** opens crop, arrow, text, and solid black redaction tools. Use Select to move annotations or resize them with their handles. The inspector edits text, color, and size or deletes the selected annotation. Undo and Redo restore edits, including crop and background changes. Copy Image and Save a Copy include the current edits, crop, and optional solid or gradient background with padding, rounded corners, and shadow. The export preview shows the final dimensions. Redacted areas become opaque black pixels in the exported image. The original remains unchanged. Closing an editor or quitting asks before discarding unsaved edits.
- **Copy Text** reads the selected screenshot on this Mac and copies recognized text in reading order. An empty result leaves the clipboard unchanged. Selecting another capture, dismissing the panel, or disabling Screenshot Actions cancels the pending copy.
- **Save a Copy** duplicates the original screenshot under a new name. Existing files are never replaced. The editor allocates a numbered name if its requested output name is occupied.
- Drag the preview into another app to share the original saved file. Use **Recent** to switch between up to 20 captures from this session. Dismissing the panel never deletes a screenshot.

Saved files in enabled library sources are indexed and become searchable normally. Saving into another folder does not automatically add that entire folder to the library; use Add Folder if desired. Changing the native screenshot location is picked up while Screenshot Actions is enabled. Existing files are not presented as new captures, and disabling the feature stops monitoring. It recognizes macOS screenshot metadata, so it does not treat every new image as a screenshot or intercept another capture tool's workflow.

Choose **Screenshots → Open Screenshot…** to edit an existing image. **Scrolling Capture…** selects one region on one display, then captures that same region each time you press Capture Next Frame. Scroll the target app down manually between captures and keep at least 25% of the previous frame visible. Exclude fixed headers, scroll bars, and moving content. Screen capture requires macOS Screen Recording access. Stillroom does not scroll other apps for you.

You can also import equal-sized overlapping frames in filename order. Stillroom rejects duplicate frames, uncertain overlaps, mismatched dimensions, and captures beyond 30,000 pixels tall or its 40-million-pixel limit. Rejected frames leave accepted frames available. Finish & Save creates a new stitched PNG and opens it for annotation. Cancel removes temporary frames. Existing output files are never replaced.

## Convert and PDF

Convert takes files you drop on it, or the photos and videos selected in the grid, and writes a new file. Still images can become JPEG, PNG, HEIC, AVIF, WebP, or TIFF. Video can become MP4, HEVC (in a MOV file), a short GIF, or an M4A of the audio track. WebP is written with libwebp (BSD-3-Clause, https://github.com/the-swift-collective/libwebp). AVIF is offered only when ImageIO on that Mac can write it; otherwise the panel says so and writes nothing. Output goes next to the original or into a folder you pick, and an existing file is never replaced.

PDF turns photos into one new PDF, one picture per page, on A4, Letter, or a page fitted to the photo. Wide photos use a landscape page. Searchable text is optional and runs on the Mac. Straighten looks for a document page, corrects its perspective, and raises contrast before the crop you set. Separate PDFs can be merged into a new file. Scan with iPhone uses Continuity Camera when a phone on the same Apple ID is nearby; the scan is saved as a new file. There is no watermark.

## Search

Press ⌘F. The field matches words read from pictures, file names, place names already stored in the file, and dates (`june 2024`, `2024-06-15`, `today`, a year from 1900 through 2100). A month name on its own, such as `may`, is a word, not a date. Results are one grid, best match first.

Stillroom reads text in the background with Vision (`VNRecognizeTextRequest`, accurate, language correction). On macOS 14 that is revision 3, which includes handwriting. It stores each line with the asset id, the text, a normalized box, and a confidence, and indexes the text with SQLite FTS5. Only new or changed assets are read, on a background queue. Videos and screen recordings are skipped unless **Text in Videos** is on; that reads up to four frames. Original files are not modified.

Select a result and the inspector draws a box around each matched line. Hover a phrase and that box is the one that stays strong.

Place search uses IPTC sub-location, city, state, and country when ImageIO can read them. Coordinates are also turned into a place name with `CLGeocoder`, slowly and cached in the index, so a later search for that name hits. The lookup sends the coordinate to Apple. The photo stays on the Mac. A failed lookup is remembered for 30 days.

## Describing a picture

A description such as "a red bicycle" is ranked with OpenAI CLIP ViT-B/32, an image-and-text model with 512-length vectors. The weights are MIT licensed (Copyright 2021 OpenAI): <https://github.com/openai/CLIP/blob/main/LICENSE>. Apple's MobileCLIP weights are research-only, so they are not used. The same Core ML program is meant for Intel and Apple silicon (CPU and GPU, not Apple Intelligence).

The weights are not in this repository. On a Mac, run:

```bash
bash Scripts/fetch-clip.sh
```

That downloads the published checkpoint `ViT-B-32.pt` (SHA-256 `40d365715913c9da98579312b702a82c18be219cc2a73407c4526f58eba950af`) and the BPE merge list (gzip SHA-256 `924691ac288e54409236115652ad4aa250f48203de50a9e4722a6ecd48d6804a`), converts them with `Scripts/convert_clip.py`, compiles with `xcrun coremlcompiler`, and installs:

`~/Library/Application Support/Stillroom/Models/openai-clip-vit-b32/`

Pass `--output` to write that directory somewhere else, including an app-bundle resource of the same name. The install contains `ImageEncoder.mlmodelc`, `TextEncoder.mlmodelc`, `vocab.bpe`, and `checksums.sha256`. Stillroom checks those hashes before it loads the models and does not download them itself. Image embeddings are stored in the local index and reused until the file changes. A text match and a description match are blended (text 0.6, description 0.4).

The conversion script was not run where this repository was built. There is no Xcode there, so the Core ML programs are untested until you run the script on a Mac.

## Places

The sidebar Map shows every geotagged photo and video. Markers cluster on a grid and show a count. Zooming in uses smaller cells, so a marker splits. Click a marker to limit the grid to those photos. Map tiles come from Apple Maps.

## People and pets

Still photos and screenshots are read with Vision. Faces are found with `VNDetectFaceRectanglesRequest`, then clustered with an image feature print of each face crop. Cats and dogs use `VNRecognizeAnimalsRequest`, then an image feature print of the crop, and are clustered into individual pets when the prints are close. The sidebar lists each group and its count. You can rename a group, merge two groups of the same kind, or remove a photo from a group. Removing a photo does not delete the file, and the photo is not put back into that group on the next pass. Groups stay in the local index.

## Highlights

Stillroom builds stories from the index: For you, On this day, each earlier year on this calendar day, recent days, trips, people, pets, and food. A trip is a run of geotagged photos away from the most common location, close to each other in time and distance. Food comes from Vision labels and, when the description model is installed, from how close a photo is to "a plate of food". Open a story to play it full-window: the right side and the right arrow advance, the left side and the left arrow go back, it advances on its own, and the bars at the top show progress. Shuffle a memory picks a random set, preferring photos older than 30 days. Nothing is written.

## Duplicates

Duplicates in the photo library groups exact copies by content hash and similar photos by the distance between image feature prints. Each group shows its count. You can open a photo or reveal it in Finder. The photo library Duplicates view itself has no delete button. For opt-in cleanup of byte-confirmed duplicate files across user folders, use **Files & Clean Up**.

## Files & Clean Up

Open **Files & Clean Up** from the Utilities section in the sidebar (`⇧⌘K`) or launch **Quick File Search** (`⌥⌘F` or the menu bar icon).

- **Disk catalog and search.** Scans selected user scopes (`Desktop`, `Documents`, `Downloads`, `Pictures`, `Movies`, `Music`, `Applications`, or custom folders) asynchronously without following symlinks, entering opaque packages or Photos libraries, or exposing Stillroom Hidden media. Summarizes counts and sizes by kind, groups downloads by safe `kMDItemWhereFroms` origin host, plays audio inline, previews documents/videos/images, supports Finder inspector shortcuts (`Space`, `⌘I`, `⇧⌘C`, `⌃⌘T`), pinned folders, and saved queries.
- **Clean Up categories.** Identifies byte-confirmed duplicates (50 KB+ with a protected keeper per cohort), old screenshots (30 days), installers (older than 2 weeks), big old videos (>100 MB, 6 calendar months since last use), forgotten downloads (3 calendar months since both last use and modification), unused apps (6 calendar months since last use, preferring actual last-use metadata), user/browser/developer caches, logs, device backups and software, macOS installers, Mail downloads, and app uninstallation with strictly owned support data.
- **Safety, confirmation, and Undo.** Nothing is moved automatically. Every batch requires explicit opt-in selection and confirmation showing exact count, names, sizes, and destination. Each item is re-validated live at confirmation against running apps, OS/Apple protection, Stillroom data, Photos libraries, Hidden media (including hidden descendants), symlinks, permissions, and file/directory identity drift. Stillroom never permanently deletes or overwrites files: items move to macOS Trash or a 30-day Holding Vault (for sensitive support data and device backups), with durable atomic receipts written before and after each move and safe no-overwrite Put Back.

## Mac Health and Full Checkup

Open **Mac Health** from the **Mac Health** menu (`⇧⌘H`) or from the **Menu Bar Vitals** popover.

- **Live vitals and local history.** Samples CPU and per-core load, memory pressure and swap, disk availability and SMART status, thermal pressure, fans and available hardware temperature sensors, battery state, network throughput, sleep assertions, security posture (FileVault, Gatekeeper, Application Firewall), Time Machine, Software Update settings, recent crash and panic reports, launch agents and daemons, and grouped user processes with AI agent detection. Process load balancing uses reversible macOS background scheduling (`PRIO_DARWIN_BG`) after verifying PID identity and excludes system, root, other-user, protected desktop, and Stillroom processes. Samples are stored locally in `~/Library/Application Support/Stillroom/mac-health-history.sqlite` for Hour, Day, Week, and Month charts, including single-point first-launch samples.
- **Run Full Checkup.** Choose **Run Full Checkup** from the **Mac Health** window, the **Mac Health** menu, or the **Menu Bar Vitals** popover. A full checkup refreshes system health probes and runs an explicit read-only scan of your enabled **Files & Clean Up** scopes (plus **Storage & Junk** when enabled). Normal background health polling never scans your files. The report shows actionable item counts and bytes per category with unique-by-path totals, displays running, empty, unavailable, or error states accurately, and fails closed if Stillroom's Hidden album index cannot be read. Selecting **Review in Files & Clean Up** opens that category in **Files & Clean Up** without preselecting, preauthorizing, or moving any files.
- **Quick File Search and global hotkey.** Open **Quick File Search…** from the **Menu Bar Vitals** popover, **Quick Vitals & File Search…** from the **Mac Health** menu, or **Quick Search** in the **Mac Health** window to open a floating panel that shows live vitals alongside quick file search. **Global Hotkey (⌃⌥Space)** is off by default and registers `Control-Option-Space` only when you turn it on. If macOS or another app already claims `Control-Option-Space`, Stillroom reports the conflict and keeps the toggle off.

## Hidden

Hide a photo from the inspector, or from the menu on a thumbnail. It leaves the library, search, the map, people, highlights, and duplicates. The Hidden album in the sidebar shows it after Touch ID or the Mac password (`LocalAuthentication` policy `.deviceOwnerAuthentication`). The album locks when Stillroom goes inactive, and again 60 seconds after the last selection in the album. Hiding sets a flag in the local index. The file is not moved, renamed, or changed.

## iPhone over USB

Import from iPhone… looks for a camera with ImageCaptureCore. Plug the phone in with a cable, unlock it, and tap Trust. Choose a folder. Stillroom copies into `YYYY/MM` (or `undated` when the camera has no date), skips a file it has already copied or that is already in that folder with the same size, and never deletes anything on the device. The folder is added as a source.

## Background work

Indexing, text recognition, description embeddings, and face and pet reading pause while Low Power Mode is on, while the Mac is on battery at 20% or below, and while the thermal state is serious or critical. They continue when that clears. The toolbar says why the work is paused. A desktop Mac with no battery is not treated as low battery.
