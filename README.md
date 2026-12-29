# Windsify Free

Windsify Free is the open-source Windows keyboard compatibility layer for
macOS. It provides familiar editing and app-switching shortcuts without
changing macOS Modifier Keys settings and without requiring Karabiner-Elements.

> **Just want it installed?** Get the signed, notarized build from
> **[windsify.com](https://windsify.com)** — one download, drag to Applications,
> done. The free keyboard layer below is yours forever; an optional one-time
> **Windsify Pro** adds Finder file operations, window management, and system
> shortcuts. The signed download from windsify.com (also attached to this
> repository's Releases) includes a 14-day Pro trial that falls back to Free.
>
> This repository is the buildable source of the free layer, for anyone who
> wants to read or compile it themselves. A build from this source contains
> the free layer only, with no Pro trial.

Included behavior:

- Ctrl+C, X, V, Z and other ordinary Ctrl app shortcuts;
- Ctrl+Y redo;
- Home and End line navigation in text fields;
- Ctrl+Arrow and Ctrl+Delete word navigation and deletion;
- Alt+Tab, Alt+Shift+Tab, Alt+F4 and Ctrl+F4;
- Ctrl+Insert and Shift+Insert;
- Ctrl+H opens History in Safari, Chrome, Edge, Brave, Arc, Firefox, Opera and Opera GX;
- a bare Windows key opens the selected search app (Spotlight by default, or installed Raycast);
- Win+Space input-source switching;
- the Windows Application/Menu key opens the focused contextual menu;
- native Ctrl+Space, Ctrl+Tab, Shift+Arrow selection, secure input, remote
  desktop input, and Terminal Ctrl sequences including Ctrl+C.

Choose the search app in Settings under **Keyboard > Win key alone opens**. This
choice preserves existing system and Raycast shortcuts.

Windsify Free does not include Finder automation, screenshot and system
shortcuts, Windows Terminal app actions, window management, drag-to-edge
snapping, multi-display layouts, licensing, or other Windsify Pro features.

The app processes key metadata locally through one macOS event tap. Because
macOS does not expose the standard Windows Menu key through that event tap, a
non-seizing HID listener additionally accepts only its standard `0x65` usage.
The app does not record typed text or use a kernel or DriverKit extension.

Free uses generic Windows-style mappings throughout code editors and AI chat
apps, including their embedded terminals, without discovering pane focus.
Ctrl+C becomes Command+C in these embedded terminals and is not an interrupt;
temporarily disable translation or use a standalone terminal when native shell
Control input is needed. Recognized standalone terminal apps retain native
Control sequences, as do secure input and remote sessions.

Pro retains ordinary Windows mappings in confirmed main views and uses supported
terminal adapters. Its VS Code setup enables selection-aware Ctrl+C copy/interrupt
and Ctrl+V paste; choose Set up VS Code terminal, then Developer: Reload Window.
Codex and Claude Pro terminals use explicit copy/paste chords and keep Ctrl+C
interrupt. Codex and Claude Pro use ordinary chat shortcuts when pane focus is
unknown, so a missed terminal may receive copy instead of interrupt. The VS Code
family, Cursor, Windsurf and Xcode in Pro also use ordinary shortcuts when it
is unclear whether the editor or the terminal has focus, except Ctrl+W, Ctrl+Q,
Ctrl+K and Ctrl+Shift+W, which keep their native behavior. Pro keeps native
input in Zed and JetBrains IDEs in that case, so Ctrl+C can still interrupt in
their terminals.
Pane detection and terminal adapters are private Pro implementation and are not
included in the public Free source.


## Shortcut Help

Click **Shortcut Help**, then **Test shortcut**, and press the combination once.
The app explains the result and can fill in an email draft with versions,
keyboard information, driver-advertised function-row mappings when available,
and that one test event. You can review the report before sending it. No report
is sent automatically and no typed text or background key history is collected.

Version 1.3.1 recognizes the dedicated Spotlight action key for Alt+F4 on
compatible Apple keyboards, alongside standard F4 and Fn+F4. Mission Control,
Dictation and Do Not Disturb action keys are recognized too; pressing a bare
action key keeps its native behavior. Function-key delivery varies by keyboard
and macOS, so Fn+Option+F4 remains the standard-function-key fallback.

## Interface languages

Settings > General > Language offers English, Simplified Chinese, Traditional
Chinese (Taiwan), Traditional Chinese (Hong Kong), Japanese, German, Korean, French, Spanish,
Brazilian Portuguese, Italian, and Follow System. Follow
System respects Apple's language-preference order, script and region, including
a neutral Traditional Chinese resource for `zh-Hant`. Interface changes do not
change keyboard settings. Existing choices persist, and upgrades never repeat
the first-launch welcome. The settings guide link opens the matching regional
website. See [localization rationale and glossary](docs/interface-localization.md).

## Verify a Free download

Use GitHub CLI to keep the ZIP intact. From a checkout of the Free release
tag, replace X.Y.Z below. You need macOS developer tools, Python 3 and
an authenticated `gh`.

```sh
v=X.Y.Z
tag="free-v$v"
dir=$(mktemp -d)
gh release download "$tag" --repo https://github.com/Fuzzy-and-Fluffy/windsify-free \
  --pattern "Windsify-Free-$v-unsigned.zip" --pattern "Windsify-Free-$v.dmg" --dir "$dir"
mkdir "$dir/dmg"
hdiutil attach "$dir/Windsify-Free-$v.dmg" -readonly -nobrowse -mountpoint "$dir/dmg"
python3 scripts/free_artifact.py "$tag" "$(git rev-parse "$tag^{commit}")" \
  "$dir/Windsify-Free-$v-unsigned.zip" "$dir/dmg/Windsify Mac.app"
```

This verifies GitHub's build for that commit, tag and workflow. It checks
the Developer ID team (`2KRCQ234QD`), hardened runtime and absence of
entitlements, then compares the app with the ZIP. You still trust GitHub
and the tools. A match cannot prove safety or verify the official download
with Pro. When finished, run `hdiutil detach "$dir/dmg"`.

Quit Windsify before installing. Free replaces `Windsify Mac.app` in the
same folder. It has no Pro features or automatic updates. Keep one copy.

## Build and test

Requirements: macOS 15+, Xcode 26+, and
[XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
./scripts/verify.sh
```

Or generate the project directly:

```sh
xcodegen generate
./scripts/xcode.sh free -project WindsifyFree.xcodeproj \
  -scheme WindsifyFree \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO test
```

Direct builds keep DerivedData under the ignored `build/` directory.
Verification and packaging remove their own temporary output on exit.
Set `WINDSIFY_BUILD_ROOT` to an absolute directory to override it. The Xcode app
uses its own Derived Data setting.

The project specification sets the version and build number, so a source build
reports those of the commit you check out. No version override is needed.

The first run requires macOS Accessibility permission. Menu-key support may
also require Input Monitoring permission. Review the source and build it
yourself, or visit [windsify.com](https://windsify.com) for official build
availability and Windsify Pro information.

## License

Copyright © 2026 Wondering Works.

Windsify Free is licensed under GNU GPL version 3 only. See [LICENSE](LICENSE).
The separately distributed Windsify Pro product is not included in this
repository. The official `Windsify-X.Y.Z.dmg` comes from the private codebase
and includes Pro under the Wondering Works commercial EULA. Only the separate
`Windsify-Free-X.Y.Z.dmg` is built from this source.
