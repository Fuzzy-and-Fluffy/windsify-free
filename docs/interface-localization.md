# Interface localization

The official and Free targets bundle the same eight complete tables: `en`,
`zh-Hans`, `zh-Hant`, `zh-Hant-TW`, `zh-Hant-HK`, `ja`, `de`, and `ko`. Complete regional tables
make SwiftUI locale-based lookup and explicit `L10n.text` lookup use the same
translation without requiring an application-specific fallback. Every table
must have English key parity and preserve all format placeholders. Do not
convert keys, shortcut names, product names, diagnostic fields, or OS errors.

## System selection and persistence

Follow System calls `Bundle.preferredLocalizations(from:forPreferences:)` using
the actual supported identifiers, then takes the first result. This follows
Apple's [TN2418 localization guidance](https://developer.apple.com/library/archive/technotes/tn2418/_index.html)
and avoids treating every `zh` preference as Simplified Chinese. Explicit
Taiwan and Hong Kong choices persist as `zh-Hant-TW` and `zh-Hant-HK`.
`zh-Hant` remains region-neutral, rather than becoming a Taiwan alias.

The existing `interfaceLanguage` and `interfaceLanguageInitialized` migration
is unchanged. Unknown stored values remain on disk and render English. Existing
installations keep English unless already choosing another language. A fresh
install preselects Follow System, so the first-launch page appears in the
resolved language (English when the system language is unsupported). The first
welcome includes both Chinese scripts but does not repeat after an upgrade.
Keyboard, window, trial, and license preferences remain independent.

Guide destinations are `/guides` for English, `/zh/guides` for Simplified,
`/zh-tw/guides` for Taiwan, `/zh-hk/guides` for Hong Kong, and `/ja/guides`,
`/de/guides` and `/ko/guides` for Japanese, German and Korean. The neutral
Traditional UI links to the Taiwan Traditional-script guide because there is
no neutral site route; this does not change its localization identity.

## Editorial glossary

The initial character-conversion scaffold was reviewed and edited for actual
UI context. Regional spelling is applied to values only. Apple terminology is
based on the [Taiwan](https://support.apple.com/zh-tw/102650) and
[Hong Kong](https://support.apple.com/zh-hk/102650) macOS shortcut references.

| Meaning | Taiwan | Hong Kong |
| --- | --- | --- |
| Keyboard shortcut | 快速鍵 | 快捷鍵 |
| Software update | 軟體更新 | 軟件更新 |
| Copy to clipboard | 拷貝 | 複製 |
| Folder | 檔案夾 | 資料夾 |
| User account | 使用者帳號 | 用戶帳戶 |
| File / document | 檔案 / 文件 | 檔案 / 文件 |
| Settings / clipboard / window | 設定 / 剪貼板 / 視窗 | 設定 / 剪貼板 / 視窗 |
| Accessibility | 輔助使用 | 輔助使用 |
| Terminal | 終端機 | 終端機 |
| Shortcut Help | 快速鍵說明 | 快捷鍵說明 |
| Screen Recording permission (short name) | 螢幕錄影 | 螢幕錄影 |
| Screen & System Audio Recording (System Settings pane) | 螢幕與系統錄音 | 螢幕與系統錄音 |

Copy labels here refer to clipboard operations, including Finder copy-and-move.
A future Duplicate action must use `複製` in Taiwan; do not blindly rewrite
all instances of Copy or Duplicate. Product names such as Spotlight, Raycast,
VS Code, and Polar remain unchanged. The neutral table uses region-neutral
Traditional wording and remains a separate complete resource.

## Verification

Shared `AppLanguageTests` run in both target schemes and check preference
priority, script/region matching, explicit choices, unknown values, restart,
migration, guide routes, actual bundle directories, every table key and format
placeholder, explicit lookup, regional vocabulary, and dynamic service errors.
Check real SwiftUI menu, settings, onboarding, permission explanations, and
Shortcut Help in each language after building both targets. macOS-owned
permission dialogs use the system's localization and are outside these tables.
The Free source exporter includes all localization assets and this document.

## Japanese, German and Korean (2026-12)

These tables follow Apple's own macOS terminology in each language
(アクセシビリティ / Bedienungshilfen / 손쉬운 사용, システム設定 /
Systemeinstellungen / 시스템 설정). Key names inside shortcuts (Ctrl, Alt, Win,
Home, End, F2) stay in English so they match the shortcut list. German uses the
informal "du", as current German macOS does, and Apple's German key names in
prose (Befehlstaste (⌘), Wahltaste (⌥)); the website writes Strg for the Windows
Ctrl key, while the app keeps Ctrl to match its shortcut list. Japanese uses
ウィンドウ in prose and keeps 「ウインドウ」 only when quoting Apple's menu name.
Korean uses 창 for a window (윈도우 only inside a quoted Apple label) and 무료 체험
for the Pro trial (체험판 implies a cut-down build). Japanese uses トライアル
(無料トライアル on the site), German Testphase. The three bilingual first-launch
labels (`Continue / 继续`, `Language / 语言`, `Continue / 继续 / 繼續`) keep their
English value in every table, as in the Chinese tables. Every change to these tables follows the website's localization workflow
(windsify-site `docs/l10n/README.md`): glossary, style guide and banned-term list
per language live there. The tables have had an AI native-reader review but no
human native-speaker review yet; the composed conflict sentence
`%@ %@ and may overlap with Windsify Mac %@.` should be checked in the running
app for each language.

## French, Spanish, Brazilian Portuguese and Italian (2026-12)

Made with the website's localization workflow (windsify-site `docs/l10n/README.md`); the
per-language glossary, style guide and banned-term list are in windsify-site `docs/l10n/`.
Register follows Apple's own support pages in each language: French uses vous, Spanish tú,
Brazilian Portuguese você, Italian tu. Trial wording: fr « essai », es «prueba», pt-BR
"período de teste", it "prova". Spanish is one neutral table (`es`) that Latin-American
Macs also fall back to; where Apple's Spain and Latin-America labels differ, the Spain label
is quoted (see glossary-es). Key names inside shortcuts stay as in English (Ctrl, Alt, Win,
Home, End) to match the shortcut list, and "Ctrl" always means the Windows key; the Mac key is
written Control/Contrôle. The tables have had an AI native-reader review and a Codex
cross-review, not a human native-speaker review.
