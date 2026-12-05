---@module 'lib.lua.logview.archive'
--- Rotated and packed logs: which file names are logs (`x.log`, `x.log.1`,
--- `x.log.2026-10-07`, `x.log.gz`, `x.zip`), and the bytes inside a `.gz` or a
--- `.zip` member, unpacked in memory.
---
--- DEFLATE (RFC 1951) is decoded here, in plain Lua: the core runs in LuaJIT
--- and in Lua 5.4 (casedesk-web), so there are no bit operators and no `bit`
--- library -- shifts and masks are arithmetic on numbers below 2^24. gzip
--- (RFC 1952) and the ZIP format (stored and deflated members, no ZIP64, no
--- encryption) are read on top of it. CRCs are not checked; the lengths are.
---
--- Unpacking is bounded: `opts.limit` is the most bytes a stream may unpack to
--- (more is an error, whatever the archive declares -- a zip bomb lies about its
--- size), `opts.stop` ends it early once that many bytes are out (the head of a
--- log to recognise its format), and the declared sizes (`gzip_size`, a zip
--- entry's `size`) let the caller refuse before unpacking anything.
---
--- Pure: strings in, strings out; the file access is `casedesk.log_files`.

local M = {}

local byte, char, sub = string.byte, string.char, string.sub
local floor = math.floor
local unpack = rawget(table, "unpack") or unpack ---@diagnostic disable-line: deprecated

--- 2^0 .. 2^32.
local POW = {}
for i = 0, 32 do
  POW[i] = 2 ^ i
end

-- ── File names ─────────────────────────────────────────────────────────────

--- The extension of a log in a name that carries a rotation suffix after it:
--- `x.log.1`, `x.log.12`, `x.log.2026-10-07`, `x.log.20261007`.
---@param lower string  the name, lower case
---@return string|nil ext
local function rotated_ext(lower)
  return lower:match("%.(%w+)%.%d+$")
    or lower:match("%.(%w+)%.%d%d%d%d%-%d%d%-%d%d$")
    or lower:match("%.(%w+)%.%d%d%d%d_%d%d_%d%d$")
end

--- File extensions of logs, lower case, without the dot: what `:Case ki logs`,
--- `:Case log view` and casedesk-web offer as logs (`casedesk.logs.EXTENSIONS`
--- is this table).
---@type table<string, true>
M.EXTENSIONS = {
  log = true,
  txt = true,
  out = true,
  ndjson = true,
  jsonl = true,
  json = true,
  xml = true,
  csv = true,
}

--- Whether a file name is a log by its extension: the last one is in
--- `extensions`, or the one before a rotation suffix is (`x.log.1`; `x.1.log`
--- already ends in `.log`).
---@param name string  a file name (no directories)
---@param extensions table<string, true>  lower case, without the dot
---@return boolean
function M.is_log_name(name, extensions)
  local lower = name:lower()
  local ext = lower:match("%.(%w+)$")
  if ext and extensions[ext] then
    return true
  end
  local rotated = rotated_ext(lower)
  return rotated ~= nil and extensions[rotated] == true
end

---@alias Lib.Logview.LogKind "log"|"gz"|"zip"

--- What a file name stands for: a log, a gzip-packed log (`x.log.gz`,
--- `x.log.1.gz`; the inner name is the name without `.gz`), a zip archive (its
--- members are looked at one by one), or nothing (nil).
---@param name string  a file name (no directories)
---@param extensions table<string, true>
---@return Lib.Logview.LogKind|nil kind
---@return string|nil inner  the name of the log inside (`x.log` for `x.log.gz`)
function M.kind(name, extensions)
  local lower = name:lower()
  if lower:match("%.zip$") then
    return "zip", nil
  end
  if lower:match("%.gz$") then
    local inner = name:sub(1, -4)
    if M.is_log_name(inner, extensions) then
      return "gz", inner
    end
    return nil, nil
  end
  if M.is_log_name(name, extensions) then
    return "log", name
  end
  return nil, nil
end

--- Whether a name is a redacted copy (`shot.redacted.png`, `device.redacted.log`): never offered as a log, its
--- original stands for it (`casedesk.redaction.is_redacted_copy` is this).
---@param name string
---@return boolean
function M.is_redacted_copy(name)
  return name:match("%.redacted%.%w+$") ~= nil
end

--- Separator of a zip member in a log's path: `C:/case/assets/01/run.zip::logs/a.log`.
M.MEMBER_SEP = "::"

--- The archive and the member of a member's path (`x.zip::dir/a.log`); nil for
--- any other path.
---@param path string
---@return string|nil archive
---@return string|nil member
function M.split_member(path)
  local archive, member = path:match("^(.-%.[Zz][Ii][Pp])::(.+)$")
  return archive, member
end

--- The name a log is recognised by: the last part of its path (of the member's
--- path inside a zip), without a `.gz`. `formats.detect` and the header read it
--- (`ToscaCommander-…`, `Log_20261028_…`).
---@param path string
---@return string
function M.inner_name(path)
  local _, member = M.split_member(path)
  local name = (member or path):match("[^/\\]+$") or path
  if name:lower():match("%.gz$") and #name > 3 then
    name = name:sub(1, -4)
  end
  return name
end

-- ── Little-endian integers ─────────────────────────────────────────────────

---@param s string
---@param at integer
---@return integer
local function u16(s, at)
  local a, b = byte(s, at, at + 1)
  return a + b * 256
end

---@param s string
---@param at integer
---@return integer
local function u32(s, at)
  local a, b, c, d = byte(s, at, at + 3)
  return a + b * 256 + c * 65536 + d * 16777216
end

-- ── DEFLATE ────────────────────────────────────────────────────────────────

-- stylua: ignore start
local LBASE = {
  3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
  35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
}
local LEXT = { 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 }
local DBASE = {
  1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
  257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
}
local DEXT = { 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 }
local ORDER = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }
-- stylua: ignore end

--- Window of back references, and the size of the pieces the output is joined from.
local WINDOW = 32768
local PIECE = 4096

--- Dynamic blocks a stream may hold before each must have unpacked to
--- `BLOCK_BYTES` on average. A compressor writes a dynamic block only when its
--- code tables pay off (thousands of bytes); empty ones are an attack.
local FREE_BLOCKS = 64
local BLOCK_BYTES = 32

--- Bits of the direct lookup table: codes up to this long are found in one
--- step, longer ones (rare symbols) by walking the canonical code. A table of
--- 2^15 entries per block would let a stream of empty blocks cost 32 768 steps
--- for every 25 bytes it holds.
local ROOT = 9

---@class Lib.Logview.Huffman
---@field max integer  longest code
---@field root integer  bits of the lookup table (`min(max, ROOT)`)
---@field count integer[]  codes of each length 1 .. max
---@field symbol integer[]  the symbols ordered by code (1-based)
---@field [integer] integer  next `root` bits (first bit lowest) -> symbol * 16 + code length

--- A decoding table from code lengths (index 0 .. n-1 of `lengths`).
---@param lengths table<integer, integer>
---@param n integer
---@return Lib.Logview.Huffman|nil
---@return string|nil err
local function huffman(lengths, n)
  local count, max = {}, 0
  for l = 0, 15 do
    count[l] = 0
  end
  for s = 0, n - 1 do
    local l = lengths[s] or 0
    count[l] = count[l] + 1
    if l > max then
      max = l
    end
  end
  local left = 1
  for l = 1, 15 do
    left = left * 2 - count[l]
    if left < 0 then
      return nil, "over-subscribed code"
    end
  end
  -- Symbols ordered by code: by length, then by symbol.
  local offs, at = {}, 1
  for l = 1, 15 do
    offs[l] = at
    at = at + count[l]
  end
  local symbol = {}
  for s = 0, n - 1 do
    local l = lengths[s] or 0
    if l > 0 then
      symbol[offs[l]] = s
      offs[l] = offs[l] + 1
    end
  end
  local next_code, code = {}, 0
  count[0] = 0
  for l = 1, 15 do
    code = (code + count[l - 1]) * 2
    next_code[l] = code
  end
  local root = math.min(max, ROOT)
  local t = { max = max, root = root, count = count, symbol = symbol } ---@type Lib.Logview.Huffman
  for s = 0, n - 1 do
    local l = lengths[s] or 0
    if l > 0 then
      local c = next_code[l]
      next_code[l] = c + 1
      if l <= root then
        local r = 0
        for _ = 1, l do
          r = r * 2 + c % 2
          c = floor(c / 2)
        end
        local step, value = POW[l], s * 16 + l
        for k = r, POW[root] - 1, step do
          t[k] = value
        end
      end
    end
  end
  return t
end

local fixed_lit, fixed_dist

---@return Lib.Logview.Huffman lit
---@return Lib.Logview.Huffman dist
local function fixed()
  if not fixed_lit then
    local l = {}
    for s = 0, 143 do
      l[s] = 8
    end
    for s = 144, 255 do
      l[s] = 9
    end
    for s = 256, 279 do
      l[s] = 7
    end
    for s = 280, 287 do
      l[s] = 8
    end
    fixed_lit = assert(huffman(l, 288))
    local d = {}
    for s = 0, 29 do
      d[s] = 5
    end
    fixed_dist = assert(huffman(d, 30))
  end
  return fixed_lit, fixed_dist
end

---@class Lib.Logview.UnpackOpts
---@field limit? integer  most bytes the output may have; more is an error
---@field stop? integer  end once this many bytes are out (the result is cut)
---@field partial? boolean  input that ends early gives what was unpacked so far

--- Error raised inside `inflate`, caught and returned as a message.
local Abort = {}

--- Decode a raw DEFLATE stream starting at byte `pos` of `data`.
---@param data string
---@param pos? integer  1-based start (default 1)
---@param opts? Lib.Logview.UnpackOpts
---@return string|nil out
---@return string|integer next_or_err  the byte after the stream; else the error
---@return boolean|nil cut  stopped early (`stop`, or `partial` input)
function M.inflate(data, pos, opts)
  opts = opts or {}
  pos = pos or 1
  local limit = opts.limit or math.huge
  local stop = opts.stop or math.huge
  local len = #data
  local bitbuf, bitcnt = 0, 0

  local hist, outn = {}, 0
  local piece, pn = {}, 0
  local parts = {}
  local message

  local function fail(msg)
    message = msg
    error(Abort, 0)
  end

  -- Make sure `n` bits are buffered; past the end zeros come in, and `drop`
  -- notices when one of them is used.
  local function need(n)
    while bitcnt < n do
      local b = byte(data, pos) or 0
      bitbuf = bitbuf + b * POW[bitcnt]
      pos = pos + 1
      bitcnt = bitcnt + 8
    end
  end

  local function past_end()
    return pos > len + 1 and (pos - 1 - len) * 8 > bitcnt
  end

  local function bits(n)
    if n == 0 then
      return 0
    end
    need(n)
    local v = bitbuf % POW[n]
    bitbuf = (bitbuf - v) / POW[n]
    bitcnt = bitcnt - n
    if past_end() then
      fail("truncated stream")
    end
    return v
  end

  ---@param l integer
  local function consume(l)
    bitbuf = floor(bitbuf / POW[l])
    bitcnt = bitcnt - l
    if past_end() then
      fail("truncated stream")
    end
  end

  ---@param t Lib.Logview.Huffman
  local function decode(t)
    local max = t.max
    if max == 0 then
      fail("no codes")
    end
    need(max)
    local e = t[bitbuf % POW[t.root]]
    if e then
      local l = e % 16
      consume(l)
      return (e - l) / 16
    end
    -- A code longer than the table: walk the canonical code bit by bit
    -- (codes of one length are consecutive numbers, `first` the lowest).
    local count, code, first, index, rest = t.count, 0, 0, 1, bitbuf
    for l = 1, max do
      local b = rest % 2
      rest = (rest - b) / 2
      code = code + b
      local c = count[l]
      if code - first < c then
        consume(l)
        return t.symbol[index + code - first]
      end
      index = index + c
      first = (first + c) * 2
      code = code * 2
    end
    fail("invalid code")
  end

  local function flush()
    if pn > 0 then
      parts[#parts + 1] = char(unpack(piece, 1, pn))
      pn = 0
    end
  end

  local function put(b)
    hist[outn % WINDOW] = b
    outn = outn + 1
    pn = pn + 1
    piece[pn] = b
    if pn == PIECE then
      flush()
    end
    if outn > limit then
      fail(("unpacks to more than %d bytes"):format(limit))
    end
  end

  local function stored()
    -- To the byte boundary; whole bytes buffered ahead go back to the input.
    local drop = bitcnt % 8
    bitbuf, bitcnt = floor(bitbuf / POW[drop]), bitcnt - drop
    pos = pos - bitcnt / 8
    bitbuf, bitcnt = 0, 0
    if pos + 3 > len then
      fail("truncated stream")
    end
    local n, nn = u16(data, pos), u16(data, pos + 2)
    if n + nn ~= 65535 then
      fail("stored block length does not match its complement")
    end
    pos = pos + 4
    if pos + n - 1 > len then
      if not opts.partial then
        fail("truncated stream")
      end
      n = len - pos + 1
    end
    for i = pos, pos + n - 1 do
      put(byte(data, i))
      if outn >= stop then
        pos = i + 1
        return
      end
    end
    pos = pos + n
  end

  local function dynamic()
    local nlen, ndist, ncode = bits(5) + 257, bits(5) + 1, bits(4) + 4
    if nlen > 286 or ndist > 30 then
      fail("too many codes")
    end
    local cl = {}
    for i = 1, ncode do
      cl[ORDER[i]] = bits(3)
    end
    local lencode, err = huffman(cl, 19)
    if not lencode then
      fail(err)
    end
    ---@cast lencode Lib.Logview.Huffman
    local lengths, i = {}, 0
    while i < nlen + ndist do
      local sym = decode(lencode)
      if sym < 16 then
        lengths[i] = sym
        i = i + 1
      else
        local value, rep
        if sym == 16 then
          if i == 0 then
            fail("repeat without a length")
          end
          value, rep = lengths[i - 1], 3 + bits(2)
        elseif sym == 17 then
          value, rep = 0, 3 + bits(3)
        else
          value, rep = 0, 11 + bits(7)
        end
        if i + rep > nlen + ndist then
          fail("too many lengths")
        end
        for _ = 1, rep do
          lengths[i] = value
          i = i + 1
        end
      end
    end
    if (lengths[256] or 0) == 0 then
      fail("no end-of-block code")
    end
    local lit, lerr = huffman(lengths, nlen)
    if not lit then
      fail(lerr)
    end
    ---@cast lit Lib.Logview.Huffman
    local d = {}
    for k = 0, ndist - 1 do
      d[k] = lengths[nlen + k]
    end
    local dist, derr = huffman(d, ndist)
    if not dist then
      fail(derr)
    end
    ---@cast dist Lib.Logview.Huffman
    return lit, dist
  end

  local function codes(lit, dist)
    while true do
      local sym = decode(lit)
      if sym < 256 then
        put(sym)
        if outn >= stop then
          return
        end
      elseif sym == 256 then
        return
      else
        sym = sym - 256
        if sym > 29 then
          fail("invalid length code")
        end
        local n = LBASE[sym] + bits(LEXT[sym])
        local ds = decode(dist)
        if ds > 29 then
          fail("invalid distance code")
        end
        local d = DBASE[ds + 1] + bits(DEXT[ds + 1])
        if d > outn then
          fail("distance before the start")
        end
        for _ = 1, n do
          put(hist[(outn - d) % WINDOW])
        end
        if outn >= stop then
          return
        end
      end
    end
  end

  local ok, err = pcall(function()
    local last, blocks = 0, 0
    while last == 0 and outn < stop do
      last = bits(1)
      local kind = bits(2)
      if kind == 0 then
        stored()
      elseif kind == 1 then
        codes(fixed())
      elseif kind == 2 then
        -- Each dynamic block builds its tables before it emits anything; a
        -- stream of (nearly) empty ones is work without output.
        blocks = blocks + 1
        if blocks > FREE_BLOCKS + outn / BLOCK_BYTES then
          fail("too many dynamic blocks for the bytes they unpack to")
        end
        codes(dynamic())
      else
        fail("invalid block type")
      end
    end
  end)
  if not ok then
    if err ~= Abort then
      return nil, tostring(err)
    end
    if not (opts.partial and message == "truncated stream") then
      return nil, message
    end
    flush()
    return table.concat(parts), len + 1, true
  end
  flush()
  local out = table.concat(parts)
  local cut = outn >= stop
  if #out > stop then
    out = sub(out, 1, stop)
  end
  -- Whole bytes buffered ahead of the end belong to what follows the stream.
  return out, pos - floor(bitcnt / 8), cut
end

-- ── gzip ───────────────────────────────────────────────────────────────────

--- The size a gzip file declares for its content (the last member's ISIZE,
--- modulo 2^32), from the file's last four bytes; nil when `tail` is shorter.
---@param tail string  the end of the file (four bytes or more)
---@return integer|nil
function M.gzip_size(tail)
  if #tail < 4 then
    return nil
  end
  return u32(tail, #tail - 3)
end

--- Whether `data` starts like a gzip file.
---@param data string
---@return boolean
function M.is_gzip(data)
  return sub(data, 1, 3) == "\31\139\8"
end

--- The byte after a gzip member's header at `pos`.
---@param data string
---@param pos integer
---@return integer|nil start
---@return string|nil err
local function gzip_header(data, pos)
  if sub(data, pos, pos + 1) ~= "\31\139" then
    return nil, "not a gzip file"
  end
  if byte(data, pos + 2) ~= 8 then
    return nil, "gzip: unknown compression method"
  end
  local flags = byte(data, pos + 3) or 0
  local at = pos + 10
  if at - 1 > #data then
    return nil, "gzip: truncated header"
  end
  if flags % 8 >= 4 then -- FEXTRA
    if at + 1 > #data then
      return nil, "gzip: truncated header"
    end
    at = at + 2 + u16(data, at)
  end
  for _, bit in ipairs({ 8, 16 }) do -- FNAME, FCOMMENT: zero-terminated
    if flags % (bit * 2) >= bit then
      local z = data:find("\0", at, true)
      if not z then
        return nil, "gzip: truncated header"
      end
      at = z + 1
    end
  end
  if flags % 4 >= 2 then
    at = at + 2
  end -- FHCRC
  if at > #data + 1 then
    return nil, "gzip: truncated header"
  end
  return at
end

--- The content of a gzip file (all its members, one after the other).
---@param data string
---@param opts? Lib.Logview.UnpackOpts
---@return string|nil text
---@return string|nil err
---@return boolean|nil cut  stopped at `opts.stop` (or at the end of `partial` input)
function M.gunzip(data, opts)
  opts = opts or {}
  local limit = opts.limit or math.huge
  local stop = opts.stop or math.huge
  local out, total, pos = {}, 0, 1
  repeat
    local start, err = gzip_header(data, pos)
    if not start then
      if opts.partial and #out > 0 then
        break
      end
      return nil, err
    end
    local text, next_or_err, cut = M.inflate(data, start, {
      limit = limit - total,
      stop = stop - total,
      partial = opts.partial,
    })
    if not text then
      return nil, "gzip: " .. tostring(next_or_err)
    end
    out[#out + 1] = text
    total = total + #text
    if cut then
      return table.concat(out), nil, true
    end
    local trailer = next_or_err --[[@as integer]]
    if trailer + 7 > #data then
      if opts.partial then
        return table.concat(out), nil, true
      end
      return nil, "gzip: truncated trailer"
    end
    if u32(data, trailer + 4) ~= #text % POW[32] then
      return nil, "gzip: the size in the trailer does not match the content"
    end
    -- Another member follows only if it starts like one (padding after is ignored).
    pos = trailer + 8
  until sub(data, pos, pos + 1) ~= "\31\139"
  return table.concat(out), nil, false
end

-- ── ZIP ────────────────────────────────────────────────────────────────────

--- Bytes at the end of a zip that hold its end record (22 + the longest comment).
M.ZIP_TAIL = 22 + 65535

---@class Lib.Logview.ZipDir
---@field offset integer  0-based offset of the central directory
---@field size integer  its bytes
---@field count integer  its entries

--- The central directory's place, from the end of the file.
---@param tail string  the last bytes of the file (up to `ZIP_TAIL`)
---@return Lib.Logview.ZipDir|nil
---@return string|nil err
function M.zip_directory(tail)
  -- The record whose comment ends where the file ends; a signature inside the
  -- comment is no record (the last one seen is the fallback for a cut comment).
  local at, fallback
  for i = #tail - 21, 1, -1 do
    if byte(tail, i) == 0x50 and sub(tail, i, i + 3) == "PK\5\6" then
      if i + 21 + u16(tail, i + 20) == #tail then
        at = i
        break
      end
      fallback = fallback or i
    end
  end
  at = at or fallback
  if not at then
    return nil, "zip: no end of central directory (not a zip, or cut)"
  end
  local count, size, offset = u16(tail, at + 10), u32(tail, at + 12), u32(tail, at + 16)
  if count == 0xFFFF or size == 0xFFFFFFFF or offset == 0xFFFFFFFF then
    return nil, "zip: ZIP64 archives are not supported"
  end
  if u16(tail, at + 4) ~= 0 or u16(tail, at + 6) ~= 0 then
    return nil, "zip: archives split over several files are not supported"
  end
  return { offset = offset, size = size, count = count }
end

---@class Lib.Logview.ZipEntry
---@field name string  path inside the archive, forward slashes
---@field method integer  0 stored, 8 deflated
---@field encrypted boolean
---@field packed integer  compressed bytes
---@field size integer  declared bytes after unpacking
---@field offset integer  0-based offset of its local header
---@field modified string|nil  `YYYY-MM-DD HH:MM` as the archive says it (MS-DOS time: local, no zone)

--- `YYYY-MM-DD HH:MM` of an MS-DOS date and time; nil for none (a date of 0).
---@param date integer
---@param time integer
---@return string|nil
local function dos_time(date, time)
  local d, m = date % 32, floor(date / 32) % 16
  if d == 0 or m == 0 or m > 12 then
    return nil
  end
  return ("%04d-%02d-%02d %02d:%02d"):format(
    floor(date / 512) + 1980,
    m,
    d,
    floor(time / 2048) % 32,
    floor(time / 32) % 64
  )
end

--- The entries of a central directory (directories left out).
---@param dir string  the central directory's bytes
---@return Lib.Logview.ZipEntry[]|nil
---@return string|nil err
function M.zip_entries(dir)
  local out, at = {}, 1
  while at + 45 <= #dir and sub(dir, at, at + 3) == "PK\1\2" do
    local flags, method = u16(dir, at + 8), u16(dir, at + 10)
    local packed, size = u32(dir, at + 20), u32(dir, at + 24)
    local nlen, xlen, clen = u16(dir, at + 28), u16(dir, at + 30), u16(dir, at + 32)
    local offset = u32(dir, at + 42)
    local name = sub(dir, at + 46, at + 45 + nlen):gsub("\\", "/")
    if at + 45 + nlen > #dir then
      return nil, "zip: truncated central directory"
    end
    if name:sub(-1) ~= "/" then
      out[#out + 1] = {
        name = name,
        method = method,
        encrypted = flags % 2 == 1,
        packed = packed,
        size = size,
        offset = offset,
        modified = dos_time(u16(dir, at + 14), u16(dir, at + 12)),
      }
    end
    at = at + 46 + nlen + xlen + clen
  end
  if #out == 0 and at == 1 and #dir > 0 then
    return nil, "zip: no central directory"
  end
  return out
end

--- Bytes of a local header before its data, from its first 30 bytes.
---@param head string
---@return integer|nil length
---@return string|nil err
function M.zip_local_length(head)
  if #head < 30 or sub(head, 1, 4) ~= "PK\3\4" then
    return nil, "zip: no local header"
  end
  return 30 + u16(head, 27) + u16(head, 29)
end

--- Why an entry cannot be unpacked, or nil.
---@param e Lib.Logview.ZipEntry
---@param limit? integer
---@return string|nil
function M.zip_refusal(e, limit)
  if e.encrypted then
    return "zip: " .. e.name .. " is encrypted"
  end
  if e.method ~= 0 and e.method ~= 8 then
    return ("zip: %s uses method %d (only stored and deflated are read)"):format(e.name, e.method)
  end
  if e.packed == 0xFFFFFFFF or e.size == 0xFFFFFFFF then
    return "zip: ZIP64 archives are not supported"
  end
  if limit and e.size > limit then
    return ("zip: %s unpacks to %d bytes, over the limit of %d"):format(e.name, e.size, limit)
  end
  return nil
end

--- The content of a member from its packed bytes.
---@param e Lib.Logview.ZipEntry
---@param packed string  the member's data (after the local header)
---@param opts? Lib.Logview.UnpackOpts
---@return string|nil text
---@return string|nil err
---@return boolean|nil cut
function M.zip_member(e, packed, opts)
  opts = opts or {}
  local why = M.zip_refusal(e, opts.limit)
  if why then
    return nil, why
  end
  if e.method == 0 then
    local stop = opts.stop or math.huge
    if #packed < e.packed and not opts.partial then
      return nil, "zip: truncated member"
    end
    local text = sub(packed, 1, math.min(e.packed, stop))
    return text, nil, #text < e.size
  end
  local text, err_or_next, cut = M.inflate(packed, 1, opts)
  if not text then
    return nil, "zip: " .. e.name .. ": " .. tostring(err_or_next)
  end
  if not cut and #text ~= e.size then
    return nil, "zip: " .. e.name .. ": the size in the directory does not match the content"
  end
  return text, nil, cut
end

return M
