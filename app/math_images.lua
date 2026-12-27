-- Draws equations as images for targets that cannot show math: paste targets
-- and WeasyPrint. Simple ones that pandoc can write as plain text stay text.

local TYPST = os.getenv("TYPST_BIN") or "typst"
local PPI = 300

function Math(el)
  local doc = pandoc.Pandoc({ pandoc.Plain({ el }) })
  -- Pandoc falls back to the TeX source, delimiters included, when it is stuck.
  local plain = pandoc.WriterOptions({ html_math_method = "plain" })
  if not pandoc.write(doc, "html", plain):find("$", 1, true) then return nil end

  -- Math pandoc cannot parse comes out as escaped text, not a $...$ formula.
  local formula = pandoc.write(doc, "typst")
  if not formula:match("^%s*%$") then return nil end

  local display = el.mathtype == "DisplayMath"
  local name = "_math-" .. pandoc.utils.sha1(el.mathtype .. el.text) .. ".png"
  -- White rather than transparent, so black symbols stay legible in dark apps.
  local source = "#set page(width: auto, height: auto, margin: 2pt, fill: white)\n"
    .. "#set text(size: 11pt)\n#let eq = [x " .. formula .. "].children.find(c => c.func() == math.equation)\n"
    -- Only block equations get a page as tall as they are; inline ones are cut
    -- off at the line height. Lay both out as blocks, keeping inline sizing.
    .. "#math.equation(block: true, "
    .. (display and "eq.body" or "math.inline(eq.body)") .. ")\n"
  local ok = pcall(pandoc.pipe, TYPST,
    { "compile", "--format", "png", "--ppi", tostring(PPI), "-", name }, source)
  local file = ok and io.open(name, "rb")
  if not file then return nil end
  local size = pandoc.image.size(file:read("a"))
  file:close()

  return pandoc.Image({ pandoc.Str(el.text) }, name, "", pandoc.Attr("", { "equation" }, {
    style = string.format("width:%dpx;", math.floor(size.width * 96 / PPI + 0.5))
      .. (display and "display:block;margin:0.5em auto" or "vertical-align:middle"),
  }))
end
