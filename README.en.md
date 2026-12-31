<img src="design/icon/exports/iOS-Default.png" alt="FFFilm" width="96">

# FFFilm

**English** | [简体中文](README.md)

Shoot film-style photos on iPhone and iPad, plan data rates, storage and shutter settings on set, and slice scanned film on macOS. Native SwiftUI with bundled film colour tables and no third-party runtime libraries.

## Film Camera (iPhone and iPad)

Choose Film Camera or Tools at first launch. Settings lets you change that choice. Shoot opens a full-screen finder. Tools returns to the previous workspace. Open Film in the menu beside the shutter to compare thirteen stocks using the same scene. Within each project, each stock advances independently to a new roll after 36 shots. Choose 3:2, 4:3, 1:1, 16:9 or 65:24. The optional film edges sit outside the composition.

Open the thumbnail beside the shutter or the album button in Tools. Browse the current project by capture time, newest first, filter by film and swipe between photos. A new project starts every stock at roll 001, frame 01. Switching back restores the previous counters. The app keeps a local review copy up to 2048 pixels on the long side. It does not read or sync the system photo library, so photos saved by older versions cannot be backfilled. Removing a review copy from the viewer leaves Photos and the counters untouched.

Tap the project name at the top of the album, then swipe left on a project and confirm to delete it with its counters and local review copies. Photos already saved in the system library stay there. Deleting the last project starts a fresh default project.

Tap to focus, or touch and hold to lock focus and exposure using the current metering mode. The lock badge shows AE, AF or both, as the lens reports them. Switch lenses at the bottom of the image, or drag that switch for the zoom dial. Tap the aspect above the image to change it directly. Open Tint in the six-dot menu and slide left for green or right for magenta. Tap reset to return to neutral. Auto and Pro share this adjustment in the finder and finished photos. Aspect, exposure, lock, film edges and camera settings also share this menu. The app’s Settings tab holds general options only. Drag vertically for exposure compensation or pinch to zoom.

The histogram on the left estimates scene EV within the composition. Shadows are at the bottom and highlights at the top. With an iPhone held sideways, it usually lies below the photo with shadows on the left. The yellow 18% gray line and its EV reading follow metering, film stock and lighting. The red highlight and cyan shadow guides start at +3 EV and −6 EV relative to gray. Under Settings → Histogram in the six-dot menu, turn the display on or off and adjust each guide in third stops. The guides leave capture exposure unchanged.

Open the six-dot menu and choose Metering & EV at the top right in Auto or Metering at the bottom left in Pro. Both share the last selection and default to Smart. Tap to move the Spot or Partial metering box. Wide meters a larger area around the tap. Average meters the whole composition regardless of where you focus.

In **Pro → six-dot menu → Metering**, choose **M** for manual shutter and ISO, **Av** to set aperture and ISO with automatic shutter, or **Tv** to set shutter and ISO with automatic aperture. Both priority modes accept EV compensation and show any remaining error at a limit.

The real lens aperture is the widest stop. Priority modes offer film times up to 30 seconds. To simulate a smaller aperture, the camera shortens sensor integration to protect highlights. Tv holds the selected film time. The actual sensor settings shown below the dial determine depth of field and motion blur. **Settings → Reciprocity compensation** defaults to on. Turn it off to see the simulated loss of film sensitivity in long Av and Tv exposures.

Auto adjusts capture exposure for the selected film, including the saved original. Area metering aims to develop a neutral card in the selected area to 18% linear brightness. Smart retains the system's scene and face weighting. Exposure shows the film correction separately from your EV adjustment. Hiding the histogram leaves metering active. In M or with exposure locked, changing film preserves the exposure.

Tap Auto to the left of the shutter to enter Pro. Tap Pro to hide or show the controls. To leave Pro, tap Auto at the bottom left of the panel. Tap Lens, Gain, Shutter, Focus, Colour filter or ND to open or close a dial. Gain uses the phone’s ISO scale. The film’s box speed and colour balance stay fixed. Turning the focus dial switches from AF to MF.

Find Macro beside the lens stops, including on the Lens dial in Pro. On supported devices, Macro lets the system choose the lens in Auto. In Pro it selects the physical ultra-wide camera with close focus. Lens changes keep both filters and retain shutter and gain within the new lens’s limits. Focus returns to AF.

Both filters start off. The 80A costs two stops, and the 85 and 85B cost two thirds of a stop. Simulated ND2 through ND64 reduce exposure by one to six stops and can be combined with a colour filter. Adjust shutter speed or gain to compensate manually. Automatic scan colour correction, under Settings in the six-dot menu, is off by default. It corrects colour casts in processed colour photos while retaining filter light loss.

Open **six-dot menu → Settings → 3D LUT filters** to import a `.cube` (2–65 points per axis, up to 16 MiB). Enter the display name to print on the edge and select both colour spaces specified by the LUT maker. **Choose either a LUT or a built-in film.** The LUT renders the camera image directly. Each LUT has a separate counter per project and neutral graphite edges showing its name, roll and frame. Select a look on the film strip or in the catalogue. Choosing a built-in stock leaves LUT mode.

Tap Edges in the six-dot menu to show or hide film edges in the finder. When visible, use the button at the right of the header or at the top right of the menu to switch between the top and bottom or the left and right. Choose Auto under Settings → Film edges in the same menu to follow the orientation again. Framed photos use the chosen position even when the preview is off.

The default output is a framed photo. Two independent switches add an unframed rendition and the original. Saving continues when you leave the finder. Staged photos can resume after relaunch. If a photo is still in memory, free space and retry before quitting to avoid losing it.

If a staged photo keeps failing, open **Check** to export the original to Files without removing the job. Confirm **Save only the original** to skip film processing and save the original to Photos. **Remove from queue** deletes the staged files for that shot after confirmation. Export any original you need first.

Held sideways, iPhone keeps its portrait layout like the system camera: controls stay put and only symbols and short labels turn upright. iPad switches to a side-column layout in landscape. Choose the preferred still format under Settings → Capture format in the six-dot menu; Apple ProRAW is the default. The choice carries across lenses and launches. A lens without it uses the next format in the order **Apple ProRAW → Bayer RAW → PHOTO**, and the mark at the top of the finder shows the format in use. Auto requests the largest photo size. Manual and locked exposures preserve shutter speed and ISO, which can reduce resolution. Originals are DNG for RAW and JPEG for PHOTO. New RAW shots use one linear gain for the entire photo. Reliable pairs of RAW and video samples refine the contrast and colour of subsequent previews on the same lens and capture path. Clipped SDR highlights remain unavailable to the finder. Image detail comes from the full still and the original file stays intact. The V4 engine works in extended linear BT.2020. It models the exposure and development of 12 colour stocks by layer and uses a separate panchromatic response for TRI-X. The Display P3 rendering follows printing or scanning and optional scan correction. See the [colour pipeline and capture notes](docs/film-camera.md). Camera colour tables derived from [spektrafilm](https://github.com/andreavolpato/spektrafilm) by Andrea Volpato carry a separate [CC BY-SA 4.0 licence](FFFilm/FilmCamera/SPEKTRAFILM_LICENSE.txt). See the [changes](FFFilm/FilmCamera/CHANGELOG.txt).

### Open the finder directly on iPhone

- **Home Screen** — Touch and hold an empty area, choose Edit → Add Widget, search for FFFilm and add the small Film Camera widget.
- **Lock Screen** — Touch and hold the Lock Screen, then choose Customize → Lock Screen. Tap the date line above the clock or the widget area below it to add FFFilm. To replace a bottom control, remove it and tap + to choose FFFilm’s Film Camera.
- **Control Center** — Tap + → Add a Control and search for FFFilm. Edit the control to use Current Film or choose a particular stock.
- **Action button** — On supported iPhones, go to Settings → Action Button and choose the Film Camera control or a shortcut. Press and hold the button to open the finder.
- **Shortcuts, Siri and Spotlight** — Add FFFilm’s Open Film Camera action in Shortcuts and optionally choose a film. Search for the action in Spotlight or say “Open the film camera in FFFilm” to Siri. You can assign a saved shortcut under Settings → Accessibility → Touch → Back Tap.

The widget shows the current project’s film and next frame. System updates can lag behind the app, so tapping always uses the latest selection in FFFilm. A stock chosen through a control or shortcut stays selected for future shots. Opening the finder leaves your home preference unchanged and never fires the shutter. Unlock the device when prompted and grant camera access on first use. Launching with the physical Camera Control and shooting while locked are currently unsupported.

## Features

**Recording** — camera, format and cadence in; rate and storage out.

- Tap the keyboard beside Sensor FPS to enter up to three decimal places. Continuous rates follow the format and card limits. Fixed-rate profiles accept only the listed values. Standalone ProRes uses project FPS.
- Data rate as GB/h or GiB/h, with the matching Mb/s bitrate.
- The storage plan shows required capacity, runtime per card and card count. When one card is insufficient, both the result and the copied plan show how many card changes are needed. The copied plan includes the selected media alongside that count.
- Plan 0–24 hours with the iOS wheel. The Mac duration field and the summary editor on all platforms accept decimal hours or a clock time such as `1.5` or `01:30:00`. Card runtime shows complete recordable seconds and includes days when needed.
- Review significant automatic FPS changes before copying or adding a setup. Switching back to a compatible card before confirmation restores the requested frame rate. Invalid backup inputs pause Copy and Add. A destination with too little space shows the shortfall.
- Group estimates by project, shooting day and rig. Each entry keeps its original format, figures and units. Add the planned duration from capacity mode or one card from runtime mode. Duplicate entries count toward the total.
- Each entry keeps its copy count and reserve percentage. Capacity plans include their proxy and extra files. Card entries use nominal card capacity alone. The first destination holds one copy of each entry. The combined requirement counts all copies. Missing rates limit the recording estimate to a subtotal. The full-day backup requirement is unavailable if any entry lacks a rate or historical backup settings.
- Per-camera format memory. Media and planned duration stay per-window.
- Choose the recording format first, then enter the storage plan. The result panel has no technical-details section.

ALEXA 35 Open Gate ARRIRAW uses manufacturer card-runtime references of 28 / 56 minutes at 24 fps for 1 TB / 2 TB Compact Drives. HDE is an offload estimate. FX6, VENICE 2 and V-RAPTOR XL expose catalogued internal recording profiles. Some modes have a 24 fps reference only. Unverified modes and generic estimates are identified separately. A configuration link opens a preview on the receiving device before adoption. [ARRI manual](https://www.arri.com/resource/blob/389818/03a1421ba039d246cd4c895c2f791f79/alexa-35-user-manual-sup-4-0-0-data.pdf) · [Sony X-OCN tables](https://pro.sony/s3/2023/09/11132750/Sony_X-OCN_WhitePaper_Sep20231.pdf) · [FX6 specifications](https://pro.sony/ue_US/products/handheld-camcorders/ilme-fx6) · [RED recording formats](https://docs.red.com/955-0203/955-0203_V1.7%20Rev-B%20RED%20PS%2C%20V-RAPTOR%20XL%208K%20VV%20Operation%20Guide%20HTML/Content/B_TechSpecs/Specs_V-RAPTOR_XL.htm)

The default day follows the local date. A manually started shooting day stays open across midnight. Starting a new day archives the previous handoff for viewing and copying. Legacy settings-only entries migrate by their original date and distinguish reconstructed estimates from unavailable historical figures.

**Shutter** — three modes sharing camera FPS and a user-set maximum angle.

- **Convert** — angle ⇄ exposure time, with the primary readout following the conversion direction.
- **Flicker reference** — optical-cycle model candidates for mains (50/60 Hz), a custom optical rate, or 2–16 display refresh rates. Adopt a candidate directly and inspect its relative exposure difference; test footage is still required.
- **Frame rate (over / undercrank)** — match by keeping angle or exposure time, with playback speed and an optional light check. Over-limit results show the theoretical target and the achievable exposure at the limit. The light check reports whole-cycle coverage for each.

Preset frame rates retain exact rational values, including the camera preset `119.88 (120000/1001)`. Typed decimals stay literal, including rates imported from Recording. Entering `23.976` keeps the decimal while selecting the matching preset imports `24000/1001`. Import the camera rate alone or both camera and project rates from Recording. On a portrait iPhone, tapping the compact shutter readout returns to the full result. At accessibility text sizes, results and actions scroll with the page.

DIT shortcuts expose common FPS, angles and exposure times; time input accepts `1/50`, `20 ms` and `0.02 s`. Independent A/B/C camera slots retain settings and camera/mode notes, including window-local drafts while switching. Saved setups and the latest 12 distinct calculations restore to their source camera slot. Field-check conditions and notes are user-recorded observations, not automatic flicker detection.

**Camera catalog** — 39 profiles across ARRI, Sony, RED, DJI, Kinefinity and standalone Apple ProRes, with manufacturer-grouped search, reorderable favorites and per-camera recording-mode details.

**Settings** — decimal GB/TB or binary GiB/TiB, applied to rates and totals without changing bitrate or runtime. Switch between Simplified Chinese and English in the app, with immediate updates and a saved preference. The initial language follows supported system preferences, falling back to English; camera models, codec names and FPS stay in their source form.

## Film Simulation (iPhone / iPad)

Open **Film Simulation** and import from the photo library or Files (TIFF / JPEG / PNG / HEIC / HEIF, including large 8/16-bit RGB or grayscale images); other apps can also hand images straight to FFFilm through the system Open-in flow — cold launches included, and a failed import keeps the current source. Zooming sharpens the preview on demand within the source dimensions and memory budget.

The camera offers a lens choice (an automatic multi-lens camera with macro takeover, or explicit ultra-wide / wide / telephoto) and 720p / 1080p / 4K capture, with tap-to-focus where the hardware allows it. Exposure and white balance lock for live positive preview; frozen exports use the video frame dimensions.

Choose the **input type** at the top of the camera or file workbench. For color or black-and-white negatives, choose **Calibrate & invert**, select an unexposed edge and confirm. Before calibration the source stays visible for finding a film edge, and you can preselect a look. Confirmation automatically inverts the negative and applies the selected look to the result. Slides and ordinary camera scenes use the original image as the starting point for simulation. The app remembers the input type. Resample for a different roll; switching input types or optical configurations invalidates calibration.

The camera fills the screen and reveals the complete frame during sampling. The first thumbwheel stop, **Standard**, shows the calibrated positive for a negative, neutral grayscale for a calibrated black-and-white negative, or the original slide or scene. Choose any of the same thirteen stocks as the camera. The three legacy shortcuts select PORTRA 400, E100 or the TRI-X 400 approximation. In **Film looks**, drag the slider or use the +/− buttons to set strength from 0–100% in 5% steps. Each look remembers its own setting. On live, frozen or imported images, **Compare original** temporarily shows the source before inversion and styling. Returning to simulation restores the selected look and strength. Returning from the camera to review keeps the last frame and its look. Links to Kodak reference sheets remain available for the previous four models. [Film look profiles](docs/film-look-profiles.md)

Negatives and slides export at full size with the selected look and intensity. Standard or 0% preserves the neutral positive or original slide. Scene mode remains preview only. When you open an FFFilm Log or HLG TIFF as a slide, the standard view and regular exports map highlights to SDR. Choose **Export original signal (TIFF)** to preserve camera code values. Share as 16-bit sRGB TIFF / PNG or 8-bit sRGB JPG. JPG can also be saved to Photos with add-only permission. Processing stays on-device and preserves the input file. Multi-page and floating-point TIFF inputs are unsupported.

See the [implementation notes](docs/ios-negative-film-preview.md) for simulator evidence and outstanding real-device validation of large-file limits and camera behavior.

## Film slicing (macOS only)

Open **Film** in the Mac toolbar, or press **⌘3**. Drop or import a TIFF / experimental Flextight FFF scan, detect frames and conservatively fit their four edges, or draw frames manually, then crop, rotate, reorder and export. Scan dimensions and sprockets identify 135, 120 or large format; select a format manually when detection is uncertain. **Add frame** joins the previous frame and sizes the new slice for the film format. Naming or checking a whole scan keeps it as a separate output when you add the first slice. Without reliable gaps, 120 starts at 6×6 and subsequent frames inherit the preceding frame's height. Automatic identification and boundaries are candidates and should be checked. Save `.ffbatch` batches to restore multiple scans, crops, ordering, checks and review status. Existing single-scan `.fffilm` projects still open; source scans are never modified.

Automatic selection identifies stable dark scanner margins and combines strip-wide aperture evidence with per-frame edges to remove broad black borders; it does not discard dark subjects using a whole-image brightness threshold. It reuses import analysis, checks long scans in overlapping segments, and refines uncertain edges from source-precision pixels. Use **Sample film base** in the canvas tool picker or **Calibrate from current frame** to help refine other automatic frames. Repeat detection preserves manual edits and identifies edges needing review. Sampling and calibration are session-only; final crops are saved in the project. Automatic transport pitch stays separate from the trimmed image width when adding a frame. See the [validation record](docs/film-detection-validation.md) for test and performance evidence.

Detection combines film margins, perforations and spacing to locate straight and slanted gaps. A manual film format guides the next detection pass. Use **Next review point** to inspect uncertain base samples, gaps and edges without changing the strip zoom or export checks. Dashed orange edges mark areas for review. Translucent bands show the overlap retained to protect faint image detail. You can clear the base sample and frame calibration independently.

Export current, checked or all frames as 16-bit Adobe RGB TIFF or 8-bit sRGB JPEG. Whole-strip output places rotated crops in their original slots, clipping to the slot boundaries; individual exports retain full rotated bounds. Zoom, undo/redo and batch selection remain available.

Select or drop multiple scans at once; later imports append to the batch. Click a scan to edit it and use its checkbox for batch actions. Each scan retains independent undo history, viewport, base samples and calibration. Imports run sequential automatic detection by default; turn it off, detect checked scans or assign their film format from Batch actions. **Mark reviewed and next** advances through review; automatic detection never marks a scan reviewed. Untagged files wait for explicit input-profile assignment while other scans continue. Failed scans can be retried or located again.

Choose **Export checked scans…** to export the current, checked or all scans, with all frames, each scan's checked frames or whole-strip output. Current-scan export also retains the current-frame option. **File organization** offers one folder per scan or direct output into the destination. Source filename prefixes are the default; relative-path previews and collision handling cover the entire batch and existing files. Scans without matching frames are explicitly skipped without creating empty folders. Cancellation preserves completed files; resume remaining items or retry failures without repeating successful output. Switching scans preserves the batch job. Scans in a running export are locked for editing; other scans remain editable. Save the `.ffbatch` to retain delivered frames, the latest export job, and the destination bookmark. On reopening, FFFilm checks each completed output against its full-file SHA-256 digest. Missing outputs can be resumed. Changed files and existing outputs from older jobs without a full digest require review. If a scan has moved, use **Locate** before resuming. See the [export framework contract](docs/film-export-framework.md).

Use **Show export job** to reopen a collapsed panel. Saving during export captures the progress so far. Save the batch again when the delivery record changes. Confirming **Clear record** removes resume and verification information for that job. The files stay on disk.

**Color management** remains for accurate input/output interpretation: embedded input profiles take precedence; untagged scans require explicit assignment or a matching RGB ICC. Floating-point previews preserve extended RGB and exports embed their output profiles. No automatic negative conversion is applied. See [color-management notes](docs/film-color-management.md).

**FFF compatibility is experimental:** ImageIO full-resolution 16-bit RGB decoding works for the tested sample, but this does not establish every proprietary variant or calibrated scanner color. Camera RAW FFF and FlexColor processing history are not supported.

## Build, run and test

Requires Xcode 26.3 or later and iOS/iPadOS 18.6+ or macOS 15.6+. Device and simulator builds for iOS use Xcode’s Metal Toolchain component to compile the film kernels. The project includes the [colour tables and grain textures](docs/film-camera.md#生成查找表), so building the app requires no Python installation.

Open `FFFilm.xcodeproj` or run the following commands from the repository root.

```sh
# macOS app
xcodebuild -project FFFilm.xcodeproj -scheme FFFilm \
  -destination 'platform=macOS' build

# iOS Simulator
xcodebuild -project FFFilm.xcodeproj -scheme FFFilm \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
```

```sh
# Unit tests — catalog integrity, rate tables, media planning, shutter math and the negative renderer
xcodebuild -project FFFilm.xcodeproj -scheme FFFilm \
  -destination 'platform=macOS' -only-testing:FFFilmTests test

# UI tests — run on a simulator; the flag avoids a clone-launch flake
xcodebuild -project FFFilm.xcodeproj -scheme FFFilm \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -parallel-testing-enabled NO -only-testing:FFFilmUITests test
```

Tests retain distinct responsibilities:

| Area | Test files | Retained coverage |
| --- | --- | --- |
| Rates and catalog | `FFFilmTests`, `KinefinityTests`, `SonyMirrorlessTests` | Published numeric anchors, camera compatibility, capture/playback cadence |
| Calculator state | `CalculatorStoreTests`, `StorageUnitTests`, `QuickStartOrderTests` | Reset/undo, window isolation, unit boundaries, persistent favorites |
| Shutter | `ShutterTests`, `DITShutterTests`, `ShutterWorkspaceTests` | Mathematical boundaries, independent reference calculations, parsing, rigs and history |
| macOS film | `FilmTests`, `FilmFormatTests`, `FilmFrameDetectionTests`, `FilmRefinementTests`, `FilmZoomTests`, `FilmExportTests` | Cropping/detection, source precision, zoom, document state, safe export and recovery |
| Negative and camera | `NegativeTests`, `NegativeStoreTests`, `NegativeCameraPerformanceTests`, `FilmCameraTests`, `FilmCameraUITests` | Color, orientation, depth, GPU buffers, finder and print exposure, film edges, counters per project, save recovery and album filters |
| Language and UI | `AppLanguageTests`, `FFFilmUITests`, `NegativeUITests` | Translation resources, platform privacy configuration, essential interactions and layout |

A bug fix does not automatically require a new test. Check existing coverage first and prefer updating a case or adding assertions to the same scenario. Add a case only for a missing critical behavior, independent failure path, or boundary. UI tests verify control wiring and complete user workflows; numerical combinations belong in unit tests. A dedicated language-switching workflow covers localization instead of repeating business flows per language. Assertion-free launch screenshots, launch benchmarks without a baseline, and tests of test-only helpers are excluded from regular regression coverage.

UI tests prefer accessibility identifiers and pin the language when checking copy. macOS film tests and iOS camera tests compile conditionally; a macOS-only run does not cover iOS. Use an available simulator name from `xcrun simctl list devices available`. The large TIFF stress test is opt-in through `NEGATIVE_LARGE_TEST=1` and remains off for ordinary runs. Pass `-resultBundlePath` to `xcodebuild` to preserve evidence; UI screenshots are stored in the `.xcresult` bundle.

```sh
# macOS app lifecycle
script/build_and_run.sh            # build and launch
script/build_and_run.sh --verify   # confirm the process is running
script/build_and_run.sh --debug    # launch under lldb
script/build_and_run.sh --logs     # stream the unified log
```

## License

This project is licensed under the GNU Affero General Public License v3.0 only (SPDX: `AGPL-3.0-only`). See [LICENSE](LICENSE) for the full terms.
