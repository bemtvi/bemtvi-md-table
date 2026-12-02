-- bemtvi-md-table.layout — the pure half of the plugin: parse GFM pipe-table rows and
-- work out the padding that lines a table's columns up. No editor state, no I/O; the
-- provider in `init.lua` finds each table with the treesitter grammar, feeds its lines
-- here and turns the result into marks.
--
-- Columns throughout are BYTE offsets into the line (what an extmark anchors on);
-- widths are DISPLAY cells (`btv.str.displaywidth`), so wide characters line up.

local M = {}

-- A table wider than this many display cells (its columns and pipes summed) is left
-- unpadded: it can't line up on any screen, and padding it would mean strings as long as
-- its widest cell on every row.
M.MAX_WIDTH = 1000

-- How far along a row it is parsed at all, in display cells. Past `M.MAX_WIDTH` a table
-- isn't padded, but it can still be drawn as a grid fitted to the window (the long
-- prose cell that grid is for); past this, its cells aren't read, and it is drawn as
-- typed.
M.MAX_PARSE_WIDTH = 10000

-- A table of more rows than this is left alone too: lining it up means reading every
-- row again whenever the buffer changes.
M.MAX_ROWS = 20000

-- And one of more cells than this, all rows together: each cell is parsed and kept,
-- and a table of many narrow columns stays under the other two caps.
M.MAX_CELLS = 200000

-- The tab stops widths are measured on: the `'tabstop'` of the buffer the table is in,
-- which its caller sets (`init.lua` does, per buffer). `nil` means the current buffer's.
M.tabstop = nil

-- Printable ASCII: one cell a byte. Anything else (a tab, a control character the
-- window draws as `^X`, a multi-byte character) is measured.
local NOT_PLAIN = "[%c\128-\255]"

-- The display cells `s` takes when it starts at screen column `col` (tabs expand from
-- there, on `M.tabstop`). Printable ASCII is one cell a byte, which skips the measure
-- for the common cell.
local function width(s, col)
  if not s:find(NOT_PLAIN) then
    return #s
  end
  return btv.str.displaywidth(s, col or 0, M.tabstop)
end
M.width = width

-- `s` without the spaces and tabs around it: a cell's padding, in markdown's terms. Any
-- other byte (a stray `\r`, a form feed) is text, and kept. A scan rather than
-- `^%s*(.-)%s*$`, whose lazy capture rescans a run of inner spaces at every step
-- (quadratic on a long one).
local function trim(s)
  local a = s:find("[^ \t]")
  if not a then
    return ""
  end
  local b = #s
  -- The scan stops at `a`, a non-blank, at the latest.
  local c = s:byte(b)
  while c == 32 or c == 9 do
    b = b - 1
    c = s:byte(b)
  end
  return s:sub(a, b)
end

-- How many bytes of a non-plain cell are measured at a time, so a huge one stops being
-- measured once it runs past the width limit.
local CHUNK = 4096

-- The byte offset (1-based) of the first unescaped `|` in `line` at or after `from`,
-- or nil. A pipe preceded by an odd run of backslashes is escaped (`\|` is a literal
-- pipe inside a cell, GFM's one way to put one there — including inside a code span,
-- where an unescaped pipe still splits the cell). Each backslash run is walked once.
local function next_pipe(line, from)
  while true do
    local p = line:find("|", from, true)
    if not p then
      return nil
    end
    local i = p - 1
    while i >= 1 and line:byte(i) == 92 do -- `\`
      i = i - 1
    end
    if (p - 1 - i) % 2 == 0 then
      return p
    end
    from = p + 1
  end
end

-- Whether byte `p` of `line` is an unescaped `|`.
local function is_pipe(line, p)
  return p ~= nil and line:byte(p) == 124 and next_pipe(line, p) == p
end

-- `M.row(line[, base[, limit[, lone]]])` -> nil | row. Splits a table row into cells.
-- `nil` when the line is blank, or has no unescaped pipe and `lone` isn't set. With
-- `lone`, a line without a pipe is a row of one open cell: GFM's body row written
-- without any pipe. `base` is the display
-- column `line` starts at (default 0): the width of a block quote's `> ` or a list
-- item's indent cut off before it, so column 1 is measured from the real line start
-- and tabs expand from the column they sit at.
--
-- ```
-- row = {
--   indent  = <the leading whitespace, as written>,
--   lead    = <true when the row opens with a pipe>,
--   cells   = { cell, ... },
-- }
-- cell = {
--   s     = <first byte of the cell's text>,      -- between the pipes
--   e     = <last byte of the cell's text>,       -- s - 1 when the cell is empty
--   close = <byte of the closing pipe> | nil,     -- nil: the row's open last cell
--   seg   = <display width from the previous closing pipe (or the line start, for
--            the first cell) up to this cell's closing pipe>,
-- }
-- ```
--
-- `lead` is whether the row opens with a pipe (`| a |` as opposed to `a |`).
--
-- `seg` is what the columns are aligned on. For the first cell it runs from the start
-- of the line, `base` included, so a leading pipe and any indentation count toward
-- column 1, and a row written with a leading pipe lines up with one written without.
--
-- `tail` is what follows the last pipe when that is only whitespace (as written), and
-- `text_end` the row's last byte that isn't whitespace.
--
-- With `limit`, parsing stops once the row runs past that display column, and the
-- row is `{ wide = true, cells = {} }`: a table holding it is wider than any limit
-- worth aligning, so the rest of it doesn't matter. (Not for rewriting: that row has
-- lost its cells.) A long cell is measured a chunk at a time, so one huge cell costs
-- only what it takes to run past the limit. With `max_cells`, a row of more cells than
-- that comes back the same way, before they are all built.
function M.row(line, base, limit, lone, max_cells)
  base = base or 0
  -- Printable ASCII: a cell's width is its byte count.
  local plain = not line:find(NOT_PLAIN)
  -- The width of `line`'s bytes `a`..`b` starting at screen column `col`, or nil when
  -- that would run past `limit`.
  local function measure(a, b, col)
    if plain then
      local n = b - a + 1
      if limit and col + n > limit + 1 then
        return nil
      end
      return n
    end
    local w, i = 0, a
    while i <= b do
      local j = math.min(b, i + CHUNK - 1)
      if j < b then
        -- End the chunk on a character boundary, so a ZWJ emoji or a flag isn't
        -- measured as two halves (`j` is the 0-based offset just past the chunk).
        -- Asked of the chunk plus a few bytes, not the whole line, so a huge line
        -- costs each chunk only its own bytes. That gives the line's own answer: the
        -- chunk starts on a boundary, so nothing before it bears on the ones after,
        -- and the boundary at `j` looks ahead only to the next character.
        local e = i - 1 + btv.str.grapheme_floor(line:sub(i, math.min(b, j + 16)), j - i + 1)
        if e >= i then
          j = e
        else
          -- One character longer than the chunk (a letter under thousands of
          -- combining marks): cut it between codepoints, which still measures it
          -- exactly, since the marks on their own take no cells, and keeps one huge
          -- character from being measured in one piece.
          while j < b and line:byte(j + 1) >= 0x80 and line:byte(j + 1) < 0xC0 do
            j = j + 1
          end
        end
      end
      w = w + width(line:sub(i, j), col + w)
      if limit and col + w > limit + 1 then
        return nil
      end
      i = j + 1
    end
    return w
  end
  local first_text = line:find("%S")
  if not first_text then
    return nil
  end
  local p = next_pipe(line, 1)
  if not p and not lone then
    return nil
  end
  -- The last non-space byte, found from the end (only trailing whitespace is walked).
  local last_text = #line
  local c = line:byte(last_text)
  while c == 32 or (c >= 9 and c <= 13) do
    last_text = last_text - 1
    c = line:byte(last_text)
  end
  local leading = p ~= nil and first_text == p
  local trailing = is_pipe(line, last_text)
  local cells = {}
  local prev = 0
  if leading then
    prev, p = p, next_pipe(line, p + 1)
  end
  local seg_from, col = 1, base
  while p do
    local w = (not limit or col <= limit) and measure(seg_from, p - 1, col)
    if not w then
      return { wide = true, indent = "", cells = {} }
    end
    cells[#cells + 1] =
      { s = prev + 1, e = p - 1, close = p, seg = w + (seg_from == 1 and base or 0) }
    if max_cells and #cells > max_cells then
      return { wide = true, indent = "", cells = {} }
    end
    col = col + w + 1 -- the pipe
    prev, seg_from = p, p + 1
    p = next_pipe(line, p + 1)
  end
  if not trailing then
    -- The open last cell's width stops at its text: spaces after it are invisible,
    -- and nothing follows them to line up with.
    local w = measure(seg_from, last_text, col)
    if not w then
      return { wide = true, indent = "", cells = {} }
    end
    cells[#cells + 1] =
      { s = prev + 1, e = #line, close = nil, seg = w + (seg_from == 1 and base or 0) }
  end
  return {
    indent = line:match("^%s*"),
    lead = leading,
    cells = cells,
    tail = trailing and line:sub(last_text + 1) or "",
    text_end = last_text,
  }
end

-- `M.aligns(row, line)` -> nil | { "left" | "right" | "center", ... }. The column
-- alignments a delimiter row (`|:---|---:|:---:|`) spells, one per cell; `nil` when
-- `row` is not a delimiter row (every cell must be `:?-+:?`, padding aside).
function M.aligns(row, line)
  if not row or #row.cells == 0 then
    return nil
  end
  local out = {}
  for i, cell in ipairs(row.cells) do
    local text = trim(line:sub(cell.s, cell.e))
    if not text:find("^:?%-+:?$") then
      return nil
    end
    local l, r = text:sub(1, 1) == ":", text:sub(-1) == ":"
    out[i] = (l and r) and "center" or (r and "right" or "left")
  end
  return out
end

local NO_ROW = { indent = "", cells = {} }

-- Fold one row into column widths: `widths[j]` is the widest `seg` in column `j` and
-- `counts[j]` how many rows reach it. `sign` is 1 to add the row, -1 to take it out;
-- taking out the last row at a column's width leaves its count at 0 (`dirty[j]`).
local function fold(row, widths, counts, sign, dirty)
  for j, cell in ipairs(row.cells) do
    local seg, w = cell.seg, widths[j] or -1
    if sign > 0 then
      if seg > w then
        widths[j], counts[j] = seg, 1
      elseif seg == w then
        counts[j] = counts[j] + 1
      end
    elseif seg == w then
      counts[j] = counts[j] - 1
      if counts[j] == 0 then
        dirty[j] = true
      end
    end
  end
end

-- Finish a measure: the alignments, whether row 2 is a delimiter row at all, and
-- whether the table is too big to align.
local function finish(m, delimiter)
  local rows = m.rows
  local aligns = M.aligns(rows[2], delimiter or "")
  m.aligns, m.delimiter = aligns or {}, delimiter or ""
  -- A table is a header row then a delimiter row; anything else (the grammar handed
  -- over rows that aren't, say) is not padded, so nothing writes dashes into text.
  m.table = aligns ~= nil and rows[1] ~= nil and #rows[1].cells > 0
  local total = 0
  for _, w in ipairs(m.widths) do
    total = total + w + 1 -- and its pipe
  end
  m.unparsed = m.nwide > 0 or m.ncells > M.MAX_CELLS or #rows > M.MAX_ROWS
  m.wide = m.unparsed or total > M.MAX_WIDTH
  return m
end

-- `M.measure_rows(rows, delimiter)` -> measured. The column widths of a table already
-- split into rows: `rows[i]` is `M.row` of line `i` (`false` for a line that isn't
-- one), and `delimiter` is the text of line 2, the delimiter row:
--
-- ```
-- measured = {
--   rows      = { row, ... },
--   widths    = { <display cells>, ... },  -- each column's widest `seg`
--   counts    = { <rows at that width>, ... },
--   aligns    = { "left" | "right" | "center", ... },  -- from the delimiter row
--   delimiter = <line 2's text>,
--   table     = <true when line 1 is a row and line 2 a delimiter row>,
--   ncells    = <cells in all rows>,
--   nwide     = <rows cut off past their limit (see `M.row`)>,
--   unparsed  = <true when a row was cut off past its limit (see `M.row`), or the
--                table has more than `M.MAX_ROWS` rows or `M.MAX_CELLS` cells: its
--                cells weren't all read>,
--   wide      = <true when the table is too big to pad: `unparsed`, or its widths
--                and pipes add up past `M.MAX_WIDTH`>,
-- }
-- ```
function M.measure_rows(rows, delimiter)
  local m = { rows = rows, widths = {}, counts = {}, ncells = 0, nwide = 0 }
  for i = 1, #rows do
    local row = rows[i] or NO_ROW
    rows[i] = row
    fold(row, m.widths, m.counts, 1)
    m.ncells = m.ncells + #row.cells
    if row.wide then
      m.nwide = m.nwide + 1
    end
  end
  return finish(m, delimiter)
end

-- `M.update(prev, rows, delimiter, gone, came)` -> measured. `prev` re-measured for an
-- edit, without walking every row again: `rows` is the new table (as for
-- `M.measure_rows`), `gone` the rows of `prev` the edit replaced and `came` the rows
-- that replaced them (both also in `rows`). Only a column whose widest cell went is
-- scanned again. `prev` is left as it was.
function M.update(prev, rows, delimiter, gone, came)
  local m = {
    rows = rows,
    widths = table.move(prev.widths, 1, #prev.widths, 1, {}),
    counts = table.move(prev.counts, 1, #prev.counts, 1, {}),
    ncells = prev.ncells,
    nwide = prev.nwide,
  }
  local dirty = {}
  for _, row in ipairs(gone) do
    fold(row, m.widths, m.counts, -1, dirty)
    m.ncells = m.ncells - #row.cells
    m.nwide = m.nwide - (row.wide and 1 or 0)
  end
  for i, row in ipairs(came) do
    row = row or NO_ROW
    came[i] = row
    fold(row, m.widths, m.counts, 1)
    m.ncells = m.ncells + #row.cells
    m.nwide = m.nwide + (row.wide and 1 or 0)
  end
  for i = 1, #rows do
    rows[i] = rows[i] or NO_ROW
  end
  local ncols = #prev.widths
  for _, row in ipairs(came) do
    ncols = math.max(ncols, #row.cells)
  end
  for j in pairs(dirty) do
    if m.counts[j] == 0 then
      local w, n = nil, 0
      for _, row in ipairs(rows) do
        local cell = row.cells[j]
        if cell then
          if not w or cell.seg > w then
            w, n = cell.seg, 1
          elseif cell.seg == w then
            n = n + 1
          end
        end
      end
      m.widths[j], m.counts[j] = w, n
    end
  end
  -- A column no row reaches any more ends the widths there. (Cells run from column 1
  -- up, so only the last columns can lose every cell.)
  for j = ncols, 1, -1 do
    if m.widths[j] ~= nil then
      break
    end
    m.counts[j] = nil
  end
  return finish(m, delimiter)
end

-- `M.measure(lines[, opts])` -> measured. Parses one whole table (the header row, the
-- delimiter row, then the body rows) and works out its column widths, as
-- `M.measure_rows`. `opts.base[i]` is the display column line `i` starts at,
-- `opts.limit` how far past it a row is parsed, and `opts.lone` makes a body line
-- without a pipe a one-cell row (see `M.row`).
function M.measure(lines, opts)
  local base = opts and opts.base or {}
  local limit = opts and opts.limit
  local lone = opts and opts.lone
  local rows = {}
  for i, line in ipairs(lines) do
    local b = base[i] or 0
    rows[i] = M.row(line, b, limit and b + limit, lone and i > 2) or false
  end
  return M.measure_rows(rows, lines[2])
end

-- `M.row_pads(measured, i[, opts])` -> the padding line `i` of a measured table needs,
-- in ascending column order:
--
-- ```
-- { { col = <0-based byte col>, n = <display cells>, delimiter = <bool> }, ... }
-- ```
--
-- A cell that falls short of its column gets the difference: before its closing pipe
-- (or before its text, or split around it, for a right- or center-aligned column when
-- `opts.align` is on, the default), and on the delimiter row (line 2) after the cell's
-- last `-`, so `:---:` stays a centered marker and the colons stay at the edges. An
-- open last cell (no trailing pipe) is never padded: nothing follows it to line up.
-- Nothing is padded in a table too big to align (`measured.wide`), or in one whose
-- first two lines aren't a header and a delimiter row (`measured.table`).
--
-- `opts.text_first` keeps the first cell of a row without a leading pipe padded on the
-- right whatever its column's alignment: padding written before its text would read
-- as indentation (and four spaces of it make the table an indented code block).
function M.row_pads(measured, i, opts)
  local out = {}
  if measured.wide or not measured.table then
    return out
  end
  local align = not (opts and opts.align == false)
  local widths, aligns = measured.widths, measured.aligns
  for j, cell in ipairs(measured.rows[i].cells) do
    local pad = widths[j] - cell.seg
    if pad > 0 and cell.close then
      if i == 2 then
        -- The last `-` of the delimiter cell; the dashes go right after it.
        local last = cell.s - 1
        for b = cell.e, cell.s, -1 do
          if measured.delimiter:byte(b) == 45 then -- `-`
            last = b
            break
          end
        end
        out[#out + 1] = { col = last, n = pad, delimiter = true }
      else
        local how = align and aligns[j] or "left"
        if j == 1 and not measured.rows[i].lead and opts and opts.text_first then
          how = "left"
        end
        local before = (how == "right" and pad) or (how == "center" and math.floor(pad / 2)) or 0
        if before > 0 then
          out[#out + 1] = { col = cell.s - 1, n = before }
        end
        if pad - before > 0 then
          out[#out + 1] = { col = cell.close - 1, n = pad - before }
        end
      end
    end
  end
  return out
end

-- `M.layout(lines[, opts])` -> pads. Every line's padding as text, for the whole
-- table at once (`M.measure` + `M.row_pads`):
--
-- ```
-- pads[i] = { { col = <0-based byte col>, text = "   ", delimiter = <bool> }, ... }
-- ```
--
-- `opts.fillchars = { pad = " ", delimiter = "-" }` names the glyphs the padding is
-- drawn in (those are the defaults here); each must be one display cell wide, since a
-- pad's width is its glyph count. `opts.align` and `opts.base` are as for
-- `M.row_pads` and `M.measure`.
function M.layout(lines, opts)
  local chars = opts and opts.fillchars or {}
  local pad_char, dash_char = chars.pad or " ", chars.delimiter or "-"
  local measured = M.measure(lines, opts)
  local pads = {}
  for i = 1, #lines do
    local row = M.row_pads(measured, i, opts)
    for _, pad in ipairs(row) do
      pad.text = (pad.delimiter and dash_char or pad_char):rep(pad.n)
    end
    pads[i] = row
  end
  return pads
end

-- `M.shrink(lines)` -> lines. The table written in the least space it takes: each
-- cell's text trimmed and set off from its pipes by one space (an empty cell is one
-- space), and each delimiter cell cut to three characters that keep its alignment,
-- with no spaces around them (`|---|:--|--:|:-:|`), so a one-character column needs
-- no padding. A row keeps its leading whitespace and its outer pipes, or their
-- absence, and no cell is added or dropped. `lines` is one whole table, as for
-- `M.layout`, starting at the table's first column (no block quote or list prefix).
-- `nil` and the reason when `lines` doesn't start with a header row and a delimiter
-- row, or holds more than `M.MAX_ROWS` rows: nothing is rewritten that isn't a table.
function M.shrink(lines)
  if #lines > M.MAX_ROWS then
    return nil, ("the table is longer than %d rows"):format(M.MAX_ROWS)
  end
  local rows, cells = {}, 0
  for i, line in ipairs(lines) do
    local row = M.row(line, 0, nil, false, M.MAX_CELLS - cells)
    if row and row.wide then
      return nil, ("the table holds more than %d cells"):format(M.MAX_CELLS)
    end
    rows[i] = row
    cells = cells + (row and #row.cells or 0)
  end
  local delimiter = M.aligns(rows[2], lines[2] or "") ~= nil
  if not (delimiter and rows[1] and #rows[1].cells > 0) then
    return nil, "its first two lines aren't a header row and a delimiter row"
  end
  local out = {}
  for i, line in ipairs(lines) do
    local row = rows[i]
    if not row then
      out[i] = line
    else
      local parts = { row.indent, row.lead and "|" or "" }
      for j, cell in ipairs(row.cells) do
        -- (The first cell of a row without a leading pipe starts at the line start; its
        -- indent is written back on its own, above.)
        local from = (j == 1 and not row.lead) and cell.s + #row.indent or cell.s
        local text
        if cell.close then
          text = trim(line:sub(from, cell.e))
        else
          -- The open last cell: its text, then whatever after it isn't a space or tab
          -- (a stray `\r` at the line's end is a character, the blanks are padding).
          text = trim(line:sub(from, row.text_end)) .. line:sub(row.text_end + 1):gsub("[ \t]", "")
        end
        if i == 2 and delimiter then
          local l, r = text:sub(1, 1) == ":", text:sub(-1) == ":"
          text = (l and ":" or "-") .. "-" .. (r and ":" or "-")
        end
        local left = j > 1 or row.lead
        if i == 2 and delimiter then
          parts[#parts + 1] = text -- dashes run pipe to pipe
        elseif text == "" then
          parts[#parts + 1] = " "
        else
          parts[#parts + 1] = (left and " " or "") .. text .. (cell.close and " " or "")
        end
        if cell.close then
          parts[#parts + 1] = "|"
        end
      end
      -- Spaces and tabs after the last pipe go; anything else there (a stray `\r`)
      -- is kept, since it may not be padding.
      parts[#parts + 1] = (row.tail:gsub("[ \t]", ""))
      out[i] = table.concat(parts)
    end
  end
  return out
end

-- `M.expand(lines[, opts])` -> lines | nil, reason. The table written out as the
-- aligned grid the plugin draws, with real spaces and dashes: shrunk first
-- (`M.shrink`), so stray spacing is dropped, then every cell padded to its column's
-- widest. `opts.align` (default true) places the padding by the delimiter row's
-- colons, and `opts.base` gives each line's starting column, as for `M.measure`.
-- `nil` and the reason for what `M.shrink` refuses, a table too big to align (see
-- `M.MAX_WIDTH` and `M.MAX_CELLS`), or one with a tab in a cell: padding written before a tab moves it to another tab stop and
-- changes its width, so no padding lines it up for good.
--
-- The first cell of a row without a leading pipe is padded on the right whatever its
-- column's alignment (see `opts.text_first` on `M.row_pads`).
function M.expand(lines, opts)
  local shrunk, why = M.shrink(lines)
  if not shrunk then
    return nil, why
  end
  for _, line in ipairs(shrunk) do
    -- (A tab in the leading whitespace sits before any padding, so it never moves, and
    -- neither does one in a row without a pipe, which is never padded.)
    if next_pipe(line, 1) and line:find("\t", #line:match("^%s*") + 1, true) then
      return nil, "a cell holds a tab, which padding would move; replace it with spaces"
    end
  end
  local measured =
    M.measure(shrunk, { base = opts and opts.base, limit = M.MAX_WIDTH, lone = true })
  if measured.wide then
    return nil,
      ("the table is wider than %d display cells or holds more than %d cells"):format(
        M.MAX_WIDTH,
        M.MAX_CELLS
      )
  end
  local pad_opts = { align = not (opts and opts.align == false), text_first = true }
  local out = {}
  for i, line in ipairs(shrunk) do
    local parts, pos = {}, 0
    for _, pad in ipairs(M.row_pads(measured, i, pad_opts)) do
      parts[#parts + 1] = line:sub(pos + 1, pad.col)
      parts[#parts + 1] = (pad.delimiter and "-" or " "):rep(pad.n)
      pos = pad.col
    end
    parts[#parts + 1] = line:sub(pos + 1)
    out[i] = table.concat(parts)
  end
  return out
end

-- ----- the fitted grid --------------------------------------------------------
--
-- Under `'wrap'`, a table wider than its window is drawn as a grid that fits it: the
-- columns are narrowed and each cell's text wraps inside its own column, so one table
-- row may take several screen rows. The functions below work that grid out; the
-- provider draws each row's screen rows in place of the line (`virt_lines_replace`).
-- Widths here are of a cell's trimmed TEXT, since the grid is drawn afresh, with one
-- space between the text and each pipe: `| text | text |`.

-- The narrowest a column is squeezed to, in cells, while its text has a longer word:
-- a word longer than its column breaks by width, which reads worse the narrower the
-- column is.
M.MIN_COL = 6

-- The display cells a grid adds to its columns' widths for `ncols` columns: a pipe
-- before each column and after the last, and a space either side of each column's text.
function M.grid_overhead(ncols)
  return 3 * ncols + 1
end

-- `s` with each tab drawn as one space and the spaces around it trimmed: a cell's text
-- as the grid draws it. A tab's width depends on the column it lands in, which moves
-- as the grid wraps, so it isn't kept.
local function grid_text(s)
  return trim((s:gsub("\t", " ")))
end

-- `M.cell_texts(row, line)` -> { <text>, ... }: the trimmed text of each cell of a row
-- `M.row` split from `line`, as the grid draws it.
function M.cell_texts(row, line)
  local out = {}
  for j, cell in ipairs(row.cells) do
    -- The first cell of a row without a leading pipe starts at the line start; trimming
    -- drops its indent.
    local e = cell.close and cell.e or row.text_end
    out[j] = grid_text(line:sub(j == 1 and not row.lead and 1 or cell.s, e))
  end
  return out
end

-- The byte offset (0-based) of the end of the character starting at offset `i` of
-- `text`. Asked of a slice that grows only for a character longer than it, so stepping
-- across a cell costs its length, not its length times its characters (the boundary
-- is the same: a character's end looks only at what follows it).
local function next_grapheme(text, i)
  local n = 64
  while true do
    -- End the slice on a codepoint boundary: cut inside one, the slice's end reads as
    -- a malformed character and so as a boundary that isn't there.
    local stop = math.min(#text, i + n)
    while stop < #text do
      local b = text:byte(stop + 1)
      if b < 0x80 or b >= 0xC0 then
        break
      end
      stop = stop + 1
    end
    local slice = text:sub(i + 1, stop)
    local e = btv.str.grapheme_next(slice, 0)
    if e < #slice or i + #slice >= #text then
      return i + e
    end
    n = n * 4
  end
end

-- The display width of the longest space-separated word in `text`.
local function longest_word(text)
  local best = 0
  for word in text:gmatch("[^ ]+") do
    local w = width(word)
    if w > best then
      best = w
    end
  end
  return best
end

-- (No widest-character stat: every character but a space is part of a word, so the
-- longest word is never narrower than the widest character, and `M.MIN_COL` is wider
-- than any one character can be drawn.)

-- `M.cell_stats(texts)` -> stats. What `M.columns` needs of one row's cell texts, per
-- column: its width and its longest word. Worked out once per row, so a table
-- re-fitted after an edit only measures the rows that changed.
--
-- ```
-- stats = { nat = { <cells>, ... }, word = { ... } }
-- ```
function M.cell_stats(texts)
  local st = { nat = {}, word = {} }
  for j, text in ipairs(texts) do
    st.nat[j] = width(text)
    st.word[j] = longest_word(text)
  end
  return st
end

-- What `M.columns_of` keeps to be updated after an edit (`M.columns_update`) instead of
-- worked out again from every row: per column, the widest value of each statistic and
-- how many rows reach it, plus the widest prefix (`stats.pw`, the display width of what
-- comes before the row's table).
local STATS = { "nat", "word" }

-- Fold one row's `stats` into `agg`: `sign` 1 adds it, -1 takes it out, marking in
-- `dirty` a column (or `pw`) whose widest row went.
local function fold_stats(agg, st, sign, dirty)
  local function one(key, j, v)
    local maxes, counts = agg[key], agg[key .. "_n"]
    local w = maxes[j] or -1
    if sign > 0 then
      if v > w then
        maxes[j], counts[j] = v, 1
      elseif v == w then
        counts[j] = counts[j] + 1
      end
    elseif v == w then
      counts[j] = counts[j] - 1
      if counts[j] == 0 then
        dirty[#dirty + 1] = { key, j }
      end
    end
  end
  for _, key in ipairs(STATS) do
    for j, v in ipairs(st[key]) do
      one(key, j, v)
    end
  end
  one("pw", 1, st.pw or 0)
end

local function new_agg()
  return { nat = {}, nat_n = {}, word = {}, word_n = {}, pw = {}, pw_n = {} }
end

-- `M.columns_agg(stats)` -> agg: the aggregate of every row's `M.cell_stats`.
function M.columns_agg(stats)
  local agg = new_agg()
  for _, st in ipairs(stats) do
    fold_stats(agg, st, 1)
  end
  return agg
end

-- `M.columns_update(prev, stats, gone, came)` -> agg: `prev` updated for an edit that
-- replaced the rows whose stats are `gone` with those whose stats are `came`; `stats`
-- is every row's after it, or a function giving them, called only when a column's
-- widest row went and the column has to be scanned again. So an edit costs the rows it
-- touched. `prev` is left as it was.
function M.columns_update(prev, stats, gone, came)
  local agg = new_agg()
  for key, list in pairs(prev) do
    agg[key] = table.move(list, 1, #list, 1, {})
  end
  local dirty = {}
  for _, st in ipairs(gone) do
    fold_stats(agg, st, -1, dirty)
  end
  for _, st in ipairs(came) do
    fold_stats(agg, st, 1)
  end
  if #dirty > 0 and type(stats) == "function" then
    stats = stats()
  end
  for _, d in ipairs(dirty) do
    local key, j = d[1], d[2]
    if agg[key .. "_n"][j] == 0 then
      local w, n = nil, 0
      for _, st in ipairs(stats) do
        local v = key == "pw" and (st.pw or 0) or st[key][j]
        if v then
          if not w or v > w then
            w, n = v, 1
          elseif v == w then
            n = n + 1
          end
        end
      end
      agg[key][j], agg[key .. "_n"][j] = w, n
    end
  end
  -- A column no row reaches any more ends the columns there.
  for _, key in ipairs(STATS) do
    for j = #agg[key], 1, -1 do
      if agg[key][j] ~= nil then
        break
      end
      agg[key .. "_n"][j] = nil
    end
  end
  return agg
end

-- `M.columns_from(agg)` -> naturals, mins, widest prefix: see `M.columns`.
function M.columns_from(agg)
  local naturals, mins = {}, {}
  for j = 1, #agg.nat do
    local nat = agg.nat[j] or 0
    naturals[j] = nat
    -- At least 4 whatever `M.MIN_COL` is set to: one character can take 4 cells (`<85>`).
    mins[j] = math.min(nat, math.min(agg.word[j] or 0, math.max(M.MIN_COL, 4)))
  end
  return naturals, mins, agg.pw[1] or 0
end

-- `M.columns_of(stats)` -> naturals, mins: `M.columns` from each row's `M.cell_stats`.
function M.columns_of(stats)
  local naturals, mins = M.columns_from(M.columns_agg(stats))
  return naturals, mins
end

-- `M.columns(texts)` -> naturals, mins. For a table whose rows are `texts` (each the
-- `M.cell_texts` of a row, the delimiter row left out), each column's natural width
-- (its widest text) and the narrowest it may be squeezed to: its longest word, capped
-- at `M.MIN_COL` (and so never under its widest character, which is part of a word), nor
-- over its natural width. A column no row reaches has width 0.
function M.columns(texts)
  local stats = {}
  for i, row in ipairs(texts) do
    stats[i] = M.cell_stats(row)
  end
  return M.columns_of(stats)
end

-- `M.fit(naturals, mins, avail)` -> widths | nil. Column widths whose grid fits `avail`
-- display cells, borders included (`M.grid_overhead`). A table that fits as it is keeps
-- its natural widths. Otherwise a column no wider than its fair share of what is left
-- keeps its natural width (a short column isn't wrapped to make room), and the wider
-- columns share the rest in proportion to their natural widths, none going under its
-- minimum. `nil` when even the minimums don't fit: such a table is not wrapped.
function M.fit(naturals, mins, avail)
  local n = #naturals
  local budget = avail - M.grid_overhead(n)
  local total, floor = 0, 0
  for j = 1, n do
    total, floor = total + naturals[j], floor + mins[j]
  end
  if total <= budget then
    return table.move(naturals, 1, n, 1, {})
  end
  if floor > budget then
    return nil
  end
  local widths, open = {}, {}
  for j = 1, n do
    open[j] = true
  end
  -- Keep a column at its natural width while that is within its fair share of what is
  -- left, and still leaves the other open columns their minimums: each one kept raises
  -- the others' share, so repeat until none is. `left >= open_mins` holds throughout,
  -- which is what makes the share below always fit.
  local left, nopen, open_mins = budget, n, floor
  repeat
    local kept = false
    for j = 1, n do
      if open[j] and naturals[j] * nopen <= left and left - naturals[j] >= open_mins - mins[j] then
        widths[j], open[j] = naturals[j], false
        left, nopen, open_mins = left - naturals[j], nopen - 1, open_mins - mins[j]
        kept = true
      end
    end
  until not kept or nopen == 0
  -- The open columns: `max(min, floor(t * natural))` for the largest scale `t` that
  -- fits what is left. At `t = 0` that is the minimums, which fit.
  local function sized(t)
    local sum = 0
    for j = 1, n do
      if open[j] then
        sum = sum + math.max(mins[j], math.floor(t * naturals[j]))
      end
    end
    return sum
  end
  local lo, hi = 0, 1
  for _ = 1, 40 do
    local mid = (lo + hi) / 2
    if sized(mid) <= left then
      lo = mid
    else
      hi = mid
    end
  end
  local used = 0
  for j = 1, n do
    if open[j] then
      widths[j] = math.max(mins[j], math.floor(lo * naturals[j]))
    end
    used = used + widths[j]
  end
  -- Rounding leaves a few cells: they go one at a time to the open column furthest
  -- from its natural width (the leftmost, on a tie).
  for _ = 1, budget - used do
    local best, gap = nil, 0
    for j = 1, n do
      local g = naturals[j] - widths[j]
      if open[j] and g > gap then
        best, gap = j, g
      end
    end
    if not best then
      break
    end
    widths[best] = widths[best] + 1
  end
  return widths
end

-- `word` (a run without spaces, `ww` cells wide) cut into pieces on character
-- boundaries, each at most `limit()` cells (the width of the line it will start, which
-- the caller reads off `out`), appended to `out`; returns what is left, which fits the
-- next line, and its width. One walk along the word: each piece is cut at an offset,
-- never by slicing off and measuring the rest again, which grew with the square of
-- the word.
local function break_word(word, ww, limit, out)
  local plain = not word:find(NOT_PLAIN)
  local i = 0
  while ww > limit() do
    local w = limit()
    local e, used
    if plain then
      e, used = i + w, w
    else
      e, used = i, 0
      while e < #word do
        local j = next_grapheme(word, e)
        local cw = width(word:sub(e + 1, j))
        -- A character wider than the column still takes a piece of its own.
        if used + cw > w and e > i then
          break
        end
        used, e = used + cw, j
      end
    end
    out[#out + 1] = word:sub(i + 1, e)
    ww, i = ww - used, e
  end
  return word:sub(i + 1), ww
end

-- `M.wrap_cell(text, w[, cw])` -> { <line>, ... }: `text` broken into lines, the first
-- at most `w` display cells and the rest at most `cw` (default `w`; narrower when each
-- continuation line is drawn after a `'showbreak'`), at spaces where it can be. A
-- word longer than its line is broken by width, never inside a character (a character
-- wider than the line takes a line of its own). Runs of spaces where a line breaks are
-- dropped. Empty text is one empty line.
function M.wrap_cell(text, w, cw)
  cw = cw or w
  if text == "" or width(text) <= w then
    return { text }
  end
  local out, line, lw = {}, nil, 0
  local function limit()
    return #out == 0 and w or cw
  end
  local function flush()
    if line then
      out[#out + 1] = line
      line, lw = nil, 0
    end
  end
  for word in text:gmatch("[^ ]+") do
    local ww = width(word)
    if line and lw + 1 + ww <= limit() then
      line, lw = line .. " " .. word, lw + 1 + ww
    else
      flush()
      if ww > limit() then
        word, ww = break_word(word, ww, limit, out)
      end
      if word ~= "" then
        line, lw = word, ww
      end
    end
  end
  flush()
  return out
end

-- `text` (at most `w` cells wide) padded to `w` by `how`: { before, after } in cells.
local function place(tw, w, how)
  local pad = math.max(0, w - tw)
  local before = (how == "right" and pad) or (how == "center" and math.floor(pad / 2)) or 0
  return before, pad - before
end

-- `M.grid_rows(texts, widths, opts)` -> rows. The screen rows that draw one table row
-- in the grid: `texts` is its `M.cell_texts` (a column past its last cell is drawn
-- empty), `widths` the columns' widths (`M.fit`). Each screen row is a chunk run:
--
-- ```
-- rows = { { { <text>, <kind> }, ... }, ... }
-- kind = "border" | "text" | "pad" | "break"
-- ```
--
-- `opts.aligns` places each line in its column (`"left"` | `"right"` | `"center"`,
-- default left), `opts.prefix` is drawn at the start of the first screen row (a block
-- quote's `> `, a list item's indent or marker) and `opts.cont_prefix` at the start of
-- the others (default the prefix; a list marker must not repeat there, a quote's `>`
-- must), `opts.fill` is the glyph padding is drawn in (default `" "`; one display
-- cell), and `opts.showbreak` is drawn (as a `"break"` chunk) at the start of a cell's
-- every line after its first, as the window draws `'showbreak'` on a wrapped line: the
-- cell's later lines wrap that much narrower. A column too narrow to keep a cell of
-- text beside it goes without.
function M.grid_rows(texts, widths, opts)
  opts = opts or {}
  local aligns, fill = opts.aligns or {}, opts.fill or " "
  local sbr = opts.showbreak or ""
  local sw = sbr ~= "" and width(sbr) or 0
  local lines, marked, height = {}, {}, 1
  for j, w in ipairs(widths) do
    marked[j] = sw > 0 and w - sw >= 1
    lines[j] = M.wrap_cell(texts[j] or "", w, marked[j] and w - sw or w)
    height = math.max(height, #lines[j])
  end
  local rows = {}
  for r = 1, height do
    local run = {}
    local prefix = r == 1 and opts.prefix or (opts.cont_prefix or opts.prefix)
    if prefix and prefix ~= "" then
      run[#run + 1] = { prefix, "border" }
    end
    for j, w in ipairs(widths) do
      run[#run + 1] = { j == 1 and "| " or " | ", "border" }
      local text = lines[j][r] or ""
      local cont = marked[j] and r > 1 and lines[j][r] ~= nil
      local tw = width(text) + (cont and sw or 0)
      local before, after = place(tw, w, aligns[j])
      if before > 0 then
        run[#run + 1] = { fill:rep(before), "pad" }
      end
      if cont then
        run[#run + 1] = { sbr, "break" }
      end
      if text ~= "" then
        run[#run + 1] = { text, "text" }
      end
      if after > 0 then
        run[#run + 1] = { fill:rep(after), "pad" }
      end
    end
    run[#run + 1] = { " |", "border" }
    rows[r] = run
  end
  return rows
end

-- `M.grid_delimiter(widths, opts)` -> a chunk run: the delimiter row at the columns'
-- widths, `|` then each column's dashes (its width plus the two spaces beside its
-- text) with the alignment's colons at the edges. `opts.aligns` and `opts.prefix` are
-- as for `M.grid_rows`; every chunk is of kind `"delimiter"`, the pipes `"border"`.
function M.grid_delimiter(widths, opts)
  opts = opts or {}
  local aligns = opts.aligns or {}
  local run = {}
  if opts.prefix and opts.prefix ~= "" then
    run[#run + 1] = { opts.prefix, "border" }
  end
  for j, w in ipairs(widths) do
    run[#run + 1] = { "|", "border" }
    local how = aligns[j]
    -- (`:---` and `---` both read as left, so a left column is drawn without a colon.)
    local l = how == "center" and ":" or "-"
    local r = (how == "right" or how == "center") and ":" or "-"
    run[#run + 1] = { l .. ("-"):rep(w) .. r, "delimiter" }
  end
  run[#run + 1] = { "|", "border" }
  return { run }
end

return M
