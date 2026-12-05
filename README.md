# Folio

A native macOS dashboard for everything you've built with Claude: works done, cost per work and monthly productivity.

<p align="center"><img src="icon_1024.png" width="140" alt="Folio icon"></p>

- **Overview.** Works, last 30 days, cost per work and productivity %. Click a month or a category and the whole dashboard filters.
- **All works.** A searchable list with filter cards and a details panel.
- **Needs attention.** Files still sitting in chats.

Productivity is works finished ÷ your best month (or a target you set in Settings).

## Install

Needs macOS 14 or later and Apple's Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/windowthermos/Folio.git
cd Folio
bash build.sh
```

To try it, choose the `sample` folder when Folio asks for your archive. To use your own, keep a `deliverables.json` in the same shape as `sample/deliverables.json`.

Folio only reads your files, and nothing leaves your Mac.

MIT licence.
