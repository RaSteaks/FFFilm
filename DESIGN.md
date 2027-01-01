---
version: 1
name: "FFFilm Workbench"
description: "A compact monochrome field calculator that keeps live production estimates within immediate reach."
colors:
  primary: "#F2F2F2"
  background: "#111111"
  surface: "#191919"
  surfaceRaised: "#222222"
  text: "#F2F2F2"
  muted: "#A6A6A6"
  mutedDeep: "#767676"
  line: "rgba(255,255,255,0.14)"
typography:
  interface:
    fontFamily: "SF Pro"
  data:
    fontFamily: "SF Mono"
rounded:
  field: "10px"
  panel: "18px"
  capsule: "999px"
spacing:
  unit: "4pt"
  phone-gutter: "12pt"
  regular-gutter: "16pt"
  section-gap: "12pt"
  page-max: "920pt iPhone / 1180pt iPad"
components:
  button:
    minHeight: "44pt touch / 28pt macOS"
    emphasis: "native bordered or quiet capsule"
  field:
    surface: "group-owned opaque surface"
    label: "system font; values use SF Mono"
  resultPanel:
    primaryMetric: "Required storage or available recording time, selected by task"
    disclosure: "recording has no technical disclosure; shutter details stay collapsed by default"
  presetChip:
    touchHeight: "44pt"
    desktopHeight: "28pt"
---

# FFFilm Workbench Design System

## Overview

### Creative North Star

The interface should feel like a calibrated camera-side instrument: dark anodized surfaces, restrained white markings, compact controls and a live meter that responds immediately to capture-setting changes.

### Product context and register

- **Audience and primary job:** cinematographers, DITs and camera assistants estimating recording rates, media runtime and shutter relationships.
- **Target market and evidence:** global film-production users; the migrated catalog and English technical nomenclature are the current product evidence.
- **Locale and language policy:** Settings offers exactly 简体中文 and English, shown in their native names. The initial selection follows supported system preferences with English fallback; an explicit choice takes effect immediately across scenes and persists across launches. AppLanguagePreference owns language, AppText owns eager string lookup, and FFFilmApp injects the SwiftUI locale without resetting view identity. Camera models, codec names, FPS and other production terms remain source text; numeric formatting follows the active system locale.
- **Usage scene:** frequent, time-sensitive use on iPhone beside a camera, with iPad and macOS as wider workbench surfaces.
- **Register:** professional production tool.
- **Memorable signature:** on portrait phones the selected recording result stays pinned in the thumb zone above the tab bar, beside the dials that move it, behaving like the readout of a field meter.
- **Restraint:** native pickers, toggles and steppers remain familiar. On iOS the switch inverts its thumb with the track (`WorkbenchSwitchStyle`), because the system thumb stays white and disappears on the white accent. Sheets apply it themselves through `workbenchSwitches()`; decorative color, shadows and non-functional motion are avoided.
- **Anti-references:** consumer finance dashboards, colorful camera-control panels and oversized card stacks that hide the live result below the fold.
- **Token ownership/runtime mapping:** this file documents the durable intent; `Palette`, shared field surfaces and button styles in `FFFilm/ContentView.swift` are the canonical runtime mapping.

## Colors

The product is intentionally monochrome. `background` provides the chassis, `surface` and `surfaceRaised` establish depth, `text` carries primary values, and the two muted tokens establish metadata hierarchy. Selection must use contrast and shape as well as color. The app currently ships dark-only; new themes must define equivalent semantic tokens before adoption.

## Typography

SF Pro is used for native controls and action labels. SF Mono is reserved for measurements, camera settings, compact labels and result readouts. Numeric output uses monospaced figures to avoid jitter. Primary controls use Dynamic Type-aware body sizing on compact iOS layouts; metadata remains subordinate but legible.

## Layout

Compact iPhones use 12pt gutters and controls at least 44pt high. Below 600pt, the recording meter stays above the native tab bar. A compact shutter readout appears when the primary answer scrolls out of view. It distinguishes theoretical and achievable values and links back to the full result. At accessibility text sizes the results and actions scroll with the page. On iOS the form and result split 55:45 at 900pt of usable width. Capture format comes before storage planning.

iPad uses the available window width. The workbench spans up to 1180pt. The 55:45 split starts at 900pt of content for recording and 760pt for shutter, keeping the lighting controls beside expanded results in portrait. Smaller windows and accessibility text sizes use a single column with the result first. Resizing preserves drafts. The camera library presents a searchable sidebar and a detail column outside the tab shell’s size class override. Settings uses a 680pt reading width.

## Elevation & Depth

Hierarchy comes from tonal surfaces, one-pixel translucent strokes and native material/glass where already supported. Drop shadows are avoided. Glass is limited to major panels; dense form rows use stable opaque surfaces for readability.

## Shapes

Major result/header panels use 16–18pt continuous corners. Form fields use 10pt continuous corners. Presets and compact actions use capsules or circles. Borders remain thin and quiet.

## Components

### Foundational visual states

Enabled controls provide an immediate opacity/scale pressed state without moving layout. Selected chips invert foreground and surface. Disabled actions retain native disabled semantics and visibly reduce emphasis. Success feedback combines a symbol change with restrained haptics; color is never the sole signal.

### Buttons and actions

Phone header actions are 44pt icon buttons with accessible names. Wider layouts include text labels. Wide layouts expose Add to summary with the entry count in the header (phones add from the result meter), COPY changes to a checkmark briefly, and RESET lives in MORE with a one-step undo banner. Repeated feedback must remain interruptible.

### Navigation and data display

iOS keeps four persistent tools for Calculate, Shutter, Film Simulation and Settings. The middle Shoot action presents a separate full-screen camera over the selected tool. Each calculator keeps a stable page identity, scroll position and inputs. Settings uses its own NavigationStack. On iPad the tab shell uses compact size class to keep tabs at the bottom, and each page restores its actual size class. macOS uses its toolbar for navigation. Quick Start is a horizontally scrolling strip of camera presets.

### Forms and overlays

`AppCopyrightFooter` in `WorkbenchComponents.swift` displays “Copyright © 2026 朱煜天” in both app languages, prefixing `NSHumanReadableCopyright` from the app bundle with “Copyright” to keep the year and owner aligned with the existing app metadata. Use centered native caption typography and `Palette.muted`, allowing Dynamic Type and wrapping. macOS anchors the shared footer below every main workbench; iOS places it at the end of calculator and file-preview scroll content above the native tab bar. Settings uses a native form section footer, with “浙ICP备2026090281号-2A” below the copyright in the same caption style and unchanged in both app languages. Immersive camera capture retains its full viewport.

Native menu pickers are intentional because platform-owned selection behavior is appropriate for catalog choices. Shutter variables use typed numeric fields because frame rates and angles must accept production-specific decimal values outside the catalog presets. Compact fields use visible left labels and right-aligned controls. No nested vertical scrolling, custom select popovers or modal confirmation is required for routine reversible changes.

### Dials (iOS)

On iOS, horizontal ruler dials select recording cadence, media in runtime mode, and camera or project FPS in Shutter. The recording wheel selects hours, minutes and seconds. The Mac uses menus, a duration field, a stepper and presets.

- **Ruler dial:** a full-width 56pt ruler below a `DialFieldCard` row (label left, readout right) on the established field surface. Stops snap under a fixed `Palette.text` indicator; the selected stop's label is semibold, minor ticks use `mutedDeep` and the ends fade. Each detent passed while swiping updates the live result; tapping a visible stop selects it. Only user-driven scrolling selects, so external changes (presets, reset, import, typing) only move the ruler.
- **Precise readouts** keep the selected cadence. RATE pairs the Sensor FPS menu with a keyboard button. The sheet shows the allowed range or the fixed list and only commits valid values on Apply. SHUTTER keeps its inline text field. Both rulers park near a custom value such as 37.5 fps without rewriting it. Exact rational presets (24000/1001, 100/3) match by value and announce their exact labels.
- **Duration wheel:** three SwiftUI wheel columns (hours 0–24, minutes and seconds 0–59) in the style of Clock's timer: a selection band across the columns, rows that recede away from it, and fixed unit labels beside the selected row. They replace `UIPickerView` so detents share the dials' soft feedback instead of the system tick; tapping a visible row selects it. It commits when a column settles. Every reachable position is a valid plan, so the wheel always shows the plan in use and has no error state: at 24 hours the minute and second columns hold only 0 (they visibly return to 0 and reopen when the hours leave 24 — the one deliberate, visible correction to the no-clamping rule), and 00:00:00 means nothing recorded yet and needs no storage. Planned times display as HH:MM:SS with hours up to 24 (`DisplayFormat.plannedDuration`), never rolling into days. 1/4/8/12-hour presets remain.
- **Click stops:** production cadences 23.976/24/25/50/60 (`FrameRateNotch`, matching both the catalog's 23.976 and 24000/1001) draw a longer, brighter tick and label and play a slightly firmer, lower cue than ordinary detents, so the operator can feel a standard rate without looking. The duration wheel shows three rows.
- **Feedback and access:** every dial and wheel detent plays one shared, deliberately soft cue (`DialFeedback`): a short synthesized low click at low level with a soft-style haptic. The ambient audio session follows the Ring/Silent switch and mixes with other audio; detents closer than 35 ms are dropped and quick spins play quieter, so a fling sounds like a soft ratchet rather than a buzz; the engine pauses when idle. Only an actual drag (scroll phase `interacting`) selects; a touch that never moves and programmatic recentring do not. Dials recalculate at each detent but save camera and shutter memory once they settle. On iOS the root settings feedback ignores changes confined to dial- and wheel-owned fields (`CaptureSettings.ignoringDialFields`); the menu readouts beside the dials play their own selection tick. Each dial and wheel column is one adjustable accessibility element on a clear overlay matching the visible control, because scroll content's own frame spans every row; with no usable value, increment starts at the first stop and decrement at the last. Reduce Motion removes the programmatic recentring animation. No new tokens.

### Result meter (iPhone)

`RateMeter` shows the task, capture FPS, data rate, bitrate and answer. The derivation uses recording time and rate for storage, and published runtime or capacity and rate for media. The Add action shows time or card on a separate line. The summary link shows the count and total and stays available for an empty day. Adjustments requiring confirmation take the place of Add. Every add control shares the same success feedback and accessibility announcement. The workbench owns the summary sheet so it survives rotation.

### Siri and Shortcuts

Estimate Storage and Summary Total live in the app target (`RecordingIntents.swift`) on iOS and macOS. Estimate Storage takes a camera and a recording time. The catalog suggests favorites first and matches names without spaces or hyphens. The action applies the camera's remembered format and answers with format, HH:MM:SS, storage and hourly rate. Times outside one second to 24 hours get a corrective answer. Summary Total reads the persisted summary. Answers respect the selected storage unit.

On iOS, Open Film Camera opens the finder using the current film or a specified stock. Siri, Spotlight and Shortcuts share this action with the configurable system control. It requires device authentication and never fires the shutter. The system language governs these surfaces independently of the app's own language setting. The main app declares a complete `FFFilmShortcuts` list per platform. Each platform builds its own English and Simplified Chinese `AppShortcuts.xcstrings` so Xcode extracts exactly the actions it supports.

### iOS camera widgets and controls

The iOS-only `FFFilmWidgets` extension supplies one widget and one control. One widget covers the small Home Screen size and the circular, rectangular and inline Lock Screen sizes. Both surfaces use the `fffilm.viewfinder` symbol: four finder corners framing the three slices of the app icon. `script/generate_widget_symbol.py` generates it to match the system viewfinder's box, stroke and baseline.

Widget ink is white at an opacity, never a grey or a hue: ink 0.95, muted 0.62 and deep 0.40, with the icon's three slices at 0.50, 0.73 and 0.91. Full colour, tinted, clear and Lock Screen rendering therefore keep the same order of emphasis. The small widget is a dark camera body in every appearance: a vertical gradient from 10.5% to 5.5% white with a one-pixel 7% edge that follows the system corner, inside the system margins. It shows the symbol and the roll in SF Mono, the next frame in 50pt SF Mono with /36 beside it, the film in SF Pro semibold, and a frame ruler. The ruler has one tick per frame, long ticks at 1, 12, 24 and 36, and a 2pt full-height index on the next frame. The symbol, the counter, the exposed ticks and the index are the accent group; the frames still to shoot stay in the default group. A face too short for the counter uses a 40pt counter rather than clipping the ruler. On the Lock Screen the circular face is a 270° ring that opens downwards, fills with the exposed share of the roll and holds the next frame in its opening. The rectangular face shows film, roll and frame above a smaller ruler. The inline face drops the film before the counter when the date leaves no room. Without a snapshot every face becomes a launcher (symbol, slices, Film Camera and FFFilm) and never shows a counter. Each face is one accessibility element that names the film, roll, next frame and roll length, with the hint that it opens the viewfinder. Labels follow Dynamic Type up to xxLarge where the system allows it; the counter, ring and ruler keep their size. The control is a button with the symbol, the title Film Camera and the configured film as its value. A control that follows the app shows the loaded film, and Current Film in the gallery and before the first snapshot. It uses the system tint and the action hint Open Viewfinder.

The entire widget links to `fffilm://camera`. A cached label must never select yesterday's film. Control Center, Lock Screen controls and the Action button use `OpenFilmCameraIntent`, compiled into both targets. The control passes its configured `CameraLaunchTarget`, keeping Current Film distinct from the stock used to render its label. The camera opens in the authenticated app. Launch via the physical Camera Control and locked capture would require a separate capture extension.

Each window owns a `CameraLaunchRouter`. On iOS 26, SwiftUI delivers the intent to one scene before foregrounding it. Camera links and intents prefer an existing finder. On iOS 18 the app hands a foreground intent to one active window, retaining only the latest request until a window becomes active. A cold external launch uses the finder as the root without saving a home preference. A warm launch covers the existing tab without a page transition. An editor or a recovery decision can defer presentation. Reopening the finder closes transient panels and preserves the capture session. A stock change waits for any current exposure and staging reservation. Processing and album delivery continue with their original recipes.

The app publishes the selected stock, optional LUT display name, active roll position and update time to `camera-widget-v1.json` in `group.com.rasteaks.FFFilm`. Successful journal restoration, project selection, film changes and durable staging trigger publication. Serial atomic writes precede coalesced timeline reloads. Controls refresh when the active film or LUT name changes. A missing container or an invalid snapshot still permits launching. Set `FFFILM_CAMERA_APP_GROUP=NO` to build both iOS targets without the shared entitlement. The widget never reads the private photo archive.

### macOS desktop components

The macOS window uses a unified native toolbar: a label-free Recording/Shutter/Film workbench switcher, Add to summary (⇧⌘P, with count), readable Copy and MORE actions. The switcher is the one custom toolbar control, because NSSegmentedControl cannot move its selection: a single persistent thumb slides between equal-width segments on a critically damped spring (response 0.3s) for clicks and ⌘1/2/3 alike, jumps without animation under Reduce Motion, and is exposed to accessibility as the native segmented picker. Workbench pages follow the same spring: the incoming page shifts 20pt in the thumb's direction of travel while fading in, and the outgoing page fades in place within 0.12s so the two forms never double-expose. Reduce Motion keeps a 0.15s cross-fade with no shift. Each page starts at its own top scroll position. Only the macOS 15 appearance is designed; macOS 26 Liquid Glass is not yet adapted. Reset and copy-link live in MORE. Do not add capsule fills or strokes inside native toolbar buttons. The Calculator menu routes ⌘1/⌘2 to the focused window; ⇧⌘P/C/R remain available, leaving ⌘C to native text editing. Tooltips explain actions and shortcuts. Copy feedback changes the icon and accessible label.

Desktop content uses a 1120pt maximum width, 24pt gutters and 18pt section spacing. At both 1040pt default and 760pt minimum window width, recording controls and estimates share a row. Below 480pt of form width the resolution menu takes a full row. The result actions stack in narrow columns. Shutter controls use native fields in an adaptive grid above the result.

Desktop presets use a 28pt height and 7pt corner radius. Native controls keep platform focus rings, keyboard navigation and disabled states. Panel fills use the established surface token, with a quieter 60%-strength line token; the native toolbar owns material effects. These are explicit desktop variants, not changes to iPhone/iPad touch density or the existing monochrome palette. Runtime ownership is `WorkbenchComponents.swift` (Layout, Palette, FieldCard and surface modifiers) and `MacWorkbenchToolbar.swift` (toolbar and scene-focused commands).

### Shutter workbench behavior

SHUTTER exposes three persistent native segmented tasks: Convert, Frame rate and Flicker reference. Find time / Find angle is a second native segmented control within conversion; the matching goal remains an explicit secondary picker. Keep exposure time is the default matching goal; a fixed 180° angle is a shortcut, never a safety claim.

The result emphasis follows the operation: angle → time makes shutter time primary, time → angle makes angle primary, and flicker/matching make the recommended angle primary while keeping time visible. An over-limit angle is labeled theoretical, with the warning, achievable exposure at the user-set limit and exposure difference in stops beside it; never clamp the original answer. One collapsed-by-default DETAILS disclosure contains decimal seconds, milliseconds, supporting notes, playback ratios, light checks and all candidate information. Invalid/no-result messages remain visible. Preserve up to six decimal places without trailing zeros and never round stored calculation inputs. Fractional fps presets name their exact rational value; typed decimals remain literal.

On iOS, each Camera or Project FPS field has a ruler dial. Project FPS omits the capture-only presets. On macOS quick choices for 23.976, 24, 25, 50 and 60 complement the native presets menu. The 23.976 stop stores 24000/1001 and exposes the exact label to accessibility. Angle presets include 90°, 172.8°, 180° and 270°. Exposure input accepts fractions, seconds, milliseconds and bare reciprocal denominators. Exposure and multiple-display fields have a clear action that preserves focus.

New windows restore the last valid settings from versioned shutter memory. Each window retains its own unfinished inputs. Reset, undo and one-shot import update the saved settings. Copied settings identify capture FPS, the maximum angle, any matching baseline and the light model. When the target exceeds the limit the copy also reports the achievable exposure and the difference in stops.

Explicit task/direction switches use an interruptible 180ms opacity/layout transition without rebuilding the workbench or its draft owner. Common FPS controls retain their identity. Reduce Motion disables these transitions; native navigation and existing numeric feedback remain the baseline.

The shutter workspace adds three compact A/B/C camera slots above the task selector. Each keeps its own task, frame rates, angle limit, valid parameters and optional camera/mode description. Switching retains unfinished drafts within the current window, while relaunch restores only valid values. Camera descriptions are operator notes and never imply verified hardware capabilities. Importing a recording description is explicit and does not link the calculators. ShutterWorkspace owns versioned rig/library persistence; CalculatorStore owns the active computation and window-local pending numeric values. Updates merge only the active rig so one window cannot overwrite another rig's newer settings.

Setups opens a native saved/recent list. Record at completed edits, preset choices or copy actions rather than each keystroke; keep the latest twelve distinct calculations. Saved setups capture immutable settings and camera descriptions. The optional field-check flag requires conditions/notes, is explicitly user-reported, and remains attached to that snapshot and record date. It does not certify later edits or another lighting environment. Restoring explicitly targets the record's source camera slot and clears only that slot's editor drafts. Removing a saved entry requires confirmation and leaves recent records intact. Empty names use the captured numeric summary so saving needs no keyboard.

Flicker results expose up to three candidates with angle, exposure time and exposure difference relative to the target, alongside explicit light-model assumptions. Use is available only in Flicker reference and updates the preferred angle; matching candidates remain reference-only and never replace the matching target. Detailed cycle information remains in the disclosure. Saved field-check notes do not suppress the model qualification.

Exact fractional frame-rate labels appear in the presets menu, quick-chip accessibility labels and copied settings, without persistent helper text below fps fields.
The Camera FPS menu includes `33.333 (100/3)` and `119.88 (120000/1001)` as capture-only presets. Choosing them retains the exact fraction. Manual decimals keep the entered value.

The shared FieldCard owns field presentation, native TextField/Menu/Picker/Toggle own platform interaction, CalculatorStore owns settings and one-shot RATE import, and CalculatorEngine owns validation and results. Shutter fields keep editing drafts, show pending results for unfinished input and show a specific inline error after submit or blur. Invalid drafts must not leave a seemingly current computed result onscreen. RESET clears all shutter settings and draft state.

Camera FPS and maximum angle are shared across modes. One-shot import updates camera FPS and optionally project FPS. It preserves unrelated fields, including incomplete project edits. The confirmation names only the imported rates and clears on further FPS edits. Window-local drafts and validation state survive workbench and rig changes. Reset undo restores those drafts. Only valid values enter launch memory.

Place the recording-rate import beside the Camera FPS preset menu with an arrow.down.doc symbol, a 44pt touch target, localized accessibility text and a desktop tooltip. Keep confirmation beneath the field. The default 360° maximum is a user-set theoretical limit. Over-limit results show the theoretical target, achievable exposure at the limit and exposure difference. The optional light check evaluates each exposure separately.

### Release copy

Use concise, sentence-case action and field labels in English and Simplified Chinese. Avoid duplicate field explanations, repeated settings headings and persistence instructions. Recording-task guidance remains in accessibility hints; storage-unit explanations stay in the details disclosure. Show the short video-estimate footer only on Recording; Shutter owns its camera-limit and flicker-model caveats in details, with compromise qualifications always visible. Preserve units, validation, permissions, unsupported-format recovery and meaningful compatibility limits. Scanner errors recommend a supported 16-bit RGB TIFF workflow rather than requesting samples for future development. Keep catalog/source dates in maintained reference documentation rather than unrelated screen footers.

Flicker candidates show at most three nearest complete optical-cycle exposures. A 50/60 Hz mains choice explicitly assumes 100/120 Hz light pulses. Optional light checking in matching is off by default and only adds reference candidates; it never changes the target. Empty candidates, non-integer target cycles and unverified real-world lighting have distinct text. Never label a result as guaranteed flicker-free.

Maintain one page scroller, compact result-first layout, native 44pt controls, keyboard focus and Dynamic Type. Center the focused input after keyboard insets settle and reserve the result panel’s height during editing so temporary invalid drafts cannot collapse the scroller or dismiss the keyboard. Use explicit accessibility containers so parent test identifiers do not replace descendant control identifiers. Error and result states combine text with symbols and do not rely on color. No new visual tokens are introduced.

### Iconography

Use SF Symbols with a consistent outline hierarchy. Filled variants indicate committed state, not decoration. Icon-only controls always keep accessible labels and 44pt targets.

### Motion

Motion communicates selection, numeric changes and action completion. Press feedback is under 150ms; content transitions use short native springs. Reduced Motion removes transform animation while retaining state changes and haptics where the system permits them.

`TouchMotion` holds the timing for the camera and the iOS settings. Motion stays inside the control that was touched, and pages change at once.

- **Press:** controls give within 90ms and spring back (`SpringPressStyle`, `CameraDiscStyle`). The shutter moves only its inner button. The arrow of a link row moves in the direction it leads.
- **Selection:** `TouchSegments` moves one thumb between the choices. Dark copies of the labels show only through the thumb, so text stays legible while it passes. The lens stops use the same movement.
- **Change of meaning:** the six tray dots gather into a cross, the film symbol turns with the rails, the camera symbol turns by half for each switch, the switch thumb stretches on its way across, and camera symbols turn upright with the phone. The picture itself never animates a turn.
- **Opening rows:** content is uncovered as the rows below make room. Animate the container that holds the neighbours too, or they jump ahead and overlap.
- Check mid-transition frames in a screen recording before accepting a new animation.

### Content and data visualization

All result panels and summary rows support native text selection and copying, including numeric values, units, candidates and explanatory messages. On macOS, select text and use ⌘C or the native context menu; this is distinct from the configuration-copy toolbar action (⇧⌘C).

Labels are short production terms in uppercase. Results preserve units beside values, show estimated recording time against the selected media capacity, keep the recording result focused on the selected question, and retain the estimate disclaimer in copied summaries. Avoid marketing copy and decorative metrics.

RATE exposes PROJECT FPS only for standalone ProRes. Camera profiles expose SENSOR FPS only, including when the selected camera codec is ProRes; the condition follows the source profile, not the codec.

## Do's and Don'ts

- **Do:** keep the current calculation visible while users tune settings on a phone.
- **Do:** preserve native controls, accessible labels and 44pt touch targets.
- **Don't:** stack oversized cards that push the result beneath the first screenful.
- **Don't:** introduce semantic hue or decorative animation into the monochrome field-tool language.

### Camera catalog and favorites

RATE keeps a horizontal favorites strip with PRORES fixed first. A permanently visible CAMERAS button opens a native navigation sheet, separate from calculator inputs. No editing, remove icons or drag handles appear on the homepage. Empty favorites offer a short invitation to add them in CAMERAS.

The Cameras page uses a searchable, manufacturer-grouped native List. Each camera row links to its details and has a separate, explicitly labeled star button; toggling the star never navigates or changes the calculation. Native search supplies clearing and no-results feedback. Favorites are available from the top of the catalog, including while searching. The same native star action owns membership in both catalog and details.

The Favorites page lists complete camera rows in saved order. iOS Edit exposes native row deletion and drag reordering, keeping each control tied to a clearly bounded row. Context menus, VoiceOver actions and visible Move earlier/later buttons in camera details provide non-drag alternatives. Boundary moves are disabled. Details also show favorite position and allow removal or re-adding. Removal only changes membership; the camera remains in the catalog and the current RATE selection is preserved. Changes persist immediately; closing the sheet does not discard them.

Keep the existing stored shortcut order as favorites, including an intentionally empty list. Remove the former five-camera cap; the homepage scrolls as needed. PRORES is a calculation source, not a camera to favorite. Detail sensor dimensions and supported recording modes come directly from Catalog.json, with a firmware/codec qualification. Never imply that catalog metadata is an exhaustive camera specification.

Runtime ownership: CameraLibraryView.swift owns the native catalog/favorites/detail flow, QuickStartView.swift owns homepage navigation and selection, and CalculatorStore owns membership, ordering and persistence. Reuse Layout.controlHeight (44pt touch / 28pt desktop), Palette and native Dynamic Type typography; retain the monochrome identity. No new visual tokens or network requests.

## Storage unit settings

- Native Settings scene and toolbar link on macOS; a dedicated bottom tab with its own navigation bar on iOS. Tab labels and settings follow the established Simplified Chinese/English app-language preference. Switching tabs dismisses keyboard focus, retains editor drafts and resets transient copy feedback.
- On iOS each setting has exactly one place. The Settings tab (`GeneralSettings`) holds the app: start screen, language, capacity units, contrast, dial sound, repository and contact. The camera’s tray opens Camera settings (`CameraSettings`): film edges, selfie mirroring, histogram, album versions and film colour. Neither repeats or links to the other. `SettingsCard` groups rows on one surface with a muted symbol per row. Short choices stay in view as segments and never hide in a menu. Dependent rows, such as the histogram limits, appear only while their switch is on. At accessibility sizes segments stack vertically. macOS keeps its native grouped Form.
- Settings includes a compact GitHub repository card above email feedback. A native grouped section owns its surface; the full row is a native external Link to `https://github.com/RaSteaks/FFFilm`, with a localized title, repository name and outward arrow in the existing monochrome style.
- `StorageUnit` owns decimal GB to binary GiB conversion; `SettingsView` owns the native preference picker. AppStorage persists and synchronizes the default (decimal) across windows. Reset does not erase this preference.
- RATE and summary storage rates and totals follow the preference using GB/TB or GiB/TiB. Engine values and manufacturer media labels remain decimal; bitrate, recording time and utilization stay invariant.
- Explain common Apple/Windows conventions without claiming OS exclusivity; distinguish MB bytes from Mb bits.

- Storage settings keep differences, calculation impact and source links inside one initially collapsed native “详情” disclosure within the “容量换算” section, below the picker and persistence hint; the unit picker stays visible.

## Recording plan, memory and summary

The recording task picker switches between storage needed for a planned duration and recording time on one card. Both retain camera settings, the selected card and the window’s duration. Runtime displays complete recordable seconds so entering it as a duration fits one card. Preserve fractional seconds internally. The duration range is 0–24 hours with 1/4/8/12-hour presets. Mac and summary editors accept decimal hours or H:MM:SS with optional milliseconds. Invalid edits prevent applying the draft. The Mac marks the last confirmed result and preserves clock format when stepping.

Each camera remembers its confirmed format. Media and duration are window-local. A change of more than 1 fps to the capture cadence requires confirmation before copying, adding or saving the adjusted format. Until then, selecting a compatible card or format can restore the requested rate. A deliberate rate choice replaces the request.

`RecordingSummary` stores a shooting-day index and individual snapshots. Duplicate entries count independently. Capacity rows use the recorded amount and any proxy files. Runtime rows allocate a whole card. Each backup plan reserves space per destination and retains its copy count. The first destination holds one copy of every setup. The total includes all copies. Missing estimates qualify the subtotal and incomplete backup data prevents a daily backup estimate. Archived days can be viewed and copied. Reset keeps the summary.

### Multiple display shutter input

The existing LIGHT SOURCE picker owns 多显示设备. A shared FieldCard and native text field accept a comma-separated Hz list with explicit decimal-point instructions. Reuse light-field keyboard focus, scroll centering and result-height retention. Preserve raw list edits across modes/import; reset restores 60, 120. Invalid lists clear the result. When no exact common exposure fits, show a compromise angle/time with an always-visible qualification. DETAILS reports worst and per-device cycle deviation, the optimization rule and an approximation note when the bounded search applies. Matching mode preserves its primary target and puts the compromise in DETAILS only. Clipboard output carries the same qualification and reference angle. Keep fixed-refresh/PWM/VRR limitations; no measured flicker percentages or guarantees. No new visual tokens.

## macOS film slicing

The Film toolbar action and ⌘3 open a separate macOS slicing window, preserving RATE/SHUTTER as the calculator's only segmented modes. Keep the existing monochrome Palette and native controls, central preview, 300–380pt scrolling inspector and bottom frame strip.

The inspector exposes source dimensions/profile, physical film format, frame splitting/cropping/rotation/reordering and export. Show crop controls directly. Retain TIFF/FFF import, automatic gap candidates, manual frame drawing, numeric crop fields, aspect ratios, rotation, batch selection, zoom, undo/redo and project save/open. Remove color-negative/positive classification, original/processed comparison, tone, mask correction, curves, histograms, presets, editing-space selection and adjustment synchronization.

The whole Film page accepts one TIFF/FFF file from Finder, including while a scan is loaded. Use a quiet monochrome dashed outline and release label during a file drag, with no layout movement. Keep the Import button as the keyboard alternative; reuse FilmStore's busy/presentation gates, unsaved-project prompt and input-profile choice. Reject unsupported files, folders and multiple files with localized guidance.

The native Film format picker shows Automatic (135 / 120 / Large format / Unknown) and allows a persisted override. Recognition uses explicitly tagged scan DPI and paired periodic sprockets; a cropped image's aspect ratio alone is not enough to distinguish formats. Format affects geometry only. Add frame assigns a sized first slice in place of the full-scan placeholder, then appends directly at the last frame's lower boundary (right boundary for horizontal strips). Reliable gaps supply a suggested length; otherwise use 135's 3:2, 120's square first frame and large format's 5:4 fallback. Subsequent 120 frames keep the preceding frame's height. Reject a full frame that will not fit, preserving selection and undo. Draw frame and numeric crop controls remain precise alternatives for unusual formats and detection corrections.

Show the active scan's filename and Home-relative path above the preview. Keep long paths selectable and accessible at the minimum window width; source identity follows the successfully loaded scan, including restored projects.

In the strip preview's Select tool, dragging a frame's edge adjusts that side while the opposite edge stays fixed; dragging its interior moves the frame. Selected edges show inset grips so full-image crops remain operable at the canvas boundary; hover and active edges use a yellow line and directional resize cursor. Hide these grips in Draw frame mode. The four numeric crop fields remain the precise keyboard-accessible alternative. A drag remains one undoable edit.

Draw frame exposes a native Batch drawing checkbox, off by default. With it enabled, each completed rectangle adds and selects a frame while keeping Draw frame active; each frame has its own undo entry. With it disabled, a completed rectangle returns to Select. Switching canvas tools ends continuous drawing. FilmStore retains this window-local tool setting across workbench-tab switches without marking the project dirty or saving it in the project file.

Canvas zoom is relative to Fit (100%). Buttons and ⌘+/⌘− use 100/150/200/300/400/600/800% stops; ⌘0 returns to Fit. Trackpad pinch and ⌘-scroll zoom continuously around the pointer; double-click toggles Fit/200%. Button/menu zoom keeps the viewport center fixed. Strip and Frame retain independent zoom and normalized viewed regions across frame/tab switches; importing a source resets both to centered Fit. FilmStore owns this state, FilmZoomScrollView owns native scrolling/input, and SwiftUI retains the crop tools with screen-sized grips.

Keep the 1800px import/thumbnail/analysis cache. Settled canvas demand includes local display scale and requests a sharper, extended-linear RGBAh image from the full source, cropping/rotating before downsampling. Retain one high-resolution display cache, bounded to 8192px per side and 16,777,216 pixels; preserve the sharper tier on zoom-out and reject cancelled/stale renders. Source geometry determines layout so replacing a bitmap never moves the view or crop coordinates. Export resolution/profile remains independent of zoom.

Rendering changes geometry only. Existing projects may contain removed grading keys; ignore these during decoding and omit them when resaving. Do not read or delete the old user-preset library. Source ICC interpretation, floating-point preview and output profile conversion remain necessary for faithful file handling, not image grading. Untagged inputs require explicit profile assignment.

The desktop copyright footer is a layout sibling below the active workbench, not an inherited safe-area overlay. This reserves real space for AppKit-backed film split panes so the inspector's final export button and the canvas notice/cancel row remain reachable in narrow windows.

Automatic frame selection separates transport intervals from effective image bounds. FilmStore owns session-only base sampling, current-frame calibration, progress and cancellation; accepted crop changes use the existing document undo. The native canvas-tool picker adds Sample film base with a keyboard-accessible Sample at view center alternative. The inspector offers Clear film base sample and Calibrate from current frame, and labels uncertain edges in text. Repeated detection updates untouched automatic frames while preserving manual geometry. Ambiguous borders retain conservative bounds; no confidence percentages or automatic image inversion are shown. Underexposed boundaries inferred from repeated spacing are explicitly identified in the notice; both adjacent crops retain the uncertain band rather than trimming faint image content. Session calibration is reset on source load and is not added to the project format.

Export current/checked/all frames or the whole strip as 16-bit Adobe RGB TIFF or 8-bit sRGB JPEG. Individual frame output includes the full rotated bounds; whole-strip rotation is clipped to each original slot. Preserve asynchronous progress, cancellation, collision avoidance, error reporting, and unsaved-project protection. No source scans are rewritten.

The film window owns a batch workspace with a collapsible scan list and one active editor. Clicking a scan navigates; its checkbox selects it for batch actions, independently of frame checks. Preserve each scan's undo, viewport, sampling and calibration when navigating. Imports append multiple TIFF/FFF sources and use a sequential detection queue; untagged scans wait for explicit profile assignment without blocking other scans. Automatic results remain unreviewed. Mark reviewed and next advances manual review; edits invalidate review. Inactive editors keep only list thumbnails and lightweight state, releasing decoded pixels; source reload must wait for eviction to finish.

The inspector and batch toolbar open the shared export sheet. Separate scan scope (current/checked/all) from per-scan frame scope (checked/all/strip; current frame also remains available for the current scan). File organization is either one source-named subfolder per scan or direct output into the destination. Before a user choice, single-scan export defaults to direct output and multi-scan export to folders. Remember an explicit choice in the workspace. Default to each source's filename prefix, preview relative paths and reserve names across all selected scans and existing files. Empty frame selections explicitly skip the scan; never fall back to exporting all frames. Confirmation captures immutable source and crop snapshots before the sheet closes. Export runs with its own sequential source loader; navigation remains available, exported scans are locked and other scans can be edited. Keep completed files on cancellation, resume pending files and retry failed files without repeating successes. See docs/film-export-framework.md for the full contract.

Save batches as versioned .ffbatch documents with source references, crops, checks, review state and file organization. Old .fffilm documents open as single-scan batches and save into the new format. Sampling/calibration, undo, viewport and export jobs remain session-only. Closing or quitting protects the entire batch, including when the film workbench is hidden. Removing a scan affects the batch only and offers undo. At widths below 1100pt, expose the scan list in a popover so the established canvas and inspector minimums remain usable. Use existing Palette surfaces, SF Pro/SF Mono and native controls; no new color system or visual identity.

Frame-strip thumbnails show the saved rotation and keep their 96 × 60 slot while loading. JPEG exports flatten transparent rotated corners onto white before encoding; TIFF retains transparency. Treat a newly imported scan as an unsaved project so close/quit can offer to save its source link and default frame. Only one file panel or unsaved-work sheet may be active per film window; confirmed discards close without a second prompt.

## iOS Film Camera

The home choice applies at launch. Dismissing camera settings returns to the finder. Tools dismisses the finder and reveals its original workspace, including an imported negative and its calibration. The finder keeps an accessible exit when capture is unavailable. Monitor the shot counter independently for each stock. The roll number belongs to the interface only. Render the edge after mirroring and cropping to keep the inscription readable. The full-resolution pipeline and save queue survive dismissal of the finder. See [camera notes](docs/film-camera.md).

In portrait, the finder fills the space between a 44pt header and a 72pt shutter row. Automatic and manual shooting share one aperture. The aspect controls share the header, so CameraPlacement spends the room below the film on the dials first and centres the picture in what remains. A strip with horizontal perforations can give up at most the height of its two rails. On short screens the lower rail can sit beneath the ruler to keep the photograph clear. The crop stays fixed while a dial opens. The Pro panel uses one selected ruler, one information line and six readings. A phone keeps this layout whichever way it is held, as the system camera does: nothing moves under the thumb, the preview stays fixed to the phone, and the photo, its film edges, the histogram and the messages turn to the photo's upright inside the same area. Symbols and short labels turn in place (`cameraUpright`, `TouchMotion.turn`); text longer than its bar turns at its turned size and rises into the black margin rather than over the picture (`cameraUprightInHeader`). Held sideways the header shows the stock and frame on short lines, the Pro information line stacks beside the ruler, and the exposure page leaves out its explanations. Sheets stay in portrait. A tablet rotates its interface instead: in a low, wide window the controls run vertically beside the shutter rail, and a wide window uses the same vertical controls when both the histogram and the dials fit beside the picture. Auto keeps the same framing as Pro.

The bottom row holds the album thumbnail, Auto/Pro, the shutter, the tray and the camera switch. The shutter stays centered. Only the shutter, the thumbnail and an active control (Pro) are solid; the other controls are bare symbols on the black margin that show their disc while pressed, and regain it when their row is lifted over the picture. The macro switch is a bare symbol beside the lens stops, balanced by an equal space on the other side so the stops stay on the shutter's axis; it also appears on the Lens dial in Pro. Auto enters Pro. The Pro button folds or unfolds its controls. The Auto action on the parameter panel returns to automatic shooting. Closing the tray and changing lenses preserve the shooting mode.

The album also opens from the recording and shutter headers without starting capture. It shows one review copy per confirmed exposure, newest first, with film filters and a paged viewer. Switching projects selects the destination of future shots. Each project owns a full set of counters, initially roll 001 and frame 01. Staged photos keep their original project and numbers. The app only requests permission to add to Photos. The viewer can remove a local review after confirmation. This leaves Photos and the counters unchanged.

A vertical scene EV histogram is docked to the left side of the screen, square where it meets the side and rounded towards the picture. On a phone with film edges at the sides it takes exactly the width of the rail and hides its lettering with a nearly solid ground. Its scale runs from −6 at the bottom to +21 at the top. On a phone held sideways the scale lies down below the photo, with dark on the left, numbers underneath and bars growing towards the photo. With the top of the phone to the left, that is the place it has in portrait, so nothing moves on the screen. This needs 44pt of film edge or black. Where only the left of the photo has that much (rails at its ends, or a square without rails), the scale stands there instead. Where neither side does (3:2 and 4:3 without rails), a 44pt strip covers the lower edge of the photo on the translucent ground. Messages stay at the upper edge of the photo, clear of it. The bars describe the visible scene before film processing. The yellow 18% gray line follows the metered area, film response, illuminant and filters. Its EV reading takes the place of any overlapping scale number so that small shifts remain visible. Red and cyan track the highlight and shadow offsets chosen in Settings relative to that line. Signed labels distinguish these guides without relying on color. On a lying scale the 18% label shows only where it fits beside its line, since the EV reading underneath already names it. Settings lets the user hide the scale or adjust each limit independently in third stops. On a landscape phone, the parameter panel shifts to the right when there is enough width. In narrower windows the scale shortens to fit above the panel. The histogram passes gestures through to the finder and never appears in the saved image.

The lens stops lie at the lower edge of the image, one per lens, labelled by magnification (.5, 1×, 2, 5). They sit entirely on the image or entirely below it, never across its edge. Below a portrait picture they rest 8pt above the shutter row so the controls read as one group. Beside a landscape picture on a tablet a wide aspect moves up to make room for them below it. The active stop is the zoom reading. Drag or hold the stops for the zoom dial over the lower edge of the picture, where each doubling takes 16°. A session can only use one physical lens, so the dial zooms within the current lens and hands over to the matching lens when the finger lifts. The automatic camera zooms through its lenses without a new session.

The tray behind the six-dot button groups film, aspect, exposure, lock, film edges and settings. A page replaces the grid for settings that need more than one tap. It covers the controls, and their row moves above it onto the image. Film is chosen only here. Its page shows the current scene in every stock, loads one when the row comes to rest, and leads to the full catalogue. Pro shows a single dial for the selected reading. Gain follows the phone’s ISO scale, and the stock line gives the film’s fixed box speed. The colour and ND filters have independent dials. The tray uses `workbenchSurface` with a dark tint, folds away with a downward swipe, and old and new pages never show at the same time.

`CameraFrameBar` sits opposite the way back: at the right of the portrait header and, on a tablet in landscape, at the top of the side column, never over the picture. It shows the aspect, which opens its page, and with film edges visible a one-tap switch between the two pairs of edges. A narrow header drops the edge name and keeps the turning symbol. It never moves when the picture changes size and fades out while the tray grid, which offers the same switch, is open; the header keeps its width. The old rails fade first, the picture scales uniformly, and the new rails appear once it has nearly settled, so two frames never show at once. Reduce Motion skips the transition. The position also applies to framed photos. Settings combine visibility and position in one choice: off, automatic, top and bottom, or left and right.

The finder never resizes while shooting or when the tray opens. Save progress and exposure compensation sit beside the counter, followed by a bordered ProRAW or RAW mark for the format in use; a processed photo has none. The preferred capture format is chosen in camera settings and remembered for every lens and launch; a lens without it uses the next of ProRAW, Bayer RAW and photo, and its row names the lenses that have it. Messages lie over the top of the image. Messages about changes the camera made on its own leave after five seconds.

In Auto, Metering & EV groups the five metering modes with EV compensation. It shows the film correction separately from the user's dial. Changing film adjusts capture exposure unless AE is locked. The yellow guide reflects the exposure the device has applied. In Pro, Metering replaces the inactive lock tile at the bottom left. M reports the system offset for Smart and the selected area's difference from film middle grey for the other modes, leaving shutter and ISO untouched. Smart is the initial choice. Spot and Partial outline the sampled area, Wide follows the tap over a larger area, and Average keeps the whole composition regardless of focus. A non-default mode shows its symbol beside the counter.

On a lens with manual exposure, Metering also selects M, Av or Tv. Av opens the aperture dial and meters shutter speed. Tv opens the shutter dial and meters aperture. Both keep ISO adjustable. The automatic reading carries an A. The status line identifies simulation, actual sensor settings and residual EV at a limit. Camera settings control automatic compensation for long-exposure film sensitivity loss.

Camera settings manage the named 3D LUT list. An import requires a display name and explicit input and output colour spaces. The film strip and catalogue list LUTs alongside the built-in stocks as mutually exclusive choices. Each LUT renders the camera image directly and has a separate roll counter per project. On the neutral graphite rails, the captured display name and the roll and frame code share a left margin. Renaming preserves the counter and earlier photos. The settings list retains incompatible historical entries for renaming and deletion.

Touch and hold locks focus at the finger and exposure using the selected metering mode. A dashed square means settling, a square means focus, a circle means exposure. The badge and button name only what the device confirmed, so a fixed-focus lens reads AE. The selected reading shows the requested setting. Pro highlights the reported value when the difference would be visible in the photo.

A photo that needs a decision is always shown with its thumbnail, film, roll, frame, aspect, time and saved versions. A dimmed capture format states the reason in its menu item. Film comparisons use the current aspect, orientation and settled zoom. The focus marker follows the same subject through changes of framing and hides outside the visible crop without releasing a lock.

The recovery sheet separates exporting a copy to Files from finishing an album save. Saving only the original and removing an unsaved job each require confirmation for that shot. Unknown album writes still require a manual check before resubmission or cleanup. A vertical settings scroll that starts on a switch leaves the setting unchanged.

Film edges follow real strips, including black perforations on negatives and white ones on slides. Print, film and holes are separate layers: the print fades to orange at its rim, the film shares the grain of the picture, and the cuts catch a little light. Keep these effects just visible at full size. Measurements live in `FilmEdgeStyle`, with the evidence for each film in the camera notes. The rails show the measured strip at 73% of its size, 4 mm instead of 5.5 mm beside a 24 mm picture, so they take less of the finder without squashed perforations. `FilmEdgeWidth` keeps the full width for photos queued earlier. Leave out what no source confirms.

## iOS film simulation

See `docs/ios-negative-film-preview.md` for the workflow, states and acceptance criteria. Target both iPhone and iPad/iPadOS for release, with no macOS addition. The Film Simulation (胶片模拟) tab sits between Shutter and Settings, using the existing monochrome tokens and native controls. Preserve the current image and sampled base across iPad split-view/window resizing and phone/tablet orientation changes. The image is the primary surface; the sampled film-base swatch retains its real color. Provide one simulation view with temporary original comparison, sampling confirmation/cancellation, capture-lock status and accessible alternatives to dragging. Use the shared Apple Log 2 film engine for preview and full-size exports. Accept large TIFF files through the system file picker as well as ordinary photos, and offer TIFF/PNG/JPG file sharing and direct JPG saving to Photos for positive export. Compact and wide layouts prioritize the image. NegativePreviewView owns this native page; NegativeStore owns workflow state and NegativeImagePanel/NegativeZoomView own frame rendering and pinch/pan coordinates. Buttons and menus use native semantics, and format selection is the only export setting. Device-only acceptance is recorded separately in the implementation notes.

Film-base sampling uses a white crosshair and center dot around the source-sized region, with a dark shadow for contrast. The camera continuously autofocuses by default; a tap moves the continuous-focus region rather than switching to one-shot focus. Camera taps only adjust focus; the explicit Calibrate & invert action starts capture locking at image center, then reveals the full source for positioning. Do not require a separate focus/sample mode switch. Sampling retains tap and directional controls and adds a labeled Return to center action. Confirmation stores only the base RGB values in the current camera session and resumes positive preview; cancellation preserves the committed base. Restarting capture clears calibration. NegativeStore owns this state and NegativeZoomView owns the zoom-aware marker; no new visual tokens or persistent calibration storage.
The sampling target uses a compact 1.5pt center dot, 3pt crosshair arms and 1pt stroke at screen scale, preserving visibility without covering film detail; the sample-region box still represents the source sampling area.

Camera settings live in a native scrollable sheet opened from the viewfinder header. Default to Auto (Macro) only when a virtual rear camera contains an autofocus-capable ultra-wide lens; retain explicit physical lens choices and discovered video presets. Do not expose manual exposure compensation: continuous auto-exposure plus film-base sampling normalizes brightness on a light table. Show the reported minimum focusing distance with a fixed-focus explanation when needed; do not expose an autofocus recovery button. Automatic macro status is a caption below the camera hint. Switching constituent lenses invalidates calibration and leaves a persistent re-sampling hint until confirmation. Disable settings during sampling, loading, export or frozen capture. Changing lens or resolution invalidates calibration; show this before the edit. Reuse existing colors, native menus and 44pt actions.
Camera capture opens an immersive viewport with navigation/title/tab bars hidden and a return to review that suspends capture and retains the last frame and its look. The header keeps the input type visible. **Compare original** shows the unprocessed input when there is a conversion or look to compare. The bottom action panel contains focus/lock status, macro status, Sample/Resample, Freeze/Continue and Export as appropriate for the current input. Settings use a scrollable native sheet and do not resize the viewport. Source dimensions live in settings. Native buttons, menus and pickers remain the canonical interaction owners; NegativeStore retains workflow/lifecycle ownership.

Camera viewing uses centered aspect fill to the window edges. Sampling temporarily fits the full source clear of the safe-area controls so all film edges are accessible. Sample film base starts calibration. Confirming a base automatically applies negative inversion before the selected look. The thumbwheel uses this same pipeline in live and frozen views. Its first stop, Standard, shows the calibrated result for a negative or the original slide or scene. The creative stops include soft color negative, vivid slide, classic monochrome and the shared camera stock catalogue. The adjacent Film looks sheet exposes intensity per look and the source data sheet for each manufacturer profile. The RulerDial interaction owns detents, snapping, adjacent-stop taps and VoiceOver adjustment. The camera wheel displays three vertical rows at the lower right, with moving grip ridges and a fixed center band. It sits above the independently scrollable actions so that turning the wheel also works in a short window or at large text sizes. Sampling uses the unstyled source. After confirmation, the selected look resumes on the calibrated positive. Temporary original comparison preserves the selected look and strength. The compact action panel scrolls when content exceeds the available height. Wide windows place it on the right. File review keeps its fitted canvas. Capture, tap coordinates and full-resolution positive export use the source image.

The Input type picker at the top of both the camera and file workbench selects color negative, black-and-white negative, transparency or camera scene. An uncalibrated negative displays its original pixels for finding a film edge. A look chosen in advance takes effect on confirmation. Negatives expose the film-base actions. Original comparison is available whenever calibration or a creative look changes the displayed image. A black-and-white positive uses neutral luminance. Transparency export starts from the source image. Scene mode offers preview controls. File looks use the selected bitmap tier and the same color pipeline as the camera. Exports use the selected film and strength. Standard or zero strength exports the calibrated positive or original slide.

### File preview display feedback (2026-09-28)

Keep document import/render/export progress, cancellation and errors in a bottom safe-area inset above the tab bar so they remain visible while scrolling. Import starts with an 1800-pixel long-side preview; settled pinch zoom requests a sharper bitmap based on screen pixels, bounded by source dimensions and the device memory budget. Preserve zoom and the viewed region when replacing a display tier, and sharpen either comparison variant when switching back to it. Camera frames retain capture resolution. Sampling and exports continue to use source pixels; display zoom never crops or reduces exported dimensions.

Only replace a zoom preview when the actual rendered bitmap is sharper than its cached comparison variant; a memory-limited request must not reduce visible quality. A newly imported source always starts centered at fit, even when its bitmap dimensions match the previous file. Preserve zoom/pan only for tiers and comparison within the same source.

### Save positive to Photos (2026-09-29)

The shared export menu includes Save positive to Photos (JPG) in file review and immersive camera. Save the committed positive at source dimensions, independent of the selected comparison or display zoom. Keep TIFF/PNG/JPG file sharing. Ask only for add-only Photos authorization when saving; show native success/error feedback and a Settings action after denied access. NegativeStore owns pending/duplicate prevention and temporary-file lifetime; NegativePhotoLibrary owns PhotoKit. Once the system photo transaction is submitted, show saving progress without a Cancel action until completion. Reuse existing Palette, typography, native Menu/Button/alert, and English/Chinese localization.

### Open images from other apps (2026-09-29)

Register supported image document types as alternate Viewer handlers on iOS. System file-open delivery selects Film Simulation and imports a private copy, including on cold launch. ContentView owns NegativeStore and tab routing; NegativePreviewView retains presentation state and closes its transient pickers/settings for external opens. Provider reads are coordinated and security-scoped. Keep the last valid image on decoding failure. If a Photos save has already been submitted, finish it before importing the latest pending external image. This is a single-image workflow; discovery and naming of the Open in FFFilm activity remain system/source-app controlled.

### Live camera rendering and inspection (2026-10-22)

Default to 1080p when the selected lens supports it; retain discovered 720p and 4K choices. Keep the complete source at Fit, and render the camera through a color-managed, half-float Metal surface at the pixel density required by the current viewport/zoom, capped at source resolution. NegativeZoomView continues to own touch mapping, zoom and pan for both file and camera sources. Double-tap toggles 2× inspection/Full image without triggering focus or sampling; VoiceOver exposes Zoom in and Fit entire image actions. Preserve the inspected source center and zoom through resizing and display-tier replacements, including letterboxing. Respect Reduce Motion for inspection transitions.

Camera frame observation remains local to NegativeImagePanel. Native camera planes live in an app-owned bounded pool; drop excess frames instead of accumulating latency. Conversion keeps the existing linear normalization and encoded-sRGB inversion, shared with source-size export. Compare only the requested variant on the GPU; do not allocate original and positive CGImages for each live frame. Sampling uses a bounded source crop for its loupe, with black padding beyond film edges so its center stays aligned with the sample point. Keep the existing native workflow, layout, swatch colors and English/Chinese copy owners.
