-- The runnable example's notes, driven key for key against `examples/sample.md`.
-- (The example's `init.lua` only puts this repo on the runtimepath, which the test
-- runner already does, so the spec opens the sample directly.)

local md = require("bemtvi-md-table")
local expect = btv.test.expect

local ROOT = btv.utils.dirname(btv.utils.dirname(debug.getinfo(1, "S").source:sub(2)))
local SAMPLE = ROOT .. "/examples/sample.md"

-- The inline padding on screen row `row`, joined.
local function pad(row)
  local parts = {}
  for _, place in ipairs((btv._ui.virt_text or {})[row] or {}) do
    if place[1] == 1 then
      for _, chunk in ipairs(place[4] or {}) do
        parts[#parts + 1] = chunk[1]
      end
    end
  end
  return table.concat(parts)
end

-- The screen row showing buffer line `lnum` (the sample has no folds or wraps).
local function row_of(t, lnum)
  local row = lnum - btv.win.saveview().topline + 1
  expect(t:screen()[row]).to_be(t:lines()[lnum])
  return row
end

local function find(t, text)
  for i, line in ipairs(t:lines()) do
    if line == text then
      return i
    end
  end
  error("no line " .. text)
end

-- The tables are found by the markdown treesitter grammar; without it every note here
-- skips, with the reason.
local function open(t)
  if not btv.tbl.contains(btv.await(btv.treesitter.installed()), "markdown") then
    t:skip("no markdown treesitter grammar installed")
  end
  md.setup({})
  t:cmd("edit " .. SAMPLE)
  t:cmd("edit!")
  local delim = row_of(t, find(t, "|---|---|---|"))
  t:wait_for(function()
    return (pad(delim) ~= "") or nil
  end, { message = "section 1 was never padded" })
  return delim
end

btv.test.describe("examples/sample.md", function()
  btv.test.it("1. the delimiter row reads as a full-width rule", function(t)
    local delim = open(t)
    expect(pad(delim)).to_be(("-"):rep(6) .. ("-"):rep(13) .. ("-"):rep(9))
    expect(btv.bo.modified).to_be(false)
    t:feed(find(t, "|---|---|---|") .. "G$")
    expect(t:cursor()[2]).to_be(12)
  end)

  btv.test.it("2. editing a cell widens its column", function(t)
    local delim = open(t)
    t:feed("/ingest<CR>ea-and-more<Esc>")
    expect(t:lines()[find(t, "| ingest-and-more | kafka://events | worker-a |")]).never.to_be_nil()
    t:wait_for(function()
      return (pad(delim):sub(1, #("-"):rep(14)) == ("-"):rep(14)) or nil
    end, { message = "column 1 did not widen" })
  end)

  btv.test.it("6. :MdTableToggle turns it off and on", function(t)
    local delim = open(t)
    t:cmd("MdTableToggle")
    t:wait_for(function()
      return (pad(delim) == "") or nil
    end, { message = "the padding stayed" })
    t:cmd("MdTableToggle")
    t:wait_for(function()
      return (pad(delim) ~= "") or nil
    end, { message = "the padding did not come back" })
  end)

  btv.test.it("7. the fill chars change with the md_table.fillchars option", function(t)
    local delim = open(t)
    t:feed(':lua btv.o["md_table.fillchars"] = "pad:.,delimiter:="<CR>')
    t:wait_for(function()
      return (pad(delim) == ("="):rep(28)) or nil
    end, { message = "the delimiter fill did not turn to =" })
    t:feed(':lua btv.o["md_table.fillchars"] = nil<CR>')
    t:wait_for(function()
      return (pad(delim) == ("-"):rep(28)) or nil
    end, { message = "the default fill did not come back" })
  end)

  btv.test.it("8. :MdTableExpand writes the padding, :MdTableShrink takes it out", function(t)
    local delim = open(t)
    local typed = t:lines()
    t:feed("/ingest<CR>")
    t:cmd("MdTableExpand")
    t:wait_for(function()
      return (
        t:lines()[find(t, "| Queue   | Upstream       | Applied by |") + 1]
        == "|---------|----------------|------------|"
      ) or nil
    end, { message = "section 1 was never expanded" })
    expect(find(t, "| ingest  | kafka://events | worker-a   |")).never.to_be_nil()
    -- Nothing is left to pad, so no virtual padding is drawn.
    t:wait_for(function()
      return (pad(delim) == "") or nil
    end, { message = "the virtual padding stayed after expanding" })
    t:cmd("MdTableShrink")
    t:wait_for(function()
      return btv.tbl.deep_equal(t:lines(), typed) or nil
    end, { message = "section 1 never shrank back to the typed text" })
    t:wait_for(function()
      return (pad(delim) ~= "") or nil
    end, { message = "the virtual padding did not come back" })
  end)

  btv.test.it("5. the fenced table is left alone", function(t)
    open(t)
    -- Section 3 at the top, the fence below it (section 5's grid, further down, takes
    -- more screen rows than lines, so it is kept out of the rows counted here).
    t:feed(find(t, "| 名前 | Language |") .. "Gzt")
    local first = find(t, "```markdown")
    -- The section-3 table above it is on screen too, and padded: the provider ran here.
    local wide = row_of(t, find(t, "| pho | Vietnamese |"))
    t:wait_for(function()
      return (pad(wide) ~= "") or nil
    end, { message = "the scrolled-to viewport was never decorated" })
    for lnum = first + 1, first + 3 do
      expect(pad(row_of(t, lnum))).to_be("")
    end
  end)

  btv.test.it("9. a table wider than the window fits it as a grid", function(t)
    open(t)
    t:cmd("set wrap") -- the note's first step
    local header = find(t, "| Service | Endpoint | Notes | Owner of the universe |")
    -- The heading above the table at the top, the cursor on it.
    t:feed((header - 2) .. "Gzt")
    local top = btv.win.saveview().topline
    local first = header - top + 1 -- the screen row of the header
    local function grid(row)
      return (t:decor(row) or {}).virt_lines
    end
    t:wait_for(function()
      return grid(first) or nil
    end, { message = "section 5 was never drawn as a grid" })
    -- Every grid row fits the window and keeps its pipes in the same columns.
    local width = btv.win.width(0) - btv.win.textoff(0)
    local function pipes(s)
      local out, w = {}, 0
      for _, cp in utf8.codes(s) do
        if cp == 124 then
          out[#out + 1] = w
        end
        w = w + btv.str.displaywidth(utf8.char(cp))
      end
      return table.concat(out, ",")
    end
    local cols, row, rows = pipes(grid(first)), first, 0
    while grid(row) do
      expect(btv.str.displaywidth(grid(row)) <= width).to_be(true)
      expect(pipes(grid(row))).to_be(cols)
      row, rows = row + 1, rows + 1
    end
    -- Five lines (header, delimiter, three rows) drawn as more screen rows.
    expect(rows > 5).to_be(true)
    expect(btv.bo.modified).to_be(false)

    -- `/^\| billing<CR>`: the row under the cursor shows as typed.
    t:feed("/^\\| billing<CR>")
    local billing = find(
      t,
      "| billing | https://billing.internal.example.com/v2/invoices | Batch job at 02:00 UTC. | payments |"
    )
    t:wait_for(function()
      for _, s in ipairs(t:screen()) do
        if s:find("| billing | https://billing", 1, true) then
          return true
        end
      end
      return nil
    end, { message = "the cursor's row was not shown as typed" })
    expect(t:cursor()[1]).to_be(billing)

    -- `k`: drawn in the grid again (no screen row shows it as typed).
    t:feed("k")
    t:wait_for(function()
      for _, s in ipairs(t:screen()) do
        if s:find("| billing | https://billing", 1, true) then
          return nil
        end
      end
      return true
    end, { message = "the billing row stayed as typed after moving off" })

    -- `:set nowrap`: drawn as typed, no grid row at all.
    t:cmd("set nowrap")
    t:wait_for(function()
      return not grid(first) or nil
    end, { message = "the grid stayed under 'nowrap'" })
    t:cmd("set wrap")
    t:wait_for(function()
      return grid(first) or nil
    end, { message = "the grid didn't come back with 'wrap'" })
  end)

  btv.test.it("9. the grid re-fits a narrower window after :vsplit", function(t)
    open(t)
    t:cmd("set wrap") -- the note's first step
    local header = find(t, "| Service | Endpoint | Notes | Owner of the universe |")
    t:feed((header - 2) .. "Gzt")
    local first = header - btv.win.saveview().topline + 1
    local function grid(row)
      return (t:decor(row) or {}).virt_lines
    end
    t:wait_for(function()
      return grid(first) or nil
    end, { message = "section 5 was never drawn as a grid" })
    local wide = btv.str.displaywidth(grid(first))
    -- The runner's screen is 80 columns: half of it, less a number gutter, is narrower
    -- than the four columns' minimums, and the table would rightly be drawn as typed.
    t:cmd("set nonumber norelativenumber")
    t:cmd("vsplit")
    t:wait_for(function()
      local g = grid(first)
      local width = btv.win.width(0) - btv.win.textoff(0)
      return (g and btv.str.displaywidth(g) < wide and btv.str.displaywidth(g) <= width) or nil
    end, { message = "the grid didn't re-fit the split" })
    t:cmd("only")
  end)

  btv.test.it("9. 'showbreak' marks the breaks inside a cell", function(t)
    open(t)
    t:cmd("set wrap")
    local header = find(t, "| Service | Endpoint | Notes | Owner of the universe |")
    t:feed((header - 2) .. "Gzt")
    local first = header - btv.win.saveview().topline + 1
    local function marked()
      local row = first
      while (t:decor(row) or {}).virt_lines do
        if t:decor(row).virt_lines:find("↪ ", 1, true) then
          return true
        end
        row = row + 1
      end
      return nil
    end
    t:wait_for(function()
      return (t:decor(first) or {}).virt_lines or nil
    end, { message = "section 5 was never drawn as a grid" })
    t:cmd("set showbreak=↪\\ ")
    t:wait_for(marked, { message = "no cell's wrapped line started with the showbreak" })
    t:cmd("set showbreak=")
  end)
end)
