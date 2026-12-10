-- Parser for Discworld's room.writtenmap GMCP payload.
--
-- See spec/fixtures for canned payloads. The algorithm mirrors tt_dw's
-- parse_mdt (~/code/3p/tt_dw/scripts/map/mdt.tin:548-629) and Quow's
-- ParseMDT (~/code/3p/quow-reference/QuowMinimap.xml:18059+) — read those
-- as cross-reference if the behaviour here is unclear.

local M = {}

-- Number-words 0..20 are sufficient for MDT entity counts; we won't see
-- "two hundred bystanders" in practice.
local NUMBER_WORDS = {
  zero = 0, one = 1, two = 2, three = 3, four = 4, five = 5, six = 6,
  seven = 7, eight = 8, nine = 9, ten = 10, eleven = 11, twelve = 12,
  thirteen = 13, fourteen = 14, fifteen = 15, sixteen = 16,
  seventeen = 17, eighteen = 18, nineteen = 19, twenty = 20,
}

local DIRECTIONS = {
  n = true, s = true, e = true, w = true,
  ne = true, nw = true, se = true, sw = true,
  u = true, d = true,
  north = true, south = true, east = true, west = true,
  northeast = true, northwest = true, southeast = true, southwest = true,
  up = true, down = true,
  -- Nautical (boats use these instead of n/s/e/w). Discworld emits both
  -- standalones and two-word compounds — compounds are matched separately
  -- via NAUTICAL_COMPOUNDS below.
  fore = true, aft = true, port = true, starboard = true,
}

-- Two-word nautical compounds. Discworld's writtenmap puts port/starboard
-- first ("port fore", "starboard aft"); tt_dw and other clients use the
-- reverse ordering too, so we accept both.
local NAUTICAL_COMPOUNDS = {
  ["port fore"]      = "pf",
  ["port aft"]       = "pa",
  ["starboard fore"] = "sbf",
  ["starboard aft"]  = "sba",
  ["fore port"]      = "pf",
  ["fore starboard"] = "sbf",
  ["aft port"]       = "pa",
  ["aft starboard"]  = "sba",
}

-- Lowercase, collapse conjunctions, mark vision sentinel. Order matters:
-- the vision sentinel rewrite must precede the " is " → ", " rewrite
-- (otherwise "vision is" gets split incorrectly). MXP wrappers are NOT
-- touched here — parse() handles them separately via a tag-and-restore
-- pass that preserves the colour metadata.
--
-- The final step joins back-to-back payloads: a real writtenmap string
-- ends with "here." and a subsequent payload begins after ". ". Replacing
-- "here. " with "here, " makes the gmatch comma-splitter see them as one
-- flat stream of segments (tested by the "flushes on the vision sentinel"
-- case in parser_spec.lua).
function M.normalise(s)
  s = s:lower()
  s = s:gsub("the limit of your vision is ", "the limit of your vision: ")
  s = s:gsub(" are ", " is ")
  s = s:gsub(" and ", ", ")
  s = s:gsub(" is ", ", ")
  s = s:gsub("here%. ", "here, ")
  return s
end

-- Pull a leading count (digit or word) and an optional leading article.
-- Returns (count, remainder). If no count prefix is present, returns
-- (1, original-with-leading-article-stripped).
function M.parse_count(s)
  local count = 1
  -- Try numeric prefix.
  local digits, after = s:match("^(%d+) (.*)$")
  if digits then
    count = tonumber(digits)
    s = after
  else
    -- Try word prefix.
    local word, after_word = s:match("^(%a+) (.*)$")
    if word and NUMBER_WORDS[word] then
      count = NUMBER_WORDS[word]
      s = after_word
    end
  end
  -- Strip leading article.
  s = s:gsub("^a ", ""):gsub("^an ", ""):gsub("^the ", "")
  return count, s
end

function M.is_direction(s)
  return DIRECTIONS[s] == true
end

-- Count "<number-word> <direction-word>" phrases (e.g. "one west", "two
-- southeast") in a line. This construction is unique to writtenmap entity
-- lists: room descriptions and other prose say "to the north" or "leads off
-- northwards", never "one north", so a non-trivial count cleanly identifies a
-- map-door-text fragment — including the *leading* fragment of a server-
-- wrapped payload, which may carry no "the limit of your vision" sentinel at
-- all. Used by the inline accumulator to detect and buffer such fragments.
-- Verified against a week of logs: every non-MDT line scored 0, every MDT
-- fragment scored >= 22.
--
-- Apostrophes are kept inside words so a possessive like "one's" stays one
-- token. Splitting on them turned "one's" into "one" + "s", and "s" is a
-- direction (south), so an item description mentioning "one's hip ... one's
-- step" scored 2 and the accumulator gagged the next several lines as a
-- phantom map-door-text payload (reported from a bank vault).
function M.direction_density(text)
  local count = 0
  local prev = nil
  for word in text:lower():gsub("\226\128\153", "'"):gmatch("[%a']+") do
    if prev and NUMBER_WORDS[prev] and DIRECTIONS[word] then
      count = count + 1
    end
    prev = word
  end
  return count
end

-- Detect a door/exit segment by prefix. After parse_count strips count +
-- article, a segment like "door" / "doors" / "exit" / "exits" / "hard to
-- see through exit" / "exit south of one west" all qualify. Word-boundary
-- check (space or end-of-string) avoids false positives on hypothetical
-- NPCs like "doorman" or "exitsmith".
local function is_door_segment(rest)
  for _, keyword in ipairs({"door", "doors", "exit", "exits", "hard to see through exit"}) do
    if rest == keyword or rest:sub(1, #keyword + 1) == keyword .. " " then
      return true
    end
  end
  return false
end

-- Short forms of every direction word the walker may encounter. Nautical
-- shorts: f/a/p for fore/aft/port; "sb" (not "s") for starboard to avoid
-- clashing with south — they never co-occur in practice, but the disambig
-- keeps the panel display unambiguous.
local SHORT_DIRECTION = {
  n = "n", s = "s", e = "e", w = "w",
  ne = "ne", nw = "nw", se = "se", sw = "sw",
  u = "u", d = "d",
  north = "n", south = "s", east = "e", west = "w",
  northeast = "ne", northwest = "nw", southeast = "se", southwest = "sw",
  up = "u", down = "d",
  fore = "f", aft = "a", port = "p", starboard = "sb",
}

function M.short_direction(d) return SHORT_DIRECTION[d] or d end

-- xterm-256 → hex conversion. Standard palette: indexes 0-15 are the 16
-- basic colours (VGA palette), 16-231 are a 6x6x6 RGB cube, 232-255 are
-- a 24-step greyscale.
local SGR_BASIC = {
  "#000000", "#aa0000", "#00aa00", "#aa5500",
  "#0000aa", "#aa00aa", "#00aaaa", "#aaaaaa",
  "#555555", "#ff5555", "#55ff55", "#ffff55",
  "#5555ff", "#ff55ff", "#55ffff", "#ffffff",
}
local function sgr256_to_hex(idx)
  if idx < 0 or idx > 255 then return nil end
  if idx < 16 then
    return SGR_BASIC[idx + 1]
  elseif idx < 232 then
    local rgb = idx - 16
    local r, g, b = math.floor(rgb / 36), math.floor((rgb % 36) / 6), rgb % 6
    local function comp(n) return n == 0 and 0 or 55 + n * 40 end
    return string.format("#%02x%02x%02x", comp(r), comp(g), comp(b))
  else
    local v = 8 + (idx - 232) * 10
    return string.format("#%02x%02x%02x", v, v, v)
  end
end

-- Scan `s` for the first foreground-setting SGR sequence and return its
-- hex equivalent, or nil if none.
local function first_sgr_colour(s)
  for params in s:gmatch("\27%[([0-9;]*)m") do
    local n256 = params:match("^38;5;(%d+)$")
    if n256 then return sgr256_to_hex(tonumber(n256)) end
    local r, g, b = params:match("^38;2;(%d+);(%d+);(%d+)$")
    if r then
      return string.format("#%02x%02x%02x", tonumber(r), tonumber(g), tonumber(b))
    end
    local n = tonumber(params)
    if n then
      if n >= 30 and n <= 37 then return sgr256_to_hex(n - 30)
      elseif n >= 90 and n <= 97 then return sgr256_to_hex(n - 90 + 8) end
    end
  end
  return nil
end

-- Detect a "terrain" writtenmap (outside-of-city map view: ASCII art with
-- `.` plains, `#` road, `c` cabbages, `@` player, etc). Discworld emits
-- these via the same room.writtenmap GMCP frame as the entity-list
-- variant, but the shape is completely different — a multi-line grid with
-- per-character SGR colouring. The entity-list parser would happily glom
-- the whole thing into one "entity", so callers branch on this before
-- calling parse().
--
-- Heuristic: entity-list payloads are always a single line. Terrain
-- payloads always contain at least one newline and lack the vision
-- sentinel. Both checks together make false positives effectively
-- impossible.
function M.is_terrain(input)
  if type(input) ~= "string" or input == "" then return false end
  if not input:find("\n", 1, true) then return false end
  if input:lower():find("the limit of your vision", 1, true) then
    return false
  end
  return true
end

-- Decode the foreground colour for SGR state {fg, bold}. `fg` is 0-15 in
-- ANSI 16-colour space, or nil for default. Bold promotes the standard
-- 8 (0-7) into the bright 8 (8-15) — this is the de-facto behaviour of
-- most modern terminals, and matches what Discworld assumes when it
-- emits `\27[1;33m` (bold yellow) for the player marker.
local function sgr_state_to_hex(fg, bold)
  if fg == nil then return nil end
  if bold and fg < 8 then fg = fg + 8 end
  return SGR_BASIC[fg + 1]
end

-- Parse a terrain payload into a list of rows, each a list of cell
-- records {char, fg, bold}. `fg` is a hex colour string or nil for
-- default. Strips all SGR sequences; preserves leading/trailing spaces
-- (Discworld pads the diamond-shaped terrain map with spaces so it
-- renders aligned).
function M.parse_terrain(input)
  local rows = {{}}
  local fg = nil
  local bold = false

  local i = 1
  while i <= #input do
    local byte = input:byte(i)
    if byte == 27 then
      -- SGR: \27[<params>m. Anything else (unlikely in writtenmap) is
      -- skipped one byte at a time.
      local params, after = input:match("^%[([0-9;]*)m()", i + 1)
      if params then
        for code in (params .. ";"):gmatch("([^;]*);") do
          if code == "" or code == "0" then
            fg = nil; bold = false
          else
            local n = tonumber(code)
            if n == 1 then bold = true
            elseif n == 22 then bold = false
            elseif n == 39 then fg = nil
            elseif n and n >= 30 and n <= 37 then fg = n - 30
            elseif n and n >= 90 and n <= 97 then fg = n - 90 + 8
            end
          end
        end
        i = after
      else
        i = i + 1
      end
    elseif byte == 10 then  -- \n
      if #rows[#rows] > 0 then rows[#rows + 1] = {} end
      i = i + 1
    elseif byte == 13 then  -- \r — defensive; payloads observed don't have it
      i = i + 1
    else
      rows[#rows][#rows[#rows] + 1] = {
        char = string.char(byte),
        fg = sgr_state_to_hex(fg, bold),
        bold = bold and fg ~= nil,
      }
      i = i + 1
    end
  end

  -- Drop trailing empty row (terrain payloads end with \n).
  if #rows > 0 and #rows[#rows] == 0 then rows[#rows] = nil end
  return rows
end

-- Walk a normalised, MXP-tagged payload as a comma-separated stream of
-- segments, producing a list of room records.
--
-- State (mirrors tt_dw mdt.tin:570-625):
--   direction       — accumulated short-form direction, e.g. "1 n" or
--                     "1 n, 2 e" if multiple distances are merged
--   entities        — list of {raw, label, mxp_colour, count}
--   last_was_dir    — previous segment was a direction. A direction →
--                     entity transition flushes the current room (the
--                     entity belongs to the *next* room).
--   ignoring_exits  — true while consuming a door/exit phrase and its
--                     trailing direction. Reset by any non-direction.
function M.parse(input)
  if input == nil or input == "" then return {} end

  -- Stage 1: replace each MXP wrapper with "\1IDX\2NAME\1" so the
  -- name survives normalisation as a single non-letter-bounded token,
  -- and the colour can be looked up by index later. Doubled wrappers
  -- (player + title, e.g. `\27[4zmxp<#aaamxp>\27[4zmxp<#bbbmxp>NAME\27[3z\27[3z`)
  -- must be handled BEFORE the single-wrapper pattern, otherwise the
  -- single pattern's lazy `.-` swallows the inner wrapper into the name.
  -- For doubled wrappers the OUTER colour wins.
  local colour_registry = {}
  local function record_colour(colour_spec, name)
    if colour_spec:sub(1, 2) == "c " then colour_spec = colour_spec:sub(3) end
    local idx = #colour_registry + 1
    colour_registry[idx] = colour_spec
    return "\1" .. idx .. "\2" .. name .. "\1"
  end
  -- Pass A: doubled wrappers. Outer colour is captured; inner colour
  -- (capture group 2) is discarded by ignoring it in the replacement.
  local tagged = input:gsub(
    "\27%[4zmxp<(.-)mxp>\27%[4zmxp<(.-)mxp>(.-)\27%[3z\27%[3z",
    function(outer_colour, _inner_colour, name)
      return record_colour(outer_colour, name)
    end)
  -- Pass B: any remaining single wrappers.
  tagged = tagged:gsub(
    "\27%[4zmxp<(.-)mxp>(.-)\27%[3z",
    record_colour)

  -- Stage 2: standard normalisation (lowercase, conjunctions → comma,
  -- sentinel marker). MXP markers are non-letter and unaffected.
  local normalised = M.normalise(tagged)

  -- Stage 3: walk.
  local rooms = {}
  local direction = ""
  local entities = {}
  local last_was_dir = false
  local ignoring_exits = false

  local function flush_room()
    if #entities > 0 then
      rooms[#rooms + 1] = {
        direction = direction:gsub("^%s+", ""):gsub("%s+$", ""),
        entities = entities,
      }
    end
    direction = ""
    entities = {}
    last_was_dir = false
    ignoring_exits = false
  end

  for raw_seg in normalised:gmatch("([^,]+)") do
    local segment = raw_seg:gsub("^%s+", ""):gsub("%s+$", "")
    if segment == "" then
      -- skip
    elseif segment:match("^the limit of your vision:") then
      flush_room()
    elseif segment:match("from here%.?$") then
      -- Sentinel-tail continuation. A multi-direction boat sentinel like
      -- "the limit of your vision is one aft and one port aft from here"
      -- splits under " and " → ", " into a head ("the limit of your
      -- vision: one aft") and an orphan tail ("one port aft from here").
      -- The head flushes via the prefix branch above; the tail is caught
      -- here so it doesn't leak as a phantom entity.
      flush_room()
    else
      local count, rest = M.parse_count(segment)

      if is_door_segment(rest) then
        -- A door / exit reference (bare or with embellishments like
        -- "exit south of one west"). Suppress the direction that
        -- follows so it doesn't become a "room" of its own.
        ignoring_exits = true
      else
        -- Recognise the segment as a pure direction phrase: a single
        -- direction word, or a nautical two-word compound ("port fore",
        -- "starboard aft"). The check looks at the whole `rest` rather
        -- than just first_word so compounds aren't truncated to their
        -- first half.
        local short = nil
        if DIRECTIONS[rest] then
          short = SHORT_DIRECTION[rest]
        else
          local w1, w2 = rest:match("^(%a+) (%a+)$")
          if w1 and w2 then short = NAUTICAL_COMPOUNDS[w1 .. " " .. w2] end
        end

        if short then
          if not ignoring_exits then
            if direction ~= "" then direction = direction .. ", " end
            direction = direction .. count .. " " .. short
            last_was_dir = true
          end
          -- In ignoring_exits mode the direction is silently consumed.
        else
          -- Not a pure direction phrase. While in ignoring_exits mode,
          -- exit-list continuations like "port of one aft" or "fore of
          -- one starboard" begin with a direction word — keep eating
          -- them so the trailing "of one X" doesn't leak out as an
          -- entity. Boats emit multi-direction exit lists ("exits aft
          -- and fore of one starboard") that split into separate
          -- segments under " and " → ", " normalisation.
          local first_word = rest:match("^([%a]+)")
          if ignoring_exits and first_word and DIRECTIONS[first_word] then
            -- silently consumed
          else
          -- Entity. A direction → entity transition means the previous
          -- room is complete; flush it before adding this entity to the
          -- new (empty) room.
          ignoring_exits = false
          if last_was_dir then flush_room() end

          -- Recover MXP colour if the segment carries our marker.
          local mxp_colour = nil
          local label = rest
          local idx_str, name_part = rest:match("^\1(%d+)\2(.+)\1$")
          if idx_str then
            mxp_colour = colour_registry[tonumber(idx_str)]
            label = name_part
          end

          -- Extract the first foreground SGR colour as a baseline, then
          -- strip ALL SGR sequences from the label. Discworld emits
          -- per-user auto-colouring as SGR inside the writtenmap; we keep
          -- the colour so the panel can show it, while letting MXP and
          -- the user's match list override.
          local sgr_colour = first_sgr_colour(label)
          label = (label:gsub("\27%[[0-9;]*m", ""))

          entities[#entities + 1] = {
            raw = segment,
            label = label,
            mxp_colour = mxp_colour,
            sgr_colour = sgr_colour,
            count = count,
          }
          end
        end
      end
    end
  end

  -- Trailing flush in case input didn't end with the sentinel.
  flush_room()

  return rooms
end

return M
