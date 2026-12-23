# OpenClip Engineering Docs

Internal contributor and agent documentation for the OpenClip macOS app (`Swift 6`, `macOS 14+`).

For public user guides, extension authoring tutorials, and FAQs, see the website repository (`web/` / [getopenclip.app](https://getopenclip.app)). For extension manifest and JS-bridge rules, see `Extensions/AGENTS.md`.

## Tracked docs

| File | Scope |
| :--- | :--- |
| [`architecture.md`](architecture.md) | Targets, subsystem ownership, data flow, and architectural invariants |
| [`logging.md`](logging.md) | `Log` surface, sinks, categories, `--dump-logs`, and `[Trace#N]` diagnostics |
| [`runtimes/javascript.md`](runtimes/javascript.md) | `OpenClipJSHost` bridge, async/`fetch`, result resolution, and Swift 6 caveats |
| [`runtimes/shell.md`](runtimes/shell.md) | `ScriptAction`, `ShellProcessRunner` watchdog, env vars, and JSON output contract |
| [`runtimes/applescript.md`](runtimes/applescript.md) | `AppleScriptAction` and `osascript` subprocess rationale |
| [`runtimes/url-templates.md`](runtimes/url-templates.md) | `URLTemplateAction`, placeholder encoding, and regex gating |
| [`release/signing.md`](release/signing.md) | Code signing, hardened runtime, entitlements, notarization, and CI secrets |
| [`release/dmg.md`](release/dmg.md) | `dmgbuild` installer pipeline, Retina background rendering, and layout contract |

## Local workspaces (gitignored)

- `docs/plans/` — multi-phase refactor plans, execution roadmaps, and checklists.
- `docs/specs/` — feature specs, design briefs, and explorations.
