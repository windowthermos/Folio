# Folio

A small, native macOS dashboard for everything you've finished with Claude: how much work is done, how much is still ongoing, what each finished piece costs you, and how productive this month is against your own best.

Folio reads one JSON file that describes your archive and never changes your files.

<p align="center"><img src="icon_1024.png" width="160" alt="Folio icon"></p>

## What it shows

- **Overview.** Four numbers (works, finished in the last 30 days, cost per work, productivity %), works finished per month, works by category, recently finished, and productivity month by month.
- **Filters in place, like Power BI.** Click a month in the chart or a category in the ring and the whole dashboard updates. Click it again, or press Esc, to clear.
- **All works.** A sortable, searchable table with summary cards on top that filter it (All, Done, Ongoing, Last 30 days), a category menu, and a details panel for the selected work.
- **Needs attention.** Files that still live only in a chat, and works whose archive is missing a file, with a Reminders-style "done" tick.

## How productivity is measured

Productivity = works finished in the period ÷ benchmark.

- The benchmark is your best month so far, or a fixed target you set in Settings (works a month). For a category, it is that category's best month.
- The period is the last 30 days, or the month you click.
- Colours: 80 % or more is green, 50–80 % orange, below 50 % red.
- Cost per work = your monthly Claude cost ÷ works finished in the period. Set the cost and currency in Settings (⌘,).

## Requirements

- macOS 14 Sonoma or later (built and used on macOS 27)
- Apple's Command Line Tools: run `xcode-select --install` once. Xcode itself is not needed.

## Build and install

```bash
git clone https://github.com/<you>/folio.git
cd folio
bash build.sh
```

`build.sh` compiles the app, adds the icon, signs it for your Mac (ad-hoc, no Apple account needed), installs it to `~/Applications`, and offers to add it to the Dock.

## Try it with the sample data

On first launch Folio looks for a folder called `Claude Deliverables` in your home folder, in Documents, and on every connected drive. If it finds none, click **Choose Folder…** and pick the `sample` folder in this repo.

## Use it with your own archive

Make a folder (for example `~/Claude Deliverables`) with one zip per finished work and a `deliverables.json` next to them, or in a `00 Register` subfolder. Folio checks the zip sizes live and links each work to its chats.

```json
{
  "schema": 1,
  "generated": "2026-12-05",
  "currency": "USD",
  "categoryColors": { "Client work": "#0071E3" },
  "products": [
    {
      "id": "W-01",
      "title": "Onboarding guide website",
      "fullTitle": "Interactive onboarding guide for new team members",
      "category": "Client work",
      "type": "Website",
      "status": "Completed",
      "finalDate": "2026-11-27",
      "zip": "Client work/Onboarding guide website.zip",
      "sizeMB": 42.1,
      "files": 14,
      "links": [{ "title": "Live page", "url": "https://example.com/" }],
      "chats": [{ "title": "Onboarding guide", "url": "https://claude.ai/chat/..." }],
      "notes": "",
      "missing": []
    }
  ],
  "toAdd": [
    {
      "id": "TA-1",
      "category": "Client work",
      "item": "Project tracker",
      "type": "Excel",
      "date": "2026-11-26",
      "chatTitle": "Project tracker",
      "chatUrl": "https://claude.ai/chat/...",
      "needsFolder": false
    }
  ]
}
```

| Field | Meaning |
| --- | --- |
| `status` | `Completed` or `Ongoing` |
| `finalDate` | Date of the final version (`YYYY-MM-DD`); for ongoing work, the last update |
| `type` | Sets the icon: Website, Deck, Document, Code, Design, Excel, Web page, Video, App, Word, PowerPoint, Power BI, Images, Folder |
| `zip` | Path of the work's zip, relative to the archive folder |
| `missing` | Files that should be in the zip but aren't yet (shown under Needs attention) |
| `toAdd` | Files that exist only in a chat; `needsFolder: true` means it's on your Mac instead |
| `categoryColors`, `currency` | Optional |

A small script or a scheduled Claude task can rewrite this file every week as your archive grows.

## Privacy

Folio runs entirely on your Mac. It reads `deliverables.json` and the zip sizes, keeps a copy of the JSON in `~/Library/Application Support/Folio` so it still works when the drive is unplugged, and stores your settings in its preferences. Nothing is sent anywhere. Links open in your browser only when you click them.

## Code

All of the app is one SwiftUI file, `Sources/FolioApp.swift`, using Swift Charts. It avoids SwiftUI's `@State` macro on purpose, so it builds with the Command Line Tools alone.

## Licence

MIT. See [LICENSE](LICENSE).

Built with Claude.
