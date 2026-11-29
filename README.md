# ProEdit for iOS

The iPhone version of ProEdit. It has the same features and the same look as the Android app
(dark theme, coral main button). It is fully native: SwiftUI for the screens, UIKit for the
timeline, AVFoundation for video and sound, Core Image on Metal for the looks, and the phone's
hardware encoder (VideoToolbox, through AVAssetWriter) for export.

## Important: you need a Mac to build it

Apple only lets iPhone apps be built with **Xcode on a Mac**. Windows cannot build or run this
project. You have three choices:

1. **A Mac** with Xcode 15 or newer.
2. **A cloud Mac** you rent by the hour (for example MacinCloud or AWS EC2 Mac).
3. **GitHub Actions** (free for public repos). This folder already has
   `.github/workflows/ios.yml`. When you push to GitHub, it builds the app on a GitHub Mac and
   runs the tests. Open the **Actions** tab to see if it passed. This checks the code, but to put
   the app on a real iPhone you still need a Mac (or a CI service with your Apple signing set up).

## Build on a Mac

The Xcode project is ready in this folder. No extra tools are needed.

1. Install Xcode 15 or newer (Xcode 15.4 works on macOS 14).
2. Double-click `ProEdit.xcodeproj` to open it.
3. Click the **ProEdit** target > **Signing & Capabilities** > pick your **Team**
   (a free Apple ID works for your own phone). If the bundle id is taken, change
   `com.proedit.app` to something of your own, like `com.yourname.proedit`.
4. Plug in your iPhone (iOS 16 or newer), pick it at the top, and press **Run**.
   The first time, on the iPhone open Settings > General > VPN & Device Management and trust
   your Apple ID.

(`project.yml` is only for people who use XcodeGen. You do not need it.)

Tests: in Xcode press **Cmd+U**, or run
`xcodebuild test -scheme ProEdit -destination 'platform=iOS Simulator,name=iPhone 16'`.

Use a real iPhone to judge speed. The simulator is slow at video.

## Features (same as Android)

- **Home**: coral **New video** button, **Travel / Birthday / Vlog** templates, **My videos** in a
  2-column grid (long press to delete), tabs **Home / Templates / Me**.
- **Choose clips**: ProEdit's own screen with **Videos / Photos / All**, order numbers, total
  length, **Browse files** (Files app, iCloud Drive). Photos become 3-second clips. With
  "Selected photos only" access there is a **Choose more** button.
- **Editor**: live preview, timeline (drag, flick, pinch to zoom, tap to select), **undo / redo**,
  **auto-save** after every change.
- **Trim, split, copy, delete, move** clips. Photo length.
- **Text** (Khmer supported with the bundled Noto Sans Khmer font; 5 styles, 7 colors, size, timing, drag and pinch on the video) and **stickers**.
- **8 filters** with strength, and **Adjust** (brightness, contrast, saturation, warmth).
  "Use on all clips".
- **Speed** 0.25x to 4x (voices keep their pitch), **volume** 0 to 200% and mute.
- **Effects** with two tabs: **Video effects** (Zoom in, Shake) and **Body effects**
  (Background blur, Color pop, using Apple's Vision to find the person). Strength slider and
  "Use on all clips".
- **Rotate** and **flip**.
- Smooth animations: pages slide in and out, Home tabs fade, tool panels slide up and down.
- **Transitions**: fade and flash.
- **Music** (from Files) and **voiceover** recording, with volume, fade in/out and start point.
- **Canvas**: Original, 9:16, 16:9, 1:1, 4:5.
- **Export** at **720p / 1080p / 4K** and **24 / 30 / 60 fps**, saved to **Photos**, with Share.

## How it is built

| Part | File | What it does |
|---|---|---|
| Project file | `Model/Project.swift` | A small JSON edit list. Clips point at the original video and store start/end. Originals are never changed. Older files still load. |
| Edits | `Model/ProjectEdits.swift` | Split, trim, copy, delete, text, sound as pure functions. Same rules as Android. |
| Undo | `Model/EditHistory.swift` | Keeps earlier versions of the project. |
| Looks | `Model/ColorMath.swift` | One color matrix per clip (same numbers as Android), run on the GPU. |
| Saving | `Data/ProjectStore.swift` | Saves after every change, atomic write, in Documents/projects. |
| Media | `Media/MediaLibrary.swift` | Opens clips from Photos (nothing is copied) or from the app's media folder (files, music, voice). |
| Edit to video | `Media/CompositionBuilder.swift` | Builds an AVComposition: clips, speed, clip sound, music, fades. |
| Frames | `Media/Compositor.swift` | Custom GPU compositor (Core Image on Metal): rotation, flip, look, transition, canvas, text. Used by preview and export, so they match. |
| Preview | `Media/PreviewEngine.swift` | AVPlayer with hardware decoding. Color changes show at once; timing changes rebuild in a few ms. Smooth seeking while you drag. |
| Thumbnails | `Media/ThumbnailCache.swift` | Memory, then disk, then a fast decode, 3 at a time. |
| Timeline | `UI/Editor/TimelineView.swift` | One UIKit view, one draw pass. Fixed white "now" line, drag, flick, pinch. |
| Export | `Media/VideoExporter.swift` | AVAssetReader + AVAssetWriter: H.264 + AAC on the hardware encoder, same bitrates as Android, saved to Photos. |

## Notes

- `ProEdit/Fonts` has Noto Sans Khmer (SIL Open Font License, see `NotoSansKhmer-OFL.txt`).
- Clips from Photos are not copied, so a project needs them to stay in Photos. Files from
  Browse files, music and voiceovers are copied into the app.
- Volume over 100% works by adding a second copy of the sound, so the most is 200%.
- 4K and 60 fps export need a newer iPhone and take longer.
- The bundle id is `com.proedit.app`. Change it in `project.yml` if it is already taken.
