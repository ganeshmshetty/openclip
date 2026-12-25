# ``OpenSelection``

Read, monitor, copy, and replace text selections in macOS apps.

## Overview

`OpenSelection` is a Swift 6 macOS 14+ SDK built on Apple system frameworks with zero third-party dependencies. Use ``OpenSelection`` for one-off calls, or keep a ``SelectionCenter`` instance to customize timeouts, rules, pasteboards, and diagnostics.

```swift
import OpenSelection

if let selection = await OpenSelection.selection() {
    print(selection.text)
}

for await event in OpenSelection.events() {
    if case .selected(let selection) = event.outcome {
        print(selection.text)
    }
}
```

## Topics

### Zero-config entry points

- ``OpenSelection``
- ``OpenSelection/selection(in:policy:)``
- ``OpenSelection/capture(in:formats:policy:passive:)``
- ``OpenSelection/events(_:)``
- ``OpenSelection/replace(with:in:options:)``
- ``OpenSelection/copy(in:options:)``
- ``OpenSelection/permissions``

### Stateful client

- ``SelectionCenter``
- ``SelectionCenter/Configuration``
- ``SelectionCenter/current(in:policy:)``
- ``SelectionCenter/capture(in:formats:policy:passive:)``
- ``SelectionCenter/events(_:)``
- ``SelectionCenter/replace(with:in:options:)``
- ``SelectionCenter/copy(in:options:)``
- ``SelectionCenter/canEdit(in:at:)``
- ``SelectionCenter/canPaste(in:respectingPolicy:)``
- ``SelectionCenter/withPasteboard(concealed:_:)``

### Configuration and events

- ``EventConfiguration``
- ``CopyOptions``
- ``ReplaceOptions``
- ``SelectionEvent``

### Focus, permissions, and errors

- ``ApplicationFocus``
- ``ApplicationFocus/focusedApplication()``
- ``ApplicationFocus/isApplicationActive(_:)``
- ``ApplicationFocus/preferredActiveApplication(frontmost:focused:)``
- ``Permissions``
- ``Permissions/AccessibilityScope``
- ``Permissions/current``
- ``Permissions/currentAccessibilityScope()``
- ``Permissions/isAccessibilityGranted``
- ``Permissions/promptAccessibility()``
- ``Permissions/openAccessibilitySettings()``
- ``Permissions/openPasteboardSettings()``
- ``Permissions/changes(interval:)``
- ``PasteboardAccess``
- ``OpenSelectionError``

### Diagnostics

- ``DiagnosticSink``
- ``DiagnosticEvent``
- ``DiagnosticEvent/MenuState``
- ``DiagnosticEvent/EvidenceKind``
- ``DiagnosticEvent/FallbackReason``
- ``DiagnosticEvent/Cursor``
- ``DiagnosticEvent/Sentinel``
- ``DiagnosticEvent/StaticToken``
- ``FieldValue``
- ``LogLevel``
- ``LogCategory``
- ``DiagnosticPhase``
- ``CascadeStage``
- ``TraceID``
- ``TextPresence``
- ``AXErrorCode``
- ``TriggerSource``
