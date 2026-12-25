# OpenSelection

A standalone, zero-dependency Swift 6 SDK for reading, monitoring, copying, and replacing text selections across macOS applications (macOS 14+).

`OpenSelection` extracts selected text, screen bounds, rich representations (HTML, RTF, raw pasteboard flavors), and source application metadata using a deadline-bounded cascade over Accessibility, AppleScript (Microsoft Office), `Edit ▸ Copy` menu presses, and synthetic ⌘C with clipboard preservation.

It depends only on Apple system frameworks (`AppKit`, `ApplicationServices`, `CoreGraphics`, `Darwin`, `Foundation`, `os.log`, `os.lock`) and compiles in Swift 6 language mode with `InternalImportsByDefault` and complete strict concurrency checking.

---

## Products & Layout

`Packages/OpenSelection` exposes four SwiftPM products:

| Product | Role |
|---|---|
| `OpenSelectionCore` | Pure domain models (`Selection`, `RichText`, `CaptureOutcome`, `CapturePolicy`, `AppRule`, `AppRules`, `TargetApp`, `PasteboardFlavor`). Zero AppKit imports. |
| `OpenSelection` | Main macOS SDK (`OpenSelection`, `SelectionCenter`, `EventConfiguration`, `CopyOptions`, `ReplaceOptions`, `ApplicationFocus`, `Permissions`, `OpenSelectionError`, diagnostics vocabulary). Re-exports `OpenSelectionCore`. |
| `OpenSelectionDiagnostics` | Reusable diagnostic sinks (`OSLogSink`, `RingBufferSink`, `SignpostSink`), `SelectionInspector`, and `CascadeReport`. |
| `openselection-diagnose` | CLI inspector for Accessibility capabilities, focus, and live capture cascades. |

Run the package tests from the repository root:

```bash
swift test --package-path Packages/OpenSelection
```

---

## Quickstart

### Zero-Config Entry Points (`OpenSelection`)

For one-off calls using default configuration and `AppRules.builtIn`:

```swift
import OpenSelection

if let selection = await OpenSelection.selection() {
    print(selection.text)
}

let outcome = await OpenSelection.capture(formats: .rich)
try await OpenSelection.copy()
try await OpenSelection.replace(with: .plain("Updated text"))
let permissions = OpenSelection.permissions

for await event in OpenSelection.events() {
    if case .selected(let selection) = event.outcome {
        print(selection.text)
    }
}
```

### Stateful Client (`SelectionCenter`)

Use `SelectionCenter` to customize timeouts, `AppRules`, pasteboard, max text length, exclusions, or a `DiagnosticSink`:

```swift
import OpenSelection

var configuration = SelectionCenter.Configuration.default
configuration.timeout = 0.5
configuration.maxTextLength = 10_485_760

let center = SelectionCenter(
    configuration: configuration,
    rules: .builtIn
)

switch await center.capture(formats: .rich) {
case .selected(let selection):
    print(selection.text, selection.source.rawValue)
    if let html = selection.rich?.html {
        print(html)
    }
case .empty:
    break
case .blocked(let reason):
    print(reason.rawValue)
case .failed(let reason):
    print(reason.rawValue)
}
```

`SelectionCenter` also exposes:

- `current(in:policy:) -> Selection?` — convenience wrapper around `capture(in:formats:policy:passive:)` for plain text.
- `withPasteboard(concealed:_:) async throws -> T` — acquires a serialized pasteboard lease; optionally attaches concealed/transient markers.

---

## Passive Monitoring (`EventConfiguration`)

`events(_:)` accepts a defaulted `EventConfiguration` value instead of positional closures:

```swift
import OpenSelection

let center = SelectionCenter()
var config = EventConfiguration.default
config.gestures = [.drag, .multiClick, .keyboard]
config.ignoreOwnProcess = true
config.shouldMonitor = { true }
config.shouldCapture = { app in app.bundleID != "com.example.ignore" }
config.rule = { _, _ in nil }

for await event in center.events(config) {
    if case .selected(let selection) = event.outcome {
        print(selection.text)
    }
}
```

The monitor rejects gestures whose initial window moved, resized, or closed before release, cancels pending reads on a new press or app activation, and requires an enabled Copy shortcut before passive copy fallback.

---

## Explicit Copy & Replace

```swift
var copyOptions = CopyOptions.default
copyOptions.preferMenuCopy = false
copyOptions.activateIfNeeded = true
copyOptions.timeout = nil // 0.4s default for browsers, 0.25s otherwise
copyOptions.shouldProceed = { true }

try await center.copy(in: targetApp, options: copyOptions)
try await center.replace(with: .plain("Replacement"), in: targetApp, options: .default)
```

`CopyOptions` keeps overlay suppression internal (`CopyTriggerGate`) while letting hosts cancel or gate dispatch via `shouldProceed`.

> **Intentionally omitted in v1:** `cut` and existing-clipboard `paste` are not part of the `OpenSelection` public API. Use `copy(in:options:)` for explicit copies and `replace(with:in:options:)` to replace the active selection.

---

## Probes, Focus & Permissions

### Editability & Paste Availability

```swift
let editable = await center.canEdit(in: targetApp, at: cocoaScreenPoint)
let canPaste = await center.canPaste(in: targetApp)
let menuPasteEnabled = await center.canPaste(in: targetApp, respectingPolicy: false)
```

- `canEdit(in:at:)` accepts **Cocoa screen coordinates** (`CGPoint`, bottom-left origin) and flips them internally to AX coordinates to match `SelectionEvent.anchor` and `SelectionEvent.origin`. It checks `kAXValueAttribute` / `kAXSelectedTextAttribute` settability and returns `nil` when untrusted or unavailable.
- `canPaste(in:respectingPolicy:)` honors built-in deny-paste rules by default (`respectingPolicy: true`) and inspects `Edit ▸ Paste` availability via `AXMenuNavigator`. Pass `respectingPolicy: false` when the host manages its own resolved paste override.
- `AppRule.isBrowser: Bool?` lets a host supply dynamic browser classification (for example, Launch Services-discovered browser forks) so monitor fallback, copy evidence, multi-process copy timeouts, and inspector preflights match host rules without adding Launch Services lookups to `OpenSelectionCore`.

### Application Focus (`ApplicationFocus`)

Focus helpers live on the standalone `ApplicationFocus` enum rather than `SelectionCenter`:

```swift
let focused = await ApplicationFocus.focusedApplication()
let active = await ApplicationFocus.isApplicationActive(targetApp)
let preferred = ApplicationFocus.preferredActiveApplication(frontmost: frontmost, focused: focused)
```

### Permissions (`Permissions` & `AccessibilityScope`)

`Permissions` reports Accessibility scope and pasteboard access without including Screen Recording or `tccutil` helpers:

```swift
let status = Permissions.current
// status.accessibilityScope: .none | .scoped | .full
// status.isAccessibilityGranted: Bool
// status.pasteboard: .allowed | .ask | .denied | .unknown

Permissions.promptAccessibility()
await Permissions.openAccessibilitySettings()
await Permissions.openPasteboardSettings()

for await next in Permissions.changes() {
    print(next.accessibilityScope.rawValue, next.pasteboard.rawValue)
}
```

On macOS 27.3+, `currentAccessibilityScope()` distinguishes `.scoped` ("Choose Apps") from `.full` ("Override System Protections") via dynamic symbol resolution (`dlsym`) so builds on older SDKs continue to compile. `promptAccessibility()` is a no-op on macOS 27.3+.

---

## Errors (`OpenSelectionError`)

Throwing APIs throw `OpenSelectionError: Error, LocalizedError, Sendable, Equatable` with concise English `errorDescription` messages:

- `.targetUnavailable`
- `.copyBlocked`
- `.commandUnavailable`
- `.timedOut`
- `.pasteboardDenied`
- `.cancelled`

---

## Diagnostics

Attach any `DiagnosticSink` to `SelectionCenter(diagnostics:)`:

```swift
import OpenSelection
import OpenSelectionDiagnostics

let sink = OSLogSink(subsystem: "com.example.app", minimumLevel: .info)
let center = SelectionCenter(diagnostics: sink)
```

`OpenSelectionDiagnostics` also provides `RingBufferSink`, `SignpostSink`, and `SelectionInspector`. Diagnostic events (`DiagnosticEvent`) carry structured, content-free `FieldValue` entries with nested leaf vocabulary types:

- `DiagnosticEvent.MenuState`
- `DiagnosticEvent.EvidenceKind`
- `DiagnosticEvent.FallbackReason`
- `DiagnosticEvent.Cursor`
- `DiagnosticEvent.Sentinel`
- `DiagnosticEvent.StaticToken`

### CLI Inspector (`openselection-diagnose`)

Inspect the frontmost app, a specific PID, or a bundle identifier from the terminal:

```bash
swift run --package-path Packages/OpenSelection openselection-diagnose --frontmost
swift run --package-path Packages/OpenSelection openselection-diagnose --bundle com.apple.TextEdit --json
swift run --package-path Packages/OpenSelection openselection-diagnose --pid 1234 --delay 2
swift run --package-path Packages/OpenSelection openselection-diagnose --frontmost --live-run --force
```

Flags: `--frontmost`, `--pid <int>`, `--bundle <id>` (`--bundle-id`), `--delay <seconds>`, `--json`, `--text`, `--live-run`, `--force` (`-f`), `--help` (`-h`).

---

## Documentation

A minimal DocC catalog lives at `Sources/OpenSelection/OpenSelection.docc/OpenSelection.md`. Because this package has zero third-party dependencies, `swift-docc-plugin` is not bundled; open the package in Xcode or inspect the symbol catalog directly in `Sources/OpenSelection/OpenSelection.docc/`.

---

## Retrieval Cascade

| Strategy | Description | Best For |
|---|---|---|
| `.axTextControl` | Direct AX query (`kAXSelectedTextAttribute` / `kAXValueAttribute`) | Native Cocoa controls (TextEdit, Notes, Pages) |
| `.axWebArea` | WebKit text marker ranges (`AXSelectedTextMarkerRange`) with settle retries | Safari, Mail web bodies, WebKit webviews |
| `.officeScript` | AppleScript Object Model document selection retrieval | Microsoft Word, Excel, PowerPoint |
| `.menuCopy` | Locates and presses `Edit ▸ Copy` via AX menu hierarchy | Apps with disabled keystroke taps or custom menus |
| `.keyboardCopy` | Archives pasteboard, posts ⌘C, reads result, restores pasteboard with transient markers | Chromium, Electron, terminal emulators |

---

## License

Licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE) for details.
