# Architecture

OpenClip is a macOS 14+ floating-popup utility written in Swift 6 (`SWIFT_STRICT_CONCURRENCY: complete`). The Xcode project is generated from `project.yml` via XcodeGen.

## Targets & packages

```mermaid
flowchart TD
  OpenClip["OpenClip (macOS App)"] --> Core["Core (Framework)"]
  OpenClip --> OS["OpenSelection (Local SwiftPM: Packages/OpenSelection)"]
  OpenClip --> OSD["OpenSelectionDiagnostics (Local SwiftPM)"]
  OpenClip --> Deps["SPM: KeyboardShortcuts, SDWebImageSwiftUI, Sparkle, MarkdownUI"]
  Core --> OSC["OpenSelectionCore (Local SwiftPM)"]
  Core --> NL["NaturalLanguage.framework"]
  Tests["OpenClipTests (Unit Test Bundle)"] --> OpenClip
  Tests --> OS
  Tests --> OSD
```

- **`Core` (`Sources/Core/`)**: Pure domain framework. Zero `AppKit` or `SwiftUI` imports. Owns action models (`Action`, `ActionChrome`, `ActionResult`, `ActionVisibility`), catalog & ordering (`ActionRegistry`, `ActionCoordinator`, `ActionSearch`), typed settings (`SettingsStore`, `SettingKey`), app rules (`RuleEngine`), snippet/manifest parsing, shared subprocess execution (`ShellProcessRunner`), and `Log`.
- **`OpenClip` (`Sources/OpenClip/`)**: macOS app target. Owns AppKit panels and SwiftUI views (`UI/Popup`, `UI/Preferences`, `UI/Onboarding`, `UI/Design`), action runtimes (`OpenClipJSHost`, `AppleScriptRunner`), AI providers (`AI/`), OCR (`Platform/OCR`), side effects (`ActionResultHandler`), secrets (`SecretStore`), and `AppDelegate`.
- **`Packages/OpenSelection/`**: Standalone zero-dependency local SwiftPM package (`OpenSelectionCore`, `OpenSelection`, `OpenSelectionDiagnostics`, `openselection-diagnose`) providing selection monitoring, AX/pasteboard/keyboard retrieval cascade, explicit copy/replace, edit/paste probes, `ApplicationFocus`, `Permissions`, and structured diagnostics (with a minimal DocC catalog at `Sources/OpenSelection/OpenSelection.docc/`). Runs headlessly via `swift test --package-path Packages/OpenSelection`.
- **`OpenClipTests` (`Tests/OpenClipTests/`)**: Flat unit/integration test target. Runs with zero skips in headless CI (`./scripts/test.sh`); uses `TestIsolation.reset()` and `MemorySettingsStore`.

## End-to-end data flow

```mermaid
flowchart LR
  Sel["OpenSelection\n(AX / Copy Cascade)"] --> Mon["MacSelectionMonitor"]
  Mon --> Popup["PopupWindowController\n+ PopupView"]
  Popup --> Coord["ActionCoordinator\n+ ActionRegistry"]
  Popup --> Run["Action Runtime\n(Builtin / JS / Shell / AppleScript / URL / AI)"]
  Run --> Res["ActionResult"]
  Res --> Handler["ActionResultHandler\n(Paste / Copy / URL / File / Toast)"]
```

## Single-owner subsystems

Each cross-cutting concern has one entry point; callers must not bypass it:

| Concern | Owner | Rule |
| :--- | :--- | :--- |
| **Settings** | `SettingsStore` + `SettingKey<T>` (`Sources/Core/Settings/`) | No new `UserDefaults.standard` calls. Inject `SettingsStore` in Core (defaulting to `DefaultSettingsStore.shared`). |
| **Secrets** | `SecretStore` (`~/.openclip/secrets.json`, `0600`) | All API keys and secret extension options live here, never in UserDefaults. |
| **Action catalog** | `ActionCoordinator` (`Sources/Core/Actions/`) | Composition root. Managers emit `onRegister`/`onUnregister` callbacks; nothing else mutates `ActionRegistry.shared`. |
| **Presentation & chrome** | `ActionCustomizationManager` + `ActionChrome` | No `switch action.id` or concrete type checks in UI. Preferences icons use `ConfigurableAction.preferenceIconName`. |
| **Action construction** | `DefaultActionFactory` (`Sources/OpenClip/Platform/Extensions/`) | Implements `Core`'s `ActionFactory` protocol in the app target where runtimes live. |
| **Side effects** | `ActionResultHandler` (`Sources/OpenClip/Platform/Effects/`) | Owns copy, paste, open URL, file preview/save, share services, and toasts. `PopupWindowController` handles windowing and input only. |
| **Subprocesses** | `ShellProcessRunner` (`Sources/Core/Extensions/`) | All subprocess-spawning actions (`shell`, `scriptfile`, `applescript`, `shortcut`) and `CLIProvider` share its capture/streaming/throwing entry points, shared-deadline EOF pipe draining, and process-group/descendant watchdog. |
| **Browsers** | `BrowserClassifier` (`Sources/Core/Rules/`) + `PlatformBrowserProbe` (`Sources/OpenClip/Platform/`) | `PlatformBrowserProbe` owns the single Launch Services adapter, snapshot, and invalidation path; `BrowserClassifier` owns classification, link-router patterns, and cached `Info.plist` / AppleScript metadata. `OpenSelectionCore` retains only a `package`-internal static browser pattern table and bundle-layout `engine(forBundleURL:)` in `AppCatalog`. `BrowserCatalog` and `BrowserTabOpener` consume that seam; `BrowserDetector` handles URL-routing policy only. |
| **Logging** | `Log` (`Sources/Core/Log.swift`) | Never use `print()` (except CLI stdout in `AppDelegate`) or raw `Logger(...)`. See [`logging.md`](logging.md). |

## Hard invariants

- **Never-key popup panel**: `PopupPanel` stays non-activating / never-key unless explicitly switched into search or interactive input mode; do not alter activation policy or key behavior for visual effects.
- **Off-main blocking work**: Never run blocking AX probes, pasteboard reads/writes, subprocesses, or network calls on `@MainActor`. AX probes must never target OpenClip's own windows.
- **Pasteboard safety**: Synthetic copy restores use transient/auto-generated pasteboard markers—never `ConcealedType`. Concealed password-manager items are redacted from JS `openclip.pasteboard`.
- **macOS 14.0 floor**: Gate macOS 26/27 APIs behind `if #available`; do not raise the deployment target.
- **Localization**: `Sources/OpenClip/Resources/Localizable.xcstrings` is the single source of truth across both `OpenClip` and `Core` (verified by `python3 scripts/check_localization.py`).
