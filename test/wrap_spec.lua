-- End-to-end: under 'wrap', a table wider than its window is drawn as a grid fitted
-- to it, each row in place of its line (`virt_lines_replace`), and the cursor's row as
-- typed. The grid rows are virtual lines, so they read blank in `t:screen()` and their
-- text is in `t:decor(row).virt_lines`; `drawn` reads a row either way.

local md = require("bemtvi-md-table")
local expect = btv.test.expect

local function open(t, lines)
  if not btv.tbl.contains(btv.await(btv.treesitter.installed()), "markdown") then
    t:skip("no markdown treesitter grammar installed")
  end
  local path = btv.test.tempdir() .. "/t.md"
  btv.await(btv.fs.write(path, table.concat(lines, "\n") .. "\n"))
  -- One window: the test baseline doesn't close the splits an earlier case opened, and
  -- the grid fits every window on the buffer.
  t:cmd("only")
  t:cmd("edit " .. path)
  t:cmd("set wrap nonumber norelativenumber")
end

-- Screen row `row` as drawn: a grid row's chunks, or the buffer text.
local function drawn(t, row)
  local d = t:decor(row) or {}
  return d.virt_lines or t:screen()[row] or ""
end

-- Whether screen row `row` is a grid row (a virtual line).
local function is_grid(t, row)
  return (t:decor(row) or {}).virt_lines ~= nil
end

local function text_width()
  return btv.win.width(0) - btv.win.textoff(0)
end

-- The display columns of every `|` in `s`.
local function pipe_cols(s)
  local out, w = {}, 0
  for _, cp in utf8.codes(s) do
    if cp == 124 then
      out[#out + 1] = w
    end
    w = w + btv.str.displaywidth(utf8.char(cp))
  end
  return table.concat(out, ",")
end

local LONG = ("lorem ipsum dolor sit amet "):rep(4)
local WIDE_TABLE = {
  "Intro paragraph.",
  "",
  "| id | description | owner |",
  "|---|---|---|",
  "| 1 | " .. LONG .. "| alice |",
  "| 2 | short | " .. ("bob "):rep(12) .. "|",
}

-- Wait until screen rows `first`..`last` are all grid rows.
local function wait_grid(t, first, last)
  t:wait_for(function()
    for row = first, last do
      if not is_grid(t, row) then
        return nil
      end
    end
    return true
  end, { message = ("rows %d-%d were never drawn as a grid"):format(first, last) })
end

btv.test.describe("bemtvi-md-table: the fitted grid", function()
  btv.test.before_each(function()
    md.setup({})
  end)

  btv.test.it("draws a table wider than the window as a grid that fits it", function(t)
    -- (The default fill chars: the grid pads with plain spaces regardless.)
    open(t, WIDE_TABLE)
    wait_grid(t, 3, 4)
    local width, rows = text_width(), {}
    local row = 3
    while is_grid(t, row) do
      rows[#rows + 1] = drawn(t, row)
      row = row + 1
    end
    -- The long description wraps over several rows, inside its column.
    expect(#rows > 4).to_be(true)
    local cols = pipe_cols(rows[1])
    for _, r in ipairs(rows) do
      expect(btv.str.displaywidth(r) <= width).to_be(true)
      expect(pipe_cols(r)).to_be(cols)
    end
    expect(rows[1]).to_match("^| id | description +| owner +|$")
    expect(rows[2]).to_match("^|%-+|%-+|%-+|$")
    -- The text is all there, in order, a word never cut where it fits whole.
    local described = {}
    for i = 3, #rows do
      local cell = rows[i]:match("^|[^|]*|([^|]*)|")
      described[#described + 1] = btv.str.trim(cell)
    end
    expect(table.concat(described, " "):gsub("%s+", " ")).to_contain(btv.str.trim(LONG))
  end)

  btv.test.it("shows the cursor's row as typed, and the grid again once it moves off", function(t)
    open(t, WIDE_TABLE)
    wait_grid(t, 3, 4)
    t:feed("3G")
    t:wait_for(function()
      return not is_grid(t, 3) or nil
    end, { message = "the header row stayed a grid row under the cursor" })
    -- As typed: not padded out to the grid's natural widths, so it doesn't wrap.
    expect(t:screen()[3]).to_be("| id | description | owner |")
    expect((t:decor(3) or {}).virt_text).to_be_nil()
    expect(is_grid(t, 4)).to_be(true)
    t:feed("gg")
    wait_grid(t, 3, 3)
  end)

  btv.test.it("leaves a table that fits drawn as typed", function(t)
    open(t, { "x", "", "| aaa | b |", "|---|---|", "| c | d |" })
    -- Padded as usual (the short cell), and so drawn.
    t:wait_for(function()
      return (t:decor(5) or {}).virt_text ~= nil or nil
    end, { message = "the table was never padded" })
    for row = 3, 5 do
      expect(is_grid(t, row)).to_be(false)
    end
  end)

  btv.test.it("draws nothing in place of the lines under 'nowrap'", function(t)
    open(t, WIDE_TABLE)
    wait_grid(t, 3, 4)
    t:cmd("set nowrap")
    t:wait_for(function()
      return not is_grid(t, 3) or nil
    end, { message = "the grid stayed under 'nowrap'" })
  end)

  btv.test.it("is off with the md_table.wrap option off, and by setup's wrap = false", function(t)
    open(t, WIDE_TABLE)
    wait_grid(t, 3, 4)
    btv.o["md_table.wrap"] = false
    t:wait_for(function()
      return not is_grid(t, 3) or nil
    end, { message = "md_table.wrap = false left the grid" })
    btv.o["md_table.wrap"] = nil -- back to the default
    wait_grid(t, 3, 4)
    md.setup({ wrap = false })
    md.refresh()
    t:wait_for(function()
      return not is_grid(t, 3) or nil
    end, { message = "setup's wrap = false left the grid" })
  end)

  btv.test.it("fits the grid again when the window narrows", function(t)
    open(t, WIDE_TABLE)
    wait_grid(t, 3, 4)
    local before = btv.str.displaywidth(drawn(t, 3))
    t:cmd("vsplit")
    t:wait_for(function()
      local w = btv.str.displaywidth(drawn(t, 3))
      return (is_grid(t, 3) and w < before and w <= text_width()) or nil
    end, { message = "the grid didn't narrow with the window" })
  end)

  btv.test.it("draws a block quote's prefix on every grid row", function(t)
    open(t, {
      "x",
      "",
      "> | id | description |",
      "> |---|---|",
      "> | 1 | " .. LONG .. LONG .. "|",
    })
    wait_grid(t, 3, 5)
    local row = 3
    while is_grid(t, row) do
      expect(drawn(t, row)).to_match("^> |")
      -- The prefix counts toward the width the grid fits.
      expect(btv.str.displaywidth(drawn(t, row)) <= text_width()).to_be(true)
      row = row + 1
    end
  end)

  btv.test.it("links the grid's groups by default", function()
    expect(btv.hl.get(0, { name = "MdTableBorder" }).link).to_be("NonText")
    expect(btv.hl.get(0, { name = "MdTableCell" }).link).to_be("Normal")
    expect(btv.hl.get(0, { name = "MdTableHeader" }).link).to_be("Title")
  end)
end)

btv.test.describe("bemtvi-md-table: the fitted grid, shapes and windows", function()
  btv.test.before_each(function()
    md.setup({})
  end)

  -- Every grid row's pipe columns, from `first` down while rows are grid rows.
  local function grid_rows_from(t, first)
    local out, row = {}, first
    while is_grid(t, row) do
      out[#out + 1] = drawn(t, row)
      row = row + 1
    end
    return out
  end

  btv.test.it("lines up rows whose prefixes are written differently", function(t)
    open(t, {
      "x",
      "",
      "> | id | description |",
      "> |---|---|",
      ">| 1 | " .. LONG .. LONG .. "|",
      ">   | 2 | " .. LONG .. "|",
    })
    wait_grid(t, 3, 5)
    local rows = grid_rows_from(t, 3)
    local cols = pipe_cols(rows[1])
    for _, r in ipairs(rows) do
      expect(pipe_cols(r)).to_be(cols)
    end
  end)

  btv.test.it(
    "draws a list item's marker on the first screen row of a wrapped row only",
    function(t)
      open(t, {
        "x",
        "",
        "- | id | " .. LONG .. LONG .. " |",
        "  |---|---|",
        "  | 1 | b |",
      })
      wait_grid(t, 3, 3)
      local rows = grid_rows_from(t, 3)
      expect(rows[1]).to_match("^%- |")
      expect(rows[2]).to_match("^  |")
    end
  )

  btv.test.it("draws a table too wide to pad as a grid", function(t)
    local long = ("lorem ipsum dolor sit amet "):rep(40) -- over 1000 cells
    open(t, { "x", "", "| id | text |", "|---|---|", "| 1 | " .. long .. "|" })
    wait_grid(t, 3, 5)
    expect(btv.str.displaywidth(drawn(t, 5)) <= text_width()).to_be(true)
  end)

  btv.test.it("fits every window on the buffer, not just the one that drew last", function(t)
    open(t, WIDE_TABLE)
    wait_grid(t, 3, 4)
    t:cmd("vsplit")
    t:cmd("vertical resize 30")
    local narrow = btv.win.current()
    local wins = btv.tabpage.wins(0)
    local wide = wins[1] == narrow and wins[2] or wins[1]
    local function fits_both()
      local limit = math.min(btv.win.text_width(narrow), btv.win.text_width(wide))
      for _, r in ipairs(grid_rows_from(t, 3)) do
        if btv.str.displaywidth(r) > limit then
          return nil
        end
      end
      return is_grid(t, 3) or nil
    end
    t:wait_for(fits_both, { message = "the narrow window's grid doesn't fit it" })
    -- Drawn from the wide window too, it is the same grid: the narrow one still fits.
    -- A change to the wide window's own view runs it again (a cursor move wouldn't).
    btv.win.set_current(wide)
    t:cmd("setlocal number")
    t:wait_for(fits_both, { message = "the wide window's publish broke the narrow one" })
    t:cmd("only")
  end)

  btv.test.it("re-measures only the edited row of a big gridded table", function(t)
    local doc = { "x", "", "| k | v |", "|---|---|" }
    for i = 1, 2000 do
      doc[#doc + 1] = ("| %d | %s |"):format(i, i == 1 and LONG or "short")
    end
    open(t, doc)
    wait_grid(t, 3, 4)
    local layout = require("bemtvi-md-table.layout")
    local stats, aggs = layout.cell_stats, layout.columns_agg
    local measured, aggregated = 0, 0
    layout.cell_stats = function(...)
      measured = measured + 1
      return stats(...)
    end
    layout.columns_agg = function(...)
      aggregated = aggregated + 1
      return aggs(...)
    end
    t:feed("20GA!<Esc>gg")
    t:wait_for(function()
      return (btv.buf.lines(0, 19, 20)[1]:find("!", 1, true) and is_grid(t, 3) and measured > 0)
        or nil
    end, { message = "the edit was never laid out" })
    layout.cell_stats, layout.columns_agg = stats, aggs
    expect(measured <= 2).to_be(true)
    expect(aggregated).to_be(0)
  end)

  btv.test.it("fits a padded window by its text, not its width", function(t)
    open(t, WIDE_TABLE)
    wait_grid(t, 3, 4)
    t:cmd("vsplit")
    t:cmd("vertical resize 40")
    t:cmd("setlocal padding=0\\ 5")
    local narrow = btv.win.current()
    local wins = btv.tabpage.wins(0)
    local wide = wins[1] == narrow and wins[2] or wins[1]
    t:wait_for(function()
      return btv.win.text_width(narrow) > 0 or nil
    end)
    -- What the wide window's run fits to: the padded window's text, which its width
    -- less its gutter overstates by the padding.
    local view = md._fit_view({
      win = wide,
      buf = btv.win.buf(wide),
      width = btv.win.text_width(wide),
      wrap = true,
    })
    expect(view.width).to_be(btv.win.text_width(narrow))
    t:cmd("only")
  end)

  btv.test.it("fits a window again when a narrower one on its buffer closes", function(t)
    open(t, WIDE_TABLE)
    wait_grid(t, 3, 4)
    local full = btv.str.displaywidth(drawn(t, 3))
    t:cmd("split")
    t:cmd("setlocal number numberwidth=20")
    t:wait_for(function()
      return (is_grid(t, 3) and btv.str.displaywidth(drawn(t, 3)) < full) or nil
    end, { message = "the grid never narrowed for the split" })
    t:cmd("close")
    t:wait_for(function()
      return (is_grid(t, 3) and btv.str.displaywidth(drawn(t, 3)) == full) or nil
    end, { message = "the grid stayed fitted to the closed window" })
  end)

  btv.test.it("keeps a quote's `>` on a row whose prefix holds a tab", function(t)
    open(t, {
      "x",
      "",
      "> | id | description |",
      "> |---|---|",
      ">\t| 1 | " .. LONG .. LONG .. "|",
    })
    wait_grid(t, 3, 5)
    local row = 5
    while is_grid(t, row) do
      expect(drawn(t, row)).to_match("^>")
      row = row + 1
    end
  end)

  btv.test.it("draws the same grid after an edit as from scratch", function(t)
    -- A body row shaped like a delimiter, right under the delimiter: deleting the
    -- delimiter moves it into row 2, where the grid reads it differently.
    open(t, {
      "x",
      "",
      "| a | b |",
      "|---|---|",
      "|------------------------------|---|",
      "| x | " .. LONG .. " |",
    })
    wait_grid(t, 3, 3)
    t:feed("4Gddgg")
    local function snapshot()
      local out, row = {}, 3
      while row <= 20 do
        out[#out + 1] = drawn(t, row)
        row = row + 1
      end
      return table.concat(out, "\n")
    end
    t:wait_for(function()
      return #btv.buf.lines(0, 0, -1) == 5 or nil
    end)
    t:wait_for(function()
      return is_grid(t, 3) or nil
    end, { message = "no grid after the edit" })
    local after_edit = snapshot()
    md.setup({}) -- drops every cached measure
    md.refresh()
    t:feed("j")
    t:feed("k")
    t:wait_for(function()
      return snapshot() == after_edit or nil
    end, { message = "from scratch:\n" .. snapshot() .. "\nafter the edit:\n" .. after_edit })
  end)

  btv.test.it("doesn't wrap the cells again for an edit outside the table", function(t)
    open(t, WIDE_TABLE)
    wait_grid(t, 3, 4)
    local layout = require("bemtvi-md-table.layout")
    local real, wrapped = layout.grid_rows, 0
    layout.grid_rows = function(...)
      wrapped = wrapped + 1
      return real(...)
    end
    t:feed("ggA more<Esc>")
    t:wait_for(function()
      return (btv.buf.lines(0, 0, 1)[1]:find("more", 1, true) and is_grid(t, 3)) or nil
    end, { message = "the edit was never laid out" })
    layout.grid_rows = real
    expect(wrapped).to_be(0)
  end)

  btv.test.it("re-fits the other windows when one window's width changes alone", function(t)
    local doc = { "x", "", "| id | description |", "|---|---|" }
    for i = 1, 30 do
      doc[#doc + 1] = ("| %d | %s |"):format(i, LONG)
    end
    open(t, doc)
    wait_grid(t, 3, 4)
    t:cmd("split")
    t:cmd("resize 6")
    local small = btv.win.current()
    local wins = btv.tabpage.wins(0)
    local big = wins[1] == small and wins[2] or wins[1]
    -- Only the small window's width changes; the big one shows more rows.
    t:cmd("setlocal number numberwidth=15")
    btv.win.set_current(big)
    t:wait_for(function()
      local rows = grid_rows_from(t, 3)
      if #rows < 8 then
        return nil
      end
      local cols = pipe_cols(rows[1])
      for _, r in ipairs(rows) do
        if pipe_cols(r) ~= cols then
          return nil
        end
      end
      return btv.str.displaywidth(rows[1]) <= btv.win.text_width(small) or nil
    end, { message = "the big window's table mixes two grids" })
    t:cmd("only")
  end)

  btv.test.it("doesn't grid a table without trailing pipes that fits as padded", function(t)
    open(t, { "id | description", "---|---", "1 | " .. ("x"):rep(30) })
    local buf = btv.buf.current()
    local matches = { { captures = { table = { { 0, 0, 3, 0 } } } } }
    local function gridded(width)
      for _, m in ipairs(md.marks(buf, 0, 2, matches, nil, { width = width, wrap = true })) do
        if m.virt_lines then
          return true
        end
      end
      return false
    end
    -- Padded, it is 35 cells wide: no pipe after the open last cell.
    expect(gridded(35)).to_be(false)
    expect(gridded(34)).to_be(true)
  end)
end)

btv.test.describe("bemtvi-md-table: the fitted grid and 'showbreak'", function()
  btv.test.before_each(function()
    md.setup({})
  end)

  btv.test.it("marks the breaks inside a cell with the window's 'showbreak'", function(t)
    open(t, WIDE_TABLE)
    wait_grid(t, 3, 4)
    -- The long description cell wraps: no mark on its later lines yet.
    local function later_lines_marked()
      local row, found = 5, false
      while is_grid(t, row) do
        local cell = drawn(t, row):match("^|[^|]*|([^|]*)|")
        if cell and cell:find("^ ↪ ") then
          found = true
        end
        row = row + 1
      end
      return found
    end
    expect(later_lines_marked()).to_be(false)
    t:cmd("set showbreak=↪\\ ")
    t:wait_for(function()
      return later_lines_marked() or nil
    end, { message = "the cell's later lines never showed 'showbreak'" })
    expect(btv.hl.get(0, { name = "MdTableBreak" }).link).to_be("NonText")
    t:cmd("set showbreak=")
  end)
end)
