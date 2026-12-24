# Keyloom compatibility

Each result applies to a specific field, layout direction, and trigger.
An address bar result does not establish support for editors on other sites.
See [how to run the tests](README.md#interactive-compatibility-tests).

## Automated scenarios

The baseline suite types a word followed by Space and verifies both the
resulting text and the active keyboard layout. Exact language fixtures are
defined in [the test runner](tests/compatibility.swift).

| Scenario | Input layout | Expected result |
|---|---|---|
| `ru` | ABC | Correct the word and switch to Russian |
| `uk` | Russian | Correct the word and switch to Ukrainian |
| `en` | Russian | Correct the word to `hello` and switch to ABC |
| `keep` | ABC | Keep `hello` unchanged and stay on ABC |

### Test environment

Keyloom Dev 0.1.0, macOS 27.2 (26B123), Safari 27.2, Chrome 159.0.8154.113.
Each run creates fresh documents and HTML pages. Keystrokes are at least
75 ms apart. Timing starts at Space and ends when the runner observes the
expected text and layout. The control case checks again after 350 ms.
These functional checks do not estimate the overall error rate.

### December 23, 2026

| Field | EN → RU | RU → UK | RU → EN | EN → EN |
|---|---|---|---|---|
| Finder: search and rename | 2/2 | 2/2 | 2/2 | 2/2 |
| Safari: default `input` | Unchanged | Wrong text | Shorter text | Pass |
| Safari: `input` with autocorrect off, `textarea`, search, `contenteditable`, address bar | 5/5 | 5/5 | 5/5 | 5/5 |
| Chrome: the same five fields plus default `input` | 6/6 | 6/6 | 6/6 | 6/6¹ |
| TextEdit: plain text document | Pass | Intermittent² | Pass | Pass |
| System Settings: search | Pass | Pass | Pass | Pass |
| Spotlight: search | Pass¹ | Pass¹ | Pass¹ | Pass¹ |

¹ Chrome lost focus during the control case, and Spotlight retained a previous
query. These results come from separate reruns with the test tab active and
the search field empty.

² The first run returned unexpected text. A separate rerun passed. The cause
remains unknown.

In diagnostic runs, Safari's default `input` sometimes emitted
`insertReplacementText` 19–26 ms after Space. In other runs the word remained
unchanged. Keyloom does not retry a write over text that has already changed.

Across 47 successful switches from the main run and the Spotlight rerun,
median latency was 56 ms and P95 was 94 ms. These figures exclude the
control case and the separate TextEdit rerun.

## Search without Space and undo — December 24, 2026

Each passing case verified the text and layout after a pause and again
after ⌃⌥Z. Finder rename used Space instead of a pause.

| Field | Result |
|---|---|
| Finder: search | EN → RU, RU → UK, RU → EN |
| Finder: rename | EN → RU, RU → UK, RU → EN |
| Spotlight | EN → RU, RU → EN |
| System Settings | EN → RU, RU → UK |
| Pages, Numbers, Keynote 14.5: Find | EN → RU |
| Telegram, WhatsApp, Viber: search | EN → RU |
| Slack: search | Skipped: field was not empty |
| Pages: document body | Skipped: focus was on `AXScrollArea` |

## Additional coverage

| Priority | Apps and fields | Status |
|---|---|---|
| P0 | OpenCode composer, Terminal shell prompt, Google Search in Chrome | Manually verified on earlier development builds |
| P0 | Telegram composer | User-confirmed on an earlier build |
| P0 | Safari and Chrome: Find in Page, Gmail, Google Docs, Google Sheets | Untested |
| P0 | Firefox: address bar, standard fields, editors | Untested |
| P0 | Notes, Mail, Messages, Open and Save As dialogs | Untested |
| P1 | Edge, Brave, Arc, Opera, Vivaldi, Yandex | Untested |
| P1 | Slack, WhatsApp, Teams, Discord, Signal, Zoom, Viber: messages | Untested |
| P1 | Word, Excel, PowerPoint, Outlook, LibreOffice, Numbers cells, Keynote slides | Untested |
| P1 | Preview, Calendar, Reminders, Raycast, Alfred | Untested |
| P1 | VS Code, Cursor, JetBrains, Xcode, iTerm2, Warp, Ghostty | Untested |
| P2 | Notion, Obsidian, ChatGPT, Claude, Codex | Untested |

## Further checks

- Editors: preserve formatting, undo behavior, and caret position.
- Search: cover autocomplete, selections, and input without Space.
- Spreadsheets and IDEs: leave formulas, code, and commands untouched.
- Private fields: verify that Keyloom neither reads nor replaces protected
  text. Current tests simulate secure input and focus changes with AX mocks.
- Fast typing: check for duplicated or missing characters and unwanted
  layout switches after changing windows.
