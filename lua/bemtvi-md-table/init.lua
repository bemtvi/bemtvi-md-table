-- bemtvi-md-table — line up the columns of markdown pipe tables, without touching the
-- text. Built entirely on the native `btv.*` plugin API.
--
-- A `btv.decor` provider runs whenever a markdown window's viewport changes (scroll,
-- resize, an edit). For every table on screen it measures each column's widest cell
-- and draws the shortfall of every other cell as INLINE virtual text — spaces in the
-- cells, dashes in the delimiter row — so
--
-- ```
-- | Queue | Upstream | Applied by |
-- |---|---|---|
-- | a | b | c |
-- ```
--
-- reads as an aligned grid while the buffer still holds exactly what you typed. Save
-- it and the file is unchanged; the padding exists only on screen, and it looks it:
-- the added spaces are drawn as a faint `·` and the added dashes as a faint `-`, like
-- the separator itself (the fill chars below and the `MdTablePad` / `MdTableDelimiter`
-- groups restyle them).
--
-- Where the tables are comes from the markdown treesitter grammar: the provider asks
-- for `(pipe_table) @table` over the visible rows, and a table crossing the edge of the
-- screen comes back whole, so its columns agree past it. The grammar already knows a
-- table inside a code fence or an indented code block is not one, and finds the ones
-- in list items and block quotes. Without a markdown grammar nothing is drawn
-- (`:TSInstall markdown`).
--
-- The work is bounded by what is visible: only tables that touch the viewport are
-- measured (a table is read in full), and each table's layout is cached until the
-- buffer next changes.
--
-- Options (`btv.option.define`): set them like any option, and a workspace can override
-- them; `setup(opts)` gives their defaults, and a change repaints.
--
--   btv.o["md_table.enabled"]    align tables at all                  (default true)
--   btv.o["md_table.align"]      honor `:---:` / `---:` in the cells  (default true)
--   btv.o["md_table.wrap"]       under 'wrap', fit a table wider than the window as
--                                a grid                               (default true)
--   btv.o["md_table.fillchars"]  the padding's glyphs, a `"pad:·,delimiter:-"`
--                                key:char list                        (default that)
--
--   btv.wso["md_table.wrap"] = false   -- this workspace only, persisted
--
-- `:MdTableToggle` flips one buffer, kept as `btv.b[bufnr].md_table_enabled`, which wins
-- over the option. Toggled back to what the option says, the buffer follows it again.

local layout = require("bemtvi-md-table.layout")

local M = {}

local PROVIDER = "bemtvi-md-table"
local DEFAULTS = {
  filetypes = { "markdown" },
  enabled = true,
  align = true,
  wrap = true,
  fillchars = { pad = "·", delimiter = "-" },
}

-- What `setup` configures that isn't an option: the filetypes the provider runs in.
M.config = { filetypes = DEFAULTS.filetypes }

-- The last fill-chars error reported, so a bad value is reported once, not on every
-- repaint.
M._fill_error = nil

-- The width each buffer's tables were last fitted to (false: none), so a change to it
-- runs every window on the buffer again (see `fit_view`).
M._fit_width = {}

-- Per-buffer measurements, dropped when the buffer is: the tables measured at `tick`,
-- and those of the tick before, whose parsed rows the next measure reuses:
--   `{ tick, tables = { [first_row] = { first, last, col, lines, offs, measured } }, prev }`
M._cache = {}

-- The query the provider asks the parse tree.
local QUERY = "(pipe_table) @table"

-- ----- toggles ----------------------------------------------------------------

-- `M.enabled(bufnr)` -> whether tables are aligned in `bufnr` (0 = current): the
-- buffer's `:MdTableToggle` state (`btv.b[bufnr].md_table_enabled`) when it has one,
-- else the `md_table.enabled` option.
function M.enabled(bufnr)
  local b = btv.b[bufnr == 0 and btv.buf.current() or bufnr].md_table_enabled
  if b ~= nil then
    return b ~= false
  end
  return btv.o["md_table.enabled"]
end

-- `M.wraps()` -> whether a table wider than its window is drawn as a grid that fits
-- it, under `'wrap'`: the `md_table.wrap` option.
function M.wraps()
  return btv.o["md_table.wrap"]
end

-- `M.refresh([bufnr])` — repaint now, after a toggle or a config change. With no
-- argument every visible window is re-run.
function M.refresh(bufnr)
  if bufnr then
    btv.decor.invalidate({ buf = bufnr })
  else
    btv.decor.invalidate()
  end
end

-- `M.toggle([bufnr])` — flip alignment for one buffer (default: the current one) and
-- repaint it. Returns the new state. A buffer toggled back to what the option says
-- drops its own state, so it follows the option again.
function M.toggle(bufnr)
  bufnr = (bufnr == nil or bufnr == 0) and btv.buf.current() or bufnr
  local on = not M.enabled(bufnr)
  if on == btv.o["md_table.enabled"] then
    btv.b[bufnr].md_table_enabled = nil
  else
    btv.b[bufnr].md_table_enabled = on
  end
  M.refresh(bufnr)
  return on
end

-- ----- fill chars -------------------------------------------------------------

-- One fill char: a string one display cell wide, since a pad's width is its glyph
-- count. Returns the reason it isn't, or nil.
local function bad_char(key, c)
  if type(c) ~= "string" or btv.str.displaywidth(c) ~= 1 then
    return "'" .. key .. "' must be one display cell wide"
  end
end

-- `parse_fillchars(value)` -> fillchars | nil, reason. `value` is a key:char list
-- (`"pad:·,delimiter:-"`, read like `'fillchars'`: the char is the one character after
-- the colon, so a `,` or `:` is a fill char too) or a table of the same keys; keys left
-- out keep their defaults.
local function parse_fillchars(value)
  local out = { pad = DEFAULTS.fillchars.pad, delimiter = DEFAULTS.fillchars.delimiter }
  if type(value) == "table" then
    for k, c in pairs(value) do
      if out[k] == nil then
        return nil, "unknown key '" .. tostring(k) .. "'"
      end
      local why = bad_char(k, c)
      if why then
        return nil, why
      end
      out[k] = c
    end
    return out
  end
  if type(value) ~= "string" then
    return nil, "expects a key:char list or a table, got " .. type(value)
  end
  local i = 1
  while i <= #value do
    local key = value:match("^(%a+):", i)
    if not key then
      return nil, "expected key:char at '" .. value:sub(i) .. "'"
    end
    if out[key] == nil then
      return nil, "unknown key '" .. key .. "'"
    end
    i = i + #key + 1
    local c = value:match("^" .. utf8.charpattern, i)
    if not c then
      return nil, "no char after '" .. key .. ":'"
    end
    local why = bad_char(key, c)
    if why then
      return nil, why
    end
    out[key] = c
    i = i + #c
    if i <= #value then
      if value:sub(i, i) ~= "," then
        return nil, "'" .. key .. "' takes one char, got more at '" .. value:sub(i) .. "'"
      end
      i = i + 1
      if i > #value then
        return nil, "trailing comma"
      end
    end
  end
  return out
end

-- A fill-chars table as the option's key:char list.
local function fillchars_string(fc)
  return "pad:" .. fc.pad .. ",delimiter:" .. fc.delimiter
end

-- `M.fillchars()` -> fillchars | nil, error. The fill chars in effect, `{ pad = ...,
-- delimiter = ... }`, from the `md_table.fillchars` option. An invalid value gives nil
-- and an `E474` message naming it.
function M.fillchars()
  local value = btv.o["md_table.fillchars"]
  local fc, why = parse_fillchars(value)
  if not fc then
    return nil, ("E474: Invalid argument: md_table.fillchars=%s (%s)"):format(value, why)
  end
  return fc
end

-- ----- analysis ---------------------------------------------------------------

-- The cache entry for `buf`. `tables` holds what was measured at `tick`; on a change
-- they join `prev`, where a later measure of each finds the rows the edit left alone
-- (see `measure_table`). `prev` keeps older measures too, so a big table scrolled
-- away from while editing elsewhere is still found, up to a budget of cells: past it
-- the measures used longest ago go.
local function cache_for(buf, tabstop)
  local tick = btv.buf.changedtick(buf)
  local c = M._cache[buf]
  -- A tab's width follows `'tabstop'`, so a change to it re-measures from scratch.
  if not c or c.tabstop ~= tabstop then
    c = { tick = tick, tabstop = tabstop, tables = {}, prev = {}, clock = 0 }
    M._cache[buf] = c
  elseif c.tick ~= tick then
    -- Only what a later measure can reuse: a table measured whole, or one found too big
    -- with the rows it was read from (see `too_big`).
    for first, tbl in pairs(c.tables) do
      if tbl.complete or tbl.too_big then
        c.prev[first] = tbl
      end
    end
    local list = {}
    for first, tbl in pairs(c.prev) do
      -- A too-big table keeps its rows rather than its cells: they are its cost.
      local cost = tbl.too_big and #tbl.lines or tbl.measured.ncells
      list[#list + 1] = { first = first, stamp = tbl.stamp, cells = cost }
    end
    table.sort(list, function(x, y)
      return x.stamp > y.stamp
    end)
    local budget = 2 * layout.MAX_CELLS
    for i, e in ipairs(list) do
      budget = budget - e.cells
      if budget < 0 and i > 1 then
        c.prev[e.first] = nil
      end
    end
    c.tick, c.tables = tick, {}
  end
  return c
end

-- What comes before the table on each of its rows: the container markup a block
-- quote or list puts there. The grammar says where the table starts on its first row
-- (`col`, after a list marker or `> ` there); on the rows after it, the prefix is the
-- run of block-quote `>`s and whitespace the row opens with, which can be written
-- differently from row to row (`> ` then a lazy `>`, a tab for a list's indent).
local function prefix_len(line, i, col)
  if i == 1 then
    return math.min(col, #line)
  end
  return #line:match("^[ \t>]*")
end

-- The rows (0-based, inclusive) a captured node covers. A node can end at the start
-- of the line after its last row: at column 0, or inside the next row's block-quote
-- `>`s. That row isn't part of the table.
local function node_rows(buf, node)
  local first, last = node[1], node[3]
  if last > first then
    local text = btv.buf.lines(buf, last, last + 1)[1]
    if node[4] == 0 or not text or text:sub(1, node[4]):find("^[%s>]*$") then
      last = last - 1
    end
  end
  return first, last
end

-- The tables a query answered, as `{ first, last, col }`: rows (0-based, inclusive)
-- and the byte column the table starts at.
local function tables_of(buf, matches)
  local out = {}
  for _, m in ipairs(matches) do
    for _, node in ipairs(m.captures.table or {}) do
      local first, last = node_rows(buf, node)
      out[#out + 1] = { first = first, last = last, col = node[2] }
    end
  end
  return out
end

-- A row too wide to align, for a row whose prefix alone is past the width limit.
local WIDE_ROW = { wide = true, indent = "", cells = {} }

-- What a table too big to align measures as. With the `lines` it was read from kept, an
-- edit elsewhere finds the same rows and reuses the verdict instead of reading the
-- table again up to where it gave up (a too-big table on screen would otherwise cost
-- that on every keystroke). Nothing else of it is kept.
local function too_big(t, lines)
  t.lines, t.offs, t.complete, t.too_big = lines or {}, {}, false, lines ~= nil
  return {
    rows = {},
    widths = {},
    counts = {},
    aligns = {},
    delimiter = "",
    table = false,
    ncells = 0,
    nwide = 1,
    wide = true,
  }
end

-- The earlier measure that `t` most likely is now, given its `header` line: the one
-- that started on the same row, else one with the same header line (lines added or
-- removed above it moved it), else the nearest. `measure_table` checks the rows
-- themselves, so a wrong guess only costs a full parse.
local function previous(c, t, header)
  local same = c.prev[t.first]
  if same and same.col == t.col then
    return same
  end
  local best, dist = nil, math.huge
  for first, p in pairs(c.prev) do
    if p.col == t.col and (p.complete or p.too_big) then
      local d = math.abs(first - t.first) + (p.lines[1] == header and 0 or 1e9)
      if d < dist then
        best, dist = p, d
      end
    end
  end
  return best
end

-- Measure one table of `buf` for drawing. Each row is laid out from where the table
-- starts on it (see `prefix_len`), the prefix before it counted by its width.
--
-- A buffer line the edit didn't touch is the very same string as before, so the rows
-- matching an earlier measure's from either end (`==` on those is a pointer check)
-- keep their parse, and only the rows in between are parsed again; the column widths
-- are updated from those rows alone (`layout.update`). The table an edit was made in
-- costs the changed rows, and a table next to the edit, none. Row 1 is never taken
-- from the other end, since its prefix is read differently.
--
-- Parsing stops as soon as the table is known to be too big to align.
local function measure_table(buf, c, t)
  c.clock = c.clock + 1
  t.stamp = c.clock
  if t.last - t.first + 1 > layout.MAX_ROWS then
    return too_big(t)
  end
  local lines = btv.buf.lines(buf, t.first, t.last + 1)
  local n, rows, offs = #lines, {}, {}
  local head, tail = 0, 0
  local prev = previous(c, t, lines[1])
  -- The same rows as a table already found too big: the same verdict, without a read.
  if prev and prev.too_big and prev.col == t.col and #prev.lines == n then
    local same = true
    for i = 1, n do
      if lines[i] ~= prev.lines[i] then
        same = false
        break
      end
    end
    if same then
      return too_big(t, lines)
    end
  end
  if prev and prev.complete then
    local pl, pn = prev.lines, #prev.lines
    while head < n and head < pn and lines[head + 1] == pl[head + 1] do
      head = head + 1
      rows[head], offs[head] = prev.measured.rows[head], prev.offs[head]
    end
    -- Row 1 is never taken from the other end, since its prefix is read differently,
    -- nor row 2: a row reused there would change from a body row to the delimiter (or
    -- back) without being in the rows the edit replaced, which the grid's column stats
    -- are updated from.
    while
      n - tail > math.max(head, 2)
      and pn - tail > math.max(head, 2)
      and lines[n - tail] == pl[pn - tail]
    do
      rows[n - tail], offs[n - tail] = prev.measured.rows[pn - tail], prev.offs[pn - tail]
      tail = tail + 1
    end
  end
  local came, cells = {}, 0
  for i = head + 1, n - tail do
    local line = lines[i]
    local p = prefix_len(line, i, t.col)
    local row
    -- A body row may be written without any pipe (`lone`).
    if p == 0 then
      row = layout.row(line, 0, layout.MAX_PARSE_WIDTH, i > 2)
    elseif p > layout.MAX_PARSE_WIDTH then
      row = WIDE_ROW -- (each byte of a prefix is at least one cell)
    else
      local base = layout.width(line:sub(1, p))
      row = layout.row(line:sub(p + 1), base, base + layout.MAX_PARSE_WIDTH, i > 2)
    end
    if row and row.wide then
      return too_big(t, lines)
    end
    cells = cells + (row and #row.cells or 0)
    if cells > layout.MAX_CELLS then
      return too_big(t, lines)
    end
    rows[i], offs[i] = row or false, p
    came[#came + 1] = row or false
  end
  t.lines, t.offs, t.complete = lines, offs, true
  local delimiter = lines[2] and lines[2]:sub((offs[2] or 0) + 1)
  if prev and prev.complete and head + tail > 0 then
    -- Which rows the edit replaced, for the grid's column stats to be updated from
    -- (`grid_agg`). The earlier measure drops its own, so the chain is one link long.
    t.delta = {
      prev = prev,
      gone = { head + 1, #prev.lines - tail },
      came = { head + 1, n - tail },
    }
    prev.delta = nil
    local gone = table.move(prev.measured.rows, head + 1, #prev.lines - tail, 1, {})
    return layout.update(prev.measured, rows, delimiter, gone, came)
  end
  return layout.measure_rows(rows, delimiter)
end

-- ----- the fitted grid --------------------------------------------------------

-- The highlight group each kind of grid chunk draws in (see `layout.grid_rows`); a
-- cell's text is `MdTableHeader` on the header row.
local GRID_HL = {
  border = "MdTableBorder",
  text = "MdTableCell",
  pad = "MdTablePad",
  delimiter = "MdTableDelimiter",
  ["break"] = "MdTableBreak",
}

-- What the grid draws before a row's table: its prefix as written, or as spaces when it
-- holds a tab, whose width would move with the grid.
local function grid_prefix(prefix)
  if not prefix:find("\t") then
    return prefix
  end
  -- Each tab to the spaces it takes where it sits; a quote's `>` is kept.
  local out = {}
  local col = 0
  for c in prefix:gmatch(".") do
    if c == "\t" then
      local n = layout.width("\t", col)
      out[#out + 1] = (" "):rep(n)
      col = col + n
    else
      out[#out + 1] = c
      col = col + 1
    end
  end
  return table.concat(out)
end

-- The delimiter row's stats and those of a line that isn't a row: no cells, only the
-- prefix, which the grid draws on it too.
local function prefix_only(tbl, i)
  local prefix = grid_prefix(tbl.lines[i]:sub(1, tbl.offs[i]))
  return { nat = {}, word = {}, char = {}, pw = layout.width(prefix), prefix = prefix }
end

-- Row `i` of table `tbl` as the grid sees it: its cell texts, their
-- `layout.cell_stats`, and its prefix and that prefix's width. Kept on the parsed row,
-- which an edit elsewhere leaves in place (its line is the same string, so are its
-- prefix and cells), so each row is measured once.
local function grid_row(tbl, i)
  local row = tbl.measured.rows[i]
  if i == 2 or #row.cells == 0 then
    return prefix_only(tbl, i)
  end
  if not row._grid then
    local body = tbl.lines[i]:sub(tbl.offs[i] + 1)
    local texts = layout.cell_texts(row, body)
    local st = layout.cell_stats(texts)
    st.prefix = grid_prefix(tbl.lines[i]:sub(1, tbl.offs[i]))
    st.pw = layout.width(st.prefix)
    st.texts = texts
    row._grid = st
  end
  return row._grid
end

-- The column stats of table `tbl` (`layout.columns_agg`), kept on the table until the
-- buffer changes. After an edit they are updated from the rows it replaced
-- (`tbl.delta`, from `measure_table`) when the earlier measure had them, so a
-- keystroke in a big table costs the rows it touched, not the table.
local function grid_agg(tbl)
  if tbl.gagg then
    return tbl.gagg
  end
  local function all()
    local stats = {}
    for i = 1, #tbl.measured.rows do
      stats[i] = grid_row(tbl, i)
    end
    return stats
  end
  local d = tbl.delta
  if d and d.prev.gagg then
    local gone, came = {}, {}
    for i = d.gone[1], d.gone[2] do
      gone[#gone + 1] = grid_row(d.prev, i)
    end
    for i = d.came[1], d.came[2] do
      came[#came + 1] = grid_row(tbl, i)
    end
    tbl.gagg = layout.columns_update(d.prev.gagg, all, gone, came)
  else
    tbl.gagg = layout.columns_agg(all())
  end
  tbl.delta = nil
  return tbl.gagg
end

-- The fitted grid of table `tbl` in a window `width` cells wide, or false when the
-- table is drawn as typed: it fits as padded, its cells weren't all read
-- (`layout.MAX_PARSE_WIDTH` and the other caps), or even its narrowest columns don't
-- fit. Kept on the table per width, until the buffer changes.
--
-- ```
-- grid = { widths = { ... }, widest = <the widest prefix's cells>, marks = { [i] = mark } }
-- ```
local function grid_for(tbl, width, showbreak)
  tbl.grids = tbl.grids or {}
  -- Per width and `'showbreak'`: the marks each grid keeps carry its breaks.
  local key = width .. "\0" .. (showbreak or "")
  local g = tbl.grids[key]
  if g ~= nil then
    return g
  end
  g = false
  local m = tbl.measured
  if tbl.complete and m.table and not m.unparsed then
    -- As padded, each row is as wide as its columns and pipes (the first column counts
    -- from the line start, so prefix and leading pipe are in it).
    local drawn = 0
    for _, w in ipairs(m.widths) do
      drawn = drawn + w + 1
    end
    -- No pipe after an open last cell (read off the header: rows of one table close
    -- theirs alike).
    local head = m.rows[1].cells
    if head[#head] and not head[#head].close and #head == #m.widths then
      drawn = drawn - 1
    end
    if drawn > width then
      local naturals, mins, widest = layout.columns_from(grid_agg(tbl))
      local widths = layout.fit(naturals, mins, width - widest)
      if widths then
        g = { widths = widths, widest = widest, marks = {} }
      end
    end
  end
  if g then
    g.showbreak = showbreak or ""
  end
  tbl.grids[key] = g
  return g
end

-- The replace mark that draws row `i` of `tbl` in its fitted grid `g`, or nil for a
-- line of the table that isn't a row. Its padding is plain spaces, whatever the fill
-- chars: they set the padding apart from typed spaces, and nothing in the grid is laid
-- out as typed, so there every space is added and a glyph in each would only clutter it.
--
-- Every row's prefix is padded to the widest, so rows that write theirs differently
-- (`> ` and a lazy `>`, an indented row) still line up. A wrapped row's later screen
-- rows keep a block quote's `>` but not a list item's marker, which would read as
-- another item.
local function grid_mark(tbl, g, i, row)
  if g.marks[i] ~= nil then
    return g.marks[i] or nil
  end
  local m = tbl.measured
  local gr = grid_row(tbl, i)
  local prefix = gr.prefix .. (" "):rep(g.widest - gr.pw)
  local opts = {
    aligns = btv.o["md_table.align"] and m.aligns or nil,
    prefix = prefix,
    cont_prefix = (prefix:gsub("[^> ]", " ")),
    showbreak = g.showbreak,
  }
  local runs
  if i == 2 then
    runs = layout.grid_delimiter(g.widths, opts)
  elseif gr.texts then
    -- Wrapping a row's cells is the costly part, and an edit elsewhere leaves both the
    -- row and (usually) the column widths as they were: keep the result on the row.
    local key = table.concat(g.widths, ",")
      .. "|"
      .. prefix
      .. "|"
      .. table.concat(opts.aligns or {}, ",")
      .. "|"
      .. g.showbreak
    if gr.runs_key ~= key then
      gr.runs_key, gr.runs = key, layout.grid_rows(gr.texts, g.widths, opts)
    end
    runs = gr.runs
  else
    g.marks[i] = false
    return nil
  end
  local virt = {}
  for r, run in ipairs(runs) do
    local chunks = {}
    for k, chunk in ipairs(run) do
      local hl = GRID_HL[chunk[2]]
      if chunk[2] == "text" and i == 1 then
        hl = "MdTableHeader"
      end
      chunks[k] = { chunk[1], hl }
    end
    virt[r] = chunks
  end
  g.marks[i] = { row, 0, virt_lines = virt, virt_lines_replace = true }
  return g.marks[i]
end

-- `M.marks(buf, top, bot, matches[, fillchars])` -> the marks that align every table
-- touching rows `[top, bot]` of `buf`. `matches` is `ctx.query.matches` for
-- `(pipe_table) @table`: each table node with its full extent, even where it runs past
-- the viewport. `fillchars` defaults to setup's.
--
-- `view = { width, wrap, showbreak }` is the window's (the provider's `ctx.width` /
-- `ctx.wrap` / `ctx.showbreak`); a cell's lines after its first start with `showbreak`.
-- Under `'wrap'`, a table wider than `width` also gets, on each visible row, a mark
-- drawing the row in a grid fitted to the window, in place of the line
-- (`virt_lines_replace`), and no padding: the cursor's row shows the line as typed.
--
-- A table is measured once per change to the buffer, parsing only the rows that
-- changed (see `measure_table`); its padding is built for the visible rows only.
function M.marks(buf, top, bot, matches, fillchars, view)
  fillchars = fillchars or M.fillchars() or DEFAULTS.fillchars
  local tabstop = btv.bo[buf].tabstop
  layout.tabstop = tabstop
  local c = cache_for(buf, tabstop)
  local opts = { align = btv.o["md_table.align"] }
  local fit = view and view.wrap and view.width and view.width > 0 and M.wraps()
  local marks = {}
  for _, t in ipairs(tables_of(buf, matches)) do
    local tbl = c.tables[t.first]
    if not tbl or tbl.last ~= t.last or tbl.col ~= t.col then
      tbl = t
      tbl.measured = measure_table(buf, c, t)
      c.tables[t.first] = tbl
    end
    local g = fit and grid_for(tbl, view.width, view.showbreak)
    for row = math.max(top, tbl.first), math.min(bot, tbl.last) do
      -- A table drawn as a grid isn't padded: the one row the cursor reveals has no
      -- other row drawn as typed to line up with, and padded to the natural widths it
      -- would only soft-wrap across the window.
      local pads = g and {} or layout.row_pads(tbl.measured, row - tbl.first + 1, opts)
      if g then
        marks[#marks + 1] = grid_mark(tbl, g, row - tbl.first + 1, row)
      end
      for _, pad in ipairs(pads) do
        local text = (pad.delimiter and fillchars.delimiter or fillchars.pad):rep(pad.n)
        marks[#marks + 1] = {
          row,
          tbl.offs[row - tbl.first + 1] + pad.col,
          virt_text = { { text, pad.delimiter and "MdTableDelimiter" or "MdTablePad" } },
          virt_text_pos = "inline",
        }
      end
    end
  end
  return marks
end

-- ----- rewriting --------------------------------------------------------------

-- Rewrite one table's lines with `transform(bodies, base)` (`layout.shrink` /
-- `layout.expand`), which returns the new bodies or nil and a reason. Each row keeps
-- what comes before the table on it (see `prefix_len`) exactly as written. Returns
-- the new lines, or raises naming the table it can't rewrite.
local function rewrite(lines, col, first, transform)
  local prefixes, bodies, base = {}, {}, {}
  for i, line in ipairs(lines) do
    local n = prefix_len(line, i, col)
    prefixes[i], bodies[i] = line:sub(1, n), line:sub(n + 1)
    base[i] = layout.width(prefixes[i])
  end
  local out, why = transform(bodies, base)
  if not out then
    error(("the table on line %d: %s"):format(first + 1, why), 0)
  end
  for i, body in ipairs(out) do
    out[i] = prefixes[i] .. body
  end
  return out
end

-- Reformat every table touching the 0-based rows `[first, last]` of `buf` with
-- `transform`. Resolves with the number of tables whose text changed; rejects when
-- there is no table there, or no answer from the grammar. All or nothing: every table
-- is rewritten before any edit is made, so one that can't be leaves the buffer alone.
local function reformat(name, transform, buf, first, last)
  local tick = btv.buf.changedtick(buf)
  return btv.treesitter.query(buf, QUERY, { rows = { first, last + 1 } }):next(function(res)
    if res.tick ~= tick or btv.buf.changedtick(buf) ~= tick then
      error(name .. ": the buffer changed while its tables were being found; run it again", 0)
    end
    -- The query counts a table as touching a row its node merely ends in (the `>` of
    -- the line after a block-quoted table); only tables whose rows meet the range count.
    local tables = {}
    for _, tbl in ipairs(tables_of(buf, res.matches)) do
      if tbl.first <= last and tbl.last >= first then
        tables[#tables + 1] = tbl
      end
    end
    if #tables == 0 then
      if first == last then
        error(name .. ": no markdown table on line " .. (first + 1), 0)
      end
      error(("%s: no markdown table in lines %d-%d"):format(name, first + 1, last + 1), 0)
    end
    -- Bottom-up, so an edit never moves the rows of a table still to come.
    table.sort(tables, function(x, y)
      return x.first > y.first
    end)
    layout.tabstop = btv.bo[buf].tabstop
    local edits = {}
    for _, tbl in ipairs(tables) do
      local lines = btv.buf.lines(buf, tbl.first, tbl.last + 1)
      local ok, out = pcall(rewrite, lines, tbl.col, tbl.first, transform)
      if not ok then
        error(name .. ": " .. out, 0)
      end
      for i = 1, #lines do
        if lines[i] ~= out[i] then
          edits[#edits + 1] = { tbl.first, tbl.last + 1, out }
          break
        end
      end
    end
    if #edits > 0 and btv.bo[buf].modifiable == false then
      error(name .. ": E21: Cannot make changes, 'modifiable' is off", 0)
    end
    for _, e in ipairs(edits) do
      btv.buf.set_lines(buf, e[1], e[2], true, e[3])
    end
    return #edits
  end)
end

-- The buffer and rows a `shrink` / `expand` call names: `bufnr` (default the current
-- buffer) and rows `first`..`last`, which default to the cursor's row in the current
-- buffer. Another buffer has no cursor to default to, so it needs `first`.
local function target(name, bufnr, first, last)
  local buf = (bufnr == nil or bufnr == 0) and btv.buf.current() or bufnr
  if first == nil then
    if buf ~= btv.buf.current() then
      error(name .. ": give the rows to rewrite in a buffer other than the current one", 3)
    end
    first = btv.cursor.get()[1] - 1
  end
  last = last or first
  if last < first then
    first, last = last, first
  end
  return buf, first, last
end

-- `M.shrink([bufnr[, first, last]])` -> promise of the number of tables changed. Writes
-- every table touching the 0-based rows `[first, last]` of `bufnr` (default: the
-- current buffer, at the cursor) in the least space it takes: one space between each
-- cell's text and its pipes, three-character delimiter cells (`---`, `:--`, `--:`,
-- `:-:`). Rejects when there is no table there.
function M.shrink(bufnr, first, last)
  local buf, a, b = target("MdTableShrink", bufnr, first, last)
  return reformat("MdTableShrink", layout.shrink, buf, a, b)
end

-- `M.expand([bufnr[, first, last]])` -> promise of the number of tables changed. Writes
-- every table touching the 0-based rows `[first, last]` of `bufnr` (default: the
-- current buffer, at the cursor) as the aligned grid the plugin draws, with real
-- spaces and dashes: stray spacing dropped, then each cell padded to its column's
-- widest, by the column's alignment when `setup`'s `align` is on. Rejects when there
-- is no table there, or a table is too wide to align.
function M.expand(bufnr, first, last)
  local buf, a, b = target("MdTableExpand", bufnr, first, last)
  return reformat("MdTableExpand", function(bodies, base)
    return layout.expand(bodies, { align = btv.o["md_table.align"], base = base })
  end, buf, a, b)
end

-- The window a table is fitted to, as `M.marks` takes it: the narrowest of the windows
-- in this tab that show the buffer and wrap, this one by its fresh `ctx.width`, the
-- others by their mirrored text width (`btv.win.text_width`, the same measure). A provider's marks are the buffer's, not
-- the window's, so every window's run has to publish the same grid, and the one that
-- fits all of them is the narrowest's. With none wrapping, nothing is fitted.
local function fit_view(ctx)
  local width
  if ctx.wrap and ctx.width and ctx.width > 0 then
    width = ctx.width
  end
  for _, win in ipairs(btv.tabpage.wins(0)) do
    if win ~= ctx.win and btv.win.buf(win) == ctx.buf and btv.wo[win].wrap then
      local w = btv.win.text_width(win)
      if w > 0 and (not width or w < width) then
        width = w
      end
    end
  end
  -- Only the window whose width moved runs again, so the others would keep rows fitted
  -- to the old width beside this one's: when the width to fit changes, run them all
  -- once more. They come to the same narrowest width, so it settles.
  local was = M._fit_width[ctx.buf]
  M._fit_width[ctx.buf] = width or false
  if was ~= nil and was ~= (width or false) then
    btv.on_next_tick(function()
      if btv.buf.is_valid(ctx.buf) then
        btv.decor.invalidate({ buf = ctx.buf })
      end
    end)
  end
  return { width = width, wrap = width ~= nil, showbreak = ctx.showbreak }
end

M._fit_view = fit_view -- (for the specs)

-- ----- setup ------------------------------------------------------------------

-- The highlight groups the padding draws in, dimmed like other glyphs that aren't
-- text (`NonText`). Both are `default` links, so a colorscheme (or the user) can
-- restyle them; they are re-linked after a colorscheme loads, since loading one clears
-- groups it does not define.
local function define_highlights()
  btv.hl.define(0, "MdTablePad", { link = "NonText", default = true })
  btv.hl.define(0, "MdTableDelimiter", { link = "NonText", default = true })
  -- The fitted grid's rows are drawn by the plugin rather than from the text, so they
  -- carry their own groups: the pipes, a body cell's text and a header cell's.
  btv.hl.define(0, "MdTableBorder", { link = "NonText", default = true })
  btv.hl.define(0, "MdTableCell", { link = "Normal", default = true })
  btv.hl.define(0, "MdTableHeader", { link = "Title", default = true })
  -- A cell's `'showbreak'`, in the group vim draws the window's own in.
  btv.hl.define(0, "MdTableBreak", { link = "NonText", default = true })
end

-- `M.setup(opts)` — (re)configure and (re)register the provider. Called with `{}` by
-- `plugin/bemtvi-md-table.lua`, so it is on out of the box; calling it again from a
-- config just re-applies. Every key but `filetypes` is the default of the option of
-- the same name (`md_table.<key>`), which `btv.o` / `btv.wso` then set.
--
-- ```lua
-- require("bemtvi-md-table").setup({
--   filetypes = { "markdown" },  -- the filetypes whose tables are aligned
--   enabled = true,              -- line tables up at all
--   align = true,                -- honor `:---:` / `---:` in the cells; false pads
--                                -- every cell on the right
--   wrap = true,                 -- under 'wrap', draw a table wider than the window
--                                -- as a grid that fits it, cells wrapping inside
--                                -- their columns
--   fillchars = "pad:·,delimiter:-",  -- the glyphs the padding is drawn in, one
--                                -- display cell each, as a key:char list or a table;
--                                -- "pad: " draws the spaces as plain spaces
-- })
-- ```
function M.setup(opts)
  opts = opts or {}
  if type(opts) ~= "table" then
    error("bemtvi-md-table.setup: expects a table", 2)
  end
  for k in pairs(opts) do
    if DEFAULTS[k] == nil then
      error("bemtvi-md-table.setup: unknown option '" .. tostring(k) .. "'", 2)
    end
  end
  local fts = opts.filetypes or DEFAULTS.filetypes
  if type(fts) == "string" then
    fts = { fts }
  end
  local base_fill = DEFAULTS.fillchars
  if opts.fillchars ~= nil then
    local why
    base_fill, why = parse_fillchars(opts.fillchars)
    if not base_fill then
      error("bemtvi-md-table.setup: fillchars: " .. why, 2)
    end
  end
  for _, k in ipairs({ "enabled", "align", "wrap" }) do
    if opts[k] ~= nil and type(opts[k]) ~= "boolean" then
      error("bemtvi-md-table.setup: " .. k .. " must be a boolean, got " .. type(opts[k]), 2)
    end
  end
  M.config = { filetypes = fts }
  M._fill_error = nil
  M._cache = {}
  M._fit_width = {}

  -- The settings are options: `setup` gives their defaults, `btv.o` / `btv.wso` set
  -- them, and any change repaints. Defined again by a second `setup`, an option keeps
  -- a value it was given and takes the new default.
  local function repaint()
    M.refresh()
  end
  btv.option.define("md_table.enabled", {
    type = "boolean",
    default = opts.enabled ~= false,
    desc = "line up markdown tables",
    on_change = repaint,
  })
  btv.option.define("md_table.align", {
    type = "boolean",
    default = opts.align ~= false,
    desc = "honor a table's :---: / ---: column alignment",
    on_change = repaint,
  })
  btv.option.define("md_table.wrap", {
    type = "boolean",
    default = opts.wrap ~= false,
    desc = "under 'wrap', draw a table wider than the window as a grid that fits it",
    on_change = repaint,
  })
  btv.option.define("md_table.fillchars", {
    type = "string",
    default = fillchars_string(base_fill),
    desc = "the glyphs the padding is drawn in, as pad:<char>,delimiter:<char>",
    on_change = function()
      M._fill_error = nil
      repaint()
    end,
  })

  define_highlights()
  local group = btv.augroup.create("bemtvi-md-table")
  btv.on("ColorScheme", { group = group }, define_highlights)
  -- The grid is fitted to every window on the buffer (`fit_view`), but a window
  -- whose own view didn't change isn't run again when another one closes or moves
  -- to a different buffer, so it would keep a grid fitted to that window. Run the
  -- plugin's buffers on screen again, once the window is gone from the mirror.
  local function refit()
    btv.on_next_tick(function()
      local seen = {}
      for _, win in ipairs(btv.tabpage.wins(0)) do
        local buf = btv.win.buf(win)
        if not seen[buf] and btv.tbl.contains(M.config.filetypes, btv.bo[buf].filetype) then
          seen[buf] = true
          btv.decor.invalidate({ buf = buf })
        end
      end
    end)
  end
  btv.on("WinClosed", { group = group }, refit)
  btv.on("BufWinEnter", { group = group }, refit)
  btv.on("BufDelete", { group = group }, function(ev)
    M._cache[ev.buf] = nil
    M._fit_width[ev.buf] = nil
  end)

  btv.decor.provider({
    name = PROVIDER,
    bufs = { filetype = fts },
    query = QUERY,
    on_range = function(ctx, publish)
      if not M.enabled(ctx.buf) then
        publish({})
        return
      end
      local q = ctx.query
      if q.pending then
        return -- the grammar is loading or a big file's parse is unfinished: keep what's drawn
      end
      if not q.matches then
        publish({}) -- no markdown grammar, or treesitter is off here: no tables to align
        return
      end
      local fill, err = M.fillchars()
      if not fill then
        if M._fill_error ~= err then
          M._fill_error = err
          btv.notify(err, btv.log.levels.ERROR)
        end
        publish({})
        return
      end
      M._fill_error = nil
      publish(M.marks(ctx.buf, ctx.top, ctx.bot, q.matches, fill, fit_view(ctx)))
    end,
  })

  btv.command("MdTableToggle", function()
    local on = M.toggle(0)
    btv.notify("markdown table alignment " .. (on and "on" or "off"))
  end, { desc = "Toggle markdown table alignment in this buffer" })

  -- `:[range]MdTableShrink` / `:[range]MdTableExpand`: the table under the cursor, or
  -- every table the range touches.
  local function rewrite_command(fn)
    return function(o)
      fn(0, o.line1 - 1, o.line2 - 1):next(function(n)
        if n == 0 then
          btv.notify("markdown table already formatted")
        end
      end, function(err)
        btv.notify(tostring(err), btv.log.levels.ERROR)
      end)
    end
  end
  btv.command("MdTableShrink", rewrite_command(M.shrink), {
    desc = "Rewrite the markdown table at the cursor (or in the range) in the least space",
  })
  btv.command("MdTableExpand", rewrite_command(M.expand), {
    desc = "Rewrite the markdown table at the cursor (or in the range) padded into a grid",
  })

  M.refresh()
end

return M
