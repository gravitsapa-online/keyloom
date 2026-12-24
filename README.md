# Keyloom

Keyloom is a macOS menu bar utility that corrects words typed in the wrong
keyboard layout and switches to the matching layout. It supports English,
Russian, and Ukrainian. It runs locally, with no main window or Dock icon.

Type a word and press Space. In recognized search fields, you can also pause
for about 550 ms after typing at least four letters at the end of the field.
Keyloom checks the word without inserting a space.

**Undo Last Correction — ⌃⌥Z (Control + Option + Z)** restores the original
word and layout. Use it within 30 seconds, before typing again, clicking, or
switching apps. Keyloom verifies the field, caret, layout, and corrected text
before undoing. Command + Z remains available to the active app.

## Build and run

Requirements: macOS 13 or later, Rust 1.88 or later, and Xcode Command Line Tools.

```bash
git clone https://github.com/gravitsapa-online/keyloom.git
cd keyloom
./dev.sh
```

The script loads `.env.dev` if present, runs the tests, builds the app, and
opens `outputs/Keyloom Dev.app` (`com.gravitsapa.keyloom.dev`). No environment
file or Python installation is required. To build without launching, run
`./package.sh dev`. Choose **Quit Keyloom** before rebuilding a running app.

With `KEYLOOM_DEV_SIGNING_IDENTITY=auto`, the build looks for an Apple
Development or Developer ID Application certificate. If several identities
match, set the certificate's SHA-1 fingerprint in `.env.dev`. Without a
certificate, the build uses ad hoc signing, and macOS may request Accessibility
access again after a rebuild.

## First use

1. Enable the keyboard layouts you use in macOS. Keyloom recognizes ABC, US,
   Russian, Ukrainian, and Ukrainian-PC.
2. Choose **Open Accessibility Settings…** from the menu bar and grant
   Keyloom Dev access. If the status still says **Accessibility access required**,
   remove the old entry, add the current app using **Show App in Finder**, and
   choose **Restart Keyloom**.
3. Check that the menu says **Auto-correction on**. With ABC active, type
   `ghbdtn` followed by Space in a blank TextEdit document. Check that the
   word changes and Russian becomes active. Press ⌃⌥Z to restore the input.
4. Choose **Pause Auto-Correction** to suspend corrections. This setting
   persists across launches. Choose **Enable Auto-Correction** to resume.

## Privacy and editing

Keyloom uses macOS Accessibility (AX) to inspect the focused field. It skips
Secure Input, recognized password fields, selections, and uncertain focus.
It processes text locally, does not log typed text or use the clipboard, and
keeps only the latest verified correction in memory for undo.

Keyloom reads up to 40 UTF-16 code units before the caret. It prefers
`AXStringForRange`, then `AXAttributedStringForRange`. For short single-line
fields without either method, it can read `AXValue` if the field reports a
length of at most 40 UTF-16 units.

The [field policy](src/field.h) prefers atomic `AXReplaceRangeWithText`.
Where supported, Keyloom can also verify a selection and replace it directly
or send Unicode input to the same application. For Chromium and Electron,
Keyloom requests the accessibility tree on activation and requires atomic
replacement. It switches layouts only after verifying the result.

Corrections may be skipped during fast typing, when a required layout is
missing, or when an editor does not expose the necessary AX features.
See the [compatibility matrix](COMPATIBILITY.md) for field-specific results.

### Apple Terminal

Terminal selects scrollback rather than editable text. Keyloom sends Backspace
and checks the caret after each deletion before inserting the replacement.
An interruption may leave a partially deleted word. Full-screen terminal
programs may interpret Backspace differently. Keyloom skips common commands
and words shorter than three characters in Terminal. The global pause applies
to Terminal as well.

## Language models

Each bundled model contains frequencies for 220,000 word forms and trigram
probabilities. Keyloom compares candidates by physical key position, uses
trigrams for unfamiliar words, and considers up to three preceding words to
resolve Russian and Ukrainian ambiguities. If spellings match and the scores
are close, Russian is the default without context. Words are limited to
36 characters, with stricter thresholds for short words.

The Apple Ukrainian and Ukrainian-PC layouts swap the S and B keys. If a
word uses identical keys in both layouts, Keyloom can switch layouts without
rewriting the word. It does not translate text.

The derived [wordfreq 3.1.1 data](models/NOTICE.md) is distributed under
CC BY-SA 4.0. To regenerate the models:

```bash
uv run --no-project --with wordfreq==3.1.1 models/generate.py
```

## Interactive compatibility tests

Normal builds run Rust tests and isolated native tests with simulated AX
responses. Run interactive tests separately from the repository root:

```bash
./compatibility.sh                       # Four scenarios across the baseline apps
./compatibility.sh finder safari         # Four scenarios in selected apps
swift tests/compatibility.swift ru idle undo finder settings spotlight
swift tests/compatibility.swift ru idle undo office chats
swift tests/compatibility.swift uk finder safari
swift tests/compatibility.swift en textedit
swift tests/compatibility.swift keep chrome
```

Run Keyloom Dev with **Auto-correction on**, grant the terminal Accessibility
access, and enable ABC, Russian, and Ukrainian. macOS may request Automation
access for the test apps. Open System Settings with an empty search field
before `settings` and close Spotlight before `spotlight`.

Leave the keyboard and windows alone during a run. The suite creates temporary
documents and local HTML pages, switches focus and layouts, then restores the
original app and layout. `office` temporarily clears the system Find string
and creates iWork documents. `chats` opens messenger search fields. The suite
skips nonempty search fields. It does not press Return to submit browser
queries, but apps may send typed queries to their suggestion services.

The [scenarios](COMPATIBILITY.md#automated-scenarios) check both text and
layout. `idle` omits Space in search fields, `undo` checks restoration, and
`debug` prints AX metadata without field contents. Browser checks exclude
selected autocomplete suggestions. TextEdit may capitalize the first letter.

Individual runs write `outputs/compatibility-*.md`. The shell script also
writes `outputs/matrix-*.md`. `FAIL` indicates a mismatch or lost focus;
`SKIP` indicates that a check could not start. Either produces a nonzero exit.

## Release builds

`./prod.sh` loads `.env.prod` and builds `outputs/Keyloom.app`
(`com.gravitsapa.keyloom`). See [.env.example](.env.example) for settings.
Development bundle IDs must end in `.dev`. Local environment files are
excluded from Git.

Set `DEVELOPER_ID` to the full Developer ID Application certificate name
from `security find-identity -v -p codesigning`. If `NOTARY_PROFILE` is set,
the script submits the ZIP to Apple's notary service using that keychain
profile, staples the ticket, and verifies the app with Gatekeeper.
