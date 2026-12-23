# Mountwell design system

Mountwell draws its own interface. It doesn't use Liquid Glass, the Macloving glass window, system materials,
`.formStyle(.grouped)`, SF Symbols or SF for interface text. It is still a native Mac app: SwiftUI and AppKit,
real menus with shortcuts, standard windows, keyboard access, VoiceOver, Light and Dark, Increase Contrast,
Reduce Motion and a larger-text setting.

Code: `App/Sources/Design/DesignSystem.swift` (tokens), `Glyphs.swift` (the glyph set), `Components.swift`
(controls, markers, readouts, contour art). Views never use literal colours, fonts or sizes.

## Idea: a trail map

Each connection is a place on a topographic map card. The card carries fine contour lines generated from the
connection's ID (so every connection has its own terrain), the connection's name and address, a trail marker for
its state, and an elevation-style readout for space. The palette is taken from the app icon: paper, sage contour
bands, forest ink and a rust trail.

Owner decision, 13 Nov 2026: each app in this batch has its own non-Liquid-Glass look. This is Mountwell's.
Not yet reviewed by the owner (the 13 Nov run doesn't wait for design approval); screenshots are in
`docs/design-review/`.

## App icon

`script/make-icon.swift` draws it from vector geometry and writes `App/Resources/AppIcon.icon` (light, dark and
tinted, 1024 px, full bleed; macOS applies the shape) and the SVG masters in `Design/`. A hill as six
hypsometric contour bands with fine intermediate contours, a dashed rust trail climbing from the lower left, and a
summit marker (rust disc in a paper ring). Run `swift script/make-icon.swift` after changing it.

## Colour (by role)

Every colour has a light, dark and increased-contrast value (`DS.Tone`), resolved from the view's appearance.

| Role | Token | Light | Dark | Light HC | Dark HC |
|---|---|---|---|---|---|
| Window background | `canvas` | #EFEBE0 | #161A17 | #F4F1E8 | #0E110F |
| Cards | `surface` | #F9F7F1 | #1F2520 | #FFFFFF | #1A1F1B |
| Selected card, fields, secondary buttons | `surfaceRaised` | #FFFFFF | #262D27 | #FFFFFF | #222923 |
| Wells, segmented track, pressed | `sunken` | #E5E1D5 | #121613 | #E0DBCD | #0B0D0C |
| Card edges, dividers | `hairline` | #D6D1C3 | #323A33 | #8A8577 | #6C786D |
| Field and button outlines | `controlStroke` | #857F70 | #7C8A7D | #5C574B | #A3B2A4 |
| Focus ring | `focus` | #2F6B47 | #8CC79B | #1F4F33 | #B5E3C0 |
| Primary text | `ink` | #1D2620 | #ECEFE8 | #0B110D | #FFFFFF |
| Secondary text | `inkSecondary` | #4B564D | #B3BDB0 | #2F3831 | #D6DED3 |
| Notes, placeholders | `inkTertiary` | #5F665C | #95A092 | #40463E | #BCC6B8 |
| Primary button fill, selection | `forest` | #355A40 | #8DBB92 | #24432E | #AEDBB2 |
| Text on `forest` | `onForest` | #F9F7F1 | #10170F | #FFFFFF | #000000 |
| Emphasis (the trail) | `trail` | #9E4A20 | #E58A55 | #7E3714 | #F4A877 |
| Kind badge wash | `sage` | #C6D2BC | #384538 | | |
| Contour lines | `contour` | #587658 | #9DB596 | | |
| Error card | `blockedWash` | #F6E3DC | #3A211C | | |
| Notice card | `workingWash` | #F4EAD2 | #342A16 | | |

### Trail markers (status)

Status has a colour and its own shape, so colour is never the only signal (and VoiceOver reads the state).

| State | Meaning | Shape | Light | Dark |
|---|---|---|---|---|
| `clear` | Up to date | filled disc | #2D6E43 | #74C58E |
| `working` | Syncing | diamond | #8A5A00 | #E2B451 |
| `blocked` | Needs attention | rounded square with a bar | #A8321F | #F08A73 |
| `paused` | Paused | two bars | #5E625A | #A6ABA0 |

### Measured contrast (WCAG 2.2)

Text needs 4.5:1; outlines, focus rings and markers need 3:1. Measured on every surface the token can sit on,
in all four modes. The same table is enforced by `Tests/MountwellAppTests/DesignTokenTests.swift`.

| Token | Mode | canvas | surface | raised | sunken | Need |
|---|---|---|---|---|---|---|
| ink | Light | 13.06 | 14.52 | 15.55 | 11.90 | 4.5 |
| ink | Dark | 15.14 | 13.45 | 12.16 | 15.72 | 4.5 |
| ink | Light HC | 16.90 | 19.09 | 19.09 | 13.80 | 4.5 |
| ink | Dark HC | 18.99 | 16.72 | 14.90 | 19.50 | 4.5 |
| inkSecondary | Light | 6.44 | 7.16 | 7.67 | 5.87 | 4.5 |
| inkSecondary | Dark | 9.06 | 8.05 | 7.28 | 9.41 | 4.5 |
| inkSecondary | Light HC | 10.74 | 12.13 | 12.13 | 8.77 | 4.5 |
| inkSecondary | Dark HC | 13.79 | 12.14 | 10.82 | 14.16 | 4.5 |
| inkTertiary | Light | 4.98 | 5.53 | 5.93 | 4.54 | 4.5 |
| inkTertiary | Dark | 6.47 | 5.75 | 5.19 | 6.71 | 4.5 |
| inkTertiary | Light HC | 8.59 | 9.71 | 9.71 | 7.02 | 4.5 |
| inkTertiary | Dark HC | 10.77 | 9.48 | 8.45 | 11.06 | 4.5 |
| trail | Light | 5.10 | 5.67 | 6.08 | 4.65 | 4.5 |
| trail | Dark | 6.78 | 6.03 | 5.45 | 7.04 | 4.5 |
| clear | Light | 5.15 | 5.73 | 6.13 | 4.69 | 4.5 |
| clear | Dark | 8.47 | 7.53 | 6.81 | 8.80 | 4.5 |
| working | Light | 4.98 | 5.53 | 5.93 | 4.53 | 4.5 |
| working | Dark | 9.11 | 8.10 | 7.32 | 9.46 | 4.5 |
| blocked | Light | 5.61 | 6.24 | 6.69 | 5.11 | 4.5 |
| blocked | Dark | 7.19 | 6.39 | 5.78 | 7.47 | 4.5 |
| paused | Light | 5.23 | 5.82 | 6.23 | 4.77 | 4.5 |
| paused | Dark | 7.50 | 6.66 | 6.02 | 7.79 | 4.5 |
| controlStroke | Light | 3.35 | 3.72 | 3.99 | 3.05 | 3 |
| controlStroke | Dark | 4.85 | 4.31 | 3.89 | 5.03 | 3 |
| controlStroke | Light HC | 6.37 | 7.19 | 7.19 | 5.20 | 3 |
| controlStroke | Dark HC | 8.56 | 7.53 | 6.71 | 8.78 | 3 |
| focus | Light | 5.32 | 5.91 | 6.33 | 4.85 | 3 |
| focus | Dark | 9.01 | 8.01 | 7.23 | 9.36 | 3 |
| forest | Light | 6.56 | 7.29 | 7.81 | 5.98 | 3 |
| forest | Dark | 8.09 | 7.19 | 6.49 | 8.40 | 3 |

Increased-contrast rows for the status and trail colours are all above 6.2:1. Other pairs: `onForest` on
`forest` 7.29 (light), 8.39 (dark); `ink` on `blockedWash` 12.54 / 12.78; `inkSecondary` on `workingWash`
6.41 / 7.27. The decorative contour lines carry no information and are exempt.

## Type

One bundled typeface: **Manrope** (variable, SIL OFL 1.1, from the Google Fonts repository;
`App/Resources/Fonts/Manrope-Variable.ttf`, licence beside it). It's registered for the process at first use
(`CTFontManagerRegisterFontsForURL`), and each style uses the named instance nearest its weight, which renders
identically in SwiftUI, AppKit and offscreen snapshots. Numbers in readouts and captions use tabular figures.
User content (file names) is shown in the interface face; Mountwell shows no document content.

| Style | Size | Instance | Tracking | Use |
|---|---|---|---|---|
| display | 24 | Bold | -0.3 | Window title, connection name in detail |
| title | 17 | Bold | 0 | Sheet titles, empty state |
| headline | 14 | SemiBold | 0 | Card names, section leads |
| body | 13 | Medium | 0 | Body text, fields |
| bodyStrong | 13 | SemiBold | 0 | Buttons, row names |
| callout | 12 | Medium | 0 | Addresses, secondary lines |
| caption | 11 | Medium, tabular | 0 | Status lines, sizes |
| label | 11 | SemiBold | +0.4 | Field and section labels (sentence case) |
| readout | 22 | Bold, tabular | -0.4 | Elevation readout value |
| readoutUnit | 11 | SemiBold, tabular | 0 | Readout unit |

Larger text: Settings › Text size scales every style by 1.0, 1.15 or 1.3 (`mwTextScale`), in the window, the
menu bar panel and Settings.

## Spacing, radii, sizes

- Spacing: 2, 4, 8, 12, 16, 20, 28, 40 (`DS.Space.xxs…xxxl`).
- Radii: controls 8, cards 14, panels and the map header 18, markers 3. All continuous corners.
- Controls 30 high (24 compact). Glyphs 14 on a 16-unit grid. Hairlines 1, focus rings 2.
- Window: default 960 × 640, smallest 760 × 520. Card list 330 wide. Menu panel 340 wide.

## Motion

`quick` (ease-out 0.14 s) for presses, switches and hovers; `standard` (spring 0.32, damping 0.86) reserved for
larger changes. `mwAnimation` drops every animation when Reduce Motion is on. Nothing in Mountwell moves on its
own except progress bars, which show measured progress.

## Glyphs

`Glyphs.swift`: plus, gear, pause, play, retry, finder (folder with arrow), trash, pin and pinOff (download tray),
pencil, close, chevrons, warning, check, bucket (S3), key (SFTP), globe (WebDAV), arrows up and down, peak (the
menu bar mark), dots, info, list. One 1.5-unit stroke, round caps and joins, on a 16-unit box (a test checks they
stay inside it). The menu bar mark is a template image (peak over a base line), with a dot when a connection
needs attention.

## Components

- **Buttons** (`MWButtonStyle`): primary (forest fill, `onForest` label), secondary (raised fill with an outline),
  quiet (no fill until hover), destructive (blocked-colour label). Disabled at 45 % opacity; a disabled control
  has a help tag saying why when the reason isn't obvious. In Increase Contrast every button gets an outline.
- **Text fields** (`MWTextField`): raised fill, 1 pt outline, 2 pt focus ring in `focus`. Placeholders in
  `inkTertiary`. Secure fields for secrets.
- **Switch** (`MWSwitchStyle`): 34 × 20 capsule, forest when on, with an On/Off VoiceOver value.
- **Segmented choice** (`MWSegmented`): sunken track, the selected option raised with an outline.
- **Trail card** (`TrailCard`): kind badge, name, address, marker and state line, "n GB here". Contours fade in
  from the right so they never sit under text. Selected: raised fill and a 2 pt forest edge.
- **Map header**: the detail's top card, with denser contours.
- **Elevation readout**: value and unit, a tick ruler, a caption.
- **Problem card**: warning glyph, plain explanation, what Mountwell is doing meanwhile, Try Again and
  Check Sign-in Details.
- **Progress bar**: 4 pt, working colour, with a percentage for VoiceOver.

## Surfaces and their states

| Surface | States designed |
|---|---|
| Connections window | empty (no connections), populated, working, error (with retry), paused, turned off in Finder, storage problem banner (damaged or newer file) |
| Menu bar panel | empty, populated with transfers, error explanation with retry, paused |
| Connection editor | S3, SFTP (password or key), WebDAV; checking; failed with the server's reason; first-contact host key confirmation with fingerprint |
| Settings | cache limit, refresh interval, open at login, text size, show the welcome again |
| Onboarding | three pages, through the MaclovingOnboarding template and its style hook |

The About window is the shared Macloving one (never restyled). Open panels, alerts (remove confirmation) and
system prompts stay the system's.

## Owner decisions

- 13 Nov 2026: own look per app, no Liquid Glass; build it without waiting for approval, review later.
- 13 Nov 2026 (brief): trail map, sage, stone and paper, Manrope.
