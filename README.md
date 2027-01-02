<div align="center">

<img src="./assets/app-icon.png" width="96" height="96" alt="OpenClip" />

<br />

<img src="./assets/title.png" height="48" alt="OpenClip" />

<p>The open-source text action popup for macOS.</p>

<br />

<img src="https://github.com/user-attachments/assets/1a7762da-2d48-4d2e-af08-af7e3f088143" alt="OpenClip in action" width="640" />

<br />
<br />

<p align="center">
  <a href="https://github.com/ganeshmshetty/openclip/releases"><img src="https://img.shields.io/badge/macOS%2014%2B-212124?style=for-the-badge&logo=apple&logoColor=white" alt="macOS 14+" /></a>
  <a href="https://github.com/ganeshmshetty/homebrew-tap"><img src="https://img.shields.io/badge/Homebrew-212124?style=for-the-badge&logo=homebrew&logoColor=white" alt="Homebrew" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/AGPL%203.0-212124?style=for-the-badge&logo=gnu&logoColor=white" alt="AGPL 3.0" /></a>
</p>
<p align="center">
  <a href="https://getopenclip.app/docs"><img src="https://img.shields.io/badge/Read%20the%20Docs-212124?style=for-the-badge&logo=readme&logoColor=white" alt="Read the Docs" /></a>
  <a href="https://discord.gg/acYYdzM7jR"><img src="https://img.shields.io/badge/Discord-212124?style=for-the-badge&logo=discord&logoColor=white" alt="Discord" /></a>
  <a href="https://github.com/sponsors/ganeshmshetty"><img src="https://img.shields.io/badge/Sponsor%20OpenClip-212124?style=for-the-badge&logo=githubsponsors&logoColor=EA4AAA" alt="Sponsor OpenClip" /></a>
</p>

</div>

<br />

Select text in any app, and OpenClip pops up with contextual actions — transform text, run shell scripts, trigger shortcuts, evaluate math expressions, or query AI models.

## Sponsors

<table>
  <tr height="160">
    <td align="center" valign="middle" width="150" height="160">
      <a href="https://github.com/sponsors/ganeshmshetty" title="Become a GitHub Sponsor">
        <img src="./assets/sponsor-plus.svg" alt="Become a GitHub Sponsor" width="80" height="80" />
      </a>
    </td>
  </tr>
</table>

Get featured here by becoming a [GitHub Sponsor](https://github.com/sponsors/ganeshmshetty).

## Installation

### Homebrew (Recommended)
```bash
brew install --cask openclip
```

### Direct Download
Download the latest `.dmg` from [Releases](https://github.com/ganeshmshetty/openclip/releases).

## Features

- **Contextual bar**: Appears instantly near your selection with relevant actions (case transform, search, copy/cut, math, or custom scripts).
- **Search palette (`⌥⌘C`)**: Press hotkey to fuzzy search your entire action catalog.
- **Extensions**: Write or install custom extensions in JavaScript, Shell, AppleScript, or URL schemes.
- **Native & fast**: Written in Swift 6 with strict concurrency; lightweight background footprint.
- **Optional AI actions**: Run text through local Ollama models, Apple Intelligence, or OpenAI/Anthropic keys.
- **Privacy-first**: Zero telemetry, no analytics, 100% local execution.

## Extensions

Extensions are simple folders in `~/.openclip/extensions/`. A basic URL lookup extension only needs an `openclip.json`:

```json
{
  "identifier": "com.example.lookup",
  "name": "Wikipedia Lookup",
  "actions": [
    {
      "title": "Lookup",
      "icon": "symbol(magnifyingglass)",
      "type": "url",
      "url": "https://en.wikipedia.org/wiki/Special:Search?search={query}"
    }
  ]
}
```

Install community extensions from **Preferences → Extension Store**, or read the [extension docs](https://getopenclip.app/docs).

## Building from Source

**Prerequisites:** macOS 14+, Xcode 27+, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
git clone https://github.com/ganeshmshetty/openclip.git
cd openclip

# Generate Xcode project
xcodegen generate

# Build and run
./scripts/dev_run.sh

# Run tests
./scripts/test.sh

# Package release DMG
./scripts/package_app.sh
```

## Community & Support

- **Docs:** [User & Extension Docs](https://getopenclip.app/docs) · [Engineering Docs](docs/README.md)
- **Discord:** [Join Community](https://discord.gg/acYYdzM7jR)
- **Issues:** [Report a bug](https://github.com/ganeshmshetty/openclip/issues)
- **Sponsor:** [GitHub Sponsors](https://github.com/sponsors/ganeshmshetty) · [Buy Me a Coffee](https://buymeacoffee.com/ganeshmshetty) · [Ko-fi](https://ko-fi.com/ganeshmshetty)

## License

[AGPL-3.0](LICENSE) © 2026 Ganesh M and OpenClip Contributors. See [NOTICE.md](NOTICE.md).
