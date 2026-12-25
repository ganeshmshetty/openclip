<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/banner-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="assets/banner-light.svg">
    <img alt="OpenSelection: Read, monitor, copy, and replace text selections in macOS apps" src="assets/banner-dark.svg" width="100%">
  </picture>
</p>

OpenSelection reads the active text selection, screen bounds, rich formats like HTML and RTF, and source app metadata from native Cocoa controls, WebKit, Chromium, Electron, terminal emulators, and Microsoft Office. It uses Accessibility first, falls back to AppleScript or copy commands when needed, and restores the clipboard after temporary copies. Zero third-party dependencies.

## Requirements

- macOS 14.0 or later
- Swift 6.0 or later

## Install

Add `Packages/OpenSelection` in Xcode or declare it in `Package.swift`:

```swift
dependencies: [
    .package(path: "Packages/OpenSelection")
]
```

Add `OpenSelection` to your target dependencies. Add `OpenSelectionDiagnostics` only if you want built-in logging sinks or target inspection.

## Usage

### Read the current selection

```swift
import OpenSelection

if let selection = await OpenSelection.selection() {
    print(selection.text)
    print(selection.app.bundleID ?? "unknown")
}
```

Use `capture(formats:)` when you need HTML, RTF, raw pasteboard flavors, or the reason a capture did not return text:

```swift
import OpenSelection

switch await OpenSelection.capture(formats: .rich) {
case .selected(let selection):
    print(selection.text)
    print(selection.rich?.html ?? "")
    print(selection.source.rawValue)
case .empty:
    break
case .blocked(let reason):
    print(reason.rawValue)
case .failed(let reason):
    print(reason.rawValue)
}
```

### Monitor selection events

```swift
import OpenSelection

var configuration = EventConfiguration.default
configuration.gestures = [.drag, .multiClick, .keyboard]
configuration.shouldCapture = { app in
    app.bundleID != "com.example.ignored"
}

for await event in OpenSelection.events(configuration) {
    if case .selected(let selection) = event.outcome {
        print(selection.text)
    }
}
```

Cancel the task that iterates the stream to stop monitoring. The monitor skips gestures when the target window moves, resizes, or closes before release.

### Copy or replace the selection

```swift
import OpenSelection

try await OpenSelection.copy()
try await OpenSelection.replace(with: .plain("Updated text"))
```

Customize copy behavior with `CopyOptions`:

```swift
var options = CopyOptions.default
options.preferMenuCopy = false
options.activateIfNeeded = true
options.shouldProceed = { true }

try await center.copy(in: targetApp, options: options)
```

Throwing methods throw `OpenSelectionError`, which conforms to `LocalizedError`.

### Check editability and paste availability

```swift
let editable = await center.canEdit(in: targetApp, at: cocoaScreenPoint)
let canPaste = await center.canPaste(in: targetApp)
```

`canEdit(in:at:)` takes Cocoa screen coordinates with a bottom-left origin. Pass `respectingPolicy: false` to `canPaste(in:respectingPolicy:)` to check the Edit Paste menu item directly and skip the built-in deny list.

### Check permissions

```swift
import OpenSelection

let status = OpenSelection.permissions
print(status.accessibilityScope.rawValue)
// .none, .scoped, or .full

if !status.isAccessibilityGranted {
    Permissions.promptAccessibility()
    await Permissions.openAccessibilitySettings()
}

for await next in Permissions.changes() {
    print(next.accessibilityScope.rawValue, next.pasteboard.rawValue)
}
```

On macOS 27.3 and later, `.scoped` represents per-app Accessibility access and `.full` represents all-apps access, and `promptAccessibility()` does nothing. Use `Permissions.openPasteboardSettings()` to open the Pasteboard privacy pane.

### Resolve application focus

```swift
import OpenSelection

let focused = await ApplicationFocus.focusedApplication()
let active = await ApplicationFocus.isApplicationActive(targetApp)
let preferred = ApplicationFocus.preferredActiveApplication(
    frontmost: frontmost,
    focused: focused
)
```

## Customization

Hold a `SelectionCenter` instance in your app when you share custom timeouts, maximum text length, excluded bundle IDs, pasteboards, rules, or diagnostics:

```swift
import OpenSelection

var configuration = SelectionCenter.Configuration.default
configuration.timeout = 0.5
configuration.maxTextLength = 10_485_760

let rules = AppRules.builtIn.overriding { app in
    guard app.bundleID == "com.example.browser" else { return nil }
    return AppRule(
        capture: CapturePolicy(allowed: [.accessibility, .keyboardCopy]),
        isBrowser: true
    )
}

let center = SelectionCenter(configuration: configuration, rules: rules)
```

Set `isBrowser` on `AppRule` when your app discovers browsers dynamically so copy fallbacks, timeouts, and diagnostics treat them as browsers.

Use `withPasteboard(concealed:_:)` to serialize custom clipboard work:

```swift
try await center.withPasteboard(concealed: true) { pasteboard in
    pasteboard.clearContents()
    pasteboard.setString("value", forType: .string)
}
```

## Diagnostics

Pass any `DiagnosticSink` to `SelectionCenter(diagnostics:)` to record structured events without selected text or clipboard contents:

```swift
import OpenSelection
import OpenSelectionDiagnostics

let sink = OSLogSink(subsystem: "com.example.app", minimumLevel: .info)
let center = SelectionCenter(diagnostics: sink)
```

## Notes

- Your app needs Accessibility permission to read selections or monitor gestures in other apps.
- On macOS 15.4 and later, `Permissions.current.pasteboard` reports whether the user allowed programmatic clipboard reads.
- Temporary copies restore the previous clipboard snapshot immediately after reading.

## Used in production by

- [OpenClip](https://github.com/ganeshmshetty/openclip): Floating selection popup app for macOS.

## Development

Run the test suite from the repository root:

```bash
swift test --package-path Packages/OpenSelection
```

Open `Packages/OpenSelection` in Xcode to preview the DocC reference from `Sources/OpenSelection/OpenSelection.docc/OpenSelection.md`.

## License

Licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
