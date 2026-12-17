# TOM

**Your 1:1s, their action items, and your calendar — in one app, on your Mac.**

TOM is a meeting companion for the people you see on a schedule. It keeps track
of when you're due to meet each of them, holds the notes and action items from
every 1:1, and puts your calendar feeds in the same place. Everything it stores
stays on this computer — no account, no cloud, no one else's copy of your
meetings.

Requires macOS 26.

## What it does

- **People you see regularly.** Add the people you meet on a cadence — weekly,
  every other week, or monthly — and TOM keeps track of when each of them is
  next.
- **Record the meeting.** When you meet, write a few lines about it and the
  action items that came out of it. The default note fields are Roses (wins),
  Thorns (challenges), Help Needed (support), and Other Notes. Write in Markdown
  — TOM styles it in place as you type: the line you're editing shows its
  source, the rest stays rendered, and markup that isn't active hides itself.
  You can customize the fields with a JSON file.
- **See what's due.** A daily list of who you're due to meet, who you've
  missed, and every open item you've agreed to, each one able to carry a note.
- **Your calendar, in the loop.** Connect your calendar feeds and see your 1:1s
  alongside everything else on a month grid. Search finds any note, meeting, or
  item.
- **A nudge when a 1:1 starts.** TOM posts a notification at the start of
  every event on your calendar — and keeps ringing with the window closed.
- **Take your 1:1s with you.** Export everything to an Excel file — one sheet
  per person, every meeting with all its notes — or draft a formatted recap
  email from a saved meeting, polished on-device if you like.
- **Keep your 1:1s in Obsidian.** Choose a vault folder in Settings and every
  1:1 TOM saves becomes a markdown note under `One on Ones/<Person>/<date>.md` —
  written on record and on edit, with the date linked and the person tagged
  so Obsidian's graph and search connect your 1:1s, and anything you add
  outside TOM's marked block left untouched.

## Install

With Homebrew:

```sh
brew trust platten/cask              # once; Homebrew gates third-party taps
brew install --cask platten/cask/tom
```

Or download the latest DMG from the
[GitHub releases page](https://github.com/platten/tom/releases/latest).

## Using TOM

TOM has four screens in the sidebar, plus search:

- **Due** — who you're due to meet and who you've missed. A slot is due on its
  day; recording the 1:1 settles it, a missed day stays overdue until it's
  settled, and a skipped day is never due. Feed problems and an *Undo the last
  restore* card surface here too.
- **Items** — every open action item from every person, in one list, each named
  after its person. Complete, carry over, pin, or edit an item in place; add a
  free-form note to any of them.
- **Calendar** — the month as a grid, with each event wearing its person's
  colour. Click an event for its details, or a day to schedule something.
  Recurring 1:1s, hand-made 1:1s, and feed events all live here; from an
  event you can cancel a single day, move it, or edit the whole series.
- **People** — pick someone to see their open items, recently-done items, and
  recent meetings; open a meeting to read its notes rendered as markdown, and
  record, edit, or archive the person from here.
- **Search** (⌘F) — full-text search across every note, meeting, and item,
  available from any screen.

**Settings** (⌘,) holds the things TOM configures: your own email address,
which TOM CC's on every recap email it drafts; how often it checks your
calendar feeds (15 minutes to a day, or never); the Obsidian folder your 1:1
notes are written into; and the feeds themselves — add one by pasting its ICS,
and refresh by hand any time.

When a 1:1 is due to start, TOM posts a system notification (banner and sound)
at the exact start instant. It asks once for permission at launch.

**The window is optional; the app isn't.** TOM lives in the menu bar. Closing
the window — or pressing ⌘Q — closes the window, and TOM keeps running: the
status item, the feed checks, and the 1:1 notifications all stay alive. With
no window open, ⌘Q quits for good. The status menu carries **Open TOM**
(bring the window back), **Schedule new 1:1** (the calendar with today's add
sheet), **Start at Login** (put TOM on the login clock), and **Quit TOM** —
the one that really quits. A 1:1's notification even rings after a full
Quit: the system keeps armed notifications for you.

Open a saved meeting to read its notes rendered as markdown, then use the
email row at the bottom of its body: **Open Email Draft** assembles a recap
from the nonblank fields marked for email on that meeting — addressed to the
person when they have an email address, otherwise Mail opens with an empty To for you to
fill, and CC'ing your own address from Settings when you have one entered —
and hands it to your mail app formatted: the markdown you wrote
arrives rendered, headings, lists, and bold intact — in Mail, carrying
your Settings address on the Cc line. Outlook's compose does not expose its
Cc field to automation yet, so there the draft opens without the CC — TOM
will not type into your keyboard to fill it. If your mail
client is a browser, TOM asks first, then opens Gmail's web compose: the same
recipients and subject, with the recap as plain text. **Copy Recap** puts the same recap on the pasteboard as plain text. In the
meeting editor, the note fields style themselves as you write; **Polish Wording** above them is an optional, entirely on-device
tidy-up of the fields marked for email. It needs Apple Intelligence and never
sends anything over the network.

## Customize your 1:1 notes

TOM writes `schema.json` beside the `nitrite` store on first launch, holding
the built-in schema — edit it there. For the installed
app, that is `~/Library/Containers/com.platen.tom/Data/.tom/schema.json`. For an
unsandboxed build, `~/.tom/schema.json`. The built-in schema is:

```json
{
  "fields": [
    { "key": "roses", "label": "Roses", "email": true },
    { "key": "thorns", "label": "Thorns", "email": true },
    { "key": "help_needed", "label": "Help Needed", "email": true },
    { "key": "other_notes", "label": "Other Notes", "email": false }
  ]
}
```

The order in the file is the order on the form. Give each field a unique `key`
(ASCII letters, digits, `_`, or `-`) and a nonblank `label`. Keep the key when
renaming a field so Excel still recognizes it as the same column. A field is
eligible for recap email only when `email` is `true`; omitting it means `false`.

The next record form you open uses the new schema. Saved meetings keep their
own field order, labels, and email flags. Editing the file does not change those
meetings, including which of their notes can appear in a recap. A missing file
uses the defaults; an unreadable or invalid file uses the defaults and shows a
warning.

## Keyboard shortcuts

| Key | Command | Menu |
| --- | --- | --- |
| `⌘N` | New Person… | File |
| — | Schedule new 1:1 | File |
| `⌘E` | Export Backup… | File |
| `⌘⇧E` | Export 1:1s… | File |
| `⌘O` | Restore from Backup… | File |
| — | Undo Last Restore | File |
| `⌘F` | Search… | View |
| `⌘⇧F` | Calendar Feeds… | View |
| `⌘R` | Refresh Feeds Now | View |
| `⌘,` | Settings… | TOM |

## Your data

Meeting data lives in a local Nitrite store (a directory):

- the shipped (sandboxed) app keeps it at
  `~/Library/Containers/com.platen.tom/Data/.tom/nitrite`;
- a build you run from source keeps it at `~/.tom/nitrite`.

If TOM finds an older `tom.db` SQLite file alongside the store, it imports
its contents once and leaves the original file untouched. JSON backups from
the old version can still be restored.

From **File** you can export the whole database as a JSON backup (`⌘E`) and
restore from one (`⌘O`) — a restore previews the counts before it writes and
leaves an *Undo the last restore* card behind, so it's reversible. **Export
1:1s…** (`⌘⇧E`) writes your saved meetings to an Excel workbook, one sheet per
person. The export can be restricted to a date range — the range is optional,
and unless you choose a span everything is exported. Each sheet includes
columns for the current schema and fields from older meetings; a meeting
without a field has an empty cell.

## Building from source

You need Rust (edition 2024, stable) and Xcode with the macOS 26 SDK. On a new
machine, `./tool/setup-macos.sh` audits what's missing and prints the steps.

```sh
./tool/dev.sh        # the whole loop: cargo test, the bridge dylib,
                     # swift test, and a Debug xcodebuild of the app
```

`DESIGN.md` is the design record — the *why* behind the architecture and
behavior. `CLAUDE.md` carries the agent guidance and the command reference.

## More

- Website: <https://platten.github.io/tom/>
- [DESIGN.md](DESIGN.md) — the design record.