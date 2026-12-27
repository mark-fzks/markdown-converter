-- Smooths over differences between how markdown is written in practice and
-- what pandoc's writers expect.

-- Word gets equal columns unless told otherwise. Once a table is too wide for
-- one line per row, give each column room for its longest word, then share what
-- is left by how much text it holds. Sizes are in characters.
local LINE = 80

local function word_widths(tbl)
  local floor, want = {}, {}
  for i = 1, #tbl.colspecs do floor[i], want[i] = 5, 5 end
  local function measure(rows)
    for _, row in ipairs(rows) do
      local col = 1
      for _, cell in ipairs(row.cells) do
        if cell.col_span == 1 and floor[col] then
          local text = pandoc.utils.stringify(cell.contents)
          local word = 0
          for w in text:gmatch("%S+") do word = math.max(word, utf8.len(w) or #w) end
          floor[col] = math.max(floor[col], math.min(word, 14) * 1.2 + 3)
          want[col] = math.max(want[col], math.min(utf8.len(text) or #text, 60) + 3)
        end
        col = col + cell.col_span
      end
    end
  end
  measure(tbl.head.rows)
  for _, body in ipairs(tbl.bodies) do measure(body.body) end

  local wanted, floors, extra = 0, 0, 0
  for i = 1, #floor do
    want[i] = math.max(want[i], floor[i])
    wanted, floors = wanted + want[i], floors + floor[i]
    extra = extra + want[i] - floor[i]
  end
  if wanted <= LINE then return {} end
  local spare = math.max(LINE - floors, 0)
  local widths = {}
  for i = 1, #floor do
    local share = extra > 0 and spare * (want[i] - floor[i]) / extra or 0
    widths[i] = (floor[i] + share) / math.max(floors, LINE)
  end
  return widths
end

local function tidy_table(tbl)
  local widths = FORMAT == "docx" and word_widths(tbl) or {}
  for i, spec in ipairs(tbl.colspecs) do
    -- Pandoc sizes columns by the number of dashes in the separator row, which
    -- crushes long columns when they are all "---". Let the output size them.
    local align = spec[1]
    if align == "AlignDefault" then align = "AlignLeft" end
    tbl.colspecs[i] = { align, widths[i] }
  end
  return tbl
end

local function is_html(el)
  return el.t == "RawBlock" and el.format:match("html")
end

-- Writers other than HTML drop raw HTML, so turn HTML tables into real ones.
local function parse_html_tables(blocks)
  if FORMAT:match("html") or FORMAT:match("revealjs") or FORMAT:match("epub") then
    return nil
  end
  local out, i = pandoc.List(), 1
  while i <= #blocks do
    local last
    if is_html(blocks[i]) and blocks[i].text:lower():match("^%s*<table") then
      for j = i, #blocks do
        if is_html(blocks[j]) and blocks[j].text:lower():match("</table>") then
          last = j
          break
        end
      end
    end
    if last then
      local html = {}
      for j = i, last do
        html[#html + 1] = is_html(blocks[j]) and blocks[j].text
          or pandoc.write(pandoc.Pandoc({ blocks[j] }), "html")
      end
      local parsed = pandoc.read(table.concat(html, "\n"), "html").blocks
      out:extend(parsed:walk({ Table = tidy_table }))
      i = last + 1
    else
      out:insert(blocks[i])
      i = i + 1
    end
  end
  return out
end

local function line_break(el)
  if el.format:match("html") and el.text:lower():match("^<br%s*/?>$") then
    return pandoc.LineBreak()
  end
end

return {
  { Blocks = parse_html_tables },
  { Table = tidy_table, RawInline = line_break },
}
