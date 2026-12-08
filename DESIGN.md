# Ties design library

This file describes how Ties looks and behaves today, read from the SwiftUI code in `Ties/` on
`main`. Anyone changing the UI should read it first and keep to it. The same tokens are in
`design/tokens.json`. Paths are relative to `Ties/` unless they say otherwise. Line numbers refer
to the commit this file was added in.

## Purpose and personality

A quiet research assistant for your address book. It reads what is already on your Mac and on the
public web, then answers "who do I know who can help with this?". The app is grey, careful and
honest: anything the AI produced carries a sparkle, and colour appears only to say how sure a match
is, or that something needs you.

Who it is for: someone with hundreds or thousands of contacts who wants to know what those people
do, and who cares where their data goes. It runs on macOS 15+, and everything stays on the Mac
unless the user picks a cloud AI with their own key.

## Tokens

### Colour

Ties ships no AccentColor asset, so the accent is the user's system accent. Every other colour is a
system colour with a fixed meaning. Hex values are the macOS 15 reference for designers (macOS 26
shifts some slightly). Never hard-code them.

| Token | SwiftUI | Light | Dark | Means | Used in |
|---|---|---|---|---|---|
| `accent` | `.tint` / `Color.accentColor` | user's accent (default `#007AFF`) | user's accent (default `#0A84FF`) | "this one", "you are here" | Current step dot, selected logo tile ring, lit relationship segments, Contacts hero before access, Sources hero, ask-mode score bar, matched words in a result's "why", closed privacy lock, prominent buttons |
| `accent.done` | `Color.accentColor.opacity(0.5)` | accent at 50% | accent at 50% | step already passed | `StepDots` behind the current step |
| `accent.wash` | `.tint.opacity(0.15)` | accent at 15% | accent at 15% | a researched skill | "Can help with" chips in the person detail |
| `match.sure` | `.green` | `#28CD41` | `#32D74B` | sure / done / ready | `ConfidencePill` "High" and "Chosen", granted Contacts icon and count, Done seal and "profiles" stat, profile-written check on Extract, finished-stage ticks, `SourceRow` "Ready", detected-provider dot on logo tiles |
| `match.unsure` | `.orange` | `#FF9500` | `#FF9F0A` | needs you | `ConfidencePill` "Unsure", Done "unsure" stat, `SourceRow` "Needs Full Disk Access" |
| `caution` | `.yellow` | `#FFCC00` | `#FFD60A` | something degraded | `SourceRow` collector error, scan notice icon |
| `caution.wash` | `.yellow.opacity(0.12)` | `#FFCC001F` | `#FFD60A1F` | | Scan notice banner background |
| `failure` | `.red` | `#FF3B30` | `#FF453A` | failed / conflicting | Error labels across the app (about 15), `EvidenceChip` conflict, update-check failure |
| `match.no` | `.gray` | `#8E8E93` | `#98989D` | rejected | `ConfidencePill` "No" |
| `status.wash` | `<status>.opacity(0.15)` | | | | `ConfidencePill` and `EvidenceChip` backgrounds |
| `text.primary` | `.primary` | `#000000` at 85% | `#FFFFFF` at 85% | | Names, values |
| `text.secondary` | `.secondary` | `#000000` at 50% | `#FFFFFF` at 55% | | Subtitles, captions, chips, footers. 68 uses, the app's main voice. |
| `text.tertiary` | `.tertiary` | `#000000` at 26% | `#FFFFFF` at 25% | | Upcoming step dots, app path on Sources |
| `fill.chip` | `.quaternary` | `#0000001A` | `#FFFFFF1A` | | Stage capsules, progress pills, count badge, lookup answer chips, skeleton placeholders |
| `fill.chip.soft` | `.quaternary.opacity(0.6)` | `#0000000F` | `#FFFFFF0F` | | `SparkleChip`, `KnownAsChips`, search expansion chips |
| `fill.well` | `.quaternary.opacity(0.4)` | `#0000000A` | `#FFFFFF0A` | | Notes editor and draft editor backgrounds |
| `avatar.monogram` | `LinearGradient(gray 65% → gray)`, white text | `#8E8E93A6` → `#8E8E93` | `#98989DA6` → `#98989D` | | `AvatarView` when there is no photo |

Rule kept everywhere today: **grey is the default, and colour is a verdict.** Chips, captions and
icons are `.secondary` unless they report a match status, a failure or the current position.

### Type

System font (SF Pro) throughout; SF Pro Rounded only for the Done stats.

| Token | SwiftUI | Used for |
|---|---|---|
| `display` | `.largeTitle.bold()` | "Ties" (Welcome), "All set" (Done) |
| `person.name` | `.title.bold()` | Name in the person detail header |
| `screen.title` | `.title2.weight(.semibold)` | "Choose your AI", the only wizard screen with a heading |
| `lead` | `.title3` | Welcome tagline, the one sentence on Contacts and Sources |
| `body` | `.body` | List row names, detail headline (occupation · company); `.body.weight(.medium)` for candidate names |
| `callout` | `.callout` | Explanations, contact channels, facts, summary, note and draft editors, errors in overlays; `.callout.weight(.medium)` for fact-group titles |
| `sheet.title` | `.headline` | "Which one is {name}?", "Tavily needs a key" |
| `caption` | `.caption` | Row subtitles, chips, footers, relationship row, "Sources: …", time left |
| `caption.small` | `.caption2` | `EvidenceChip`, stage capsules, engine hint; `.caption2.bold()` for `ConfidencePill` and the candidate count badge; `.caption2.monospaced()` for the app path |
| `stat` | `.system(size: 30, weight: .semibold, design: .rounded)` + `.monospacedDigit()` | Done screen counts |
| `tile.name` | `.system(size: 9)` | Provider and lookup tile names (see Gaps) |
| `monogram` | `.caption.bold()`, white | Avatar initials, at every avatar size (see Gaps) |
| `numeric` | `.monospacedDigit()` | Every live count and clock |

Symbol and image sizes: app icon 96 (Welcome), hero symbols 64 (Contacts, Done) and 52 (Sources),
logo 40 in an 84 tile, fallback symbols 26 (tiles) and 21 (sources), source app icons 28. Avatars
are 32 in lists, 40 in the candidate picker and 96 in the detail header.

### Spacing

The scale in use is 2, 4, 6, 8, 10, 12, 16, 20, 24, 40. The common ones are 6, 8, 12 and 10.

| Token | Value | Where |
|---|---|---|
| `screen.hero` | 40 pt | Wizard screens with a centred subject (Welcome, Contacts, Done; Sources and AI use 40 horizontal) |
| `screen.list` | 20 pt horizontal, 24 pt top | Wizard list screens (Select, Research, Review, Extract) |
| `detail` | 20 pt | Person detail content; settings tabs that aren't forms |
| `sheet` | 20 pt content, 16 pt footer | Edit sheet, candidate picker, key sheet |
| `popover` | 16 pt | Draft popover; 14 pt for the sources popover |
| `bar` | 12 pt horizontal, 8 pt vertical (20 × 10 in the detail) | Bottom bars on `.bar` |
| `row.height` | 44 pt | `ContactListView` rows |
| `row.gap` | 10 pt | Avatar to text in rows |
| `stack.section` | 16 pt | Between header, actions and sections in the detail |
| `chip` | 7 × 3 pt (most), 8 × 3 (`ConfidencePill`, expansion and lookup chips), 9 × 4 (skills), 6 × 2 (count badge) | See Gaps |
| `pill.progress` | 10 × 4 pt | Spinner pills in the detail bar, Review footer and Settings › Sources |
| `tile` | 84 × 84 pt, 12 pt grid gap | Logo tiles |

### Radii

| Token | Value | Where |
|---|---|---|
| `tile` | 16 pt | `LogoTile`, `LookupTile` |
| `card` | 12 pt | Sources list on the wizard's Sources step |
| `overlay` | 8 pt | Main window error overlay |
| `well` | 6 pt | Notice banner, note and draft editors, skeleton placeholders |
| `capsule` | Capsule | Every chip, pill and action button (`.clipShape(Capsule())` on bordered buttons) |
| `avatar` | Circle | `AvatarView`, candidate photos |
| `appIcon` | 22% of the plate | App icon |

### Materials and Liquid Glass

| Material | Where |
|---|---|
| `.regularMaterial` | The whole wizard window background (`WizardWindow.swift:36`); the main window error overlay |
| `.thinMaterial` | Logo and lookup tiles; the Sources list card |
| `.bar` | Bottom bars of the sidebar, people list and detail; the search expansion strip |

Liquid Glass: nothing calls `glassEffect`. On macOS 26 builds the system draws the
`NavigationSplitView` sidebar, the toolbar search field, segmented pickers and bordered buttons in
its own glass style. The project targets macOS 15, so any glass added later must sit behind
`if #available(macOS 26, *)`. It should go on the controls layer (bottom bars, action pills) and
never on content (rows, chips, the detail).

### Shadows

None in the UI. The only shadow is the inner shadow drawn into the app icon.

### Motion

One curve for everything: **`.snappy`** (about 40 uses). New motion uses `.snappy` too.

| Token | Value | Where |
|---|---|---|
| `curve` | `.snappy` | List changes, status changes, chips, progress, hover |
| `wizard.step` | `.transition(.push(from: direction))` + `.snappy` | Forward pushes from trailing, Back and jumps behind from leading |
| `appear` | `.opacity` transition | Banners, stage capsules, progress pills, answers, hints |
| `count` | `.contentTransition(.numericText())` | Done stats |
| `headline` | `.contentTransition(.opacity)` | Progress caption line |
| `success` | `.symbolEffect(.bounce)` | Contacts granted, Done seal |
| `welcome` | scale 0.6 → 1 | App icon on Welcome |
| `tile.selected` | scale 1.06 | Logo and lookup tiles |
| `dot.current` / `dot.hover` | scale 1.3 / 1.6 | `StepDots` |
| `debounce.ask` | 350 ms | Typing after `?` before the search runs |
| `debounce.note` | 500 ms | Note autosave |
| `tick` | 1 s | Elapsed and remaining clock (`TimelineView`) |

The 0.1 spec also asks for a `matchedGeometryEffect` photo from row to detail, and for a shimmer on
skeleton rows. Neither is built; see Gaps.

### Icons

**App icon** (`scripts/make-icon.swift`): a white plate fading to `#ECEEF2`, corner radius 22%,
inset 64 px on 1024, with a 3 px hairline at black 6%. On it sit two overlapping circles (the
tie), radius 24.5% of the plate, offset 62% of the radius, filled with one gradient from `#3478F6`
(top left) to `#8E5BF5` (bottom right). The overlap is lightened with white at 28%, and each circle
has an inner shadow (0, −10, blur 26, black 28%). No text.

**Provider logos**: 21 brand SVGs in `Resources/Assets.xcassets/ProviderLogos`, never recoloured
(see `Resources/LOGOS-LICENSE.md`). Fallbacks: `cpu` (llama.cpp), `desktopcomputer` (GPT4All),
`puzzlepiece.extension` (custom), `sparkles` (anything else).

**SF Symbols by meaning**:

| Meaning | Symbol |
|---|---|
| AI made this | `sparkle` (chips, smart lists header, expansion strip, judge button), `sparkle.bubble` (Draft), `sparkles` (Providers tab, extraction in progress) |
| Lists | All `person.2`, Researched `checkmark.seal`, Unsure `questionmark.circle`, Manual `pencil`, Reconnect `arrow.uturn.backward.circle`, smart lists one of 24 allowed symbols (`TiesCore/.../AISchemas.swift:36`), fallback `person.2` |
| Pick a different match | `person.crop.circle.badge.questionmark` |
| Actions | Message `message`, Call `phone`, FaceTime `video`, Mail `envelope`, Share `square.and.arrow.up` |
| Send a draft | `message.fill`, `bubble.left.and.bubble.right.fill` (WhatsApp), `envelope.fill` |
| Run control | `pause.circle`, `play.circle`, `xmark.circle` (stop) |
| Progress line | `magnifyingglass` searching, `doc.text.magnifyingglass` reading pages, `tray.full` collecting, `sparkles` extracting, `clock` waiting out a rate limit |
| Scan depth | `hare` Quick, `tortoise` Thorough |
| Sources | `checkmark.circle.fill` ready, `lock.fill` needs access, `minus.circle` unavailable, `exclamationmark.triangle.fill` error |
| Evidence | `envelope`, `phone`, `building.2`, `mappin`, `person`, `at`, `photo`, `exclamationmark.triangle` (conflict), `link.badge.plus`, `person.text.rectangle`, `signature`, `graduationcap` |
| Known as | `person.text.rectangle` (alias, honorific), `link` (verified by their own link) |
| Relationship | `heart.text.square`, then the channel's filled symbol |
| Facts | `link` to source, `questionmark.circle` not found in sources |
| Errors | `exclamationmark.triangle` (about 15 places), `externaldrive.badge.exclamationmark` (database) |
| Settings tabs | General `gearshape`, Providers `sparkles`, Research `magnifyingglass`, Sources `tray.full`, Lookup `antenna.radiowaves.left.and.right` |
| Wizard | Back `chevron.backward`, Cancel `xmark.circle`; Welcome row `person.2.crop.square.stack`, `magnifyingglass.circle`, `sparkle.magnifyingglass`; Contacts `person.crop.circle.badge.checkmark`; Sources `tray.full` |

## Components

Shared components live in `Ties/Components/`. Patterns that are re-implemented inside screens are
listed after them.

| Component | File | States |
|---|---|---|
| `PrimaryButton` | `Components/PrimaryButton.swift` | `.borderedProminent`, large, always the default action (Return). **Disabled** set by the caller. **Loading**: callers put a small `ProgressView` 28 pt to its trailing side (Contacts, AI). One per screen. |
| `ConfidencePill` | `Components/ConfidencePill.swift` | Reads candidate **status**, never the score: Chosen and High (green), Unsure (orange), No (grey). The score is the tooltip and the accessibility value. |
| `SparkleChip` | `Components/SparkleChip.swift` | `sparkle` + the AI's reason, one line, soft fill. A label, never a control. |
| `EvidenceChip` | `Components/EvidenceChip.swift` | Icon per evidence kind, `.secondary` at 15%; **conflict** is the only red one. |
| `KnownAsChips` | `Components/KnownAsChips.swift` | Honorifics first, then aliases, capped at `limit` (3 in the detail, 2 in Review), then a text-less `link` chip. **Empty**: draws nothing at all. |
| `AvatarView` | `Components/AvatarView.swift` | **Photo**: clipped circle. **No photo**: initials (first and last word) in white on a grey gradient; "?" with no name. Hidden from VoiceOver. |
| `StepDots` | `Components/StepDots.swift` | 6 pt dots in a 14 × 18 target. **current**: tint, ×1.3; **done**: accent 50%; **upcoming**: tertiary; **hover**: ×1.6 with the step name as tooltip; **pressed**: jumps to that step. |
| `SourceRow` | `Components/SourceRow.swift` | App icon (or symbol), name, status glyph, switch. **ready**, **needs access**, **unavailable** (row at 0.55 opacity, disabled), **error** (message in the tooltip). |
| `RelationshipRow` | `Components/RelationshipRow.swift` | "Talked 3 weeks ago", channel symbol, five-segment strength bar (thresholds 0, 1, 5, 20, 100). **Empty**: "No messages yet". |
| `LogoTile` | `Components/LogoTile.swift` | 84 pt square on `.thinMaterial`, radius 16. **default**: logo only; **hover**: name fades in; **selected**: 2 pt tint ring, ×1.06, name shown; **detected**: green 8 pt dot top-trailing; **no asset**: fallback symbol. |
| `ProviderGrid` / `ProviderFields` | `Components/ProviderPicker.swift` | One grid row per tier (on device, free cloud, CLI, local, paid cloud, custom), dividers between them. Fields write as you type: API key (+ "Get a key" link) for cloud, Base URL + Model for local and custom, nothing for CLI and on-device. |
| `SearchBackendPicker`, `SearchBackendKeySheet`, `KeyField` | `Components/SearchBackendPicker.swift` | DuckDuckGo, Tavily, Exa. Choosing a keyed engine without a key opens the sheet first. The sheet's "Use Tavily" is **disabled** until a key exists. `KeyField` writes to the Keychain as you type and commits on Return or blur. |
| `ScanModePicker` | `Components/ScanModePicker.swift` | Segmented, icon-only: hare (Quick) and tortoise (Thorough), with tooltips that spell out the numbers. |
| `ContactListView` | `Components/ContactListView.swift` | Letter sections, 44 pt rows, 32 pt avatar, name, optional subtitle and trailing view. Three modes: **multi-select** (checkbox, whole row toggles), **single-select** (system highlight, arrow keys), **read-only**. Filters by name or phone digits. |
| `ProgressCaptionView` | `Components/ProgressCaptionView.swift` | Bar + pause/resume + stop; notice banner; one-line headline with icon; stage capsules (green ticks, spinner on the live one); "12:34 left · 2:10 elapsed" and "143 of 312". **paused**: clock stops; **starting**: "Starting…"; **estimating**: "estimating…" until two people are done; **finished**: no countdown. |

Patterns re-implemented in place (candidates to extract; see Gaps):

| Pattern | Where | Look |
|---|---|---|
| Action pill | `Main/PersonDetailView.swift:200`, `Main/DraftPopover.swift:76` | `.bordered` + `Capsule` clip, label with symbol. **Disabled** when no number or address, with tooltip. **Control-click** lists every number. |
| Progress pill | `Main/PersonDetailView.swift:436`, `Onboarding/ReviewView.swift:114`, `Main/SourcesSettingsView.swift:83` | Small spinner or bar + caption text on `.quaternary` capsule, 10 × 4 |
| Error label | about 15 places | `Label(message, systemImage: "exclamationmark.triangle")` in red, at callout, caption or body size |
| Skeleton | `Onboarding/ScanView.swift:230` (52 × 18), `Onboarding/ExtractView.swift:128` (88 × 18) | `.quaternary` rounded rect, radius 6, `.redacted(.placeholder)`, static |
| `LookupTile` | `Main/LookupSettingsView.swift:333` | A private copy of `LogoTile`, with the green dot meaning "has a key" |
| `FlowLayout` | `Main/PersonDetailView.swift:550` | Wrapping row for "Can help with" chips, 6 pt gaps |
| Empty and failed states | `ContentUnavailableView` | "Nobody here yet" + "Set up Ties…", "Select a person", "Search failed", `.search`, "Nothing found", "Nothing researched yet", "Nothing to extract", "Ties can't open its database" + "Show in Finder" |

## Layout patterns

- **Root**: one `WindowGroup` that shows one of three things. If the database is unavailable, a
  `ContentUnavailableView` (min 520 × 360). If setup is unfinished, the wizard. Otherwise the main
  window.
- **Wizard**: fixed 720 × 520 on `.regularMaterial`. Content fills the window, and a bottom bar
  holds `StepDots` (centred) with ✕ Cancel (only when re-entered from the app) and ‹ Back on the
  leading side. Nine steps: Welcome, Contacts, Sources, Select, Research, AI, Review, Extract,
  Done. There is one `PrimaryButton` per screen, centred at the bottom of the content, and Return
  always advances. Back is hidden on Welcome, Research, AI, Extract and Done.
- **Main window**: `NavigationSplitView` with three columns, default 1000 × 640, min 900 × 560.
  - Sidebar: 170 / 190 / 260 pt, holding the fixed lists, then "Smart lists" with a refresh button
    in its header, then a gear for Settings in a `.bar` at the bottom.
  - List column: min 280, ideal 340, with the one search field in the toolbar ("Search or ask…").
    The title is the list name and the subtitle "N people". Expansion chips sit under the field,
    and a bottom bar holds + New Person and the match count.
  - Detail: a scroll view with 20 pt padding. Header (96 pt avatar, name, headline, known-as chips,
    relationship row, confidence pill and sources), then action pills, then the `GroupBox`es
    "Contacts", "Researched" and "Yours", then a `.bar` with errors, the refresh pill, Refresh and
    Edit.
- **Sheets**: Edit Person (grouped `Form`, min 480 × 560, Cancel and Save footer), candidate picker
  (min 560 × 420, "None of these" leading, Cancel trailing, Choose per row), search key (380 wide).
- **Popovers**: Draft (380 wide, arrow on the bottom edge), sources per Review row (320 wide, max
  320 tall).
- **Settings**: `TabView` 600 × 480 with General, Providers, Research, Sources and Lookup. Grouped
  forms; explanations go in section footers in caption secondary.
- **Menus**: File › New Person… (⌘N); Research › Refresh Selected (⌘R), Add More Contacts…. A
  context menu on action pills lists every number or address.
- **Confirmation**: "Delete everything?" is the only `confirmationDialog`, with the destructive
  button repeated.

## Copy rules

Tone: plain, warm, exact. One sentence, said the way a person would say it. Privacy is stated
precisely, never vaguely. The app says what it is doing right now and to whom.

Real strings:

- "Find who you know that can help." (Welcome)
- "Ties reads your contacts to build profiles you can search." (Contacts)
- "Your Mac already knows who these people are." (Sources)
- "Researching {name}…", "Reading {name}'s pages…", "Searching {stage} for {name}…", "Waiting
  for DuckDuckGo to let us back in…", "12:34 left · 2:10 elapsed"
- "Check what was found, then pick who to write up." (Review)
- "Which one is {name}?" / "Pick the profile that matches, or say none of them do."
- "Nothing is sent. The app opens with the draft in it." (Draft)
- "Your own notes. Saved as you type, and searched along with the research."
- "Paste your Tavily API key. It is kept in this Mac's Keychain and is only ever sent to Tavily."
- "Talked {3 weeks ago}", "No messages yet", "People you haven't talked to in three months"
- "Couldn't start the AI. That API key was rejected." with the button "Choose a different AI";
  "{name} isn't installed on this Mac."
- "Every person, profile, note, researched page, cached download and saved API key is removed from
  this Mac. This can't be undone."

Rules:

- **Use**: people, contacts (for the address book), research, profile, match, unsure, sources,
  smart lists, AI (not "model" or "LLM" outside the Model field), this Mac, write up, draft.
- **Avoid**: user, scrape, crawl, LLM, "powered by", exclamation marks. "Sync" is kept for one thing
  only: the import from Contacts ("The next sync with Contacts replaces these").
- Anything the AI produced gets a `sparkle` and is worded as a suggestion ("AI pick: …"), never a
  decision.
- In-progress text ends in "…". Buttons that open more UI end in "…" ("Export JSON…", "Set up
  Ties…").
- Name the person in progress text and tooltips ("Draft a message to {name}"), not "this contact".
- Errors say what happened in one sentence, and the way out is a button next to it ("Couldn't start
  the AI. That API key was rejected." + "Choose a different AI").
- No subtitles under list rows that explain the row. `SourceRow` deliberately has none.
- Capitalisation is mixed today (see Gaps). The target is Title Case for buttons and menu items,
  and sentence case for toggles, labels and sentences.

### Arabic and RTL

Ties is English-only today: there is no String Catalog, and many strings are built by
interpolation. The data, though, is often Arabic: names, honorifics, messages. Rules:

- **Layout mirrors already.** Stacks use leading and trailing; Back is `chevron.backward`; the
  wizard pushes from `.trailing` and `.leading`; `FlowLayout` is a SwiftUI `Layout`, which mirrors
  by default. Keep it that way: never use `.left`, `.right`, `chevron.left` or `chevron.right`.
- **Honorifics**: Arabic forms (دكتور, مهندس, …) fold to canonical ids and show as "Dr", "Eng".
  In an Arabic UI, show the Arabic form (د., م.) from the same id.
- **Names**: Arabic names get their own letter sections, sorted after Latin by code point, with
  "#" last. Avatar initials take the first letter of the first and last words, which works for
  Arabic. Keep `.textSelection` on names.
- **Numbers and dates**: use formatters (`Text(value, format: .number)`,
  `RelativeDateTimeFormatter`), as Done and `RelationshipRow` already do. Interpolated counts
  ("143 of 312", "N people", "Research 312") must move to formatted, pluralised strings when
  localised.
- **Phone numbers, emails, URLs, API keys and paths** stay left to right. Wrap them in Unicode
  isolates (U+2066 … U+2069) inside Arabic sentences.
- **Search**: highlighting splits on whitespace and punctuation, which works for Arabic, but the
  stop-word list is English only. Add Arabic stop words when the UI is localised.
- **Mixed-script chips** (an Arabic alias in an English UI) get their direction from their own
  text; don't force alignment on them.

## Accessibility

What is already done well:

- Every icon-only button has an `accessibilityLabel` and a `.help` tooltip (41 labels): pause,
  stop, settings, new person, refresh, pick a different match, remove term, open source, back,
  cancel.
- `ConfidencePill` reads "Confidence: Unsure" with the score as its value.
- `StepDots` reads "Review, step 7 of 9".
- Selected tiles add `.isSelected`, and detected ones add the value "Ready on this Mac".
- Avatars are hidden because the name is always beside them. Chips combine into one element with
  the full sentence ("Known as {alias}").
- Colour is never the only signal for a verdict: pills carry a word, sources carry a glyph shape
  and a tooltip, the strength bar has a label.
- Keyboard: Return is always the primary action. ⌘N, ⌘R, Esc to skip setup, arrow keys in the
  people list.

What is missing (details in Gaps):

- Nothing reads Reduce Motion: push transitions, bounces and scale-ins always run.
- Tile names are 9 pt and appear only on hover or selection.
- Avatar initials are caption size even at 96 pt.
- Two Esc buttons can share a window.
- The green "detected" dot is a colour-only signal for sighted users.

## Gaps

Each gap comes with a suggested fix. This branch changes no code.

1. **The chip family has drifted.** Seven hand-made capsules use three fills (`.quaternary`,
   `.quaternary.opacity(0.6)`, a status colour at 15%), four paddings (6 × 2, 7 × 3, 8 × 3, 9 × 4)
   and two fonts (`.caption`, `.caption2`). They are in `SparkleChip`, `KnownAsChips`,
   `EvidenceChip`, `ConfidencePill`, the expansion chip (`PeopleListView.swift:93`), the stage
   capsule (`ProgressCaptionView.swift:175`), the lookup chip (`LookupSettingsView.swift:207`) and
   the skills chips in the detail.
   *Fix*: one `Chip(text, symbol:, role:)` with three roles: **neutral** (`fill.chip.soft`, caption,
   7 × 3), **verdict** (status colour at 15%, caption2 bold, 8 × 3) and **count** (`fill.chip`,
   caption2 bold, 6 × 2).
2. **Three greys doing one job.** Chip and pill backgrounds use `.quaternary` in some places and
   `.quaternary.opacity(0.6)` in others for the same kind of neutral chip. Text wells use a third,
   `.quaternary.opacity(0.4)`.
   *Fix*: keep two tokens, `fill.chip.soft` for chips and pills and `fill.well` for editors. Retire
   bare `.quaternary` as a chip fill.
3. **Two warning colours.** Orange means "needs you" (Unsure, needs Full Disk Access). Yellow means
   a collector failed or web search was switched off.
   *Fix*: orange for anything needing attention, including the scan notice banner, and red for a
   collector that failed. Drop yellow.
4. **Green dots on logo and lookup tiles** (`LogoTile.swift:44`, `LookupSettingsView.swift:366`)
   are status pips, and the same dot means "detected" in one grid and "has a key" in the other.
   *Fix*: show unavailable tiles at 0.55 opacity, the way `SourceRow` already shows an unavailable
   source, so a ready tile is simply the one at full strength. Order ready tiles first within their
   tier.
5. **Selection is a coloured edge.** Selected tiles get a 2 pt tint ring.
   *Fix*: a `.tint.opacity(0.15)` fill (the same wash as the skills chips) plus the existing 1.06
   scale and visible name. No stroke.
6. **`StepDots` are dots.** Where you are in setup can only be read by hovering.
   *Fix*: a row of the nine step names in caption, with the current one in `.primary` semibold and
   the others `.secondary`, still clickable. Or "Review · 7 of 9" with the dots dropped.
7. **`LookupTile` is a private copy of `LogoTile`**, without its truncation or padding.
   *Fix*: make `LogoTile` take a logo name, a display name, a fallback symbol and a `ready` flag,
   and use it in both grids.
8. **The progress pill is written three times** (detail bar, Review footer, Settings › Sources).
   *Fix*: `ProgressPill(text:, value:, onStop:)` in `Components/`.
9. **The error label is written about 15 times**, at three sizes, and the Lookup test result
   (`LookupSettingsView.swift:162`) is grey instead of red.
   *Fix*: `ErrorLabel(message)` (caption, red, triangle) for inline errors, and
   `ContentUnavailableView` when the error is the whole screen.
10. **One action, two icon weights.** Detail action pills use outline symbols (`message`,
    `envelope`). The Draft popover's send buttons and `RelationshipRow` use filled ones
    (`message.fill`, `envelope.fill`).
    *Fix*: outline for buttons, filled for status glyphs. Change the three send buttons to `message`,
    `bubble.left.and.bubble.right`, `envelope`.
11. **"Get a key" has two icons**: `arrow.up.right.square` in `ProviderFields`, `key` in Lookup.
    *Fix*: `arrow.up.right.square` in both, because the link leaves the app.
12. **`xmark.circle` means two things**, and the two can be on screen together. It stops a run
    (`ProgressCaptionView`) and it cancels setup (`WizardWindow`); after "Add More Contacts…", the
    Research screen shows both. On Welcome, "Skip setup" and the wizard's Cancel are both
    `.cancelAction`.
    *Fix*: `stop.circle` for stopping a run. One Esc target per window: when setup is re-entered,
    drop the shortcut from "Skip setup".
13. **"Stop researching" shows on Extract and Collect too** (`ProgressCaptionView.swift:71`).
    *Fix*: switch on `work`: "Stop researching", "Stop writing up", "Stop reading".
14. **Avatar initials don't scale.** `.caption.bold()` at 32, 40 and 96 pt.
    *Fix*: `.font(.system(size: size * 0.4, weight: .semibold, design: .rounded))`, the way Contacts
    draws them.
15. **9 pt tile names**, below the readable minimum, fixed in size, and only visible on hover.
    *Fix*: `.caption2`. Also show the name when the tile has keyboard focus.
16. **Spec features that were never built.** `matchedGeometryEffect` from row to detail, and a
    shimmer on skeleton rows. Comments in `ScanView` and `ExtractView` still say "shimmer", but the
    placeholders are static.
    *Fix*: build a shimmer behind Reduce Motion, or change the comments and the spec to "static
    placeholder". Drop the photo transition from the spec: across `NavigationSplitView` columns it
    adds motion without meaning.
17. **Capitalisation is mixed.** "Grant Access", "Show This Copy", "Delete Everything", "Select
    All" are Title Case. "Skip setup", "Review unsure", "Start searching", "Collect again" are
    sentence case. The same command is "Add More Contacts…" in the menu and "Add more contacts…" in
    Settings.
    *Fix*: Title Case for every button and menu item (the macOS convention, which the menus already
    follow), and sentence case for toggles, checkboxes and sentences.
18. **Machine-made copy.** Disabled pills say "No facetime details for {name}", "No mail details for {name}"
    (`PersonDetailView.swift:214`, `DraftPopover.swift:83`). Contact labels fall back to lower-case
    "phone", "email", "url".
    *Fix*: a sentence per action ("No phone number for {name}", "No email address for {name}"), and
    labels "Phone", "Email", "Website".
19. **Wizard screens open three different ways.** Welcome and Done have a large title. "Choose your
    AI" has a `title2` heading. Contacts and Sources have a `title3` sentence. Select, Research,
    Review and Extract have none (Review has a callout sentence in the header row).
    *Fix*: every step opens with one `title3` sentence. Hero steps centre it under their symbol;
    list steps put it on the leading side of the header row, where Review already has its sentence.
    Keep `largeTitle` for Welcome and Done only.
20. **`.tint` and `Color.accentColor` are mixed** (`StepDots`, privacy lock, ask-mode bar, highlighted
    words).
    *Fix*: `.tint` everywhere, so a `.tint()` set on a subtree recolours everything in it the same
    way.
21. **Nothing reads Reduce Motion.**
    *Fix*: read `accessibilityReduceMotion` in `WizardWindow` and swap `.push` for `.opacity`. Skip
    the bounce, the Welcome scale-in and the tile scale when it is on.
22. **Material on material.** Tiles and the Sources card use `.thinMaterial` on top of the wizard's
    `.regularMaterial`.
    *Fix*: on the wizard, use a plain fill (`fill.chip.soft`) for tiles and the Sources card. Keep
    materials for the one surface behind everything.
