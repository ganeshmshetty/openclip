# Known debt and current-state realities

This file holds OpenClip's current-state notes, the places where the code has not yet
reached the target architecture. These change more often than the hard rules, so they are
tracked here rather than in `AGENTS.md`. Keep this file current when you touch any of these
areas; stale debt notes are worse than none.

## Extension hot reload

- `ExtensionsDirectoryWatcher` uses recursive FSEvents notifications and one-shot settling checks,
  not a recurring directory scan. An unchanged tree has no scheduled snapshot work. It watches an
  existing ancestor to detect extensions-root replacement/recreation and filters unrelated and
  hidden paths. Reloads remain serialized through the existing loader callback.
- Missing/unreadable roots preserve the registry and wait for another filesystem event rather than
  retrying forever. Stream startup failure is logged; there is no polling fallback. Settling still
  uses modification-date snapshots, so a writer paused longer than the quiet interval can appear
  complete, and edits preserving paths and modification dates remain indistinguishable.
- Permission polling is reference-counted across view-scoped monitors (`startMonitoring`/`stopMonitoring`),
  and request-initiated polling ends when its permission is granted or its bounded deadline expires.
  The shared poller stops only when neither active views nor pending requests need it.
  Event-driven selection listeners are unchanged.
  Removing idle extension scans does not guarantee that app-wide CPU usage always displays exactly zero.

## Extension automatic updates

- About → Extension Updates contains a persisted toggle, disabled by default. When enabled,
  the app checks at launch and every six hours while running, and applies updates only to
  store-sourced packages through the existing installer/trust flow. Revoked packages stay revoked.
- Turning the toggle off prevents subsequent automatic installs; an install already in progress
  finishes. Manual update controls remain available. Local and sideloaded packages are excluded.

## Extension uninstall

- Uninstall clears declared package and action options for top-level actions and group sub-actions,
  using the same group-relative IDs as the action factory. Both ordinary settings and secret entries
  are cleared even when the package's actions are not currently loaded. Nested groups remain
  unsupported, matching the factory. Other actions' options and the cloud AI credential are preserved.

## AI action prompting

- `AIRequestSupport.systemPrompt` uses a task-driven deliverable contract for both selected-text
  and standalone requests. Selected text is source material or context; explanations and examples
  are allowed when requested. Editing preservation rules apply to edits, not all tasks. Tagged
  (`result` / optional `title`) and structured response contracts remain provider-specific.
- Built-in prompt updates affect defaults. Persisted presets retain their stored prompts, including
  customized built-ins; no automatic prompt migration is performed. The shared system contract
  applies to both stored and default presets. Translate still targets English. Fix Code requests minimal corrections preserving intended
  behavior and interfaces, returns raw corrected code, and permits a brief missing-context response
  when a reliable fix cannot be determined.
- **Custom system prompt.** `SettingKey.aiCustomSystemPrompt` (Settings → AI → System Prompt)
  replaces only `AIRequestSupport.defaultGuidelines` (role and behavior rules 1 to 4). The fixed
  formatting rules (plain replacement text vs. card-friendly Markdown), the task, the `<text>` input
  rule and the tagged/structured output contract are always appended and renumbered, so parsing and
  paste behavior never depend on user text. Blank or unchanged-default text is stored as `""`, so the
  built-in prompt always applies (pinned by `AICustomSystemPromptTests`). `AIServiceManager.currentProvider`
  passes the value into every provider's `customGuidelines`. CLI providers send it as part of the
  prompt argument, beneath the tool's own agent instructions.

## Manual update window activation

- Production builds use Sparkle's standard UI and daily scheduler, with no forced launch check.
  Development/unknown bundle IDs never create an updater. `AppUpdateManager` configures
  `automaticallyChecksForUpdates` and `automaticallyDownloadsUpdates` before starting the updater
  and implements Sparkle's gentle-reminder delegate (`standardUserDriverShouldHandleShowingScheduledUpdate`
  returning `false`) so scheduled checks never open Sparkle's window uninvited. Instead, scheduled
  discovery and silent staging on quit post one quiet notification per version (when automatic
  checks are enabled) and update the menu item to “Update Available…” or “Update Ready on Quit…”
  without a menu bar icon dot or version number. Attention clears the notification; session
  completion clears unstaged availability and releases activation. Staged-on-quit updates retain
  the existing menu/settings entry without announcing the same version twice.
  Each notification task owns a unique request ID; a late canceled delivery only removes its own
  request and cannot overwrite the newer announcement history. AppKit menu validation enforces
  the development-build restriction even when automatic item enabling runs.
  Settings exposes “Automatically Check for Updates” and “Automatically Download Updates”, and
  shows “View Update…” for available updates; opening the update from the notification, menu, or
  Settings presents Sparkle's normal UI, skip, download, verification and relaunch behavior.
  The app does not retain/use the immediate-install callback while returning `false` from
  `willInstallUpdateOnQuit`; that callback requires taking ownership of installation.
  Tests cover gentle-reminder suppression, legacy `notifyOnUpdate` migration, reminder state,
  notification history, development gating and overlapping activation leases. A signed two-version
  installation/relaunch smoke test remains a release validation step.
- Manual and scheduled Sparkle windows share `AppActivationPolicy` with Settings. A single activation lease spans
  the update flow and is released by `didFinishUpdateCycleFor`, including cancellation, errors, and
  no-update outcomes. Repeated checks during a session do not acquire extra leases. The last lease
  restores the original activation policy once no regular windows remain visible; a Settings window
  opened during the check keeps its own lease.

## Preferences search

- The sidebar keeps its seven static rows when the query is blank. A nonblank query searches the
  local settings-page index, concrete General controls, registered actions/extensions, and AI
  presets by displayed name and explicit alias only. English settings labels remain alternate
  names for localized settings. Broad action keywords, internal ids, breadcrumbs, package metadata,
  preference values, secrets and the Store catalog are excluded from matching. Store search is an
  explicit handoff row that applies the captured query only after activation. Action entries are
  rebuilt from the coordinator, customization, binding aliases, and AI manager so installed and
  disabled actions remain discoverable without enabling them. General control results use stable
  row ids to scroll into view and briefly highlight the control. Search results use flat text-only
  rows, a neutral selected/hover state and just a title and location. One/two-character queries
  require a name/alias prefix; longer queries match tokens within a name/alias. At most six ranked
  local results are shown, with no expansion control. Up/down arrows move selection through those
  results and the separated Store row;
  Return opens the selected destination. Store is never implicitly selected for zero local results.
  Query state stays in the sidebar so typing does not invalidate the full preferences/detail view.
  The catalog is normalized only when entries change; results and ids are cached once
  per query, rather than filtering the full catalog from each row’s selection/hover rendering.

## Settings migration (UserDefaults → SettingsStore)

- The typed settings abstraction is `SettingsStore` + `SettingKey<T>` (see `Sources/Core/Settings/`).
  New settings code must route through it. `DefaultSettingsStore` caches decoded values (including
  materialized `Set<String>` values and a missing-optional sentinel) and metadata behind its recursive
  lock, reuses its JSON encoder/decoder, and invalidates on `setRawObject`, external
  `UserDefaults.didChangeNotification`, or `invalidateCache()` (also called by `TestIsolation.reset()`).
  `ActionUsageStore` updates recency synchronously in memory and debounces persistence; `flush()`
  writes pending changes at quit and on reset.
- The AI-config `@AppStorage` surface remains (`AIServiceManager` keys), and `completionCopyToClipboard`
  / popup theme still read via `@AppStorage`, but the theme keys (`popupTheme`,
  `popupThemeColor`) now reference `SettingKey` definitions instead of raw literals. Migrating to
  `SettingsStore` is ongoing, **don't add new direct call sites.** (`startAtLogin` was consolidated
  onto `SettingKey.startAtLogin`, `LaunchAtLoginManager` persists through `DefaultSettingsStore`.)
- Secrets live in SecretStore, not UserDefaults or macOS Keychain. Sensitive credentials
  (the cloud AI API key and action secret options) use `SecretStore` (`~/.openclip/secrets.json`
  with 0600 POSIX permissions), replacing macOS Keychain to avoid code-signing ACL prompts.
  `AIServiceManager.cloudAPIKey` is `@Published`, backed by `SecretStore` (account `aiCloudAPIKey`);
  do not convert it back to `@AppStorage`. A one-time migration reads the old `UserDefaults`
  `"aiCloudAPIKey"` key, then deletes it. The legacy Keychain read is guarded by a persisted
  completion flag (`openclip.secretStore.legacyKeychainMigrated`), set only after a confirmed missing
  item or a successful disk migration; failed reads and failed saves stay retryable. Preferences
  secret text fields (`AIConfigureForm`, `DynamicActionConfigView`) update their drafts per
  keystroke but debounce `SecretStore` writes and flush on submit, focus loss, and disappear;
  programmatic `AIServiceManager.cloudAPIKey` writes stay synchronous with the failed-persistence
  rollback guard intact, and option rows only advance their persisted baseline after readback
  confirms the write.
- `isAppEnabled` is consolidated onto `SettingKey.isAppEnabled`. The status bar item and the
  Preferences toggle read/write it through `DefaultSettingsStore`. It means **"Appear
  Automatically"** (its label in both places): it owns the selection monitor's passive auto-show and
  nothing else. It is applied in `MacSelectionMonitor.deliverSelection` (the mouse-release/keyboard
  path) as the global form of the per-app `hotkeyOnly` rule; the explicit **Hold Mouse to Trigger**
  gesture delivers from `handleMouseDown` and is exempt, so off + hold = hold-only mode. The ⌥⌘C
  hotkey is an explicit request and is deliberately *not* gated on it.
  `HotkeyManager.triggerAllowed` gates on the
  real kill switches instead: Pause (`pauseUntilTimestamp`), app exclusion, per-app `disabled`.
  `SettingKey.doubleTapModifier` (`DoubleTapModifier`, `"none"` default) powers the Shortcuts →
  **Popup Bar** double-tap trigger, which likewise stays independent of `isAppEnabled` while honoring
  the same pause/exclusion/`disabled`/website-disabled kill switches. Builtin store-backed actions
  (`CalculateAction`, `CalendarAction`, `SearchAction`) accept an injected `SettingsStore` via
  `BuiltinRegistry.makeCoreBuiltins(settingsStore:)`.
- Menu bar visibility is store-backed and reversible. `SettingKey.showMenuBarIcon` defaults to
  true. `StatusBarController` removes/recreates its `NSStatusItem` immediately when the General-tab
  toggle changes, while reopening the running app presents Preferences so a hidden icon can be
  restored without terminating OpenClip.
- `ActionConfigSheet` is gone (dead code, zero presenting call sites; its `useText` keys were
  write-only). Removing it also dropped the only UI that wrote `SettingKey.searchURL` /
  `SettingKey.calculateMode`; the actions still read those keys (defaults apply). Search-engine
  configurability is restored via the built-in Search action's preset picker in the Preferences
  edit sheet (`DynamicActionConfigView`, Google / DuckDuckGo / Kagi / Brave / Bing / Ecosia /
  Custom), which writes the option-store key `action.builtin.search.option.url`
  (`SearchEnginePreset` in Core holds the curated catalog); calculate-result-mode still has no
  Preferences surface.
  `ConfigurableAction` keeps only `preferenceIconName` (used by `tableIcon`/`rowIcon` icon fallback).
- **Dynamic action option keys** (`JavaScriptAction`, `AppleScriptAction`): the target pattern is
  `SettingKey<String>("action.<id>.option.<identifier>", defaultValue:)` via `SettingsStore`. The JS
  path already reads through the injected `optionStore` (`OpenClipJSHost` reads options read-only via
  `ActionOptionReading`). File-backed `ScriptAction` exposes merged manifest/action options and
  resolves them through the factory-injected store on each invocation as `OPENCLIP_OPTION_*`
  environment variables, including secrets; `AppleScriptAction` does not consume options today.

## Action seams already implemented

- Parent-group disable state is resolved through the registry's existing provider/custom-group
  membership and package rules, exposed by `ActionCoordinator.isDisabledByParentGroup`. Child
  switches in Actions, Shortcuts, extension lists, and action editors show off and are non-interactive
  while their parent is disabled. Child settings and configuration access are preserved; re-enabling
  a group restores each child's previous choice rather than enabling every child. Outline signatures
  include parent state so reused rows refresh. Per-action hotkeys use the same membership gate,
  including canonical provider-owned IDs; standalone AI presets do not inherit AI Tools' switch.

- Coordinator composition is done. `ActionCoordinator.loadInitialState()` wires `ExtensionManager`
  to the registry via `onRegister`/`onUnregister`; the manager never calls `ActionRegistry.shared`
  directly. GUI-authored actions persist as manifest packages (via `CustomActionManifestWriter`);
  `custom_actions.json`/`CustomActionManager` are retired.
- Action catalog mutations batch through `ActionRegistry.register(actions:)` and
  `performBatchUpdate(_:)`, sorting and publishing once; group materialization resolves each member
  through a first-group-wins map. `ActionCoordinator` relies on `registry.$actions` mirroring rather
  than assigning `actions` again. `HotkeyManager` tracks enabled action IDs separately from installed
  `onKeyUp` handler IDs, skips unchanged bindable ID sets, and enables/disables only deltas.
  `ScriptOutputSniffers` uses precompiled regular expressions, and `DefaultActionFactory` reads each
  script file once per action creation.
- `TextLanguageDetector` samples at most 400 characters before scanning, uses the spell-only
  `TextSpellChecking.firstCorrectlySpelledLanguage(for:)` path when appropriate, and runs
  `NLLanguageRecognizer` off-main in `detectLanguageCode(for:)`. `OpenClipJSHost` computes
  `textLanguage` only for scripts that reference it (including module sources scanned in the
  package directory) and caches the result on the action context’s `VisibilityMemo`; detected
  dates use `Date.ISO8601Format()` directly. Pasteboard `text`/`html`/`rtf` representations are
  loaded lazily only when a script accesses them and are tied to the checked `changeCount`, so a
  clipboard replacement returns empty rather than exposing new concealed contents; concealment and
  `restrictedToPreview` guards remain intact.
- Shell runtimes share one executor. `ScriptAction` script files and `CustomAction.shellScript`
  both run through `ShellProcessRunner` (one watchdog; `TimeoutFlag`/`OnceGate` live in
  `ShellProcessRunner.swift`) and translate stdout JSON via `ShellResultMapper`; `NSUserNotification`
  is gone (`.notify` is handled by the effect door via `UNUserNotificationCenter`). AppleScript
  joins the same executor via `AppleScriptRunner` (osascript subprocess), so no code runs
  `NSAppleScript` in-process anymore. Since the hang fix, the watchdog is a GCD timer (immune
  to Swift-concurrency-pool starvation) and pipe output is read via GCD `readabilityHandler` (never
  a blocking `readToEnd()`, so a stuck child can't permanently consume a cooperative thread), with
  stdin seeded and closed synchronously so a script reading stdin always sees EOF. Both pipe
  accumulators are drained before their buffers are read: `waitUntilExit()` returns when the
  direct child exits, so the readability handler can still be behind, or not have run at all. The
  drain is bounded. It waits `grace` (2 s) for EOF, reads what is pending, then closes the handle,
  so it captures output that reached the pipe before that deadline. A descendant that writes after
  the close still loses its output.
- Delivery is resolved by `ActionResultDelivery`, not per-runtime translation. Runtimes
  (`OpenClipJSHost.run`, `ShellResultMapper`, kind actions) return only raw results; implicitly
  returned text (JS string return, AppleScript output, shell stdout, text snippets) is emitted as
  `.text` and the paste-vs-copy/preview delivery decision (Select → Probe → Toast) is applied
  downstream from the action's author-declared output contract (`output` and `result` in manifest /
  `ActionChrome`), optional user per-action delivery override (`ActionCustomizationManager`),
  the universal secondary-click Clipboard Invariant (secondary click copies; or previews if primary is copy;
  a user "Show in card" preference keeps a text result in the card on secondary click too),
  and the unified paste availability. The flawed global settings (`primaryClickBehavior`/
  `secondaryClickBehavior`) are fully removed. The old `after` translator (the pre-refactor `after` orchestration step and its
  adapter) is fully removed. Synchronous JavaScript (including the top-level synchronous phase
  of async actions) is bounded by JavaScriptCore's VM execution-time limit only when the run
  carries a budget (`Request.timeout`), so an explicit timeout unwinds `evaluateScript` and
  releases its sync-evaluation gate slot. Idle promise waiting is bounded by the `TimeoutFlag`
  watchdog under the same budget. Runs with no budget (the default for extension/custom actions)
  have no timer and hold their gate slot until they settle or are cancelled; Swift task cancellation
  remains cooperative.
  A fetch response that arrives after the evaluation ends is discarded (`FetchTaskBox.isEnded`);
  the host does not call the JavaScript VM for it (issue #40). Uncaught exceptions that escape
  native-to-JS callbacks after initial evaluation (issue #48) reject the promise bridge via a
  per-evaluation `exceptionHandler` and surface as `.toast(.error)` without waiting for the idle
  watchdog. This does not detect detached unhandled promise rejections.
  JS bridge lifetime is JS-thread-owned (issues #46/#47). Production fetch reuses one static
  redirect-validating `PolicySession` built from `URLSession.shared`; a non-shared injected session
  lazily builds its own `PolicySession` on first fetch and invalidates it through
  `FetchTaskBox.setCloseHandler` when the run ends, so non-fetch runs allocate no session and custom
  sessions do not leak a delegate/worker threads/Mach ports. Normal `finish()` cleanup cancels any
  request still in flight without invalidating the shared session, and `cancelAll()` cancels them
  on abort. Response bodies stay raw `Data` (no `Data → String → Data` round-trip), with
  `text()` and `json()` decoding lazily. Fetch completions post to the JS `CFRunLoop` and wake it
  immediately; the async pump sleeps in at most 0.5 s slices (shorter near the deadline) while
  cancellation and the timeout watchdog wake that same run loop rather than polling 20 times a
  second. No block stored on a `JSValue` and no off-thread closure retains a `JSContext`/`JSValue`: `nativeFetchBlock` and
  `fetchResponse`'s `json()` resolve the context via `JSContext.current()` (the URLSession
  completion reaches it only through `WeakJSContextBox`), in-flight resolve/reject functions live in
  a JS-thread-owned `FetchResolvers` registry the completion touches only through `WeakRef` (the
  host calls `FetchResolvers.clearPending()` in the same run-end `defer`, so a fetch that never
  settles is dropped too), and `PromiseState.clear()` drops the settled `JSValue`s when the run
  ends. This keeps the final release
  of every JavaScript reference on the JS thread, which the off-thread-release hazard requires.
  `OpenClipJSHostTests.testFetchBridgeDoesNotRetainContextAfterRun` probes the finished `JSContext`
  deallocating after a fetch that calls `json()` (autorelease pool drained, since JavaScriptCore
  hands out autoreleased receipts).
- Custom action groups use canonical IDs with dynamic materialization and folder semantics.
  User-defined action groups are defined via `ActionGroupDef` (`Sources/Core/Actions/ActionGroupDef.swift`),
  stored as JSON in `SettingKey.actionGroups`. Rather than rewriting action identifiers with virtual ID
  prefixes (e.g. `vgroup.<id>.<actionID>`), grouped actions retain their exact canonical IDs
  (`builtin.copy`, `com.user.ext.action`). `ActionRegistry` dynamically materializes `CustomGroupAction`
  (`Sources/Core/Actions/CustomGroupAction.swift`, conforming to `Action` and `SubActionProviding`)
  group rows, injecting them contiguously before their member actions in `actions`, while `SettingKey.actionOrder`
  stores real, canonical IDs (excluding synthetic group headers and grouped AI presets). `ActionCoordinator`
  manages the group lifecycle (`createGroup`, `updateGroup`, `ungroup`, `removeFromGroup`, `loadGroupDefs`).
  The enforced rule is not a hard minimum of two: a group created or saved empty is kept (a folder to fill
  later), while a group emptied by a mutation (`removeFromGroup`, moving its last member into
  another group, deleting its last member action) is dissolved. Unresolved member IDs are filtered
  when the group is materialized and on mutating saves, but an existing member that is merely
  unregistered this session is retained so the group survives an extension reload; `loadGroupDefs`
  never rewrites the saved configuration, and there is no `pruneOrphans` boot pass (an earlier
  spec claimed one). Availability resolution in
  `ActionRegistry.availableActions(for:)` maps canonical IDs to owning custom groups to hide member actions
  when their parent group is disabled or filtered out.

## Extension JS module runtime

- JS file scripts run in module mode (CommonJS). A `javascript` action with `"script"` gets
  `require`/`module`/`exports`/`__dirname` and can split across local files; resolution is Node-style
  and contained to the package directory (`OpenClipModuleLoader` + `Constants.isPathSafe`), with
  `../`/symlink escapes, absolute paths, and bare/Node-builtin specifiers rejected. Containment is
  checked on the final symlink-resolved candidate, including the appended `.js` / `index.js`
  (issue #39). Folder installs are not scanned for symlinks at install time, only `.zip`
  entries are (`validateZipEntries`), and `ExtensionPackageHashResolver` skips out-of-package
  symlink targets from the trust hash, so the loader is the last line of defense for file reads.
  Containment verification is bound directly to the open file descriptor via `fcntl(F_GETPATH)`
  before reading, preventing check-then-read races. Inline `scriptCode` actions have no modules
  (byte-identical legacy behavior).
- Third-party libraries live on the author side, not the host. npm deps are bundled by the
  author with esbuild (`--platform=browser --target=es2020`) into `dist/main.js`; the host loader is
  `.js`-only, so TypeScript works only through the bundle path (`--with-npm` scaffold). Node
  builtins are rejected at build time by the esbuild platform, they can never run.
- The consent gate has landed. Capability *enforcement* remains future work. Nothing runs until
  a package is enabled (fail-closed trust states `seen`/`trusted`/`revoked` behind a single
  trust-model consent surface), and a tamper-watch auto-disables a trusted package whose content
  hash changed at a later load. The digest composition is versioned
  (`ExtensionPackageHashResolver.currentSchemeVersion` ↔ `extension.trustHashSchemes`, tracked per
  package); any change to which files the digest covers must bump the constant and retire the old
  verifier, so an unchanged package is re-recorded only after its stored baseline is reproduced.
  Still future: JIT permission prompts, gating `fetch`/`keyPress`/`runShortcut`, seeding
  `ManifestCapabilityGate`, and a JS honesty-scan acting on mismatches.
  Extensions still execute in-process with the app's user context; module containment bounds file
  reads but is not a privilege boundary.

## Presentation / rule holes

- No `switch action.id` fallback remains. `ActionCustomizationManager.tableIcon()` resolves via
  `ConfigurableAction.preferenceIconName`, the legacy block is gone. Keep it that way: never add
  id-string switches in presentation.

## Typed inline results

- Inline values are `InlineResultValue` (text, canonical sRGB color). `PopupModeStore`
  publishes typed values; the shared `InlineResultLabel` renderer and `InlineResultLayout` width
  math serve the main bar, group sub-bar, and search accessory. Core owns validation, bounds, and
  delivery capability; AppKit/SwiftUI presentation stays in `Sources/OpenClip/`.
- Automatic preview runs `OpenClipJSHost.Request(restrictedToPreview: true)`, which replaces effect
  and clipboard APIs with throwing stubs and omits pasteboard capture before top-level code or
  `require`d modules execute. This is capability removal, not a memory sandbox: JavaScriptCore's
  execution limit stops nonterminating synchronous code, but allocation attacks remain a JSC
  limitation.
- `InlineResultEvaluator` caches at most 200 outcomes and 1 MiB. Only Calculate survives
  `endSession`; extension caches are session-scoped because time and randomness make persistent
  determinism unsafe. `null`/invalid outcomes are cached as not-applicable and are not retried
  automatically; an explicit activation may start one fresh bounded evaluation. Selection text/markup
  fingerprints and resolved `matchInfo` are cached per presentation on `VisibilityMemo`, and
  `JavaScriptAction.scriptCodeHash` avoids re-hashing source on every memo lookup.
- The shared JavaScript execution gate rejects a request when its in-flight cap is reached rather
  than queueing it; inline queue waiting therefore surfaces as a failed preview. Visible-row
  prioritisation and a bounded queue remain follow-up work.
- The typed color card owns its body. The color swatch grows with the card while the hex keeps its
  fixed type size; the card offers explicit Copy (hex) and Save (plain-text hex), but a color still
  never enters automatic Paste/Copy delivery. Emoji glyphs are ordinary text: same row metrics,
  same Paste/Copy controls, delivered verbatim.
- `displayOnly` is action-level on leaf inline JavaScript actions and requires
  `minOpenClipVersion` 1.10.0 or newer. It is enforced at the shared invocation seams
  (`canPerformAction`, `runBoundAction`, the evaluator, and each surface's activation handler), not
  only in SwiftUI click closures. `project.yml` sets `MARKETING_VERSION` to 1.10.0 for this release;
  keep `InlineResultValue.minimumOpenClipVersion` and the app version in step.
- Extension-author documentation, validator rules, and examples for `displayOnly`, `output:
  "color"`, and typed JavaScript returns belong to the separate `openclip-extensions`
  repository.

## Action-search palette and popup growth

- Shortcut-opened search resolves cached selection or clipboard input synchronously and never waits
  for AX before presenting its field. The focused palette does not start AX retrieval: the
  system-wide focused app is OpenClip itself, and reading its SwiftUI accessibility hierarchy from
  the inspect queue crashes the main-actor isolation check. Cold copy-only apps therefore use the
  clipboard snapshot captured at invocation, or an empty context. In-flight passive selection work
  is cancelled before focus moves. Per-action hotkeys retain full retrieval. The source indicator is
  read-only, and Tab is consumed without changing focus or input. Keyboard selection gestures
  invalidate the previous cached input before their debounce begins.

- The unscoped search palette starts with runnable contextual matches, using the bar's stable
  contextual-first ordering and honoring both the global toggle and per-action contextual opt-outs.
  Other actions retain their saved relative order; neither the registry nor saved preferences are
  reordered. Typing still uses the existing alias/title/fuzzy/keyword ranking and usage tie-breaks;
  clearing the query restores contextual-first order. Scoped palettes keep their explicit child order.

- Suggestions are managed from the Customize page's **Suggestions** card: the
  toggle, suggestion position, and per-action opt-outs. The Actions page stays one flat list; membership is
  capability-based (`isContextual`) and participation is `disabledContextualActionIDs`. The popup
  promotes matching suggested actions when the feature is on. There is no section split or
  cross-section reorder.

- Popup presentation cache lifetime: `MacSelectionMonitor` prewarms one `VisibilityMemo` (including
  typed intermediate values for Define, Reveal in Finder, Completion, and extension visibility
  results) and one `searchCatalog`, then passes them through `PopupPrewarmHandoff` to
  `PopupWindowController.show`. The handoff is reused only when selection text, source bundle ID,
  and effective `pasteTargetAvailable` match; otherwise `show` creates a fresh memo and resolves the
  catalog once. The catalog is refreshed when the async editability probe updates the action
  context, cleared by `hide()`, and `PopupView` performs with the same shared memo so built-in
  lookups/stat/assessment caches survive from visibility checks through execution. Inline-result
  prewarm values stay in `InlineResultEvaluator`'s separate session-scoped cache.
  `PopupSearchView` also keeps one static `PrewarmedIndexCache` for the unscoped palette, populated
  by `prewarmIndex(catalog:)` during passive selection monitoring and reused on palette entry only
  while the catalog IDs and reflected action content fingerprints (so same-ID custom-action snippet,
  URL, or script edits invalidate it), `ActionUsageStore.recency`, `ActionBindingStore.aliases`, and
  the presenter's display titles all match. A mismatch rebuilds and replaces the cache entry; it is
  process-wide and has no explicit clear, and scoped palettes always build their own index. When
  `PopupMetrics.searchPaletteMinWidth >= PopupMetrics.searchPanelContentWidth`, the palette uses
  the fixed content width and skips natural row-width measurement for entry and query changes
  (`naturalRowWidth` stays 0); otherwise it measures the widest row once per result set.

- Classic popup shadows use a separate padded rendering buffer. `PopupCardChromeModifier`
  rasterizes only the solid rounded surface and its contact/ambient shadows, with
  `popupShadowInset` inside the buffer. The buttons and other live content remain outside that
  rasterization. This prevents the rectangular shadow cut-off observed a few seconds after
  presentation as AppKit adds backing layers. The negative outer padding preserves the surface's
  layout size; the panel still reserves its existing shadow ring. Glass retains its live material
  rendering. The isolated live panel confirmed the fix on the affected Mac; offscreen captures
  check idle stability and fading at the panel boundary but cannot reproduce WindowServer's
  delayed compositing by themselves.

- **Action bar hover chrome** uses a rounded highlight in the system accent color softened 8% toward white. Text buttons keep their full-width pill: at an exposed island edge the pill takes the 3-point edge inset on that side only, and the label is nudged by half that inset so the word stays centered in the pill rather than the pill being moved or narrowed. Icon buttons keep 2 scaled points for interiors and `outerInset` (3 points on the main bar, 2 inside the sub-bar's 1-point row padding) at an exposed island edge. All highlights are inset by 3 scaled points vertically, shared by the main and sub-action bars. Interior corners use a 7-point radius; outer edge corners use 10 points (both scaled). Foregrounds and full button hit areas stay unchanged; hovered buttons use a white foreground and the highlight snaps between them with no transition; search chrome is unchanged.

- AI presets can leave AI Tools. `SettingKey.standaloneAIActionIDs` records presets dragged
  to the Actions list's root. Their canonical IDs participate in `action.order`, survive preset
  reconciliation, and appear directly in the popup. AI Tools excludes those presets from its
  sub-bar and scoped search. Dropping a preset onto AI Tools removes its explicit order and
  returns it to the group. Bar and palette clicks share the controller's AI execution path;
  the global AI switch and individual preset enablement still apply.
- AI Tools follows group visibility and membership. Its Actions-list and menu-bar toggles
  use `disabledActionIDs`, independently of the global AI service switch. Hidden groups also
  hide their grouped presets from the bar and search, while standalone presets remain usable.
  The available-action catalog retains eligible AI children so hover sub-bars and scoped search
  resolve the same members, without rebuilding filtered-out presets from the AI singleton.
  Empty AI groups disappear from the popup and Actions list. Ungroup moves all members to the
  root, Remove from Group moves one, and a standalone preset's Add to Group > AI Tools menu
  restores the group even after its final member left. Add to Group captures all selected eligible
  actions, including multiple standalone AI presets. Dropping between its members also works.
  AI presets support selection-based Delete in the Actions list, removing the saved preset and
  clearing its shortcut, alias, appearance override, and standalone placement.
  Return on a single selected action or its Rename context menu edits its display name inline
  through the customization store; double-clicking a row opens its editor.
  The editor hero title also supports double-click renaming. A slow second click on a selected
  name also renames it. Enter or focus loss commits, and Escape cancels. The list chevron still opens the full editor.
- Actions-list drag destinations are explicit. A soft accent fill highlights only the destination
  group header, without an outline; root drops use the native full-width insertion line. The leading
  gutter at an expanded group’s bottom gap moves actions out; the indented side reorders inside. Multi-member drops reorder the
  whole selection using the displayed gap index. Returning AI presets uses the same insertion
  calculation. Moving the last member out preserves the root destination when its empty group
  disappears; dragging a group with selected children keeps its membership intact.
- AI presets share the standard action editor. Their AI settings pages expose the same icon
  picker, Icon/Text display mode, search alias and per-action shortcut as other leaf actions,
  alongside an autosaved prompt field. Appearance and aliases use the existing stores keyed by
  canonical action ID, so moving a preset into or out of AI Tools preserves its customization.
  Text remains the default; Icon mode falls back to the AI symbol when no icon has been chosen.
  The new-preset form exposes appearance, alias and shortcut controls before creation. Its draft
  defaults to Text and only persists these settings when Add Action succeeds, after alias
  validation; cancelling does not register a shortcut or reserve an alias.
  AI output still streams into its result card, so the ordinary delivery picker is not shown.

- Content-driven panel growth has no controller callback. The `NSHostingView` auto-resizes the
  panel window top-anchored when its SwiftUI content grows (e.g. entering search mode);
  `onPreferenceChange`/`onContentSizeChange` never fires for this and `sizingOptions` has no effect.
  The only reliable hook is `PopupPanel.setFrame` (`PopupPanel.swift:42`): when
  `pinBottomEdgeOnResize` is set it keeps the bottom edge fixed so results-above-the-field growth
  never shoves the popup. For the search palette the pin is one-shot
  (`releasesBottomPinAfterGrowth`): it covers the entry growth only. The palette captures its
  height from the initial result count, so filtering does not resize the card or move the field;
  longer result sets scroll within that height. `exitSearch()` re-arms the pin for the search→bar
  collapse after restoring the bar's bottom edge (Esc no longer jumps the popup). Both flags are
  cleared by `show(for:)` and `hide()` before intentional placement.
- Search and content modes are the two key exceptions to the never-key rule. `PopupPanel.allowsKey`
  enables `canBecomeKey`/`canBecomeMain` in both modes (`PopupPanel.swift:19`), routed through the
  same `enterKeyMode()`/`exitKeyMode()` primitives (`PopupWindowController.swift:196,206`). A
  `@FocusState`-in-onAppear request is silently dropped on macOS, so search forces focus via
  `focusSearchField()` on the next run-loop turn (`PopupWindowController.swift:245`). The result
  card takes the same route through `focusResultCard()`: it focuses the follow-up field when one
  exists, otherwise it makes the card's AppKit `ResultCardKeyCatcher` first responder, then retries
  after the content swap so a regular action's card is usable without a click. `previousFrontmostApp`
  is captured once per session (on `show(for:)`/`enterKeyMode`, never re-captured mid-session) and
  re-activated on `exitKeyMode`/`hide`.
- Search and content modes suspend distance and scroll-wheel auto-dismissal while
  `modeStore.mode == .search` or `.content`, so typing or scrolling inside the card does not close it.
  In action mode, horizontal trackpad/Magic Mouse scrolling or swipe events over the main bar or group
  sub-bar page that surface instead of dismissing (`PopupPageSwipeRecognizer` + `modeStore.pageStepRequest`);
  the claimed surface stays latched through momentum and page-width resizes. Horizontal scrolls elsewhere
  are ignored rather than dismissing; only vertical scrolling accumulates dismissal.
  Dragging a result card sets `hasUserMovedCard` only to keep `keepPanelOnScreen` from snapping it back;
  it no longer pins the card. Only `modeStore.mode == .content && modeStore.isCardPinned` sets
  `cardIsModal` so the card survives outside clicks, window key-resignation, `.swipe` gestures, and
  app switches (including source-app reactivation in `.search` and `.content`). Unpinning a visible
  card restores key status (`restoreKeyFocus`) so subsequent focus changes dismiss it, Space changes
  (`workspaceActiveSpaceDidChange`) still dismiss all popups including pinned cards, and fresh
  `show(for:)` / `startTestSession` calls clear `isCardPinned` and `hasUserMovedCard`.
- The floating bubble panel is gone, and content renders inline. The second `PopupPanel` (and its
  `showBubble`/`hideBubble`/`bubbleBlocksDismiss` machinery) was removed, action/AI result
  content renders inside the single panel via `.content` mode (`PopupModeStore`) as a native
  SwiftUI `ResultCardView`. The card is general, not AI-specific: any text-returning action lands
  there with its customization-resolved icon (`DeliveryContext.actionIcon`, snapshotted by the same
  perform paths as `actionTitle`); AI streaming deliveries pass no icon and keep the sparkles glyph. `StatusBadgeModel` and the old `.info`/`.result`/`.menu` emphasis
  model are gone, and the inline status banner is gone too: every `StatusFeedback` renders as a
  floating toast (`ToastPanelController`) with no queue, statuses appear near the cursor, and
  `showsLoading` actions (manifest `"loading"`) use the early-close spinner toast.
  Fresh toasts capture the cursor position and prefer a clear position above the pointer or
  action/group bar before using space below or beside it. Above-bar preference is limited to
  140 pt from the cursor so tall cards do not send feedback far away. Toasts avoid screen edges.
  They stay fixed during mouse movement; loading completion retains the initial
  position. Toasts without a popup use the same cursor-relative placement. Capture-toast ownership
  is tracked by presentation ID, so closing an OCR popup does not hide a newer action-result toast.
  Toast windows also use `canJoinAllApplications` for other apps' fullscreen Spaces. A bounded
  150 ms visibility check replaces an invisible/off-Space window once per presentation, retaining
  the content, position, and dismissal timer without activating OpenClip. New shows and hide
  invalidate the check. Actual fullscreen pixels still require validation on the affected Mac.
  All toasts, including cancellable loading pills, reserve `toastShadowInset` inside the
  window. Cancellable pills use a subtle theme-aware inset rounded hover tint,
  preserving their outer chrome while displaying an × and “Cancel Task”. Shadows render inside the
  window so they are not clipped. The container excludes the ring from
  view hit-testing; true cross-application click-through for interactive toast rings still
  requires window-level mouse-event routing (returning nil from hit-testing alone is insufficient).
- Result-card fitting runs on entry into content mode and on settled updates (`!isStreaming`).
  A streaming card locks its dimensions on entry (`resultCardSize`/`isSurfaceUserSized`), so
  steady-state streaming chunks in existing content mode update text in place without calling
  `fitPanelToContent()`. Each fit increments `resultCardLayoutGeneration`; the synchronous fit and
  its main-queue and 0.05 s safety-net retries bail out unless that generation still matches and
  the popup is still in content mode, and only settled retries call `focusResultCard()`.
  Completion (settled `showResultCard`) refits and restores focus. Generated `<title>` extraction
  stops after the first non-empty title per stream (both live chunks and settled fallback).
- Search and result-card footers share separate theme-aware buttons.
  `PopupFooterButtonChrome` uses a native `.glassEffect` capsule for the glass theme on
  macOS 26+, with a material/tint fallback; secondary actions are neutral and the primary action
  uses the accent color. In light mode, primary glass buttons use a full-opacity accent base and
  glass tint to avoid washing out the color beneath white labels. Buttons are capsules with compact targets and a 6pt gap, with an 8pt
  trailing inset so the final button sits closer to the popup edge.
- The search header can move the popup. Dragging its magnifying glass or the clear strips above
  and below the text field uses the result card's panel-drag path; editing and selecting search text
  remains on the text field. The pre-search bar frame moves by the same delta so leaving search
  returns the bar to the dragged position. The trailing source indicator shows whether the active
  action context is the selection or clipboard. It is read-only; Tab is reserved for a future
  palette action and is currently consumed without changing focus or input.
- Define has a single display picker. Popover mode is a system Look Up popover, not inline
  content. `DefineAction` exposes one `definitionDisplay` picker (`card` default / `popover` /
  `dictionary`), replacing the old `openInDictionaryApp` boolean; a legacy `true` migrates to
  `dictionary` once at launch (`BuiltinRegistry.makeCoreBuiltins` →
  `DefineAction.migrateLegacyDisplayOptionIfNeeded`). `card` resolves in-process and lands in the
  result card like any text result; `dictionary` opens the `x-dictionary:` URL; `popover` returns the
  presenter-owned `ActionResult.showDefinition(word)` case, handled at the effect door by
  `NSView.showDefinition(for:at:)` anchored to the popup's content view. It has no card but is
  kept-open (`dismissesPopup == false`) so the popover keeps its anchor. Caveat: `PopupPanel` is a
  `.nonactivatingPanel`, so whether Look Up renders without an `NSApp.activate()` is unverified.
- File results preview inline by kind. `FileOutputKind`
  (`Core/Actions/FileOutputKind.swift`) classifies a `FileOutputPayload` into `image` / `pdf` / `text` /
  `other` from its MIME type, falling back to `UTType` conformance on the filename extension, so
  path-only results (no MIME) classify correctly; `isImage` is now `kind == .image`. `ResultCardView`
  routes on the kind: images keep the aspect-fitted `NSImage`/SVG preview, PDFs embed `PDFKit`'s
  `PDFView`, text-kind files load up to 100 KB and render inline monospace (an unreadable/binary file
  downgrades to `other`), and everything else (audio/video/office/archives/unknown) embeds
  `QLPreviewView` with a filename/size caption. The generic icon + metadata card (`NSWorkspace` icon)
  stays the fallback for a failed image or binary-text load, so a file result is never blank. The
  temporary-output filename map in `ShellProcessRunner.extensionForMimeType` gained the
  generated-document/media MIME types (md, csv, html, xml, yaml, rtf, docx, xlsx, pptx, wav, m4a, mov,
  webm) plus a `UTType` fallback instead of the old closed 11-entry list. ⌘S/⏎ save and ⌘C copies;
  Space no longer opens the Quick Look panel (the key is left to the focused preview), the generic
  fallback card keeps a click-only **Preview** button. Embedded `PDFView`/`QLPreviewView` previews
  render outside the card's outer `ScrollView` so their own scrolling isn't shadowed, PDF card
  sizing uses page 0's rotated crop box, and an unopenable PDF falls back to the generic card.
  Drag-out is scoped to the filename caption for embedded previews (leaving PDF text selection the
  page area) and stays whole-body for images and text files.
- `MathEvaluator` replaced crash-prone `NSExpression`. `CalculateAction` used to run
  `NSExpression(format:)`, which throws an uncaught Objective-C exception on malformed selection
  text like `+` or `1+` (crash). The pure-Swift `MathEvaluator` (`Sources/Core/Actions/MathEvaluator.swift`)
  returns nil (never traps) and supports `%` modulo. Regression coverage in
  `Tests/OpenClipTests/CalculateActionTests.swift`.
- Search rows render icons as `[icon | text]`. A `.text` icon in the icon column would
  duplicate the title, so `PopupSearchView.rowIcon` falls back to `ConfigurableAction.preferenceIconName`; all four
  `ActionIcon` cases render through the shared `ActionIconView` (`Sources/OpenClip/UI/Icons/ActionIconView.swift`),
  including Iconify-format symbols (`prefix:name`). The popup bar keeps its own `iconView(for:)`
  (`PopupView.swift`) because text icons there need natural width + horizontal padding, not a fixed frame.
- Iconify SVGs load through `IconifySVGLoader` (`IconPickerView.swift`): at most 6 requests at once,
  an 8 s timeout, 3 attempts with 0.4 s / 0.8 s backoff on network errors, 408, 429 and 5xx, and a muted
  `questionmark.square` instead of an endless placeholder (#156). Successes are cached for the session;
  failures are skipped for 30 s, then refetched when the view reappears. There is no tap-to-retry, because
  the tile sits inside the picker's selection button and the popup's action buttons. Search results drop
  multicolor sets, since the API returns them despite `palette=false`: `IconifyPaletteCatalog` asks the
  `/collections` endpoint for each prefix's `palette` flag once and falls back to
  `IconifyFetchPolicy.multicolorPrefixes` when that call fails. Only timeouts, lost connections and DNS or
  connect failures are retried; offline, cancelled and bad-URL errors give up at once.
  Fetches are one request per icon, not batched through `/{prefix}.json`.
- Popup sizing constants live in the App target. `PopupMetrics`
  (`Sources/OpenClip/UI/Popup/PopupMetrics.swift`) holds the UI-only values, `searchMaxRows`
  (5), `searchResultRowHeight` (32), `searchPeekRowFraction` (0.5), `popupMaxHeight` (300, the
  shared height cap for the popup panel, lifted per-session via `PopupPanel.heightCap` while the
  result card shows, since a user-resized card may be taller), the AI card bounds
  (`aiCardMinWidth` 220 / `aiCardIdealWidth` 320 / `aiCardMaxWidth` 360 / `aiCardMinHeight` 200 /
  `aiCardMaxHeight` 280, the max bounds only cap the content-driven default; the card's resize
  handles go up to the screen, see `PopupResizeGeometry`) plus placement/dismissal
  distances. The remembered card size is a popup preference declared in the App
  target (`SettingKey+ResultCard.swift`, next to
  `SettingKey+MenuBar.swift`) because it is pure presentation. `Core/Selection/Constants.swift` keeps only
  domain/runtime constants (timeouts, key codes, env vars, manifest keys).

- The Search all actions button is optional. `SettingKey.showSearchAllActions` defaults to
  true and is exposed under General → App. Hiding it removes its width reservation
  from popup pagination and updates the popup preview in Customize. The search hotkey stays available.

- AI result bodies render Markdown once settled. `MarkdownPresence`
  (`Core/Utils/MarkdownPresence.swift`) is a detection-only scan (no parsing): line-anchored
  constructs plus paired inline markers, checked outside fenced code blocks, with shell-comment
  (`# lowercase`) and glob (`* .swift`) guards; texts over 20 000 characters stay plain.
  `ResultCardView.bodyText` routes AI answers (`canFollowUp`) through `ResultMarkdownBody`
  (MarkdownUI, 13.5 pt body, toned-down heading scale) only when not streaming, refining, errored,
  or showing the diff. Copy/paste/drag keep using `payload.text`, so the Markdown source is what
  leaves the card. Card height uses the rendered body's measured layout height (PreferenceKey
  report, reset on payload change) and falls back to the source-text estimate before the first
  layout pass; width still measures the source text. `AIRequestSupport` carries a fixed formatting
  rule: replacement tasks return plain text, explanatory tasks may return Markdown. Remote images
  are disabled with custom `ImageProvider`/`InlineImageProvider` implementations, so model output
  cannot trigger network fetches. Known gaps: no toggle back to source view (⌘D is the diff), and
  MarkdownUI brings NetworkImage + swift-cmark into the dependency graph.

- Extension text previews can declare a card format. `presentation` (`plain`, `markdown`, `code`,
  `diff`) resolves action → package → plain in `DefaultActionFactory` and rides `ActionChrome` →
  `DeliveryContext` → `ResultCardPayload`; a typed text result can override it via
  `.presentedText`. Copy/paste/drag ignore the presentation. `diff` reuses
  `TextDiff.isMeaningfulEdit` and falls back to plain text for large or unrelated results.

## AI providers

- Anthropic in-stream error events fail the request, even after text deltas. The error card or
  toast uses a localized message without the provider error body.
- CLI process waits are event-driven (`Process.terminationHandler` with a semaphore for captured
  commands and a checked continuation for streaming) instead of polling; cancellation and timeout
  terminate the process group. Streaming reuses one `JSONDecoder` for Codex JSONL lines.
  `CLIExecutableCache` keeps its login-shell PATH for five minutes and still invalidates on refresh.
  Configured Codex/Copilot models are loaded off-main by `AIConfigureForm`'s `.task` and folded into
  its resolved model list, keeping `defaultModels` free of synchronous config-file reads.
- The custom loading toast spinner respects macOS Reduce Motion. Reduced motion uses a static hourglass, and the animation is discarded if the setting changes during a run.
- Apple Intelligence is gated by one availability source. `AppleIntelligenceAvailability`
  (`Sources/OpenClip/AI/AppleIntelligenceAvailability.swift`) folds the `#available(macOS 26.0, *)`
  floor together with `SystemLanguageModel.default.availability` (`deviceNotEligible`,
  `appleIntelligenceNotEnabled`, `modelNotReady`) into one `Status`, and owns the copy for each. The
  Preferences status row (`AIConfigureForm`) and the provider's runtime errors both read it, so they
  can't disagree about *why* the feature is off. The Apple picker segment is still selectable on
  unsupported machines, it explains rather than disables.
- The Apple provider uses guided generation, not tag scraping. `AppleIntelligenceResponse`
  (`@Generable`, in `AppleIntelligenceProvider.swift`) declares `result`/`title`, so the framework
  constrains the model's output; the provider re-emits those fields via
  `AIRequestSupport.taggedResponse` into the `<result>`/`<title>` contract that the palette, result
  card, and save-as-tool flows already parse. `systemPrompt(structuredResult:)` swaps the tag
  instructions for schema-field wording, because asking for tags would make the model embed them
  inside the fields; `taggedResponse` additionally runs values through `stripTagMarkup` for the same
  reason, since the palette's text-shaped prompts still say "inside <title> tags".
- One name per response. `<title>` carries the short name for the work, a task heading for the
  answer card, or a reusable action name when saving a palette instruction as an AI tool. Which
  style to produce is the flow's business and lives only in the prompt wording
  (`PaletteAIPrompt.saveToolTaskPrompt`); one generated name serves both the preset title and the
  card heading in the save flow.
- `tokenCount` is only used as a pre-flight guard. The provider counts tokens (macOS 26.4+) and
  compares against `contextSize` only when the input exceeds `tokenBudgetCheckThreshold` (2000
  chars), throwing `requestTooLarge` before paying for a doomed generation. Oversized selections are
  not auto-routed to another provider.
- macOS 27 APIs are not yet adopted. `PrivateCloudComputeLanguageModel`, the new `LanguageModel`
  protocol, and the Vision-backed tools (OCRTool/BarcodeReaderTool) are macOS 27 / Xcode 27 only and
  are absent from the 26.5 SDK this repo builds against, so they cannot be referenced at all
  (`#if canImport(FoundationModels)` is already true on 26.x, so a symbol reference breaks the
  build rather than failing at runtime). Adding Private Cloud Compute and the model-abstraction
  refactor is deferred until the toolchain is upgraded.

## Screen text capture

The menu bar and the dedicated ⌥⌘O shortcut start Apple's interactive region selection
(`/usr/sbin/screencapture -i`) and run Vision OCR locally on the resulting image. The system tool
owns the crosshair, the non-activating selection surface, the mouse grab, multi-display geometry,
and full-screen Spaces; OpenClip never activates, so the source window keeps focus and Safari
AutoPiP and full-screen Spaces are unaffected. The PNG is eagerly decoded into an owned `CGImage`
before the temp file is deleted, so Vision always has pixel data without a second full-size RGBA
bitmap redraw. On macOS 27.2 a 600×300 pt selection produced a 1202×602 px
image, so the system path keeps the display's native scale. Captured text opens the ordinary action
bar beside the pointer's position when the selection finished, using the standard popup gap and
`SelectionSource.ocr`. Interactive mode does not report the selected rectangle on this OS, so
`selectionBounds` and the drag-direction hint are nil; if the pointer moves more than eight points
while recognition runs, the popup follows its current location. A one-second arrival grace avoids
distance-dismissal from cursor movement during recognition. Switching to another app cancels the
pending OCR delivery.
OCR sessions permit Copy and other actions that accept text. Extension `requirements.input` now
separates optional input, nonblank text, a live selection, and a confirmed editable selection;
legacy `requiresSelection` maps to `text`/`optional`. OCR satisfies `text`, while selection-bound
requirements reject OCR and clipboard sources. `requiresPasteTarget` describes destination support
independently from input source. At the result-delivery boundary, OCR cut/paste effects are converted
to Copy and simulated paste is dropped, including direct and loading action paths. Actions that
require a live or editable selection recheck the captured selection generation and target before
their effects run. This check does not sandbox scripts or prevent arbitrary side effects authored
inside them. Catalog manifests using the new fields must wait for the first app release that enforces
them; the current source version (1.7.3) is not a confirmed compatibility floor. The OCR flow silently copies nonempty recognized text by default, then opens the action
bar. The “Copy to Clipboard Automatically” checkbox beneath Capture Text in General → Shortcuts
can disable the copy. Successful capture has no toast: the action bar is the feedback. Failures
use a content-free `ToastPanel` near the pointer; placement prefers above the cursor and chooses a
clear nearby side when the popup, a group bar, or screen edges obstruct it. The position never
follows mouse movement, and the toast auto-dismisses after 1.2 seconds. The action panel never
grows, shrinks, or moves for feedback. OCR group sub-bars prefer opening below the actions;
hover tooltips avoid the toast. Dismissal and new sessions clear it.
Copy uses the shared clipboard coordinator and rechecks cancellation/session validity after
acquiring its lease, so superseded recognition does not overwrite the clipboard. Screen Recording access is
requested by the system on
first capture with bounded permission polling rather than an indefinite monitor. Errors are mapped by cause: a declined permission points to System Settings, while an
unreadable selection and a Vision failure get their own messages. A hotkey
pressed in a paused or excluded app shows a "Paused" toast instead of doing nothing. Selection monitoring
is suppressed and pending OCR is cancelled through the capture request token, so stale OCR results
cannot replace a newer popup; cancelling also cancels the Vision request itself.

Capture Text deliberately does not own the selection overlay. macOS only honors `NSCursor` changes
and cursor rects for the active app, so a custom crosshair over a non-activating panel would need
either activation (which blurs the source window and can enter Safari PiP or switch Spaces), the
private `SetsCursorInBackground` connection property plus an Accessibility event tap (what
RetinaShot and Snapzy do), or ownership of the selection surface itself. Delegating to
`/usr/sbin/screencapture -i` is the root-level fix: the system process already has a
non-activating, full-screen-capable selection surface, a WindowServer event grab, and a registered
crosshair, so OpenClip never touches the cursor. The trade-off is Apple's selection UI rather than a
branded overlay, and no selected rectangle for `selectionBounds` in interactive mode. A
"Recognizing text…" spinner shows near the release point until the popup or a failure toast replaces
it. Escape is handled by the system tool; the global cancel shortcut terminates the child process as
well.

Vision recognition is the only slow stage and is prewarmed. `VisionTextRecognizer` runs a real
recognition on a small rendered text image at launch and when a capture starts. The first accurate
Vision request after macOS evicts its text model can take tens of seconds, while warm requests take
about 100 ms; a blank warm-up image does not load the text model. Real recognition cancels any
in-flight warm-up and refreshes the warm-up timestamp. The recognition time is logged on
the `selection` channel. The system selection process adds its own startup cost before the
crosshair appears; there is no supported way to prewarm `/usr/sbin/screencapture`.

Recognized lines keep Vision's own order, which is already reading order including column by column;
`RecognizedTextLayout` only joins a fragment that continues the previous line with a space. Sorting
lines by height interleaved multi-column text.

## Unused / latent

- `ActionContext.modifiers` is currently unused. No action reads it; `PopupWindowController`
  passes `modifiers: []`. The click intent itself *is* plumbed: `ActionContext.isSecondaryClick` is
  set from
  the run's resolved intent by the bar/sub-bar/palette perform paths (right-click or ⇧-click via
  the bar/sub-bar mouse intent; ⇧⏎ and the ⇧⏎ footer badge via the palette's own `replace` flag,
  passed explicitly through `onWillPerformAction`/`onRunLoadingAction`) and read by `DefineAction`
  to copy a definition headlessly. True modifier keys (⌘/⌥) still don't reach actions.
- Paste delivery is now standardized but relies on the probe. Leaf `.paste` results are
  re-decided by `ActionResultDelivery` (App target) per the rule in the dev-guide §5b: a secondary
  click uses the declared `secondary` outcome (else derives `.copy` from a `.paste` primary), and
  the unified `PasteAvailability` answer (per-app rules win, AX `PasteAvailabilityProbe` fills
  in) downgrades a chosen `.paste` to `.copy` when it says no; otherwise the requested paste is
  honored. The delivery inputs are snapshotted at perform time, before
  the dismissing `hide()` clears the session context, so `denyPaste` holds even for pastes that
  dismiss the popup, and the AI card's Paste/Copy buttons are explicit requests
  (`performCardEffect`) that carry no delivery context and are never re-decided. The live probe
  (`PasteAvailabilityProbe`) needs
  Accessibility permission and
  walks the target's Edit ▸ Paste AX menu item; without AX it returns "unknown", which hides
  built-in Paste only when a destination is confirmed unavailable. Text insertion is separate
  evidence (AX settable state), so text paste requires confirmed editability and degrades to copy
  instead of trusting the app-level menu. The exception is a selection that was actually read
  through the standard ⌘C path in an app configured for keyboard copy: there an enabled Paste
  command is the editing contract, so a live selection may paste. A configured `keyboard-copy`
  policy alone is not enough: apps such as Slack and Discord still read their messages through
  Accessibility first, so a read-only message keeps the strict check. A browser's web-area policy is
  excluded even when its read falls back to keyboard copy, so a read-only page still copies.
  `modeStore.canPaste` still feeds the card's Paste button
  and palette labels, while Paste/Cut visibility comes from their `isEnabled` gates
  (`ActionEligibility`). The probe is started by the trigger sites in parallel with selection
  retrieval and applied before the first frame (probe-before-render, nothing cached), so a
  same-app focus-context change re-probes cleanly. The click-intent capture reads
  only ⇧ (not ⌘/⌥); the bar/sub-bar take it from mouse-down, while the palette resolves it itself
  (`replace` for ⇧⏎ / the ⇧⏎ badge, else the captured mouse intent) and passes it explicitly into
  the delivery snapshot, and entering the palette resets `pendingClickIntent` so a keyboard run
  never inherits the right-click that opened a group's scoped palette. Since Task 4, each action's
  declared `Action.delivery` (a distinct
  secondary outcome + per-click `primaryToast`/`secondaryToast`) is snapshotted alongside the click
  intent and fed into `resolve`, and the returned tuple's toast is rendered directly, the manual
  `isDowngradedToCopy`/`isCopyDefinition` inline toast detection was removed in favor of the resolved
  `.toast`. Since Task 8, a script-emitted `.toast` (or any result whose `containsToast` is true)
  suppresses the delivery companion toast entirely, one toast per run, and `keepVisible: true`
  stops a toast's auto-dismiss and keeps the popup open (a `.toast` dismisses by default). Only the
  SwiftUI inline perform path snapshots via the new `onWillPerformAction` closure;
  the completion-button paste path (`PopupView` `onResult(.paste(word))`) routes through
  `deliverResult`, which clears `pendingDelivery` right after its snapshot (single-use per perform),
  so a prior non-dismissing action's declared delivery can never leak onto a completion paste. The
  force-copy probe short-circuit skips the AX walk for a secondary click whose outcome is a copy;
  a declared `.paste` secondary is the exception and still probes, so it is honored when the target
  can paste (and downgrades to copy when it cannot). Implicitly returned text
  (runtimes emit `.text`, never auto-dismissing) is resolved by `ActionResultDelivery.resolve`
  using the action's author output contract (`output` and `result` in manifest / `ActionChrome`),
  optional user per-action delivery override (`ActionCustomizationManager`), the universal secondary-click
  Clipboard Invariant, and unified AX paste availability: a paste outcome probes like any paste
  and downgrades to copy when the target can't paste, a copy outcome delivers a native copy with no toast,
  and a preview outcome keeps the popup open for the card render, dismissal for `.text` is decided by
  the controller's `shouldDismiss`, not `dismissesPopup`. The loading re-show path (`settleLoadingResult`)
  re-creates the popup from the pre-early-close selection snapshot to present the card.
  - Target application and delivery context are snapshotted before perform. Asynchronous actions snapshot
    the target application, app policy, and declared delivery into an `inFlightDeliveryContext` (or local task
    constant) before performing. If the user switches applications while an asynchronous action is executing,
    `resolveDelivery` detects that the target application is no longer active and downgrades `.paste`
    to `.copy` with a "Copied" toast to prevent pasting into the newly focused application.
  - Re-show binds to the current frontmost app. The loading-preview re-show
    (`settleLoadingResult`) re-creates the popup from the selection snapshot, but `hide()`
    clears `previousFrontmostApp`, so the re-show re-captures whatever is frontmost at settle
    time, if the user switched apps during a multi-second spinner, dismissal reactivates that
    app. The card's paste probe correctly targets the snapshotted app; only dismissal's
    reactivation is affected.
  - Sequences resolve item by item. `ActionResultDelivery` selects and probes each item of a
    `.sequence`. A declared secondary replaces the whole sequence once before that walk. The popup
    runs each remaining item after the previous item is complete.
- **HotkeyManager.executor pattern** (`HotkeyManager.swift:22`): a latent `Task { @MainActor in`
  inside the shortcut callback could be hardened to an explicit executor; optional.

## Concurrency

- AX caller deadlines and worker lifetimes are separate. Inspect, menu press,
  paste probes, and copy-menu probes run on concurrent background queues with independent
  watchdogs. A deadline resumes the caller promptly, but the worker retains its concurrency
  permit until the synchronous AX work returns. At saturation, new work fails fast rather
  than adding abandoned threads. OS messaging timeouts and aggregate menu-walk deadlines
  still cannot forcibly terminate a synchronous call already executing.
- Effect-door blocking work stays off the main actor. Image-file copy decodes and encodes
  TIFF + PNG with ImageIO in a detached task before taking the pasteboard lease, applying source
  orientation via the thumbnail transform; SVG/special formats fall back to
  `NSImage`/`SDImageSVGCoder` only when ImageIO cannot decode. Shortcut temp-file write and cleanup
  run detached with cleanup on both success and failure; the launch-time stale `.ics` purge runs
  detached with the launch cutoff so current-session events are never removed. Firefox
  private-window detection and SmartCut/SmartPaste AX work use `BoundedAXRunner` utility workers
  with fail-open deadlines (0.2 s / 0.15 s). SmartCut's bounded timeout race only reads a plan;
  applying the plan is a separate awaited off-main step that rechecks the system-wide focused
  element/PID and deadline, and both ⌘X/⌘V paths recheck cancellation and target activation after
  any wait before touching the clipboard or posting the key.
- Subprocess pipe reads are non-blocking (hang fix). `ShellProcessRunner` previously read stdout/
  stderr with blocking `readToEnd()` tasks and a `Task.sleep` watchdog, both can be starved, so a
  child (or grandchild) holding a pipe open could wedge the cooperative pool and hang the test
  suite indefinitely (observed mid-suite in `ScriptActionTests.testScriptExecution`). The runner now
  uses a GCD timer watchdog + GCD `readabilityHandler` reads + synchronous stdin close. This claim
  covers only the pipe reads: `process.waitUntilExit()` still blocks its detached thread until the
  child exits, bounded only when the invocation carries an explicit `timeout`, which arms the
  watchdog; with none (the default) it runs until the child exits or the caller cancels. At timeout
  the watchdog starts descendant cleanup (the child, the process group when the child is the leader,
  and remaining descendants).
  `waitUntilExit()` waits only for the direct child; descendant SIGKILL is scheduled asynchronously
  and may finish after the wait returns. Descendants come from a `proc_listchildpids` walk of the
  child's own subtree (not a scan of the whole process table), snapshotted with start times before
  `terminate()`. Two limits remain: a probe that reports 0 children is still read once, because a
  spurious 0 would silently drop a descendant; and a grandchild that reparented to launchd before
  the snapshot is unreachable by any pid walk.

## Selection retrieval

- Extension rich input is captured on demand. Per-action manifest flags `captureRtf`
  and `captureHtml` ask `RichInputAction` to prepare missing representations before the
  runtime executes, shared by bar/search/hotkey/loading entry points. The app's injected
  generation validator and source PID are rechecked after clipboard acquisition.
  `PasteboardCopyEngine` accepts a user-action lease and an awaited menu trigger, then
  restores the user's clipboard before returning captured input. Existing representations
  skip the extra copy; clipboard/OCR contexts never copy from another app. No unavailable
  source representation is guaranteed (HTML/RTF conversions remain the engine's fallback).
  Inline previews cannot request rich capture, preventing clipboard operations on hover.
  Explicit action-time Copy/capture ignores floating System UI recording panels after source
  activation, but still refuses full-screen screenshot pickers; a picker refusal has its
  own feedback instead of being mislabeled as a changed source.

- Built-in Copy uses the source application's native command for live selections.
  `CopyAction` returns the typed `copySelection` effect; the platform handler validates the
  captured PID and selection generation again after acquiring the clipboard lease and
  activating the source. OpenSelection's `NativeCopyOperation` holds user-action ownership
  through the bounded response window and leaves the app's clipboard items, private formats,
  and lazy data providers intact. Menu-copy policies use bounded AX menu workers. Cancellation
  after posting drains the response window; no plain-text fallback or restoration overwrites
  a successful/native or external copy. Clipboard change count confirms an observed update,
  not its provenance; external apps cannot be locked and late writes beyond the response
  window remain a platform limitation. OCR and explicit text/rich-payload results retain
  their supplied-output behavior. Cut still reconstructs plain text and is separate work.
  The project consumes the released OpenSelection package at `v2.16.1`; for local package development, switch `project.yml` back to `path: openselection`.

- Mouse gesture checks precede retrieval. A bounded AX hit-test of the original press rejects
  identifiable toolbar/titlebar chrome, including unchanged fullscreen windows, while
  allowing embedded text controls and web content. Unknown AX hierarchies fail open; generic
  document groups are not treated as chrome merely because they have a window ancestor, and
  neither is a bare `AXWindow` hit, apps with flat or lazily built AX trees (terminals, canvas
  editors, Electron before its tree exists) report their whole content area that way. Each
  rejection logs `monitor: skipped press on window chrome`. The hit-test never sets a messaging
  timeout on the system-wide element (that would change the process-wide AX default); its
  deadline race bounds it instead, as in `SelectionEditabilityProbe`.
  Multi-clicks also recheck window geometry after their settle delay for delayed zoom/resize updates.
- Automatic Copy needs a text cue from the gesture. A drag or multi-click is a selection *gesture*,
  not a selection: the pointer may have been on a scrollbar, a photo, a video, or window content,
  and the copy tier would post a real ⌘C against an app with nothing selected. AppKit answers that
  with the system alert sound and a flashing Edit menu (issues #210, #159, #109). `handleMouseUp`
  therefore requests the copy fallback only when the press, the drag (`mouseDragSawBeam`), or the
  release showed the I-beam (`textCue` in the selection log); arrow, pointing-hand, and unclassified
  cursors keep every AX strategy but never reach a synthetic copy for ordinary native apps. Copy-only
  policies (`keyboard-copy`) and browser web-area policies (`ax-web-area`) are exempt from the
  pre-AX cursor gate so custom-cursor web pages remain selectable; OpenSelection's copy-evidence
  gate blocks WebKit browsers (`safariGroup`) when an exposed `AXWebArea` reports no selection
  without a text cue (closing the Safari #210 hole) while Chromium/Firefox/Arc remain gated on an
  enabled Edit ▸ Copy command. Keyboard, hold, and hotkey paths are not gated.
- Capability facts are tri-state and decided in one place. `TargetCapabilities` carries text
  insertion (Accessibility settable state), pasteboard paste (the Edit ▸ Paste probe), whether the
  selection was actually read through the keyboard-copy fallback, and target liveness;
  `ActionEligibility` turns them into visibility and delivery decisions. Text insertion is
  element-level evidence: a read-only text view exposes a selection range but accepts no edits, and
  the app-level Paste command is enabled in browsers that cannot insert text at the caret. Cut and
  text paste therefore require positive editability (paste degrades to copy otherwise), except that
  a selection actually read through keyboard copy in an app configured for that fallback may paste
  on an enabled Paste command: there Accessibility could not expose the text surface, so the
  standard editing contract is the only positive evidence available. A configured `keyboard-copy`
  policy alone does not qualify, because apps such as Slack and Discord still read their messages
  through Accessibility first. Browsers keep the strict check even when their read falls back to
  keyboard copy, because their web-area policy means the fallback is not the app's editing
  contract. Clipboard and file payloads use the Paste probe because Finder, Preview, and canvases
  accept them without a text control. OpenSelection v2.16.5 reads settable state during inspect and adds
  `EditabilityProbe` for sessions that open without a selection. Extensions that declare
  `input: editableSelection` or `requiresPasteTarget` map onto the same needs; a keyboard-copy
  exception applies only to delivery, not to those declared gates.
  Residual debt: a loading action captures editability at selection time and does not re-probe
  the focused element at delivery, so a focus change inside the same app is caught only by the
  selection-generation check. `requiresLiveSelection` plus `OCRInputAction` remain a separate
  input-provenance axis from target capabilities.
- Mouse-gesture results must be where the gesture was. AX reports the document's selection,
  not the gesture's: Chromium's double-click selects the closest word even over a video, so a
  player with `opacity: 0` controls yields an invisible selection far from the click (issue #162),
  and a stale selection elsewhere looks the same. `SelectionGestureLocality` rejects a
  double-click result whose AX bounds miss the click point, or a drag result whose bounds miss
  the press-to-release rectangle (both padded 12 pt). Nil, empty, sub-2 pt, or off-screen bounds
  fail open. Triple-clicks are not checked: Chromium reports paragraph ranges as a 1×1 rect or
  offset by a line. Keyboard, hold, and hotkey reads are not checked either.
- Double-click reads no longer wait out a possible third press. Every multi-click read starts
  after the same 50 ms window-geometry settle, so a double-click popup appears promptly instead
  of after the system multi-click interval. A third press cancels a read that is still in
  flight; if the word popup already opened, the press keeps it up and the paragraph result
  replaces its content instead of dismissing and re-showing it. Title-bar zoom remains guarded
  by the pre-read chrome hit-test and the post-settle window-frame check.
  Mouse-up Paste availability inspection begins only after a valid text result is accepted.
- Clipboard operations share ownership. OpenSelection's pasteboard coordinator reserves
  the clipboard through preparation, activation, and the bounded delivery window. Posted
  captures drain independently of caller cancellation; permanent OpenClip copies queue behind
  committed operations. Snapshot inheritance and restoration check clipboard generations so
  intervening external writes survive. External apps cannot be locked: a write arriving beyond
  the configured capture/delivery window, or between an OS clipboard check and write, remains
  a platform limitation.
- Automatic copy is authorized separately from AX evidence. Weak evidence consults the
  Command-C menu state; evidence-required automatic capture needs a confirmed enabled command.
  Unknown or disabled commands refuse weak-evidence capture before clipboard mutation.
  Opaque media/item surfaces no longer waive the evidence requirement. Explicit hotkey and
  legacy opt-out callers retain their permissive fallback. Strong evidence
  bypasses the menu walk. Probes run off the main actor with independent caller deadlines and
  a cap held until workers exit. Capture checks cancellation, source PID, and overlays before
  posting. All hotkey retrieval paths bind authorization to their captured source PID.
- Selection reads return explainable outcomes. OpenSelection's `retrieveResponse`,
  `AutomaticCopyCapture.captureResponse`, and `PasteboardCopyEngine.captureResponse`
  distinguish empty selection, changed target, timeout, blocked copy, cancellation, policy
  refusal, worker saturation, and failure. Optional APIs remain compatibility projections.
  Core's `TextReadResponse` and `SelectionTriggerResponse` carry these through the bridge
  and hotkey/monitor paths. Clipboard fallback retains the original retrieval reason.
  Reports add an optional `readStatus` so older report JSON remains readable; outcome logs
  contain codes, never selected text or clipboard payloads.
- Mouse drags retain press-time text context. When a genuine drag begins with an I-beam,
  `MacSelectionMonitor` carries that weak cursor evidence into retrieval even if release happens
  over whitespace with an arrow/custom cursor. It does not waive the selection-evidence gate:
  unknown/disabled Copy commands and non-text object roles still block automatic Copy. The cursor
  snapshot is consumed on release and cleared on cancellation/app switches; popup positioning
  continues to use the actual release point.
- A completed drag or multi-click is itself weak Copy evidence. Electron pages often show an
  arrow or custom cursor over selectable text, and with no AX tree (Claude before the step below)
  the target has no role at all, so neither the cursor nor the role could justify Copy and every
  arrow-to-arrow drag was refused. `dragEnd`/`doubleClick`/`mouseUp` triggers now yield
  `selection-gesture:<trigger>` weak evidence, so Copy still needs a confirmed enabled Edit ▸ Copy
  (AppKit apps disable it with nothing selected). It never applies to hold, keyboard, or
  programmatic triggers, to image/item surfaces, or when AX exposes a web area that reports no
  selection (a Figma canvas object drag). A Chromium Copy command that reads stale or disabled
  still blocks; the menu-gate refusal now logs at debug with `menuState` and `evidence`.
- Electron apps get their AX tree on demand. Electron builds no web-content AX tree until a
  client sets `AXManualAccessibility`. `ElectronAccessibilityEnabler` sets it once per process
  (keyed by pid and launch date) for apps bundling `Electron Framework.framework`, off the main
  actor, on monitor start, app activation, and mouse-down; a failed set is retried on the next
  request. Chrome ignores the attribute and is not touched; enabling `AXEnhancedUserInterface`
  there is known to disturb window animations and window managers. The first gesture after
  activation can still race the tree build and fall back to Copy.
- Selection logging is summarized and correlated. Each retrieval emits one completion
  event with configured/winning strategies, reason, timings, retry counts and observed
  clipboard restoration. Poll-level details are trace-only. Task-local correlation follows
  capture and detached menu work; response IDs correlate monitor/hotkey delivery decisions.
  Reports retain structured metrics without duplicating the app's completion line. Phase
  measurements overlap; they are diagnostic boundaries, not additive latency components.
- Delayed paste checks observed selection freshness. Monitor invalidation advances a
  generation carried by selection contexts. Hotkey reads reject results after a generation
  changes, and popup delivery checks freshness before and after paste probing, downgrading
  stale paste results to copy. This covers observed mouse/keyboard field changes and app
  switches; programmatic focus changes without an observed gesture are not detected.
  It is not an AX focused-element identity guarantee, and arbitrary extension keystrokes
  remain outside this paste-result check.
- OpenSelection 2.15.4 contains the issue #159 automatic-Copy fix. `project.yml` resolves
  the remote exact version; the release points to `7bad227`. The package repository remains
  separate from OpenClip.
  Inspect and menu budgets use monotonic clocks. Inspect deliberately leaves the initial
  system-wide focused-app lookup at the process-default timeout to avoid mutating the
  process-global AX timeout. That call remains residual exposure; subsequent element
  reads are bounded. Shared-trace refresh can extend an overlapping retry worker's budget.
- Selection-to-popup diagnostics carry the retrieval trace. `SelectionContext.traceID`
  survives context transformations and correlates blocked delivery, placement failures,
  recovery, and related occlusion/dismissal events. Routine successful presentation is quiet.
  See `docs/logging.md`. Window state is evidence, not proof of on-screen pixels;
  pre-retrieval gesture rejection may have no retrieval trace.
- Popup fullscreen eligibility is explicit. The main panel uses `canJoinAllApplications`
  alongside `canJoinAllSpaces` and `fullScreenAuxiliary` to join other apps' fullscreen
  Spaces. At the first delayed visibility check, a visible non-key panel still off-Space
  gets one replacement panel with the existing hosting view and frame, only while its
  source PID remains frontmost. A separate presentation token invalidates checks on hide
  or replacement (including re-shows retaining an AI session). Resetting flags on the old
  window failed in live traces #102/#104/#106; the new window identity replaces that failed
  approach. Recovery is restricted to action mode. The content view and frame survive; recovery never activates OpenClip or makes the panel key. The second check logs
  unresolved placement. Automated tests verify the guards and bounded retry; actual
  fullscreen placement still requires WindowServer validation on the affected machine.
- Hover over fullscreen rides the panels' `.activeAlways` tracking areas, not the event
  monitors. While OpenClip is inactive over another app's fullscreen Space, the global monitor
  receives no own-window `mouseMoved` events (they are not "global"), the local monitor gets none
  (the non-activating panel is not key and the app is not active), and SwiftUI `.onHover` does not
  fire for an inactive non-key window, so hover highlights, tooltips, and the group sub-bar dwell
  all died in fullscreen. `PopupPanel.ContentView` and `SubBarPanel.ContentView` now install
  `.activeAlways` + `.mouseMoved` tracking areas (AppKit delivers these regardless of app/key
  status) and forward mouse movement, entry, and exit to `PopupWindowController.handleTrackingMouseMoved`,
  which drive the same `updatePopupHover`/`updateSubBarHover` pipeline. That path deliberately passes
  `toggleClickThrough: false`: with no monitor to notice pointer re-entry, toggling
  `ignoresMouseEvents` would strand the panel under the cursor. The monitors remain the source of
  click/scroll/key dismissal. A freshly shown panel syncs click-through from the live pointer when a
  global monitor exists, so a card that opens with the pointer on its shadow ring is inert from the
  first frame instead of resolving the cursor for an interactive transparent window. Panel
  `mouseExited` updates hover and sub-bar grace; it does not dismiss the main popup. Group and AI Tools buttons route SwiftUI `.onHover` solely through
  the local fallback; it cannot start or cancel dwell while cursor tracking owns hover. Both
  paths use the same target-transition handler, so duplicate entries and stale local exits cannot
  restart dwell or cancel a different group's timer. Pointer-distance dismissal in fullscreen remains dependent on monitor
  delivery and is not supplied by this tracking-area path.
- Adjacent group buttons share that corridor. While a sub-bar is open, `SubBarAim` keeps it
  when the pointer moves inside the triangle from its previous position to the open row's near
  edge, including across the next group button (#194). Leaving the triangle starts the same
  `SubBarAim.switchDwell` (200 ms) countdown as resting on the button; the next group then replaces
  the row. A non-group immediate neighbor uses the same triangle and dwell window, but its
  resolution is dismissal instead of a switch. The keep/switch/dismiss decision is a pure function
  of the pointer samples, the visible sub-bar rect, and the rest time.
- Tooltip and sub-bar windows follow the toast Space recovery. Both panels include
  `canJoinAllApplications`. Each show schedules one 150 ms check; a reused window that is
  invisible or off the active Space is replaced once, keeping its content view and frame,
  without activating OpenClip. Hide and a newer show cancel the check. Tooltip measurement
  falls back to the measured text size when the hosting view reports a zero `fittingSize`,
  so one miss cannot suppress later hovers. A fade-out completion orders out only the panel
  it animated, and a show from a hidden panel commits alpha in a zero-duration transaction
  before ordering front.
- Automatic reads are tied to the selection source process. The monitor uses the activated app
  from the workspace notification and cancels pending reads and clears the cached selection on a
  switch away from the source. Queued notifications for apps no longer frontmost, activation of
  the source itself, and OpenClip's own popup activation are ignored. Delivery rechecks the source
  PID and suppression after asynchronous retrieval, paste probing, editability probing, and inline
  prewarming, so a late result cannot show over another app. The injected copy capture also checks
  the original source PID before entering OpenSelection's capture, covering a switch that happens
  during AX retrieval before the package snapshots the frontmost PID. Mouse and keyboard passive monitoring
  both withhold copy fallback when automatic appearance is disabled or the app is `hotkeyOnly`;
  native AX reads still populate the shortcut cache.
- Window gestures are rejected before retrieval. OpenSelection's `SelectionGestureWindow`
  supplies the geometry snapshot; OpenClip's monitor records the top normal window
  under the initial press and compares that window's frame on release. A move, resize or missing
  window cancels retrieval even if the focused editor still exposes an old selection. Missing
  initial window metadata leaves ordinary selection detection intact; the copy authorization
  above still applies. This geometry check does not classify every custom control drag, or a
  window moved away and back to exactly its original frame within one gesture.
- The coordinator runs a targeted strategy chain with native AX prioritization.
  `retrievalMode` picks the entry point; retrieval runs that strategy and its fallbacks
  (native text controls fall back to keyboard copy unless strictly native; web areas cascade
  `ax-web-area → keyboard-copy`). Browsers resolve natively via `AXWebArea` in <1 ms with deep
  ancestor search (depth 25 + window search) and fall back to keyboard copy with a 0.6 s timeout,
  removing the legacy `browser-script` AppleScript subprocess churn and permission friction.
- Web-area settle-retry exhaustion is untested. The `.axWebArea` retry loop
  (`webAreaSettleMaxRetries` = 6, re-inspecting fresh each attempt) returns `nil` when the text
  never appears, but the exhausted path has no dedicated test, the loop is exercised only through
  fixture snapshots in `SelectionRetrievalCoordinatorTests`.
- Copy-path clipboard visibility caveat (mostly closed in OpenSelection 0.2.6). The
  `.menuCopy`/`.keyboardCopy` engine restores the archived items synchronously in the same
  run-loop turn as the capture read (no grace sleep; exposure is microseconds), tagged
  `org.nspasteboard.TransientType` + `AutoGeneratedType` + `ConcealedType` so clipboard managers
  skip it. A residual microsecond race remains for a clipboard manager polling `changeCount`
  between the synthetic copy landing and the restore; `pasteboardRestoreDelay` no longer gates
  the capture path (it only backs the paste-back `SelectionReplacer`).
- Hold-trigger clipboard fallback is structurally gated, not cursor-gated. The
  `MacSelectionMonitor` hold task inherits the clipboard only when the press point resolves to
  editable text via `pressIsOverEditableText` (and paste is not denied): an AX hit-test to a text
  control, or the focused editable element's frame covering the press (CodeMirror/Monaco's
  caret-anchored hidden textarea). The earlier I-beam-cursor signal was dropped, browsers render
  an I-beam over *read-only* selectable text, so it re-admitted the fallback over web articles.
  A "shared web area" widening was also rejected: it admitted any read-only page text while an
  input elsewhere held focus, which is the leak the gate exists to prevent. Residual limit: a
  custom-drawn editor exposing no AX text control at all (rare outside terminals, which are
  policy-excluded) will not fall back. `SelectionEditabilityProbe` runs the lookup on a dedicated
  concurrent queue, with the press coordinates and source PID captured before dispatch. A watchdog
  returns false at `axReadTimeout`; each AX message uses the remaining shared budget and no new
  read starts after the deadline. Actual workers are capped at `axMaxConcurrentInspects` and keep
  their permits until they exit, so timed-out workers cannot accumulate unbounded threads.
  Saturation fails closed (no clipboard fallback) while those workers finish. The main actor
  remains responsive throughout.
- OpenClip's own surfaces never feed gesture probes. When OpenClip owns focus or has a visible
  window, the palette editability probe returns unknown rather than resolve an AX focused element
  that may be its own SwiftUI overlay; unknown editability keeps paste on its safe copy fallback.
  A system-cancelled mouse press (`.mouseCancelled` on macOS 26+) clears the press point, gesture
  window, chrome flag, and pending retrieval/hold, and advances the press generation, so a hold
  that already fired but is still retrieving drops its delivery. A cancelled press never
  surfaces a popup.

## Test isolation

- **Shared reset for the app singletons:** `Tests/OpenClipTests/TestIsolation.swift` centralizes
  `TestIsolation.reset()`, clears `ActionRegistry.shared`, `ActionCustomizationManager.shared`,
  `RuleEngine.shared`, and `ExtensionManager.shared` (loaded actions, `onRegister`/`onUnregister`
  callbacks, and factory). The singleton-touching test classes call it in `setUp()`, so the suite is
  order-independent. `ActionCoordinator.shared` needs no explicit reset: it mirrors the registry's
  `@Published` state, which `ActionRegistry.reset()` clears.
- Tests must wire what they read. A test that expects loaded extensions to land in the shared
  registry must set `ExtensionManager.shared.onRegister` itself (see
  `GoldenExtensionPlatformTests.setUp`) rather than relying on wiring left behind by an earlier
  test class. Keep using `TestIsolation.reset()` rather than cross-class state.
- Store-backed behavior tests use `MemorySettingsStore`. The shared in-memory test double
  (`Tests/OpenClipTests/MemorySettingsStore.swift`) replaces `UserDefaults.standard` mutation in
  `CalculateActionTests`, `ActionRegistryTests`, `GoldenExtensionPlatformTests`, and
  `ActionCustomizationTests`. Prefer it (or `DefaultSettingsStore(userDefaults: suiteName)`) over
  writing the real preferences domain.
- Isolated in-memory test doubles and seams. Store-backed tests use `MemorySettingsStore`
  rather than writing the real preferences domain, and `SecretActionOptionStoreTests` redirects to a
  temporary file (`SecretStore.setFileURLForTesting`),
  eliminating live system pasteboard/keychain mutation during test runs.
- **Removed slow/flaky/environment-dependent tests:** the Apple Intelligence live-model test
  (`testAppleIntelligenceMatchesPresetPrompts`) made
  real on-device `LanguageModelSession` calls; `DebugLogEndToEndTests` polled `OSLogStore`
  with multi-second sleeps; `ScriptActionTests` duplicated `ScriptActionExecutionTests`; and
  interactive popup panel/toast/search UI tests requiring live window-server positioning were
  trimmed to optimize test execution speed and keep the unit test suite fast and deterministic.
  Core domain logic, validation, action execution, and isolation tests remain fully covered.

## Logging

- The single `Log` surface is in place. `Sources/Core/Log.swift` owns every `os.Logger` category
  (`settings`, `presentation`, `chrome`, `factory`, `coordinator`, `result-handler`, `shell`, `js`,
  `selection`, `extensions`, `ai`, `permissions`, `icons`, `updates`); all `print()` calls are gone. See
  `docs/logging.md` for the category table and filtering workflow.
- The level budget is conservative. Most messages are `.notice`/`.error`; `.debug` is used for
  defensive parses and transient network hiccups (filtered out by default in Console).
- The `chrome` category is reserved but unused. No popup-window-chrome code logs yet.
- `RotatingFileLogSink` keeps all non-`Sendable` state on its serial queue, including
  its `DateFormatter`. Its `@unchecked Sendable` depends on that rule (#45). Initial log-file
  preparation is queued asynchronously so launch does not block on directory/file I/O and stats;
  later `record`/`flush` work stays ordered after it on the serial queue.

# Popup appearance preview and pagination

The appearance preview uses one contextual sample (Calculate), text labels for Copy/Cut/Paste,
and fixed SF Symbol sample actions, with a presenter that ignores saved action customizations.
Its stable preview viewport pins the contextual island at a left inset as the main bar grows.
Per-action contextual exclusions do not change the static sample. The main bar's Actions Per Page setting
and width budget apply to the standard island independently of the contextual island.

Outer bar hover insets are 3 pt at each exposed edge, matching the vertical inset; sub-bars
account for their existing 1 pt row padding. Text buttons take that inset on the exposed side
only and offset the label by half of it, so the pill keeps its width and the word stays centered.
Contextual edge rounding uses island-local offsets independently of the global hover index,
including when the contextual island is on the right.

## Actions per page ([#148](https://github.com/ganeshmshetty/openclip/issues/148))

Appearance uses a Liquid Glass count stepper (2 to 24, default 6) with native press-and-hold
repetition. The former Fit to width toggle (`popupFitToWidth`) was removed; a stale stored value
is simply ignored.
Actual capacity depends on the popup display, scale, controls, and rendered action widths.

## Native content requirements (1.9.0 source)

Extension requirements now declare `content: ["url", "email", "date", "path", "phone", "address"]` (any listed type). A lazy, lock-protected cache on each immutable `SelectionContext` supplies the same ordered recognition results to applicability and JS execution; cursor/editability copies retain the cache. URL/email scans share their native link results. Content requirements classify an action as contextual while preserving user exclusions and existing input/destination/app/regex gates. JS receives deeply frozen `openclip.input.detected` arrays, and all JS HTTP/HTTPS effects preserve source-browser routing independently of content requirements. Open Link, Add Event, and Reveal in Finder share the native detector; Finder existence checks remain platform-side and bounded, with cached exact lexical candidates checked before cleaned alternatives so literal filename punctuation survives.

The former expression evaluator was retired. Manifests declaring `requirements.expression` fail decoding with an actionable migration diagnostic instead of dropping their gate. No catalog manifest used it in the implementation inventory. Path detection is lexical and does not guarantee existence; native date/phone/address recognition remains dependent on system formats. URL scanning now covers the complete selection rather than the old 2,000-character prefix. Very large selections may incur synchronous native detection latency once per requested type. Colors/JSON remain deferred. Arbitrary JS applicability callbacks now ship as the narrow, file-based `requirements.predicate` gate: one CommonJS function, read-only input, package-confined `require`, a 5 ms budget, and fail-open errors/timeouts. Contextual promotion follows the uniform narrowing-requirement rule and can be overridden with the action-level `contextual` boolean; user settings still win. Destination gates such as `requiresPasteTarget` do not promote on their own. Packages using content requirements reserve the 1.9.0 compatibility floor and must wait for its release before store publication.

## URL opening

Builtin Open Link opens all distinct detected web URLs in first occurrence order. Like Search,
it targets the recognized source browser, falling back to the system default otherwise. Every
JavaScript `openclip.openURL` HTTP/HTTPS effect uses the same routing, regardless of content
requirements; other schemes retain their system handlers. Effects run through the existing
BrowserTabOpener front-window scripting and LaunchServices fallback. JavaScript owns its loop
and deduplication when opening multiple URLs. Firefox has no tab scripting; from a private window
(detected by the English "Private Browsing" title suffix) it launches Firefox through LaunchServices
with `--private-window URL` and a forced new instance. A bare executable launch makes OpenClip the
TCC-responsible process on macOS 27, which cannot read the protected Firefox profile; LaunchServices
makes Firefox responsible instead. The forced new instance is required because LaunchServices drops
arguments when it reuses a running app. Firefox forwards the argv to the running instance and exits,
so the tab lands in the existing private window. A non-default Firefox profile can still miss the
remote port and start a second instance; OpenClip cannot read `profiles.ini` for the same TCC reason.

## Default app blocks

`DefaultAppRules.disabledApps` ships a `disabled: true` catalog rule for VMs, remote desktops,
emulators, and canvas-first apps. It is a normal rule layer: a user rule with `disabled: false`
overrides it, and the menu bar's **Disable in <App>** item writes exactly that override. `AppFilter`
is now only the never-target tier (OpenClip itself, Dock, SystemUIServer, the character palette,
PopClip, and the bundle-less Java launcher); it runs before the rules engine, so those identities
cannot be re-enabled from a rule file. `RuleEngine` stores one `AppRules` wrapper for `selectionRules`
and caches per-app built-in/user resolution inside its locked rule state; user-rule and website-rule
mutations invalidate that cache. `AppCatalog` partitions built-in patterns into exact bundle-ID sets
and wildcard/scoped patterns so exact matches avoid scanning wildcard lists.

Known UI gap: the Rules page lists only user rules. A default-blocked app therefore shows
"No App Rules Configured" there until the menu bar writes an override, and the row switch reads the
effective policy so it never claims a blocked app is enabled. Planned: one merged list with a
Default badge and Reset-to-default.

## Double-tap modifier trigger & website rule modes

- `DoubleTapModifierMonitor` listens for global and local `NSEvent` events (`.flagsChanged`,
  `.keyDown`, mouse downs, `.scrollWheel`, and workspace app activation — no `CGEventTap`, so it
  uses the existing Accessibility grant without an Input Monitoring prompt) and drives
  `DoubleTapModifierStateMachine` (0.30 s hold/gap thresholds). Any non-modifier key, extra
  modifier, click, real scroll event, or app switch interrupts the sequence; real scroll events also
  cancel an in-flight async retrieval task (`cancelTrigger()`), while zero-delta `.mayBegin`/`.cancelled`
  trackpad touch phases leave both intact.
- Popup-mode behavior differs deliberately across modes: when visible in `.actions`, a double-tap
  dismisses the bar; in `.search` or when `cardIsModal` is true for the active app, it is ignored;
  in `.content` (unpinned inline preview), it falls through to re-evaluate the live selection.
  Unlike `⌥⌘C`, empty selections are silent no-ops with no clipboard fallback.
- `WebsiteRule` (`WebsiteRuleMode`: `.disabled` | `.hotkeyOnly`) gives websites the same contract
  as app rules, with specificity precedence (section > site, subdomain > parent domain, literal >
  wildcard, `.disabled` on equal specificity) and legacy `"websites"` entries decoding as `.disabled`.
  `MacSelectionMonitor` skips all retrieval and clears `latestSelection` on `.disabled` sites, keeps
  AX-only passive caching on `.hotkeyOnly` sites, and blocks Hold Mouse on both. Explicit triggers
  (`HotkeyManager` `⌥⌘C`/action hotkeys and `DoubleTapModifierMonitor`) check `BrowserDocumentURL`
  with `ignoreCache: true` whenever a `.disabled` website rule exists, and `MacSelectionMonitor`
  invalidates the browser URL cache on `.command`/`.control` shortcuts so tab switches never serve a
  stale allowed URL.
