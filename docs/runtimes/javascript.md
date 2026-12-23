# JavaScript action runtime

The JavaScript action runtime ([`OpenClipJSHost`](../../Sources/OpenClip/Platform/Runtimes/OpenClipJSHost.swift),
reached via [`JavaScriptAction`](../../Sources/OpenClip/Platform/Runtimes/JavaScriptAction.swift)) executes
`type: "javascript"` extension scripts using macOS `JSContext` (JavaScriptCore). It injects a
read-only `openclip` object into the global scope and resolves collected effects into an
[`ActionResult`](../../Sources/Core/Actions/ActionResult.swift).

An action that consumes rich source input can declare `"captureRtf": true` and/or
`"captureHtml": true` in its action object. Missing rich representations are captured
when the action is invoked, before `openclip.input.rtf` / `openclip.input.html` are populated.
The clipboard is restored before JavaScript runs. Existing rich input is reused; plain-text
source apps may still provide no rich representation. These flags also supply `{rtf}` / `{html}`
and the existing shell/AppleScript inputs. They cannot be combined with inline previews.

Extensions opt into asynchronous execution with the manifest flag `"async": true`
(`ExtensionActionMetadata.isAsync`). Async extensions get a `fetch()` polyfill bridged to URLSession,
and the host awaits the action's returned promise (or the promise an entry function returns) before
resolving. Without the flag, scripts run in the legacy synchronous mode described below and any
promise-like return is ignored (never pasted as `[object Promise]`).

## Console logging

A global `console.log(...)` is available in every script (sync and async). It is variadic, e.g.
`console.log('x', 42, { a: 1 })`, and redacts values into non-sensitive structural metadata (e.g.
`<string len=1>`, `<number>`, `<Object keys=[a]>`) before producing a single log line.
To adhere to OpenClip's privacy guidelines ("keep text, clipboard, and extension data private"), raw string
contents and object property values are never logged verbatim.
It routes to the app's `js` log category (`Log.js`) and is a debugging aid. Without the shim,
`console` was undefined and calling `console.log` threw a `ReferenceError` that broke the action. Filter it with `log stream --predicate 'subsystem == "com.openclip" && category == "js"'`.

## The `openclip` JS object

```typescript
interface OpenClipBridge {
  input: {
    text: string;            // Full selected text
    html: string;            // Source-app HTML (when available, else empty)
    rtf: string;             // Source-app RTF (when available, else empty)
    matchedText: string;     // Text matched by the action's regex (falls back to text)
    captures: string[];      // Regex capture groups (empty when no regex)
    app: { bundleID: string; name: string }; // Frontmost source app
    isSecondaryClick: boolean; // True on a right-click or ⇧-click activation
  };
  options: Record<string, string>; // Resolved option values (values only, read-only)
  option(id: string): string | undefined; // Functional form of options[id]
  locale: string;          // Active app UI locale identifier (e.g. "zh-Hans", "en", "fr-FR")
  language: string;        // Active UI language/script tag (e.g. "zh-Hans", "en")
  textLanguage: string;    // Language of the selected text (e.g. "en", "sv", "zh-Hans"), or "" when unknown
  t(key: string, vars?: Record<string, string>): string; // Looks up key in the package's locales/<bcp47>.json and interpolates {var}
  i18n(dict: Record<string, string>): string; // Resolves dictionary against active UI language with fallbacks
  pasteboard: {
    text: string;          // Plain text content (getter/setter emits openclip.copy)
    html: string;          // HTML content (getter/setter emits openclip.copyContent({ html }))
    rtf: string;           // RTF content (getter/setter emits openclip.copyContent({ rtf }))
    content: Record<string, string>; // Multi-flavor content (getter/setter emits copyContent)
    hasContent: boolean;   // True if non-empty, non-concealed content exists
    hasHtml: boolean;      // True if HTML flavor is available
    hasRtf: boolean;       // True if RTF flavor is available
    types: string[];       // UTI types on the pasteboard
  };

  // Effect functions (call order is preserved):
  paste(value: string): void;
  copy(value: string): void;
  pasteContent(payload: { 'public.utf8-plain-text'?: string; 'public.html'?: string; 'public.rtf'?: string } | { text?: string; html?: string; rtf?: string }): void;
  copyContent(payload: { 'public.utf8-plain-text'?: string; 'public.html'?: string; 'public.rtf'?: string } | { text?: string; html?: string; rtf?: string }): void;
  cut(value: string): void;
  openURL(urlString: string): void;      // Invalid and local-file/scripting URLs are ignored
  keyPress(key: string, modifiers: string[]): void; // e.g. openclip.keyPress("a", ["command"])
  runShortcut(name: string): void;       // Runs a macOS Shortcut (requires /usr/bin/shortcuts)
  notify(title: string, body: string): void;
  toast(message: string, style?: string, options?: { keepVisible?: boolean }): void; // style: "success" | "error" | "info"
  requireConfiguration(payload: object): void; // { reason?: string, missing?: string[] }
  file(payload: {
    path?: string;        // Absolute path or file:// URL to an existing file
    data?: string;        // Base64 encoded file content (written to ~/.openclip/cache/outputs/)
    filename?: string;    // Custom display/saved filename (sanitized with lastPathComponent)
    mimeType?: string;    // MIME type (e.g. "image/png")
    action?: "copy" | "copyfile" | "save" | "savefile"; // Optional immediate copy or save bypass
  }): void;
  copyFile(path: string): void; // Copies file at path to clipboard
  saveFile(path: string): void; // Saves file at path to configured save location
}
```

Modifier names accepted by `keyPress`: `command`/`cmd`, `shift`, `option`/`alt`,
`control`/`ctrl`. The key is a macOS virtual-key name (QWERTY/ANSI layout is assumed), e.g.
letters `a` through `z`, digits `0` through `9`, or named keys like `return`, `space`, `escape`.

`openclip.language` and `openclip.locale` are the active app UI language, taken from
`Bundle.main.preferredLocalizations` (so a per-app language override is honored) with
`Locale.preferredLanguages` as the fallback list. `openclip.textLanguage` is the language of the
selected text: a sentence is recognized by the system language identifier, and a word or two is
reported only when one of the languages of the enabled keyboard input sources accepts it. It is an
empty string when OpenClip cannot tell (including a word that is misspelled in every one of those
languages). `openclip.i18n` and `openclip.t` keep using `language`, not `textLanguage`.

`openclip.t("key", vars)` reads flat keys from `<package>/locales/<bcp47>.json` (for example
`locales/en.json` and `locales/zh-Hans.json`). A missing key returns the key itself. The same
`%key%` tokens can be used in manifest fields such as `name`, `description`, action `title`, and
option `label` (see `Extensions/AGENTS.md` for manifest schema details).

The former canvas bridge (`showContent(tree, { size })` / `h()`) has been **removed**; calling
those names surfaces a JS error (`.toast(.error)`).

## Modules, npm bundling, and TypeScript

A `javascript` action that runs from a file (`"script": "main.js"`) runs in module mode: the
CommonJS bindings `require`, `module`, `exports`, and `__dirname` are in scope, and the entry file
may load other files inside the package. Inline `scriptCode` actions keep the legacy single-file
behavior: no `require`, `module`/`exports`, or `__dirname`.

- `require('./lib/helper.js')` resolves relative to the requiring file's directory, trying the
  exact file, `.js` appended, then `index.js` in the directory. Modules are cached per run, cycles
  resolve to partial exports, and symlinks are resolved so an in-package symlink and its target are
  one module whose `__dirname` is the target's directory.
- `module` / `exports` are the current module's export object; `__dirname` is the package
  directory. The entry script's `require` base and `__dirname` are bound to the package root, not
  the entry file's directory, so keep entry scripts at the package root (`script: "src/main.js"`
  resolves `require('./helper.js')` against the package root, not `src/`).
- Entry dispatch finds, in order: a function `module.exports`; `module.exports.action`;
  `module.exports.main`; an in-scope `action`; an in-scope `main`. The entry is called as
  `(selection, options)`; with no match the script still runs and resolves to `.success`.
- Resolution is contained to the extension package directory. `OpenClipModuleLoader` plus
  `Constants.isPathSafe` enforce the canonical path boundary on the opened file descriptor;
  `../` escapes, symlinks pointing outside, and absolute paths are rejected with
  "resolves outside the extension package". Bare specifiers never resolve: Node builtins get
  "Node builtin … is not available to OpenClip extensions", and other bare names get
  "Bare specifier … is not supported; bundle npm libraries with esbuild".

### npm + TypeScript bundle path

Third-party libraries and TypeScript use the `--with-npm` scaffold: it writes `package.json`
(esbuild + TypeScript dev deps), `tsconfig.json`, `src/main.ts`, `src/openclip.d.ts`, and a
manifest whose `script` points at `dist/main.js`. Run `npm install` once, `npm run build` after
every edit to `src/`, then install the package with `Extensions/scripts/install.sh`. The host loads
only `dist/main.js` (`validate.sh` rejects an npm package without it and warns when the bundle is
stale). TypeScript is supported only through this bundle path; the host never reads `.ts` files.
`npm run typecheck` (`tsc --noEmit`) is optional.

The bundle is built with `--platform=browser --target=es2020`, so Node builtins and native `.node`
bindings are rejected at build time. There is no DOM: JavaScriptCore provides no `window`,
`document`, or browser globals. Libraries that expect `process.env.NODE_ENV` need an esbuild
`--define:process.env.NODE_ENV='"production"'` shim in the build script; `--inject`/`--alias` can
provide other globals from under `src/`. No default watchdog exists for extension/custom actions:
only runs with an explicit `Request.timeout` (such as inline previews) are killed on a budget.

The manifest schema and user-facing extension authoring contract live in the extension catalog's
`Extensions/AGENTS.md`; module containment is implemented by
`Sources/OpenClip/Platform/Runtimes/OpenClipModuleLoader.swift` and the prelude/entry dispatch in
`Sources/OpenClip/Platform/Runtimes/OpenClipJSHost.swift`.

## Options and preference integration

Extension options declared in the manifest are resolved through the injected option store
(`ActionOptionReading`), **not** `UserDefaults` directly. Non-secret options come from
`SettingsStore` (`SettingKey<String>("action.<id>.option.<identifier>")`); `.secret` options come
from `SecretStore` (`~/.openclip/secrets.json` with POSIX 0600 permissions) via `SecretActionOptionStore`. Values land in `openclip.options` and
`openclip.option(id)`. The wrapped script also receives them as the second argument:

```javascript
(function() {
  var selection = openclip.input.text;
  var options = openclip.options;
  // ...your code...
  if (typeof action === 'function') { return action(selection, options); }
  if (typeof main === 'function')   { return main(selection, options); }
  return null;
})();
```

Define an `action(selection, options)` or `main(selection, options)` entry function.

## Secondary click behavior (`isSecondaryClick`)

A right-click or ⇧-click activation surfaces as `openclip.input.isSecondaryClick === true`. JS
actions cannot declare a manifest `secondary` (validation rejects it), so a distinct secondary
behavior is written in code. Branch on the flag and emit an explicit effect for each path:
`openclip.paste(...)` for the primary, `openclip.copy(...)` for the secondary, rather than relying
on a string-return convention.

```javascript
function action(selection) {
  const result = selection.toUpperCase();
  if (openclip.input.isSecondaryClick) {
    openclip.copy(result);
  } else {
    openclip.paste(result);
  }
}
```

The effect the branch picks becomes the action's primary result, so the standard delivery pipeline
still applies to it (the paste-then-copy probe, and the click's declared `toast`/`secondaryToast`, see
[`Extensions/AGENTS.md` §5b/§5c](../../Extensions/AGENTS.md)).

## Pasteboard API (`openclip.pasteboard`)

`openclip.pasteboard` provides a snapshot of the current system pasteboard at the time the action runs, with reactive getters and setters:

- `openclip.pasteboard.text`: Getter returns plain text string. Setting it (`openclip.pasteboard.text = "..."`) triggers an `openclip.copy(...)` effect.
- `openclip.pasteboard.html`: Getter returns HTML string. Setting it triggers `openclip.copyContent({ html: "..." })`.
- `openclip.pasteboard.rtf`: Getter returns RTF string. Setting it triggers `openclip.copyContent({ rtf: "..." })`.
- `openclip.pasteboard.content`: Getter returns a dictionary of available types and their representations. Setting it triggers `openclip.copyContent(...)`.
- `openclip.pasteboard.hasContent`: Boolean indicating whether non-empty, non-concealed clipboard content is present.
- `openclip.pasteboard.hasHtml` / `openclip.pasteboard.hasRtf`: Booleans indicating whether HTML or RTF flavors exist.
- `openclip.pasteboard.types`: String array of available UTI types (e.g. `["public.utf8-plain-text", "public.html"]`).

*Privacy Guard*: If the clipboard contains concealed types from password managers (e.g. `org.nspasteboard.ConcealedType`, `com.agilebits.onepassword`), `hasContent` returns `false` and text/html/rtf values are redacted to empty strings.

## Async mode (`"async": true`)

In async mode the entry function may return a `Promise`. The wrapped script dispatches the entry
point through an internal `__openclip_dispatch` that settles the host's promise bridge, immediately
for synchronous returns, via `.then`/catch for promises. A script with no `action`/`main` entry
(top-level side effects only) still settles, so it never hangs. A rejected promise surfaces as
`.toast(.error, message)`.

Uncaught exceptions that escape a native-to-JS callback after the initial `evaluateScript` (for
example a throw inside a `fetch` completion invoked via `openclip.__nativeFetch`) are captured by a
per-evaluation `JSContext.exceptionHandler`. The handler assigns `context.exception` (preserving
the synchronous exception check) and rejects the promise bridge so the runloop pump terminates
promptly rather than waiting for the idle watchdog. Handled `try/catch` errors and ordinary
returned-promise rejections are unchanged. Detached, never-awaited promise rejections are **not**
detected by this handler.

### `fetch(url, options)`

Async scripts get a global `fetch(url, options)` polyfill bridged to URLSession:

```javascript
async function action(selection) {
  const r = await openclip.fetch("https://example.com/api", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ q: selection })
  });
  const body = await r.json();
  return r.status + ":" + body.ok; // "201:true"
}
```

`options`: `method` (default GET), `headers` (object), `body` (string; use `JSON.stringify` for
JSON). The response is `{ status: number, ok: boolean, text(): Promise<string>,
json(): Promise<any> }`. Network errors reject the promise. Requests use the injected URLSession
(`URLSession.shared` in production; tests inject a URLProtocol-mocked ephemeral session).

HTTP/HTTPS URLs opened by `openclip.openURL(url)` use the recognized source browser,
just like Search, falling back to the default browser when the source is not recognized.
This applies with or without `requirements.content`. Other URL schemes use their system
handlers, except `file:`, `javascript:`, `data:`, `blob:` and `about:`, which are ignored.
Call `openclip.openURL` repeatedly to queue multiple links in call order; scripts choose
whether to deduplicate.

### Execution model and watchdog

Every run executes inside a `Task.detached` on a background thread, never the `MainActor`. All
JavaScript VM access is confined to that single thread; URLSession completions hop back onto the
thread's CFRunLoop via `CFRunLoopPerformBlock` + `CFRunLoopWakeUp`, and the host pumps the runloop
until the promise settles. A per-evaluation exception handler rejects the promise bridge and exits
the pump on the same path as a returned-promise rejection if an exception escapes a native-to-JS
callback, so it does not wait for the idle watchdog. When the run carries a budget (`Request.timeout`),
a watchdog (`TimeoutFlag`, mirroring the `ShellProcessRunner` pattern) throws `Script timed out after
N seconds` once it elapses, and a JavaScriptCore VM execution limit interrupts the synchronous phase.
Runs with no budget (the default for extension and custom actions) have no timer: they end when the
promise settles or the caller cancels. Running async tasks can be cancelled immediately by clicking
the loading toast, which cancels in-flight fetch requests. A fetch response that arrives after the
evaluation ends is discarded; the host does not call the JavaScript VM for it. This holds on every
exit path: success, JS exception, promise rejection, timeout, cancellation, and thrown error.

Synchronous evaluations are capped. A CPU-bound synchronous script cannot be interrupted when it
runs without a budget (`JSVirtualMachine.invalidate` no longer exists), so a stuck sync script would
permanently park a cooperative-pool thread. `OpenClipJSHost` refuses new synchronous evaluations
(including the top-level synchronous evaluation phase of async scripts) once
`Constants.maxConcurrentSyncScriptEvaluations` (4) are in flight, logging at `.error` and throwing, so thread accumulation stays bounded. (Once an async script enters its promise pump loop, the sync
gate is released while the watchdog + pump loop bounds the async phase.)

JS bridge lifetime is JS-thread-owned (issues #46/#47). No block stored on a `JSValue` and no
off-thread closure retains a `JSContext`/`JSValue`: `nativeFetchBlock` and `fetchResponse`'s
`json()` resolve the context via `JSContext.current()` (the URLSession completion reaches it only
through `WeakJSContextBox`), in-flight resolve/reject functions live in a JS-thread-owned
`FetchResolvers` registry the completion touches only through `WeakRef`, and the host calls
`FetchResolvers.clearPending()` in the same run-end `defer`, so a fetch that never settles is
dropped too. `PromiseState.clear()` drops the settled `JSValue`s when the run ends. This keeps the
final release of every JavaScript reference on the JS thread, which the off-thread-release hazard
requires. `OpenClipJSHostTests.testFetchBridgeDoesNotRetainContextAfterRun` probes the finished
`JSContext` deallocating after a fetch that calls `json()` (autorelease pool drained, since
JavaScriptCore hands out autoreleased receipts).

> **Compiler landmine:** inside the `Task.detached` closure, static members must be referenced by
> the explicit type name (`OpenClipJSHost.execute(...)`), never `Self.execute(...)`. `Self.x` in a
> detached-task closure trips a Swift 6 region-based-isolation checker bug (`"pattern that the
> region-based isolation checker does not understand how to check"`).

## Result resolution

`OpenClipJSHost.run` resolves the outcome in a deterministic order:

1. A JavaScript exception: `.toast(.error, message)` (never thrown as a Swift error).
2. `requireConfiguration(...)`: `.openConfiguration`.
3. `toast(...)`, alone: `.toast`, or coexisting with effects: `.sequence([.toast, …effects])`.
4. Effects (paste/copy/pasteContent/copyContent/cut/openURL/keyPress/runShortcut/notify/file/copyFile/saveFile) resolve to a single
   `.paste`/`.copy`/etc, or to a `.sequence` of them when multiple were called. `pasteContent`/
   `copyContent` payloads are read via either key style (`public.utf8-plain-text`/`public.html`/
   `public.rtf` or `text`/`html`/`rtf`); a payload with none of the three is ignored (no effect).
5. File / Object return value: returning an object with `type: "file"`, `type: "copyFile"`, or `type: "saveFile"` resolves directly to `.file(...)`, `.copyFile(...)`, or `.saveFile(...)`.
6. String return value: `.text(string)`, implicitly returned text, delivered per the user's
   per-click preference (preview/paste/copy).
7. Otherwise: `.success`.

A JavaScript exception produces `.toast(.error, message)` instead of throwing; the toast dismisses
the popup by default (`keepVisible: true` keeps it open).

## Practical examples

### Prettify JSON (returns a string, which is pasted)

```javascript
function action(selection) {
  try {
    var obj = JSON.parse(selection);
    var indent = parseInt(openclip.options.indent_spaces || "2", 10);
    return JSON.stringify(obj, null, indent);
  } catch (e) {
    return "Invalid JSON: " + e.message;
  }
}
```

### Search web (opens a URL)

```javascript
function action(selection) {
  var query = encodeURIComponent(selection.trim());
  openclip.openURL("https://duckduckgo.com/?q=" + query);
}
```

### Replace the selection with uppercased text

```javascript
function action(selection) {
  openclip.paste(selection.toUpperCase());
}
```

### Display file preview card (image or document)

```javascript
function action(selection) {
  openclip.file({
    path: "/tmp/generated_qr.png",
    filename: "QRCode.png",
    mimeType: "image/png"
  });
}
```

## Native detected content (1.9.0)

Declare `requirements.content` to receive native recognition results under `openclip.input.detected`: `urls`, `emails`, `dates`, `paths`, `phones`, and `addresses`. All are deeply frozen arrays; only requested types are populated. Native recognition scans the full original selection and shares its snapshot with contextual filtering. Implemented in `Sources/Core/Extensions/NativeContentDetector.swift`.
