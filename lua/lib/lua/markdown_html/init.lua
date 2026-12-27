---@module 'lib.lua.markdown_html'
--- Markdown to the small HTML a rich-text field takes (a ticket in ServiceNow, a mail, a chat): what a page shows when
--- the text is pasted as HTML instead of as plain text, so links stay links.
---
--- Not a full Markdown engine: headings, paragraphs, bullet and numbered lists (nested by indentation), block quotes,
--- fenced code, rules and pipe tables; inside text: links, bare URLs, bold, italic, strike-through and code. A line
--- break inside a paragraph stays a line break (`<br>`): a reply is written line by line, and a ticket field would
--- otherwise run the lines together.
---
--- Pure: no `vim` API, text in, HTML out, so it runs in plain Lua 5.1 to 5.4 too (casedesk-web bundles it).
---
--- ```lua
--- local md = require("lib.lua.markdown_html")
--- md.to_html({ "# Title", "", "See [the docs](https://example.com)." })
--- --> "<h1>Title</h1>\n<p>See <a href=\"https://example.com\">the docs</a>.</p>"
--- ```

local M = {}

---@class Lib.MarkdownHtml.Opts
---@field images? boolean  `![alt](src)` as an image (`<img>`) instead of a link to it

---@param s string
---@return string
local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

---@param s string
---@return string
local function esc(s)
  return (s:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

---@param s string
---@return string
local function esc_attr(s)
  return (esc(s):gsub('"', "&quot;"))
end

--- The text of one line or cell: escape it, then turn the Markdown marks into tags.
--- Code spans and links are lifted out first, so what is inside them is not
--- read as emphasis, and put back at the end.
---@param text string
---@param in_link? boolean  the text is the label of a link: no link inside it
---@param opts? Lib.MarkdownHtml.Opts
---@return string
function M.inline(text, in_link, opts)
  local held = {}
  ---@param html string
  ---@return string
  local function hold(html)
    held[#held + 1] = html
    return ("\1%d\2"):format(#held)
  end

  local s = text
  -- `code`
  s = s:gsub("`([^`\n]+)`", function(code)
    return hold("<code>" .. esc(code) .. "</code>")
  end)
  -- ![alt](src) is kept as a link to the image; [text](url "title"), [text](<url>). The
  -- brackets are matched as a balanced pair, so a URL with brackets of its own
  -- (`.../Foo_(bar)`) stays whole.
  s = s:gsub("(!?)%[([^%]\n]*)%](%b())", function(bang, label, paren)
    local inner = trim(paren:sub(2, -2))
    local url = inner:match("^<([^>%s]+)>") or inner:match("^(%S+)")
    if not url then
      return nil -- `[x]()` is no link: left as written
    end
    if bang == "!" and opts and opts.images then
      return hold(('<img src="%s" alt="%s">'):format(esc_attr(url), esc_attr(label)))
    end
    local shown = label ~= "" and label or url
    return hold(('<a href="%s">%s</a>'):format(esc_attr(url), M.inline(shown, true)))
  end)
  if not in_link then
    -- <https://...>
    s = s:gsub("<(https?://[^%s>]+)>", function(url)
      return hold(('<a href="%s">%s</a>'):format(esc_attr(url), esc(url)))
    end)
    -- a bare URL, without what ends a sentence or closes emphasis around it (`.`, `**`, `_`);
    -- a closing bracket only when the URL opened none (`(see https://e.com/a)`, `.../Foo_(bar)`)
    s = s:gsub("(https?://[^%s<>%]\1]+)", function(url)
      local clean = url
      while true do
        local last = clean:sub(-1)
        local opened = select(2, clean:gsub("%(", ""))
        local closed = select(2, clean:gsub("%)", ""))
        if last:match("[%.,;:!%?%*_~]") or (last == ")" and closed > opened) then
          clean = clean:sub(1, -2)
        else
          break
        end
      end
      local tail = url:sub(#clean + 1)
      return hold(('<a href="%s">%s</a>'):format(esc_attr(clean), esc(clean))) .. tail
    end)
  end

  s = esc(s)
  s = s:gsub("%*%*([^%*\n]+)%*%*", "<strong>%1</strong>")
  s = s:gsub("__([^_\n]+)__", "<strong>%1</strong>")
  s = s:gsub("~~([^~\n]+)~~", "<s>%1</s>")
  s = s:gsub("%*([^%*%s][^%*\n]*)%*", "<em>%1</em>")
  s = s:gsub("%f[%w_]_([^_%s][^_\n]*)_%f[^%w_]", "<em>%1</em>")

  -- back, innermost last: a held link may hold a held code span
  for _ = 1, 3 do
    s = s:gsub("\1(%d+)\2", function(n)
      return held[tonumber(n)]
    end)
  end
  return s
end

--- The cells of a table row. A pipe behind an odd number of backslashes belongs to the cell (GFM `\|`), and
--- that one backslash goes; so does it inside a code span.
---@param line string
---@return string[]
local function cells(line)
  local out = {}
  local body = trim((line:gsub("^%s*|", "")))
  local parts, start, pos = {}, 1, 1
  while true do
    local p = body:find("|", pos, true)
    if not p then
      break
    end
    local bs = 0
    while p - bs - 1 >= 1 and body:byte(p - bs - 1) == 92 do
      bs = bs + 1
    end
    if bs % 2 == 1 then
      parts[#parts + 1] = body:sub(start, p - 2)
      start = p
    else
      parts[#parts + 1] = body:sub(start, p - 1)
      out[#out + 1] = trim(table.concat(parts))
      parts, start = {}, p + 1
    end
    pos = p + 1
  end
  -- what follows the last pipe is a cell, nothing there is the closing pipe
  parts[#parts + 1] = body:sub(start)
  local rest = table.concat(parts)
  if rest ~= "" or #out == 0 then
    out[#out + 1] = trim(rest)
  end
  return out
end

---@param line string
---@return boolean
local function is_table_rule(line)
  return line:match("^%s*|?%s*:?%-+:?%s*|[%s|:%-]*$") ~= nil
end

--- The HTML of Markdown lines: one block per line of the result.
---@param lines string[]
---@param opts? Lib.MarkdownHtml.Opts
---@return string html
function M.to_html(lines, opts)
  ---@param text string
  ---@return string
  local function inl(text)
    return M.inline(text, false, opts)
  end
  local out = {}
  local para = {}
  -- open lists: { tag = "ul"|"ol", indent = n }
  local lists = {}

  --- Add to the block being built: a list is one piece, not one per tag.
  ---@param piece string
  local function append(piece)
    out[#out] = out[#out] .. piece
  end

  local function flush_para()
    if #para == 0 then
      return
    end
    local parts = {}
    for _, l in ipairs(para) do
      parts[#parts + 1] = inl(trim(l))
    end
    out[#out + 1] = "<p>" .. table.concat(parts, "<br>") .. "</p>"
    para = {}
  end

  ---@param to_indent integer|nil  close lists deeper than this; nil closes all
  local function close_lists(to_indent)
    while #lists > 0 and (to_indent == nil or lists[#lists].indent > to_indent) do
      append("</li></" .. lists[#lists].tag .. ">")
      lists[#lists] = nil
    end
  end

  local i, n = 1, #lines
  while i <= n do
    local line = lines[i]:gsub("\r$", "")
    -- the info string of a backtick fence has no backtick: "```a``` b" is a line of text
    local fence = line:match("^%s*(```+)[^`]*$") or line:match("^%s*(~~~+)")
    if fence then
      flush_para()
      close_lists()
      local code = {}
      i = i + 1
      -- closed by the same mark, at least as long, with nothing else on the line
      local closing = "^%s*(" .. fence:sub(1, 1) .. "+)%s*$"
      while i <= n and #(lines[i]:match(closing) or "") < #fence do
        code[#code + 1] = esc((lines[i]:gsub("\r$", "")))
        i = i + 1
      end
      out[#out + 1] = "<pre><code>" .. table.concat(code, "\n") .. "</code></pre>"
    elseif line:match("^%s*$") then
      flush_para()
      -- a blank line between two items does not end the list
      local nxt = lines[i + 1]
      local item_follows = nxt ~= nil
        and (nxt:match("^%s*[%-%*%+]%s") or nxt:match("^%s*%d+[%.%)]%s")) ~= nil
      if not (#lists > 0 and item_follows) then
        close_lists()
      end
    elseif line:match("^%s*([%-%*_])%s*%1%s*%1[%s%1]*$") then
      flush_para()
      close_lists()
      out[#out + 1] = "<hr>"
    elseif line:match("^#+%s") then
      flush_para()
      close_lists()
      local hashes, title = line:match("^(#+)%s+(.-)%s*$")
      -- closing hashes only after a space (or alone): `# Fix in C#` keeps its `#`
      title = title:gsub("^#+$", ""):gsub("%s+#+$", "")
      local level = math.min(#hashes, 6)
      out[#out + 1] = ("<h%d>%s</h%d>"):format(level, inl(title), level)
    elseif line:match("^%s*>") then
      flush_para()
      close_lists()
      local quote = {}
      while i <= n and lines[i]:match("^%s*>") do
        quote[#quote + 1] = (lines[i]:gsub("^%s*>%s?", ""):gsub("\r$", ""))
        i = i + 1
      end
      i = i - 1
      out[#out + 1] = "<blockquote>" .. M.to_html(quote, opts) .. "</blockquote>"
    elseif line:match("^%s*|") and lines[i + 1] and is_table_rule(lines[i + 1]) then
      flush_para()
      close_lists()
      local head = cells(line)
      local rows = { '<table border="1"><thead><tr>' }
      for _, c in ipairs(head) do
        rows[#rows + 1] = "<th>" .. inl(c) .. "</th>"
      end
      rows[#rows + 1] = "</tr></thead><tbody>"
      i = i + 2
      while i <= n and lines[i]:match("^%s*|") do
        rows[#rows + 1] = "<tr>"
        for _, c in ipairs(cells(lines[i])) do
          rows[#rows + 1] = "<td>" .. inl(c) .. "</td>"
        end
        rows[#rows + 1] = "</tr>"
        i = i + 1
      end
      i = i - 1
      rows[#rows + 1] = "</tbody></table>"
      out[#out + 1] = table.concat(rows)
    else
      local indent, _, rest = line:match("^(%s*)([%-%*%+])%s+(.*)$")
      local tag = "ul"
      if not indent then
        indent, _, rest = line:match("^(%s*)(%d+[%.%)])%s+(.*)$")
        tag = "ol"
      end
      if indent then
        flush_para()
        local depth = #indent:gsub("\t", "    ")
        local top = lists[#lists]
        if not top or depth > top.indent then
          if top then
            append("<" .. tag .. "><li>")
          else
            out[#out + 1] = "<" .. tag .. "><li>"
          end
          lists[#lists + 1] = { tag = tag, indent = depth }
        else
          close_lists(depth)
          local cur = lists[#lists]
          if cur and cur.indent == depth and cur.tag ~= tag then
            -- a numbered list right after a bullet list (or the other way round) is a list of its own
            append("</li></" .. cur.tag .. "><" .. tag .. "><li>")
            cur.tag = tag
          elseif cur and cur.indent == depth then
            append("</li><li>")
          elseif lists[#lists] then
            append("<" .. tag .. "><li>")
            lists[#lists + 1] = { tag = tag, indent = depth }
          else
            out[#out + 1] = "<" .. tag .. "><li>"
            lists[#lists + 1] = { tag = tag, indent = depth }
          end
        end
        append(inl(rest))
      elseif #lists > 0 and line:match("^%s+%S") then
        -- a continued item: the next indented line belongs to it
        append("<br>" .. inl(trim(line)))
      else
        close_lists()
        para[#para + 1] = line
      end
    end
    i = i + 1
  end
  flush_para()
  close_lists()
  return table.concat(out, "\n")
end

--- The HTML of a Markdown text (`\n` or `\r\n` between lines).
---@param text string
---@param opts? Lib.MarkdownHtml.Opts
---@return string html
function M.text_to_html(text, opts)
  local lines = {}
  for line in ((text or ""):gsub("\r\n", "\n") .. "\n"):gmatch("(.-)\n") do
    lines[#lines + 1] = line
  end
  return M.to_html(lines, opts)
end

return M
