# ``OpenSelection``

Read, monitor, copy, and replace text selections across macOS applications with zero third-party dependencies.

## Overview

`OpenSelection` is a Swift 6 macOS 14+ SDK built on Apple system frameworks. Use the static ``OpenSelection`` namespace for zero-config calls, or construct a ``SelectionCenter`` instance to customize rules, timeouts, pasteboards, and diagnostic sinks.

Explicit `cut` and existing-clipboard `paste` operations are intentionally omitted in v1.

## Topics

### Zero-Config Entry Points

- ``OpenSelection``
- ``OpenSelection/selection(in:policy:)``
- ``OpenSelection/capture(in:formats:policy:passive:)``
- ``OpenSelection/events(_:)``
- ``OpenSelection/replace(with:in:options:)``
- ``OpenSelection/copy(in:options:)``
- ``OpenSelection/permissions``

### Stateful Client

- ``SelectionCenter``
- ``SelectionCenter/Configuration``
- ``SelectionCenter/current(in:policy:)``
- ``SelectionCenter/capture(in:formats:policy:passive:)``
- ``SelectionCenter/events(_:)``
- ``SelectionCenter/replace(with:in:options:)``
- ``SelectionCenter/copy(in:options:)``
- ``SelectionCenter/canEdit(in:at:)``
- ``SelectionCenter/canPaste(in:)``
- ``SelectionCenter/withPasteboard(concealed:_:)``

### Configuration & Events

- ``EventConfiguration``
- ``CopyOptions``
- ``ReplaceOptions``
- ``SelectionEvent``

### Focus, Permissions & Errors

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
