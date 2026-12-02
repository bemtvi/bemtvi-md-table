<!-- DO NOT EDIT doc/bemtvi-md-table.txt BY HAND. It is generated from this file by
panvimdoc — run `scripts/gen-vimdoc.sh` after editing. -->

Lines up the columns of markdown pipe tables on screen without changing the text. Built entirely on
the native `btv.*` plugin API.

A table typed without padding:

```markdown
| Queue | Upstream | Applied by |
|---|---|---|
| ingest | kafka://events | worker-a |
```

is drawn as:

```markdown
| Queue ·| Upstream ······| Applied by |
|--------|----------------|------------|
| ingest | kafka://events | worker-a ··|
```

The padding is inline virtual text, drawn dimmed so it can't be mistaken for text you typed: the
added spaces as `·`, the added dashes as `-` like the separator itself. The buffer holds exactly
what you typed, so writing the file leaves it unchanged, and motions move over the real characters
only. Both the glyphs (see [Fill chars](#fill-chars)) and the colours (see
[Highlights](#highlights)) can be changed.

<!-- Passed through verbatim so `:help bemtvi-md-table` lands on this page
     (panvimdoc derives per-section tags but no bare project tag). -->
```vimdoc
                                                              *bemtvi-md-table*
```

# Install

Put the repo on your `runtimepath` with `btv.plugins` or any plugin manager.
`plugin/bemtvi-md-table.lua` auto-sources on load and turns alignment on with the defaults, so
there is nothing to configure:

```lua
btv.plugins({
  { "bemtvi/bemtvi-md-table" },
})
```

Run `:PluginSync` to clone it, then open a markdown file.

Tables are found by the markdown treesitter grammar. Without it nothing is aligned: install it once
with `:TSInstall markdown`.

# What it aligns

A GFM pipe table, as the markdown treesitter grammar finds it: a header row, a delimiter row with
the same number of cells, then body rows, at the top level or inside a list item or block quote.
Each column is widened to its widest cell, measured
in display cells, so CJK text and emoji line up. A shorter cell gets the difference as padding:

- spaces before its closing `|`, in a left-aligned (or unmarked) column;
- spaces before its text in a right-aligned column (`---:`), split on both sides in a centered
  one (`:---:`);
- on the delimiter row, dashes after the cell's last `-`, so alignment colons stay at the edges.

Rows with and without outer pipes line up with each other, since column 1 is measured from the
start of the line. That includes what comes before the table on each row: a block quote's `>`, a
list item's indent, or the list marker a table starts right after (`- | a | b |`), each counted by
its width, so rows that write them differently (`> ` then a lazy `>`, a tab for a list's indent)
still line up their columns. Only the leading pipes of such rows can't agree. A `\|` is a
literal pipe, not a cell boundary. A tab counts from the screen column it sits at, on the buffer's
own `'tabstop'`.

Left alone, because the grammar doesn't call them tables:

- tables inside a fenced code block (`` ``` `` or `~~~`);
- tables indented four or more spaces (an indented code block);
- lines that hold a `|` but are not part of a table (no delimiter row under a header).

Buffers where treesitter is off (`btv.bo.ts_highlight = false`) get no alignment either.

The last cell of a row with no trailing pipe counts toward its column's width (up to its text, not
the spaces after it) but is not padded, because nothing after it needs lining up. A body row written
without any pipe is such a cell: GFM reads it as a row of one.

A table whose columns and pipes add up to more than 1000 display cells, that has more than 20000
rows, or that holds more than 200000 cells in all is left unpadded (the first can still be drawn as
a [fitted grid](#tables-wider-than-the-window)): a table that wide can't line up
on any screen, and padding it would mean a string as long as its widest cell on every row; one that
long or that dense costs too much to read again as the buffer changes. Reading such a table stops as
soon as it's known to be one.

So does anything whose first two lines aren't a header row and a delimiter row, should the grammar
ever hand one over: nothing is padded, and neither command rewrites it.

# Tables wider than the window

With `'wrap'` on, a table wider than its window would soft-wrap each row across the whole width
and lose its columns. Instead it is drawn as a grid that fits the window: the columns are narrowed
and each cell's text wraps inside its own column, so one table row can take several screen rows.

```markdown
| Service | Endpoint             | Notes                 |
|---------|----------------------|-----------------------|
| ingest  | kafka://events.prod. | Replayed nightly from |
|         | example.com/ingest   | the cold archive.     |
```

The file still holds one line per row: the grid rows are drawn *in place of* the lines. The row
under the cursor is the exception, shown exactly as typed so you can edit it, and drawn in the grid
again once the cursor moves off. A gridded table gets no inline padding, so that row isn't padded
out to widths only the grid uses.

How the columns are narrowed:

- A column no wider than its fair share of the window keeps its width, so a short column (an ID, a
  status) isn't wrapped to make room for a long one.
- The wider columns share the rest in proportion to their widths, none going under its longest
  word, capped at 6 cells, nor under its widest character.
- A cell's text breaks at spaces. A word longer than its column breaks where the column ends,
  never inside a character. A tab in a cell is drawn as one space.
- With `'showbreak'` set, a cell's lines after its first start with it, as the window's own wrapped
  lines do, and wrap that much narrower. A column too narrow to keep text beside it goes without.

The grid re-fits when the window's width changes: a resize, a split, a gutter that grows. With the
buffer in several windows, the grid fits the narrowest of them that wraps, since the rows it draws
are the buffer's, shown in every window. A block quote's `>` or a list item's indent is drawn at
the start of every grid row and counts toward the width; rows that write it differently (`> ` and
a lazy `>`) still line up. A list marker is drawn only on the first screen row of its row.

Left drawn as typed (and padded, as usual):

- a table that fits the window;
- any table under `'nowrap'`, unless another window on the same buffer wraps: the grid's rows
  belong to the buffer, so a `'nowrap'` window shows the grid fitted to the wrapping one;
- a table whose columns don't fit even at their narrowest;
- a row wider than 10000 display cells, past which a table's cells aren't read at all.

The grid's rows are drawn by the plugin, not from the text, so they don't carry the treesitter
highlighting of what is in the cells (inline code, emphasis), and a visual selection isn't shown on
them; the row under the cursor shows both as usual. Widths are measured on the raw markup, so
`**bold**` counts its asterisks.

Turn it off with the `md_table.wrap` [option](#options), or its default in `setup({ wrap = false })`.

The grid needs a bemtvi newer than 0.1.0, which draws rows in place of a line
(`virt_lines_replace`) and tells the plugin how wide the window is. On 0.1.0 a gridded table fails
loud as a decor-provider error; `setup({ wrap = false })` keeps the plugin working there.

# Options

The plugin's settings are options it defines (`btv.option.define`), set like any other option,
and a workspace can override them:

```lua
btv.o["md_table.enabled"] = false        -- off everywhere (default: on)
btv.o["md_table.align"] = false          -- pad every cell on the right, ignoring :---:
btv.o["md_table.wrap"] = false           -- never draw the fitted grid
btv.o["md_table.fillchars"] = "pad:."    -- the padding's glyphs (see Fill chars)

btv.wso["md_table.wrap"] = false         -- in this workspace only, kept with it
btv.o["md_table.wrap"] = nil             -- back to the default
```

`btv.o` reads the value in effect: the workspace's override, else the value set, else the
default, which `setup` gives (see [Configuration](#configuration)). A change repaints straight
away. A value of the wrong type is an error, as for any option, and so is a name the plugin
doesn't define.

| Option | Type | Default | |
|---|---|---|---|
| `md_table.enabled` | boolean | `true` | line tables up at all |
| `md_table.align` | boolean | `true` | honor `:---:` / `---:` in the cells |
| `md_table.wrap` | boolean | `true` | under `'wrap'`, fit a table wider than the window as a grid |
| `md_table.fillchars` | string | `"pad:·,delimiter:-"` | the glyphs the padding is drawn in |

## :MdTableToggle

`:MdTableToggle` flips alignment for the current buffer and repaints it. The buffer keeps its
state in `btv.b.md_table_enabled`, which wins over the `md_table.enabled` option there. A buffer
toggled back to what the option says drops that state and follows the option again.

# Rewriting a table

The alignment above is only drawn. Two commands change the text itself, for when the file should
hold a grid (or should stop holding one).

## :MdTableExpand

`:[range]MdTableExpand` writes the table under the cursor as the aligned grid the plugin draws,
with real spaces and dashes:

```markdown
| Queue  | Upstream       | Applied by |
|--------|----------------|------------|
| ingest | kafka://events | worker-a   |
```

Stray spacing in the cells is dropped first, then each cell is padded to its column's widest,
before its text in a right-aligned column and on both sides in a centered one (with `align = false`
in `setup`, always on the right). The first cell of a row written without a leading pipe is always
padded on the right: spaces before it would read as indentation, and four of them would turn the
table into an indented code block.

A table with a tab inside a cell is refused: padding written before a tab moves it to another tab
stop and changes its width, so no padding lines it up. Replace the tab with spaces first. Once the text is a grid there is nothing left to pad, so no
padding is drawn over it.

## :MdTableShrink

`:[range]MdTableShrink` writes the table in the least space it takes: each cell's text one space
from its pipes (an empty cell is a single space), and each delimiter cell cut to three characters
that keep its alignment, `---`, `:--`, `--:` or `:-:`, with no spaces around them:

```markdown
| Queue | Upstream | Applied by |
|---|---|---|
| ingest | kafka://events | worker-a |
```

Alignment, if on, keeps drawing the shrunk table as a grid.

Both commands:

- rewrite every table the range touches when given one (`:%MdTableExpand` does the whole buffer);
- keep each row's outer pipes, or their absence, and never add or drop a cell;
- keep what comes before the table on each row: a block quote's `>` and a list item's indent;
- find tables through the markdown treesitter grammar, as the alignment does, so a table in a code
  fence is never touched;
- trim only spaces and tabs from a cell: anything else (a stray `\r`, a form feed) is text, and stays,
  as does a row's leading whitespace and anything after its last pipe other than spaces and tabs;
- fail with an error, leaving the buffer alone, when there is no table at the cursor or in the
  range, when the buffer isn't modifiable, or when a table in it can't be rewritten: both refuse one
  over 20000 rows or 200000 cells or that doesn't start with a header and a delimiter row, and `:MdTableExpand` also
  one too big to align (see [What it aligns](#what-it-aligns)) or with a tab in a cell. It's all or nothing: when one table of a range fails, none is changed;
- leave an already-formatted table untouched (the buffer isn't marked modified) and say so.

Each table a range rewrites is its own edit, so it takes one `u` per table to undo the command.

# Configuration

`require("bemtvi-md-table").setup(opts)` reconfigures. `plugin/bemtvi-md-table.lua` calls it with
`{}` for you; calling it again from a config re-applies. Unknown keys and values of the wrong type
are an error. Every key but `filetypes` is the default of the [option](#options) of the same name:
a value set through `btv.o` or a workspace wins over it, and a second `setup` moves the default,
not a value the option was given.

```lua
require("bemtvi-md-table").setup({
  filetypes = { "markdown" },  -- the filetypes whose tables are aligned
  enabled = true,              -- line tables up at all
  align = true,                -- honor ---: and :---: in the cells; false pads
                               -- every cell on the right
  wrap = true,                 -- under 'wrap', draw a table wider than the window
                               -- as a grid that fits it
  fillchars = "pad:·,delimiter:-",  -- the glyphs the padding is drawn in
})
```

# Fill chars

The glyphs the padding is drawn in, set like the core's `'fillchars'` and `'listchars'`: a
comma-separated `key:char` list.

```lua
require("bemtvi-md-table").setup({ fillchars = "pad:·,delimiter:-" })
```

- `pad` — drawn in place of the spaces added to the cells. Default `·`.
- `delimiter` — drawn in place of the dashes added to the delimiter row. Default `-`.

The char is the one character after the colon, so `,` and `:` work as fill chars too
(`"pad:,"`). Each must be one display cell wide. A key left out keeps its default, so
`"pad: "` changes only the spaces. `setup` also takes the table form, `{ pad = " " }`.
`"pad: "` draws the padding as plain spaces, its colour aside.

It is the `md_table.fillchars` option, whose default `setup` gives:

```lua
require("bemtvi-md-table").setup({ fillchars = "pad: " })  -- the default
btv.o["md_table.fillchars"] = "pad:."                       -- overrides it
btv.wso["md_table.fillchars"] = "pad:+"                     -- in this workspace
```

An invalid value is an error: `setup` raises it, and the option's is reported once on the message
line as `E474`, with the tables left unpadded until it is fixed.

# Highlights

- `MdTableDelimiter` — the dashes added to the delimiter row. Linked by default to `NonText`.
- `MdTablePad` — the spaces added to the cells. Linked by default to `NonText`.

`NonText` is the dim group for glyphs that aren't part of the text, which keeps the padding
visibly apart from what you typed.

The grid for [tables wider than the window](#tables-wider-than-the-window) draws its rows itself,
so it has groups for what it draws besides its delimiter row (`MdTableDelimiter`) and its padding
(`MdTablePad`). The grid's padding is plain spaces whatever the [fill chars](#fill-chars): they set
added spaces apart from typed ones, and in the grid every space is added.

- `MdTableBorder` — the pipes, and a block quote's or list's prefix. Linked by default to `NonText`.
- `MdTableCell` — a body cell's text. Linked by default to `Normal`.
- `MdTableHeader` — a header cell's text. Linked by default to `Title`.
- `MdTableBreak` — the `'showbreak'` at the start of a cell's wrapped lines. Linked by default to
  `NonText`, the group the window's own `'showbreak'` is drawn in.

All are `default` links, so a colorscheme or your config can restyle them. They are re-linked
after a colorscheme loads.

# API

## setup

`require("bemtvi-md-table").setup(opts)`

See [Configuration](#configuration).

## enabled

`require("bemtvi-md-table").enabled(bufnr)`

Whether tables are aligned in `bufnr` (`0` = the current buffer): the buffer's
`:MdTableToggle` state when it has one, else the `md_table.enabled` option.

## wraps

`require("bemtvi-md-table").wraps()`

Whether a table wider than the window is drawn as a fitted grid: the `md_table.wrap` option.

## toggle

`require("bemtvi-md-table").toggle(bufnr)`

Flip alignment for `bufnr` (default: the current buffer), repaint it, and return the new state.

## refresh

`require("bemtvi-md-table").refresh(bufnr)`

Repaint `bufnr`'s windows now, or every visible window with no argument.

## shrink

`require("bemtvi-md-table").shrink(bufnr, first, last)`

What `:MdTableShrink` runs. Rewrites every table touching the 0-based rows `first` to `last`
(inclusive) of `bufnr` (default: the current buffer, at the cursor). Another buffer has no cursor
to default to, so it needs `first`. Returns a promise of the
number of tables whose text changed; it rejects when there is no table there.

## expand

`require("bemtvi-md-table").expand(bufnr, first, last)`

What `:MdTableExpand` runs, with the same arguments and result as [shrink](#shrink).

## fillchars

`require("bemtvi-md-table").fillchars()`

The fill chars in effect, as `{ pad = ..., delimiter = ... }`, from the `md_table.fillchars`
option. An invalid value returns `nil` and the `E474` message. See [Fill chars](#fill-chars).

# How it works

A `btv.decor.provider` scoped to the configured filetypes runs whenever a window's viewport
changes: on scroll, resize, or an edit. It declares the treesitter query `(pipe_table) @table`, so
each run is handed the tables that touch the viewport, each with its full extent even where it runs
above or below the screen. It reads each table's rows, so the columns agree past the edge, and
publishes one inline `virt_text` mark per padded cell. Each publish replaces what the previous one
drew in that window's rows, so nothing is left behind when a cell shrinks, and another window on the
buffer keeps what was drawn for its own rows. While the grammar is still loading, or a large file's
first parse is unfinished, it keeps what is drawn and runs again when the tree is ready.

Only tables on screen are measured, and each table's column widths are cached until the buffer next
changes (keyed on `btv.buf.changedtick`). Its parsed rows outlive that: after an edit the table's
rows are compared with the previous ones from both ends, only those in between are parsed again, and
the column widths are updated from those rows alone, so a table next to an edit isn't parsed at all.
Earlier measures are kept, up to a budget of cells, so a big table scrolled away from while you edit
elsewhere isn't parsed again when you come back. Parsing a row stops once it runs past the width
limit, and a cell too long to fit is known to be without measuring it. The padding itself is built for the visible rows only. The cache is dropped when the buffer
is deleted.

Under `'wrap'`, the provider is told the window's text width (it runs again when that changes),
and a table wider than it gets one more mark per visible row: the row's grid rows as `virt_lines`
with `virt_lines_replace`, which the core draws in place of the line except on the cursor's row.
Each row's cell texts are measured once and kept with its parsed row, so re-fitting after an edit
measures only the rows it changed; the fitted widths are kept per table and width until the buffer
changes.

# Tests

```sh
bemtvi --test-plugin .
```

The suite runs in a real headless editor. It opens markdown files and checks the painted rows, with
the inline padding put back in, and also drives the runnable example in `examples/`. The tests that
draw tables need the markdown grammar and are reported as skipped without it.
