# Tidy: iPhone Cleaner & Compressor

A native SwiftUI app for iOS 17+ that frees storage and shows the iPhone's health in real numbers. Everything runs on the device. There are no servers, accounts, analytics or ads.

| Feature | What it really does |
|---|---|
| **Smart Scan** | Analyzes the whole photo library on-device and reports how much space can be freed. |
| **Faster repeat scans** | With full Photos access, loads saved results and reuses fingerprints for unchanged photos. |
| **Free Up Space** | Builds a reviewable plan for a storage goal using duplicate photos, old screenshots and large videos. It protects favorites by default. |
| **Duplicate photos** | Perceptual hashing (64-bit dHash) and multi-index hashing find exact and re-saved copies. It picks the best copy to keep: favorite, then edited, then highest resolution, then largest file, then oldest. |
| **Similar photos** | Apple Vision feature prints compare bursts and retakes taken within a time window. Sensitivity can be changed. |
| **Screenshots / Large videos** | Lists to review and remove in bulk, sorted by size or date. |
| **Photo compression** | ImageIO re-encodes photos to HEIC or JPEG with optional downscaling. Date, location, favorite flag and EXIF are kept. |
| **Video compression** | HEVC re-encode with AVAssetReader/AVAssetWriter and explicit bitrate control (1080p / 720p / 540p). HDR (HLG, Dolby Vision, PQ) stays HDR through a 10-bit Main10 pipeline. Usually 60–80% smaller. |
| **Media comparison** | Zoom in on two duplicate photos, or compare a compression result with its original before removing anything. |
| **Clean Downloads in Files** | Uses the iOS folder picker to scope access. Lists large files and verifies exact copies byte for byte. Previews are available in Tidy, and removal takes place in Files. |
| **Live monitor** | System memory breakdown, memory-pressure level, CPU load, thermal state, battery, Low Power Mode and storage, with a 60-second chart. |
| **Phone health score** | A 0–100 score from free storage, memory pressure, temperature and reclaimable clutter. |
| **Cache** | Measures and clears Tidy's own caches and temp files. |
| **Unused apps** | Reviews last-used dates from selected English iPhone Storage screenshots on-device and shows apps unused for six months or never opened. Offload the apps you choose in iPhone Storage. |
| **Speed-up checklist** | Context-aware tips that actually help, such as low storage, heat, Low Power Mode, updates and battery health. |

Deletions go through iOS's own confirmation sheet and land in **Recently Deleted** for 30 days. Originals are never removed unless the user confirms.

## Why there is no "Free RAM" or "Boost CPU" button

iOS sandboxing blocks every App Store app from:

- clearing **other apps'** caches,
- freeing system RAM or closing other apps,
- changing CPU speed.

"RAM booster" apps fake this. They allocate memory until iOS kills your background apps, which then reload slowly, so the phone gets *slower*. Apple rejects apps that make these claims (App Review Guidelines 2.3 and 4.2). Tidy does what is actually possible and effective instead:

1. frees real storage (iOS slows down when storage is nearly full),
2. shows live memory, CPU and thermal data, so throttling is visible,
3. explains the system settings that really speed a phone up.

## Building without a Mac (Windows)

iPhone apps can only be compiled by Apple's Xcode, which runs only on macOS. You don't need to own a Mac, though: you can borrow one in the cloud.

### 1. Build in the cloud with GitHub Actions

The workflow in [.github/workflows/ios.yml](.github/workflows/ios.yml) runs on a GitHub-hosted Mac. It generates the project, runs the unit tests and produces `Tidy-unsigned.ipa`.

1. Create a GitHub account and a new repository. A **public** repository gets free Mac build time. Private repositories use your monthly Actions allowance, and Mac minutes run out fast there.
2. Upload this folder to it, either with GitHub Desktop or with these commands:
   ```powershell
   git init; git add .; git commit -m "Initial commit"
   git branch -M main
   git remote add origin https://github.com/<you>/tidy.git
   git push -u origin main
   ```
3. Open the repository's **Actions** tab. The **iOS build** run starts by itself; you can also start it with **Run workflow**.
4. When it shows a green check, download **Tidy-unsigned-ipa** from the run's **Artifacts** section and unzip it.

If the run fails, open the failed step: the log shows the exact Swift error and line.

### 2. Install on your iPhone for free with Sideloadly

1. Install [Sideloadly](https://sideloadly.io) on Windows, plus Apple's iTunes and iCloud from apple.com (not the Microsoft Store versions).
2. Connect the iPhone by USB and tap **Trust**.
3. Drag `Tidy-unsigned.ipa` into Sideloadly, enter your Apple ID and click **Start**. Sideloadly signs the app with your Apple ID.
4. On the iPhone, turn on **Settings › Privacy & Security › Developer Mode** (iOS 16+) and restart. Then trust your Apple ID under **Settings › General › VPN & Device Management**.

With a free Apple ID the app stops opening after **7 days**; sideload it again to renew it. A free ID can also have only 3 sideloaded apps at a time. A paid Apple Developer account ($99/year) extends this to a year.

### 3. Publish to TestFlight / the App Store without a Mac

This needs the Apple Developer Program. [Codemagic](https://codemagic.io) (500 free Mac minutes a month for personal accounts) can create the signing certificates and upload builds to TestFlight automatically using an App Store Connect API key, so no Mac is needed at any step.

> Don't install macOS in a virtual machine on a Windows PC. Apple's license allows macOS only on Apple hardware. Renting a cloud Mac (for example MacinCloud or AWS EC2 Mac) is the legitimate way to use the Xcode app itself.

## Building on a Mac

### Requirements

- A Mac with **Xcode 16** or newer (iOS 18 SDK; the app runs on iOS 17+)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- An Apple Developer account to run on a device or ship

### Build & run

```bash
cd iphoneapplication
xcodegen generate          # creates Tidy.xcodeproj from project.yml
open Tidy.xcodeproj
```

1. Select the **Tidy** target, then **Signing & Capabilities**, and choose your Team.
2. Change the bundle ID in `project.yml` (`com.yourcompany.tidy`) to your own, then run `xcodegen generate` again.
3. Run on a **real iPhone** for meaningful results. The simulator's photo library is tiny, and Vision/HEVC hardware may be missing there (the code falls back gracefully).

Run the tests with ⌘U, or:

```bash
xcodebuild test -project Tidy.xcodeproj -scheme Tidy -destination 'platform=iOS Simulator,name=iPhone 16'
```

## Project structure

```
Tidy/
├── App/            TidyApp (entry, tabs, onboarding gate), ScanStore (shared scan state)
├── Core/           AppError + logging, formatters, settings, concurrency helpers, UnionFind
├── Services/       PhotoKit access, scanner, hashing, clustering, keeper selection,
│                   image/video compressors, storage, device metrics, health score, cache
├── DesignSystem/   Theme, buttons, cards, ring gauge, async asset thumbnails
├── Features/       Onboarding, Dashboard, Cleanup, Compress, Performance, Settings
└── Resources/      Asset catalog (app icon, colors), PrivacyInfo.xcprivacy
TidyTests/          Unit tests for hashing, clustering, keeper choice, compression, encode plans
```

### Engineering notes

- **Concurrency:** Scanning runs off the main actor with up to three photo analyses in flight. Cancellation stops new work, cancels outstanding PhotoKit requests and preserves the last completed results.
- **Scaling:** Exact duplicates use multi-index hashing, which is near-linear, not O(n²). Vision feature prints are computed only for photos that have a time-neighbor, which skips most of a typical library.
- **Memory:** ImageIO decodes straight to the target size, so a 48 MP photo is never fully decoded when it is being downscaled. Video frames are not copied (`alwaysCopiesSampleData = false`).
- **Safety:** A compressed result that saves under 5% is discarded. Compressed copies are saved before any original is deleted, and Tidy's own outputs (`*_tidy.*`) are never re-compressed. A free-space check runs before video encoding.
- **Long jobs:** Background-task assertion and idle-timer suppression while compressing.
- **Privacy:** A privacy manifest is included (UserDefaults CA92.1, disk space 85F4.1/E174.1). No tracking, no network.
- **Accessibility:** Dynamic Type, VoiceOver labels on gauges and thumbnails, and haptics that can be turned off.

## App Store checklist

- [ ] Replace the bundle ID and team, and bump `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in `project.yml`
- [ ] Write a privacy policy URL ("Data Not Collected" applies)
- [ ] Screenshots: Home, Clean, Duplicates review, Compress, Monitor
- [ ] Describe features accurately. Don't claim "RAM cleaner" or "CPU booster" (Guideline 2.3.1)
- [ ] Test on an older device (iPhone XR/11) with a large library
- [ ] Optional: localize `Localizable.xcstrings` (Xcode extracts strings automatically because `SWIFT_EMIT_LOC_STRINGS` is on)

## Known limitations

- On iOS 27, Tidy uses `PHAssetResource.dataSize` when available. Older systems and resources without a public size use the guarded legacy `fileSize` lookup. If size is unavailable, the app cannot rank that item by size.
- Compressed Live Photos are saved as still photos. The UI warns about this before compressing.
- iCloud-only originals are downloaded when they are compressed, so this needs a network connection.
