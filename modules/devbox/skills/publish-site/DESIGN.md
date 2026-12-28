# The site style

Every site an agent builds looks the same: cool neutrals that lean toward one cobalt accent, Geist for headings,
Inter for text, JetBrains Mono for code, a light and a dark theme that follow the device with a switch to pin one.
`gallery.html` shows every piece in use; open it next to this file.

## Use it

- Copy `site.css` and the `fonts/` folder into the site's root and link it first:
  `<link rel="stylesheet" href="site.css">`. The page's own rules come after it, built only from its tokens
  (`--bg`, `--panel`, `--sunk`, `--line`, `--text`, `--muted`, `--accent`, `--ok`/`--warn`/`--bad`/`--info`,
  `--space-1…7`, `--step--1…4`, `--radius`, `--measure`).
- The skeleton: `.bar` (sticky: `.name`, actions, the theme `.seg`), `.shell` (an `.index` of the site's objects
  beside `<main>` on wide screens, a row of links above it on phones), `.flow` for vertical rhythm, `.row` for inline
  groups.
- A reading is one page: `<ol class="steps">` of `.step`s, each a `.body` and its `.ask` button, which sits beside the
  step's number on its first line (no extra height); `.finish` closes it with the done tick. Nothing hides the next step behind a button.
- What changed since the person last looked goes in `.fresh` at the top of the page it changed, and a `.tag.new` in
  the index; never only in a feed elsewhere.
- Pieces: `button.primary` / `.quiet` / `.danger`, `.seg` (`aria-pressed`), `.field`, `.check`,
  `.tag.ok|warn|bad|info|new`, `.note.ask|ok|bad`, `.meter`, `.clock` (`.over` past time), `.toast`, `.empty`,
  `.table-wrap`, `.diff`, `.thread`, `.symbols` (keys above an answer box for what a keyboard can't type).
- Code colours: a highlighter's `hljs-*` classes take the theme's colours. Ship the highlighter with the site.

## Charts and diagrams

- A visual is data the site draws, in `<figure class="viz">`: a caption that says what to see, values on hover,
  and the data behind "Show the data" as a table. Never a picture of a chart, never code written into the page.
- Pick the form by the data's job before any colour: magnitude → bars, change over time → lines, one thing that
  matters → emphasis (it in `--viz-1`, the rest `--viz-other`), above/below a baseline → diverging (`--viz-neg`,
  `--viz-pos`), a grid of amounts → heatmap (`--viz-seq-1…7`, one hue, darker is more).
- A grid of amounts drawn as a table gets `table-layout: fixed`, so its columns are equal. Where people compare the
  amounts, draw each as a bar as long as its value instead of a coloured square.
- Series take `--viz-1…8` in that order, never cycled; past eight, fold into "Other". Scatter, bubble and small
  multiples use the first three only.
- One y-axis, never two. A legend for two or more series, direct labels up to four; text in text colours, never a
  series colour; a label inside a fill is white, or near-black on a light fill.
- In a card narrower than its table, put the numbers on the chart and link to one full table at the page's width.
- Light slots 3-5 sit under 3:1 on the page, so every chart carries visible labels or its table.
- Values and call-outs show on hover, tap or keyboard focus (`.mark` with its `data-tip`), and the other marks step
  back; at rest a chart shows only its marks, axes and which series is which, and the caption says the point.
- A question and its answer are one unit apart from the page's text (`.qa`: one box, the tagged question `.q` on
  top, a thin line, the tagged answer `.a`), never run into the text around them or split into two styles.
- Diagrams draw the mechanism: what flows, between which parts, in which order; every arrow labelled.

## Do

- Use the screen: content beside the index across the width; only paragraphs keep the reading measure. A table is as
  wide as its columns need, up to the full column.
- One primary button per view; the main thing first, details below it (stats and settings fold away).
- A card only for a separate object: a task, a part, a thread. The sections of one page sit on the background.
- Words from the reader's side ("Mark this card done", "Waits for you"), never internal names.
- Show completion where people track it: a tick they set, and a ✓ beside the item in the index.
- Check 375 px and a 1920 px screen, light and dark, on a screenshot with your own eyes before calling it done.

## Don't

- Load anything from a CDN at run time; fonts and libraries ship with the site.
- Add a second accent, gradients, emoji as icons, or a colour defined in one theme only.
- Invent sizes or spacing between the steps; use the tokens.
- Put state in colour alone.
- Show the person a control they don't use: an activity feed meant for the agent, a check-in with no clear effect, a
  code box on a text answer, a LaTeX field instead of symbol keys.
- Make the person hunt: anything added or moved shows where they already look.
