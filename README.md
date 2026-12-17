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
- a bare Windows key opens the selected search app (Spotlight by default, or installed Raycast);
- Win+Space input-source switching;
- the Windows Application/Menu key opens the focused contextual menu;
- native Ctrl+Space, Ctrl+Tab, Shift+Arrow selection, secure input, remote
  desktop input, and Terminal Ctrl sequences including Ctrl+C.

Choose the search app in Settings under **Windows keyboard essentials > Windows key search**. This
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
unknown, so a missed terminal may receive copy instead of interrupt. Other Pro
editors, including VS Code, keep native input when focus is unknown.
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

## Build and test

Requirements: macOS 15+, Xcode 26+, and
[XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
./scripts/verify.sh
```

Or generate the project directly:

```sh
xcodegen generate
xcodebuild -project WindsifyFree.xcodeproj \
  -scheme WindsifyFree \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO test
```

For a source build of the immutable `v1.4.25` tag, generate the project as
above, then explicitly set its release version and build number:

```sh
xcodebuild -project WindsifyFree.xcodeproj \
  -scheme WindsifyFree \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO \
  MARKETING_VERSION=1.4.25 CURRENT_PROJECT_VERSION=123 build
```

The project specification contains historical source-build defaults; those
defaults do not identify the official release. The official packaging workflow
sets these values explicitly. This command makes the source-built app display
`1.4.25 (123)` without changing the published tag or the signed download.

The first run requires macOS Accessibility permission. Menu-key support may
also require Input Monitoring permission. Review the source and build it
yourself, or visit [windsify.com](https://windsify.com) for official build
availability and Windsify Pro information.

## License

Copyright © 2026 Wondering Works.

Windsify Free is licensed under GNU GPL version 3 only. See [LICENSE](LICENSE).
The separately distributed Windsify Pro product is not included in this
repository. The signed DMG attached to this repository's Releases is the
official Windsify app: it is built from the private Windsify codebase, contains
Pro under the Wondering Works commercial EULA, and is not a build of this
source.
