# OpenClip Changelog

All notable user-facing changes to OpenClip.

---

## v1.14.0 - 2026-12-31

OpenClip 1.14.0 adds pagination animations for the popup bar and group sub-bars, loads the extension store from GitHub Pages, and fixes swipe and dismissal bugs.

### Popup and navigation
- The main bar and group sub-bars animate between pages and resize around their anchor (#430).
- Reduce Motion switches pagination to an opacity fade (#430).
- Swiping keeps the same relative position of the bar under the cursor when page widths change (#430).
- Diagonal trackpad swipes lock horizontally at a 1.15 ratio after 10 pt of travel (#430).
- Vertical scrolling over the main bar or a group sub-bar no longer closes the popup (#430).
- The command palette measures its height before opening, so it no longer flashes at bar height (#430).
- Mouse-away dismissal measures 80 pt from the visible card instead of the outer panel frame (#425).

### Extension store
- The store loads extensions from the static GitHub Pages catalog and verifies file checksums (#426).
- Clicking an extension opens an in-app details page with update status (#426).

### Fixes
- Settings and onboarding keep permission monitoring active (#429).
- `ActionEditorPage` keys its state by action ID (#429).
- AI builder retry tasks continue if the error view disappears (#429).
- Deleting a reloaded custom package removes its saved custom actions (#428).

---

## v1.13.3 - 2026-12-29

- Result previews now support RTL direction; code and diff blocks stay LTR (#422).
- Actions drag reordering has a floating snapshot, insertion line, hover-dwell grouping, and trackpad haptics (#421).
- The command palette labels Suggestions and Actions sections and uses a single primary footer action (#418, #419).
- The settings window is taller (#417).
- Release app bundles are smaller (#416).

---

## v1.13.2 - 2026-12-25

OpenClip 1.13.2 fixes transparent popups in Glass + Dark mode on macOS Tahoe 26.7.4 and includes reliability fixes.

### Fixes
- The popup bar and sub-bar render properly again in Glass + Dark mode on macOS Tahoe 26.7.4 (#414).
- Browser and link-router detection matches app identifiers without case sensitivity (#407).
- Selection capture fixes a missed active-app check (#412).
- Command-line AI tools and screen region capture handle cancellation and non-UTF-8 output without failing (#406, #408).

### Other
- Internal cleanup covers browser detection, accessibility timeouts, AI streaming, and extension trust checks.

---

## v1.13.1 - 2026-12-24

OpenClip 1.13.1 brings performance improvements along with fixes for selection, permissions, onboarding, and browser detection.

### Selection and actions
- Replace now pastes text with Command-V and restores the clipboard instead of trusting direct Accessibility writes (#405, #404).
- Floating overlay hit checks exclude transparent shadow rings so late triple-clicks reach the app underneath.
- Floating overlay hit checks exclude click-through windows.
- Whitespace-only copies settle after 80 ms instead of waiting for the full timeout.
- Background captures wait for an active background capture instead of returning busy.
- OpenClip classifies browsers through Launch Services and bundle metadata instead of a hardcoded list (#399).
- Selection normalization and HTML or RTF text extraction run off the main actor (#369).
- Content detection discards matches that cross scan boundaries (#370).
- Selection monitoring skips work while paused (#364).
- Selection monitoring throttles drag cursor probes (#364).
- Selection monitoring defers copy gates until a copy runs (#368).
- Selection logs record overlay bundle IDs, slow pasteboard types, and block reasons (#402).

### Permissions and onboarding
- macOS 27.3 builds use the System & App Protection Override label and manual-add steps (#402).
- Permission checks separate per-app scoped access from full all-apps access on macOS 27.3 (#402).
- Settings shows a pause banner with a minute countdown and a Resume button in General (#402).
- General Settings puts the macOS 27.3 permission instructions inside the info popover (#402).
- Rules lists Hotkey Only and Copy Only badges on app rows (#402).
- Onboarding removes the Try It sandbox step and now has 3 steps (#402).
- Onboarding uses native Liquid Glass capsule buttons on macOS 26 and newer (#402).
- Onboarding splits the Extensions step into two columns and adds a completion screen (#402).
- The permission recovery window matches onboarding sizing, uses capsule buttons, and shows numbered steps (#402).

### Popup and AI
- Result card command shortcuts are now layout-independent (#398).
- The popup bar reuses hosting views and caches layout snapshots (#374).
- The search palette caches its prewarm index and skips fixed-width measurements (#373).
- Action resolution shares the action context and caches builtin lookups (#366).
- Result card sizing and PDF preview checks are memoized (#371).
- AI CLI providers wait asynchronously and bound stdout and stderr pipe drains after a timeout (#384, #396).
- AI streaming trims layout and parsing work on the hot path (#372).
- Inline evaluation bounds prewarm waits without cancelling running evaluations (#365).
- Extension scanning streams package hashes and caches predicate runtimes (#367, #376).
- Rotating log file setup runs asynchronously (#392).
- OCR skips warm-up during active recognition (#391).

### Localization
- The app shares its 10-language roster with the extension catalog (#395).
- The roster covers German, Spanish, French, Italian, Japanese, Korean, Dutch, Brazilian Portuguese, Simplified Chinese, and Traditional Chinese.

### Contributors
- @Joaov41 fixed Replace when apps ignore direct Accessibility writes (#404, #405).

---

## v1.13.0 - 2026-12-21

OpenClip 1.13 adds swipe paging for the popup bar, complete localization in 19 languages, extension-level locale catalogs, and a dedicated Extension Updates popover. Selection handling now targets AX-focused non-activating panels, recognizes Cra Browser and the Codex desktop app, and runs through a locally vendored OpenSelection package with a tighter SDK boundary.

### Popup & Settings
- Swipe horizontally with two fingers over the main popup bar or group sub-bar to step one page per gesture; horizontal scrolling no longer dismisses the popup, while vertical scrolling still does.
- Keyboard navigation recovers off-Space action bars, delays Command shortcut hints so double-tap does not flash digits, and lets Escape exit inline word completions.
- Result card and command palette footer buttons are now capsule-shaped.
- Loading toasts and in-bar AI indicators honor Reduce Motion with static indicators instead of spinning or pulsing.
- Store and Actions pages gain an Extension Updates popover with per-extension **Update** buttons and an **Update All** action.

### Localization & Extensions
- OpenClip is now localized in 19 languages: Czech, Danish, German, Spanish, French, Italian, Japanese, Korean, Dutch, Polish, Brazilian Portuguese, Romanian, Russian, Slovak, Swedish, Turkish, Ukrainian, Simplified Chinese, and Traditional Chinese, including permission prompts.
- Extensions can ship per-language `locales/<bcp47>.json` catalogs for manifest strings, option choices, and scripts via `%key%` tokens and `openclip.t`.
- Extension icon updates now appear immediately after install or hot reload.
- Extension manifest validation, install/uninstall lifecycle, archive staging, symlink checks, and URL/JS handling were hardened.

### Selection & Actions
- Selections in AX-focused non-activating panels now target the focused panel instead of the underlying app.
- ChatGPT desktop's Codex/Electron build is classified correctly for selection capture and explicit copy.
- Cra Browser is recognized as a browser and opens new tabs through its AppleScript dictionary.
- Raster-image and RTFD selections are read more reliably while slow pasteboard types stay gated.
- Selection capture and replacement were migrated to a locally vendored OpenSelection package with a tightened public SDK surface.

### AI
- Anthropic streaming errors are now surfaced as an error card or toast instead of returning a partial answer.
- Refreshing local model lists keeps the selected model; a saved model omitted by the server stays selectable with a warning.
- CLI output no longer loses text when multibyte UTF-8 characters span pipe reads.

### Contributors
- **Giovanni (@Iconprojet)** — Italian translation contribution.
- **Mehdi Fanai (@mehdifanai)** — Anthropic streaming errors, local model discovery, CLI UTF-8 handling, and Reduce Motion loading indicators (#335, #337, #338, #340).
- **Hang (@bebound)** — fixing the extension documentation link (#331).

---

## v1.12.0 - 2026-12-09

OpenClip 1.12 focuses on the popup: a new default Frosted theme, native Liquid Glass on macOS 26, keyboard navigation, a two-card command palette, and a refreshed onboarding flow. Extensions gain icon/title display modes and safer trust handling, and AI presets move off retired models.

### Popup & Appearance
- Frosted is now the default popup theme on every macOS version; native Liquid Glass (`NSGlassEffectView`) returns as the opt-in **Glass** theme on macOS 26, with legibility fixes for key-window and Clear/Tinted modes.
- The appearance swatch uses a procedural Blue Distortion backdrop instead of reading the desktop wallpaper, and Classic/Frosted surfaces share the glass border.
- Result card and command palette scrolling use a gradual vertical edge dissolve instead of the macOS 26 blur shelf.
- **Popup Scale** now also scales the command palette and result card, and the smallest scale levels are raised.

### Keyboard & Command Palette
- Double-tap a configured modifier (⌥ Option, ⌘ Command, ⌃ Control, or ⇧ Shift) to summon and keyboard-focus the bar; arrows, Tab, Return, and Escape navigate it.
- `⌘1…⌘9` executes bar and sub-bar actions; hints stay hidden until Command is held, and pages and sub-bars follow focus.
- The command palette is now a detached search pill plus a results card, with `⌘1…⌘9` hints shown only while Command is held.
- Fixed focus, tooltips, and sub-bar sync across page changes, and double-tap triggers no longer cancel their own synthetic copy keystroke.

### Updates, Rules & Settings
- Scheduled update checks no longer open Sparkle automatically; About exposes **Automatically Check for Updates**, and installs that had notifications off stop checking.
- Added a global **Browser** preference (Auto, System Default, or a specific browser/link router) for `http`/`https` links.
- Website rules gain **Hotkey Only** alongside **Disabled**, per site or section; explicit triggers keep working where automatic popups are suppressed.

### Extensions
- Package, group, and action manifests can set **Show as** icon, title, or both, with per-action overrides in Preferences.
- Install, reinstall, and update gating is stricter: store installs confirm first, stale disabled/trust records are cleared on reinstall, and revoked extensions stay revoked across updates.
- Fingerprint-scheme upgrades now re-record unchanged trusted packages instead of reporting them as modified (#328).

### Onboarding & Selection
- Onboarding has an animated Welcome hero, a real-cursor Try It sandbox, and a completion card.
- Selection monitoring gates cheap checks before system probes, cutting main-thread work on every click.
- Clicking a floating toast copies its message.

### AI & CLI
- OpenAI `gpt-5` family presets move to their replacements before the December 11 shutdown; retired Groq, DeepSeek, and Together models are updated, and unlisted preset models warn before a live fetch.
- Plain-text CLI output preserves blank lines, so OpenCode and other presets keep paragraph structure.

### Contributors
- **@romaaurora787** — retargeting retired OpenAI model presets and the unlisted-model warning (#316).

---

## v1.11.0 - 2026-11-30

OpenClip 1.11 adds per-website and per-section disabling rules, a dark app icon variant, native system-selection OCR, and macOS 27 compatibility, alongside selection, popup, AI settings, and security fixes.

### Website Rules
- Disable OpenClip by website host or path section (including wildcards and ports) from the menu bar's **Disable on &lt;Site&gt;** / **Disable on &lt;Page&gt;** items or **Settings > App Rules**.
- Hotkey triggers continue to work on blocked websites while automatic popup triggers stay suppressed.

### Selection, OCR & Actions
- Capture Text (OCR) now uses macOS's native system selection UI, pre-warms Vision off the main actor, and drops the redundant OCR success toast.
- Non-I-beam web selections, drags whose line box sits just outside the gesture, and text replacement in keyboard-copy editors are handled reliably.
- Browser document URL and OCR region selection run off the main actor; cancelled presses and pasteboard read denials are respected without triggering spurious pasteboard reads or copies.
- Action eligibility no longer promotes destination-only gates (such as `requiresPasteTarget`) into contextual suggestions.
- Firefox private-window searches open reliably through LaunchServices.

### Popup, Settings & Appearance
- Added a dark app icon variant and the missing 3x menu bar icon rendition.
- Reorganized Settings: contextual controls and Suggested Actions live in the Actions toolbar (splitting Actions by contextual eligibility), Suggestions moved back to Customize, and the command palette icon toggle moved to App.
- Improved popup card anchoring, hover pill label centering, cursor handback when the bar appears under the pointer, Space recovery, and neighbor hover dwell before dismissing group sub-bars.
- Settings search and save feedback now work reliably across all translations.

### AI & CLI Providers
- Custom API endpoints are stored per cloud provider, and switching providers no longer clears cached models or triggers a redundant fetch.
- Improved Antigravity CLI login/auth path resolution, Codex detection and config parsing, and `mise`/`asdf` shim support.

### Extensions & Security
- Hardened extension source allowlists, 2-hop GitHub release asset redirects, and runtime execution bounds.

### macOS 27 & Fixes
- Updated menu item image visibility, privacy pane naming (`Device Control and Data Access`), and window/Quick Look focus handling for macOS 27.
- Improved overlay window hit-testing and AX self-hit avoidance across Spaces.
- Updated `OpenSelection` to `2.16.9`.

### Contributors
- **@awwcmon** (`@qing`) — Antigravity CLI login/auth path resolution, `mise`/`asdf` shim support, and Codex config parsing (#258, #279).
- **@md786-dotcom** — resetting ad-hoc Accessibility grants on dev build changes and surfacing reset failures (#285).

---

## v1.10.0 - 2026-11-15

OpenClip 1.10 adds five more AI providers, Markdown answers in the result card, typed inline results and visibility predicates for extensions, and a one-time support window. Paste and cut now check that the target accepts text, and OpenClip starts disabled in VMs, remote desktops, emulators, and canvas-first apps.

### AI
- Mistral, xAI, Cerebras, Together AI, and Fireworks join the cloud providers. Settings and the per-action model picker get a search field.
- CLI presets are current: standalone Copilot, Gemini CLI, and Cursor Agent. The selected CLI shows **Ready** with its version, **Sign in needed**, or **Not installed**, with a copyable install or sign-in command. Model lists come from the CLI when it exposes them.
- AI answer cards render Markdown once the answer settles; Copy, Paste, and drag still use the original Markdown source.
- AI prompts keep replacement tasks plain and let explanatory answers use Markdown that fits the card. Remote images are not loaded into cards.

### Extensions
- Typed inline results: synchronous inline actions can return text or a canonical color. Colors render as a swatch card with Copy (hex) and Save.
- `displayOnly` rows stay visible and searchable but never execute, deliver, or bind to a hotkey.
- Text results can declare `presentation`: `plain`, `markdown`, `code`, or `diff`, at package, action, or result level.
- `requirements.predicate` adds a package-local JavaScript visibility check. `contextual` overrides automatic contextual promotion.
- Selected-text language is available to shell, custom, and JavaScript actions as `OPENCLIP_TEXT_LANGUAGE` and `openclip.textLanguage`.
- Typed inline values, colors, and `displayOnly` require `minOpenClipVersion: "1.10.0"` in the manifest.

### Selection & Actions
- Cut requires a confirmed editable selection. Read-only text no longer offers it.
- Text paste checks that the target accepts text insertion; if it does not, the result is copied instead. File and image payloads still use the app's Paste command, and `denyPaste` rules force text to copy.
- Automatic copy waits for an I-beam text cue, so a drag or double-click on a scrollbar, image, video, or window chrome no longer sends a stray ⌘C.
- ChatGPT desktop selections show the popup again, including the renamed Codex/Electron build.
- A stale system screenshot overlay no longer blocks copy for the rest of the session.
- Double-click selections show the popup without waiting out a possible third click.
- Smart Cut keeps macOS's space handling.
- Pages now reads selections through keyboard copy, avoiding its AX text engine.
- Define shows dictionary definitions with readable structure instead of one flat block.
- Formatting shortcuts that use punctuation, such as Strikethrough's ⌘⇧- and ⌘⌃-, are now delivered.
- Word Completion can suggest only for misspelled words and can appear as a contextual action instead of the inline row.

### App Rules & Support
- VMs and remote desktop clients are disabled by default: Parallels, VMware, UTM, VirtualBox, Microsoft Remote Desktop, Citrix, Amazon WorkSpaces, Screen Sharing, Remote Desktop, Screens, TeamViewer, AnyDesk, Parsec, Jump Desktop, RealVNC, NoMachine, Splashtop, and LogMeIn.
- Emulators and canvas-first apps are also disabled: iOS Simulator, Android emulators, Unity, Blizzard games, CrossOver, Adobe apps, Pixelmator, and a few others.
- Re-enable any of them from the menu bar's **Disable in &lt;App&gt;** item or the App Rules page. The menu item is a top-level permanent switch; the timed Pause menu holds only the temporary options.
- The App Rules switch reflects the effective policy, so a default-blocked app cannot look enabled.
- OpenClip asks for support once. A small window appears a week after onboarding with **Star on GitHub**, **Support OpenClip**, and a quiet Close. Established installs already past that week see it on their first launch after updating. The ask is consumed when the window appears, so quitting with it open does not bring it back.

### Fixes & Stability
- The result card takes focus when it opens, and whitespace-only diffs stay hidden.
- Firefox private-window searches open in a private window.
- The Settings window is built per open, so a restored window cannot appear on the wrong Space.
- The app icon is padded to the standard macOS icon grid.
- The palette's search header shows its drag affordance.
- Uninstalling an extension clears its sub-action options and secrets.
- Smaller app and DMG: symbols stripped, no coverage instrumentation, and linker optimizations enabled.

### Notes for extension authors
- Declare `minOpenClipVersion: "1.10.0"` for typed inline values, `color`, `displayOnly`, predicates, or result presentation formats. Older OpenClip versions ignore unknown keys, but the new types need 1.10.0.

### Contributors
- **moonopposite (@moonopposite)** — first contribution: Markdown rendering in AI answer cards.
- **Yuqi Xiong (@Mr-xiongyq)** — first contribution: clearing extension sub-action options and secrets on uninstall.
- **dvartbox (@dvartbox)** — ChatGPT desktop selection fixes and the copy-only selection fallback.

---

## v1.9.2 - 2026-10-30

### Improvements
- **Contextual actions in search**: matching contextual actions appear before other available actions, with a small gap separating the two groups.
- **Lower idle overhead**: extension monitoring no longer polls the extensions directory while idle.
- **Faster search shortcut**: the palette opens using the current cached selection, clipboard, or an empty context without waiting for a fresh selection read. The source indicator is now read-only; switching between selection and clipboard in the palette is no longer available.

### Fixes & Stability
- **Brave Origin support**: Search and URL actions now open in Brave Origin (and Origin Beta) when that's where you selected the text, instead of your default browser ([#180](https://github.com/ganeshmshetty/openclip/issues/180)).
- **Group settings**: disabling a group also disables its child actions while preserving their individual settings.
- **Sub-bar navigation**: moving toward an open sub-bar no longer immediately switches to an adjacent group ([#194](https://github.com/ganeshmshetty/openclip/issues/194)).
- **Search input safety**: pending selection reads are cancelled before the palette takes focus, preventing a late copy from reaching its search field.

---

## v1.9.1 - 2026-10-24

### Fixes & Stability
- **Capture Text keeps the source app in place**: drawing a region no longer activates OpenClip, so full-screen windows and Safari Picture in Picture stay put. Escape still cancels.
- **Capture Text reading order**: recognized text keeps Vision's line order across columns, and fragments on the same line join with a space.
- **Clearer capture feedback**: failures name their cause, a **Recognizing text…** spinner shows progress, and a **Paused** toast explains when an app rule blocks the shortcut.
- **Hover panels recover across Spaces**: tooltips and sub-bars left on another Space reappear instead of staying hidden until restart.
- **Show in card on every click**: right-click and ⇧-click on a text result now show the card when **Show in card** is your preference, instead of copying.
- **Custom URL schemes open through the right app**: only http(s) links go to the source browser, so actions such as `goodlinks://` no longer trigger the browser's "allow this website to open…" prompt ([#177](https://github.com/ganeshmshetty/openclip/pull/177)).
- **AI Tools ordering**: AI Tools now shows your arranged actions on hover and in its search, including presets you moved in, moved out or reordered on the Actions page ([#175](https://github.com/ganeshmshetty/openclip/issues/175)).

---

## v1.9.0 - 2026-10-20

- **Action sounds**: play a sound when any action finishes. Choose Click, Drop, Tink, Pop or your own file, and silence individual actions.
- **AI follow-ups as chat**, with undo and redo (⌘Z / ⇧⌘Z).
- **Per-action AI provider and model**, with self-updating cloud model lists.
- **Editable AI system prompt**, and a new AI tab in Settings ([#161](https://github.com/ganeshmshetty/openclip/pull/161)).
- **Smarter selections**: rich text is preserved, extensions can require detected content, and several selected links open at once.
- **oMLX preset** for local LLM servers.
- **Screen Recording permission** in Settings and a restyled onboarding.
- Fixed selection missing in Chrome, Ghostty and Electron apps.
- Fixed AI settings being lost across dev and release builds, and saved prompts being renamed when re-run.

### Contributors
- 🎉 First-time contributor: thanks to @entttom for making the AI system prompt editable ([#161](https://github.com/ganeshmshetty/openclip/pull/161))!

---

## v1.8.2 - 2026-10-12

### Features & Improvements
- **Removed modifier key triggers**: Reverted modifier key selection triggers to ensure 100% reliable popup appearance across all apps, restoring the direct "Appear Automatically" toggle.
- **OCR auto-copy setting**: Added a "Copy to Clipboard Automatically" setting under **General ▸ Shortcuts** with cursor status feedback.
- **Script action options in env**: Exposed custom script options to child processes via `OPENCLIP_OPTION_<NAME>`.
- **Popup paging & UI polish**: Added fit-to-width paging and refined count stepper in glass theme.

### Fixes & Stability
- **Fixed JS extension memory leaks (#46, #47)**: Prevented the fetch bridge from retaining `JSContext` and per-run `URLSession` instances.
- **Calculator bounds & safety (#50)**: Bounded recursion depth in `MathEvaluator` and safely rejected overflowing inputs.
- **AI stream cancellation (#43)**: Correctly surfaced stream cancellations for Cloud and Local AI actions.
- **AI key persistence (#42)**: Prevented recursion on API key save failures.
- **Classic card shadow clipping**: Added rasterization padding to prevent shadow buffer clipping on promoted AppKit layers.
- **Toast placement & Spaces**: Fixed status toasts to prefer placement above cursor and bars, and enabled them across fullscreen Spaces.
- **Loading pill shadow**: Reserved insets to eliminate shadow clipping on cancellable loading pills.
- **Update reminders**: Added reliable menu bar update badges and reminders.

---

## v1.8.1 - 2026-10-09

### Features & Improvements
- **Automatic extension updates**: Store-installed extensions update at launch and every six hours while OpenClip is running. Control this with the new **About → Extension Updates → Automatically Update Extensions** toggle, enabled by default. Disabled extensions stay disabled, and developer and sideloaded packages are excluded.
- **Extension store improvements**: The New section uses first-publish dates, the store displays the full catalogue total, and search and update lifecycle handling are improved.
- **Task-focused AI prompts**: AI actions follow the selected task more closely, including translation, code fixes, and editing.
- **Simpler update preferences**: Software updates use the stable channel with streamlined About settings.
- Added Android emulators to the app exclusion filter and moved Ghostty to menu-based copy handling.

### Fixes & Stability
- Fixed group and AI Tools sub-bars failing to open when delayed SwiftUI hover events cancelled the opening timer. Hover tracking now uses a shared target-transition handler.
- Restored popup hover highlights, tooltips, and sub-bars over other apps' fullscreen Spaces.

### Contributors
Thanks to @deskangel for improving Ghostty copy handling and adding Android emulator exclusions!

---

## v1.8.0 - 2026-10-07

### Features & Improvements
- **Modifier-held selection triggers**: Trigger popup actions conditionally by holding modifier keys (⌘, ⌥, ⇧, ⌃, or fn) while making text selections, allowing quick contextual actions without cluttering normal text selection.
- **Standalone AI actions on popup bar**: Place custom AI actions directly on the main popup bar alongside standard actions for instant one-click access.
- **Command Palette toggle**: Choose whether to display the command palette (⌘) button at the end of the popup bar under **Customize → Behavior**, while retaining the keyboard shortcut (⌥⌘C).
- **Screen text capture (OCR)**: Draw a region on screen to capture text using ScreenCaptureKit; the selected text feeds directly into the popup action bar.
- **Direct extension bundle installation**: Support drag-and-drop and double-click installation of `.openclipext` bundles directly.
- **Contextual pill placement**: Choose automatic, left, or right placement for the contextual pill, defaulting to Auto.
- **Rule matching by process name and path**: Target apps without bundle identifiers using their process name or executable path.
- **Customize polish**: Inline renaming, AI preset deletion, and drag-and-drop polish in the action editor.
- **UI & accessibility polish**: Larger popup bar metrics with 15 pt labels, refined hover highlights, contextual action and command palette controls in Settings, polished button styling, and unified menu bar status layout.

### Fixes & Stability
- Hardened selection and clipboard delivery across macOS apps with correlated diagnostics.
- Improved popup eligibility in other apps' fullscreen Spaces. A popup detected outside the active Space now gets one fresh-panel recovery attempt while its source app remains frontmost.
- Restored AI group visibility and preset round trips so group membership behaves consistently.
- Reliable screen-capture crosshair cursor over the selection overlay.
- Updated OpenSelection to 2.15.3 to bound Accessibility inspection and menu traversal workers during stalled app responses.
- Retained trace-linked placement and recovery diagnostics while reducing routine selection log noise.
- Enhanced search palette layout, context indicators, and row interactions.

### Contributors
Thanks to @iiHawe, @deskangel, @md786-dotcom, and @vynexor for their contributions to this release! ([#128](https://github.com/ganeshmshetty/openclip/pull/128), [#134](https://github.com/ganeshmshetty/openclip/pull/134), [#135](https://github.com/ganeshmshetty/openclip/pull/135), [#138](https://github.com/ganeshmshetty/openclip/pull/138), [#141](https://github.com/ganeshmshetty/openclip/pull/141), [#143](https://github.com/ganeshmshetty/openclip/pull/143))

---

## v1.8.0-beta.1 - 2026-10-03

### Features & Improvements
- **Modifier-held selection triggers**: Trigger popup actions conditionally by holding modifier keys (⌘, ⌥, ⇧, ⌃, or fn) while making text selections, allowing quick contextual actions without cluttering normal text selection.
- **Standalone AI actions on popup bar**: Place custom AI actions directly on the main popup bar alongside standard actions for instant one-click access.
- **Command Palette toggle**: Choose whether to display the command palette (⌘) button at the end of the popup bar under **Customize → Behavior**, while retaining the keyboard shortcut (⌥⌘C).
- **Screen text capture (OCR)**: Draw a region on screen to capture text using ScreenCaptureKit; the selected text feeds directly into the popup action bar.
- **Direct extension bundle installation**: Support drag-and-drop and double-click installation of `.openclipext` bundles directly.
- **UI & accessibility polish**: Refined contextual action and command palette controls in Settings, polished button styling, and unified menu bar status layout.

### Fixes & Stability
- Hardened selection and clipboard delivery across macOS apps with correlated diagnostics.
- Enhanced search palette layout, context indicators, and row interactions.

### Contributors
Thanks to @iiHawe for their contributions to this release! ([#134](https://github.com/ganeshmshetty/openclip/pull/134), [#135](https://github.com/ganeshmshetty/openclip/pull/135))

---

## v1.7.3 - 2026-10-02

### Features & Improvements
- **Popup controls**: Refined search and result-card buttons with compact spacing, consistent corners, and native Liquid Glass controls on macOS 26 when using the glass theme. Removed the search footer's action count.
- **Draggable search**: Move the search palette by dragging its search icon or header edges; the action bar retains the new position when leaving search.
- **Action editor**: Colored outline icons for appearance, triggers, and output settings, with descriptions available through hover-revealed info popovers.
- **Collapsible preferences sidebar**: Actions and Installed sections remember their expanded state. Searching reveals matching entries automatically.
- **Update release notes**: The About tab shows notes in a dedicated popover with support for Markdown, HTML, and plain text.

### Fixes & Stability
- Fixed action and extension ordering across reloads and availability changes, and improved toggle updates and group enablement in Preferences.
- Fixed removing a duplicated extension accidentally removing its original package.
- Improved global action hotkey selection capture, copy fallback, and trigger checks.
- Improved cloud AI model fetching when editing credentials or leaving its settings page.
- Corrected Sparkle's install-on-quit delegate callback and replaced deprecated browser-opening APIs.
- Updated OpenSelection to v2.15.1, with cursor-buffer safety and stricter AX inspection concurrency limits.

### Developer Tooling
- Debug builds now use a separate OpenClip Dev identity, with Accessibility recovery targeting the running app.
- Development runs show structured build, install, and launch progress, with grouped warnings and `--verbose` for complete output.
- Tests show progress grouped by test class, concise results, and relevant failures; `--verbose` provides the full log.

---

## v1.7.2 - 2026-09-30

### Features & Improvements
- **Popup pagination**: Choose how many actions appear per page, from 2 to 12; the contextual action island no longer reduces the main bar's page size.
- **Extension Store**: Browse the catalog as **All**, **Popular**, or **New**. New releases can also appear in the Featured showcase, and updates fill out the New preview when needed.
- **Selection reliability**: Hardened selection and inline-result capture with editability checks, shared gesture guards, and richer diagnostics in OpenClip's logs. OpenClip now uses OpenSelection 2.15.0; this is a dependency update, not an OpenSelection release.
- **Accessibility permissions**: Opening Accessibility settings no longer resets macOS permission state. TCC reset is reserved for the explicit recovery action.
- **Appearance preview**: The popup preview keeps a stable viewport as its width and page size change, and its sample icons stay independent of personal action customizations.

### Fixes & Stability
- Fixed action and extension enablement staying out of sync between the editor and toolbar.
- Fixed selection action icons when the popup is configured to show action titles as text.
- Fixed settings window width feedback from the Actions outline view.
- Improved selection safety around window gestures, weak Accessibility evidence, and inline results.

---

## v1.7.1 - 2026-09-28

### Fixes & Improvements
- **Sequence execution**: Multi-step action sequences now run deterministically item-by-item, preserving delivery feedback and paste intent (by @md786-dotcom in [#103](https://github.com/ganeshmshetty/openclip/pull/103)).
- **AI Bar Button**: Fixed AI launcher position retention and ordering across app restarts (by @vynexor in [#120](https://github.com/ganeshmshetty/openclip/pull/120)).
- **Extensions**: Safely allows `nativeFetch` to connect to local development servers on localhost with system port protection ([#122](https://github.com/ganeshmshetty/openclip/pull/122)).
- **Preferences**: Added drag-and-drop reordering for actions within custom groups.

### Contributors
Thanks to @md786-dotcom and @vynexor for their contributions to this release!

---

## v1.7.0 - 2026-09-27

### Contextual actions
- **The popup knows what you selected.** Actions with detection rules — math, links, dates, paths, and definitions — surface first on a matching selection, in their own island. Toggle prioritization per action in Preferences › Contextual Actions.
- **Inline file previews** in the popup: images, PDFs, and text render in place, with Quick Look for audio/video/office files.

### Build actions with AI
- **Describe an action and get a working one.** The builder now handles chatty model output, infers async automatically, validates JavaScript syntax inline, and never picks an icon that doesn't exist.

### Interface
- **The Clip Store**: new branding, and first-release extensions listed under **New**.
- **Settings rebuilt with Liquid Glass**: borderless sidebar, capsule search, colored tiles, and in-window shortcut recording.
- **Define**: one display picker — result card, Look Up popover, or Dictionary app.
- Better embedded PDF previews; the appearance preview renders your desktop wallpaper.

### Fixes
- Async JavaScript exceptions surface immediately instead of hanging (#48).
- Multi-click selections are no longer swallowed by the popup's first click.
- Mouse utilities (Mac Mouse Fix, HazeOver, NotchNook), screen-capture tools (CleanShot, Shottr, Snagit), and fullscreen apps no longer suppress the copy fallback in the app underneath.
- URL actions open in the frontmost browser window (#112); Ollama reasoning models skip the thinking pass (#115); WeChat selections supported; hold-to-paste anchors to the element under the press.

### Licensing
- **OpenClip is now AGPL-3.0** (was MIT). Copies obtained under MIT remain MIT. See NOTICE.md.

---
## v1.6.2 - 2026-09-20

### Features & Improvements
- **Native file output and interactive preview card**: JavaScript actions, shell scripts, and extensions can return files via `ActionResult.file`, `ActionResult.copyFile`, or `ActionResult.saveFile`, with interactive preview cards, Quick Look, drag-and-drop, and configurable save location.
- **Inbound `openclip://` automation API**: other apps can read and write a curated set of settings and run app-level commands (`open-settings`, `pause`, `resume`, `reset-appearance`).
- **Popup card chrome**: lit top rim, gradient hairline, and contact + ambient shadows; diff and pin controls hover-reveal.
- **Popup bottom fade**: content fades at the bottom edge instead of a material band; inset Actions-list separators.
- **Browser front-window opens**: browser-sourced URLs open through the browser's scripting, so private/incognito windows get a tab in the current window.
- **Define opens in Dictionary.app** from the result card.
- **Rich pasteboard fidelity**: copy and paste preserve every representation, including app-private types.
- **Inline results stay warm** across popups and repacks.
- **Actions list rework**: clearer rows, search, and drag-and-drop grouping; deleting a custom action removes it from its groups and clears its alias.
- **Hold-to-trigger** now works with **Appear Automatically** off.
- **Keyboard selection reads** without the copy-evidence gate.

### Fixes & Stability
- **Popup shadow**: no longer clipped, with the transparent ring derived from the shadow geometry.
- **Click intent**: resolved once per run, fixing right-click bleed and the wrong ⇧⏎ copy/paste outcome.
- **Log timestamps** format on the rotating file sink's own serial queue.
- **Settings**: sidebar search strip and last-pane restore.
- **Sub-bar results**: an in-flight inline evaluation is joined, not re-run.
- **Action editor**: option labels show as field prompts.
- **PowerPoint selection**: fixed via OpenSelection 0.2.3; KeyboardShortcuts 3.1.0.

---
## v1.6.1 - 2026-09-16

### Features & Improvements
- **Apple Intelligence availability** is reported in Preferences › AI, with how to fix each state.
- **More reliable Apple Intelligence answers** via guided generation.
- **Inline results in sub-action bars** match the main bar.
- **Dependency update**: OpenSelection 0.1.2.

### Fixes & Stability
- **Overlay-safe selection reads**: no synthetic ⌘C while a foreign overlay owns the key window.
- **Result card stays on screen** as it resizes.
- **Empty-state hint** points custom actions to Actions.

---

## v1.6.0 - 2026-09-14

### First signed & notarized release
- **First genuinely signed, hardened, and notarized release** (app and DMG); every earlier build was ad-hoc and could not be notarized.
- **Re-grant Accessibility once** when upgrading from an ad-hoc build; Developer ID signing makes it survive future updates.
- **Fresh installs** open with no Gatekeeper warning.

### Features & Improvements
- **Settings rebuilt like System Settings**: one router, a searchable sidebar, and a page for every extension, built-in action, and custom action.
- **Ask AI from the palette**, including **Save as AI tool**; ⏎ shows the answer and ⇧⏎ replaces the selection.
- **Refine answers in the result card** with an inline follow-up, diffed against the original selection.
- **AI engines**: local CLIs and universal local models with automatic model resolution.
- **Duplication, pinning, and a sortable Store** with real publish dates.
- **Store**: sort options, publish dates, offline and update states, and **Install from File…**.
- **Result card and actions**: duplicate extensions and custom actions; pin button; frozen size while streaming; selection engine extracted to OpenSelection 0.1.1.

### Security & Distribution
- **Inside-out signing and notarization**: no `codesign --deep`; app and DMG are signed deepest-first, verified, and stapled, failing on any non-distributable artifact.

### Fixes & Stability
- Single-command extension pages render correctly and the hero scrolls with the page.
- Sidebar search has its own strip; the page switch no longer stretches; Store sort moved into the page.
- Follow-up keeps focus so Esc cancels; refinement never reopens a dismissed card.

### Contributors
- **Matej Bačo (@Meldiron)** — Developer ID signing, hardened runtime, and notarization; palette Ask AI; in-place result-card refinement; unified Settings window.
- **Ganesh M (@ganeshmshetty)** — AI CLI tools, universal local models, and model resolution; inline extension results.
- **JTOBIN (@binjto-boop)** — rebuilt the preferences window on stock AppKit controls.

---

## v1.5.0 - 2026-09-10

### Features & Improvements
- **Resizable result cards and search palette** with remembered maximum dimensions.
- **Per-action global hotkeys and search aliases.**
- **Extension group and sub-action reordering** via drag-and-drop, with custom member icons.
- **Universal binaries** (Apple Silicon + Intel) with verification across archives and DMGs.
- **In-app updater release notes** via Sparkle 2.9.
- **Redesigned DMG installer** with a branded, Retina background.
- **Custom icon importing** (SF Symbols, SVG, PNG).
- **Per-command extension settings** shown inline when options are declared.
- **Synchronous palette resolution and prewarming** to cut trigger latency.
- **Extension Store refresh button** and single-line descriptions.
- **Visual polish**: neutral selection highlights and capped toasts.

### Security & Distribution
- **Signed, hardened, and notarized builds** (app and DMG) open without a Gatekeeper warning.
- **Accessibility permission survives updates** with a Developer ID signature.
- **Minimal entitlements**: one exception for Apple events; the release scripts fail on any mismatch.

---

## v1.4.0 - 2026-09-07

### Features & Improvements
- **Visual before-and-after text diffs** in result cards.
- **Screen-space floating tooltips** that never clip.
- **Palette row keyboard shortcuts** (⌘1–⌘9 and alphanumeric).
- **Preferences and action-configuration fixes**, including editor persistence and Dock restore.
- **Process lifecycle cleanup** that kills descendant process trees.
- **Hardened AI presets** against prompt injection.

### Fixes & Stability
- Paste probe starvation recovery with aggregate deadlines.
- Zero idle CPU during toast dismissals.
- Selection permit released when `Edit ▸ Copy` is blocked.
- Hermetic, fully isolated test suite.

### Contributors
- **Matej Bačo (@Meldiron)** — action editor persistence; `dev_run.sh` improvements.
- **Jtobin (@binjto-boop)** — Settings window Dock restore.
- **Md (@md786-dotcom)** — descendant process termination; paste probe recovery.
- **Ganesh M (@ganeshmshetty)** — diff engine, tooltips, AI hardening, test refactor.

---

## v1.3.1 - 2026-09-05

### Features & Improvements
- **Direct action search** via shortcut, centered and focused, dismissed with Escape.
- **Search alignment clamping** within the bar and screen.
- **Layered glass contrast** with an adaptive scrim and specular borders.
- **Preferences label updates**: "Horizontal Position" and "Popup Width".

### Fixes & Stability
- **Extension Store resilience**: retries, loading states, and offline diagnostics.

---

## v1.3.0 - 2026-09-04

### Features & Improvements
- **`openclip.pasteboard` JavaScript API** for reading, inspecting, and writing clipboard content.
- **Customizable popup alignment and vertical position**, with synchronized sub-action bars.
- **Full multilingual localization**: Traditional Chinese, French, Japanese, plus multilingual search keywords.
- **Storefront and Actions overhaul**: category tabs, pagination, and drag-and-drop.
- **Snooze and per-app pause** from the status bar menu.

### Fixes & Stability
- Extension security: blocked path traversal and unauthorized script execution.
- Clipboard preservation for lazy pasteboard items.
- App-switch paste races; secret-staging permission race.
- Release notes in update prompts; settings preserved across updates.

### Community
- Join our [Discord community](https://discord.gg/acYYdzM7jR).

---

## v1.2.1 - 2026-09-02

### Features & Improvements
- **Context-aware web search** opens in the active browser.
- **Bar width slider** and dynamic page packing.
- **CLI flags** `--version`/`-v` and `--help`/`-h`.
- **Extension icon validation** in `validate_extension.sh`.

### Fixes & Stability
- Action group persistence across extension updates.
- Toast centered over the closed popup frame.
- Extension update failures logged and surfaced.
- Calendar `.ics` cleanup; safe `SettingsStore.get`; docs synced with Swift 6.

### Contributors
- **[@ayangweb](https://github.com/ayangweb)** — #26–#32.

---

## v1.2.0 - 2026-09-01

### Features & Improvements
- **Custom action groups and sub-action bar** with hovering sub-bar and scoped search.
- **Simplified Chinese localization.**
- **Search engine presets** (Google, DuckDuckGo, Kagi, Brave, Bing, Ecosia, Custom).
- **Sparkle 2 in-app updates** with background checks and release notes.
- **AI loading toast**, scaled toasts, and a menu bar icon toggle.

### Fixes & Stability
- Popup edge cursor stickiness and sub-bar hit-testing.
- AI session state across loading-toast transitions.
- Empty action groups can be created and configured.

### Contributors
- **[@ayangweb](https://github.com/ayangweb)** — #5, #12, #13.
- **[@cauton2020](https://github.com/cauton2020)** — #3.

---

## v1.1.1 - 2026-08-28

### Features & Improvements
- **Launch classification and permission recovery** for fresh installs, updates, and missing Accessibility.
- **Onboarding redesign**: 4-step wizard with recommended extensions and a live sandbox preview.
- **Reactive extension store** with instant install and remove.

### Fixes & Stability
- Reliable action reordering; correct "Copied" toast; simplified Homebrew install docs.

---

## v1.1.0 - 2026-08-26

### Features & Improvements
- **Anchored action configuration** popover with hero icon headers.
- **Unified result cards and live previews** across actions and AI tools.
- **Curated onboarding** with store recommendations.
- **Shared extension-store cache**, refined App Rules, and post-onboarding coach marks.

### Fixes & Stability
- Reliable cursor and selection detection via `NSCursor.currentSystem`.
- Clipboard fallback gated on I-beam cursors and paste probes.
- Popup shadow clicks fall through; toasts anchor cleanly.
- Catalog fixes across 25 extensions; validator accepts payload-free service actions.

---

## v1.0.1 - 2026-08-22

### Features & Improvements
- **Rich text**: capture and paste HTML/RTF with styles, headings, and links.
- **Mouse-hold trigger** with a configurable hold timer.
- **Expanded calendar providers**; normalized popup sizing across all 5 scale levels.

### Fixes & Stability
- No unexpected trust warnings while editing local extensions.
- Instant selection capture in Safari and Chromium browsers.

---

## v1.0.0 - 2026-08-21

The initial major release — a native floating action bar that turns selected text into instant actions.

### Highlights
- **Floating action bar**: contextual trigger, adaptive positioning, three themes, hover feedback, and clipboard fallback.
- **Built-in actions**: web search, calculator, dictionary, word completion, text transformations, and macOS Services/Share.
- **Search palette**: global **Option+Command+C** shortcut with recent-action ranking.
- **AI assistants**: Apple Intelligence, Ollama, OpenAI, or Anthropic, with streaming result cards and insert/replace.
- **Extensions**: in-app store, no-code custom actions, a 9,000+ icon library, and JavaScript / AppleScript / Shell / URL / Shortcuts runtimes.
- **Customization and privacy**: per-app rules, action reordering, 100% local operation, Keychain storage, subprocess isolation, and start at login.
