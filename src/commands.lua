-- mdt subcommand dispatcher.
--
-- Registered as a single `mud.alias` on the literal command "mdt"; we
-- parse the rest of the line ourselves so the user gets useful errors
-- ("unknown subcommand: foo") instead of a silent miss.

local storage = require("storage")

local M = {}

-- Vocabulary of named colours we accept. Mirrors discworld-misc's
-- highlight colour vocabulary for cross-plugin consistency.
local COLOURS = {
  red = true, yellow = true, green = true, cyan = true, blue = true,
  magenta = true, white = true, grey = true,
  ["bold-red"] = true, ["bold-yellow"] = true, ["bold-green"] = true,
  ["bold-cyan"] = true, ["bold-blue"] = true, ["bold-magenta"] = true,
  ["bold-white"] = true,
}

local function info(msg)
  mud.note("[mdt] " .. msg)
end

local function err(msg)
  mud.note("[mdt] " .. msg, { fg = "red" })
end

local function usage()
  require("help").render({
    cmd = "mdt",
    summary = "the match list that scores who and what is in nearby rooms",
    rows = {
      { "mdt list [filter]",              "show the match list (optionally only matching entries)" },
      { "mdt add <pattern> [score] [colour]", "score whatever matches pattern (default score 1)" },
      { "mdt remove <pattern|n>",         "remove by exact pattern or 1-based list index" },
      { "mdt clear",                      "wipe the match list (this character)" },
      { "mdt help",                       "show this help" },
    },
    notes = {
      { "a pattern is a lowercase substring, or a Lua pattern as ", { "/.../", "arg" } },
      { "colours: red yellow green cyan blue magenta white grey, or bold-<colour>" },
    },
    examples = { "mdt list", { "mdt add detritus 5 bold-red", run = false } },
  })
end

-- Parse a user-supplied pattern token. Returns (pattern, is_regex).
-- /.../  → regex. Otherwise: lowercased substring.
local function parse_pattern(tok)
  local inner = tok:match("^/(.+)/$")
  if inner then return inner, true end
  return tok:lower(), false
end

local function cmd_list(args)
  local filter = args:match("^%s*(.-)%s*$")
  local list = storage.load()
  if #list == 0 then
    info("match list is empty.")
    return
  end
  for i, entry in ipairs(list) do
    if filter == "" or entry.pattern:find(filter, 1, true) then
      local pat = entry.is_regex and ("/" .. entry.pattern .. "/") or entry.pattern
      local colour = entry.colour and (" " .. entry.colour) or ""
      info(string.format("  %d. %s [%d]%s", i, pat, entry.score, colour))
    end
  end
end

local function cmd_add(args)
  local pat_tok, score_tok, colour_tok = args:match("^(%S+)%s*(%S*)%s*(%S*)$")
  if not pat_tok or pat_tok == "" then
    err("usage: mdt add <pattern> [score] [colour]")
    return
  end
  local pattern, is_regex = parse_pattern(pat_tok)
  local score = 1
  if score_tok ~= "" then
    score = tonumber(score_tok)
    if not score then
      err("score must be a number (got: " .. score_tok .. ")")
      return
    end
  end
  local colour = nil
  if colour_tok ~= "" then
    if not COLOURS[colour_tok] then
      err("unknown colour: " .. colour_tok .. ". try: " ..
        table.concat({"red","yellow","green","cyan","blue","magenta","white","grey"}, ", "))
      return
    end
    colour = colour_tok
  end
  storage.add({
    pattern = pattern,
    score = score,
    colour = colour,
    is_regex = is_regex,
  })
  info("added: " .. (is_regex and ("/" .. pattern .. "/") or pattern) ..
    " score=" .. score .. (colour and (" colour=" .. colour) or ""))
end

local function cmd_remove(args)
  local tok = args:match("^%s*(.-)%s*$")
  if tok == "" then
    err("usage: mdt remove <pattern>|<index>")
    return
  end
  -- Numeric index?
  local idx = tonumber(tok)
  if idx then
    local _, removed = storage.remove_at(idx)
    if removed then
      info("removed entry #" .. idx)
    else
      err("no entry at index " .. idx)
    end
    return
  end
  -- Exact pattern. Handle /.../ form.
  local pattern = parse_pattern(tok)
  local _, removed = storage.remove_by_pattern(pattern)
  if removed then
    info("removed: " .. tok)
  else
    err("no entry matches: " .. tok)
  end
end

local function cmd_clear()
  storage.clear()
  info("match list cleared.")
end

-- Set by M.register. Invoked after any subcommand that mutates the match
-- list so main.lua can re-score the current room (the panel is keyed off a
-- cached payload that the match list now scores differently).
local on_change = nil

local function dispatch(m)
  -- `m` is a LuaMatch userdata. m.args is the rest-of-line after the
  -- command name, already trimmed by the host.
  local rest = m.args
  if rest == "" then
    usage()
    return
  end
  local sub, sub_args = rest:match("^(%S+)%s*(.*)$")
  sub_args = sub_args or ""
  if sub == "help" then usage()
  elseif sub == "list" then cmd_list(sub_args)
  elseif sub == "add" then cmd_add(sub_args); if on_change then on_change() end
  elseif sub == "remove" or sub == "rm" then cmd_remove(sub_args); if on_change then on_change() end
  elseif sub == "clear" then cmd_clear(); if on_change then on_change() end
  else
    err("unknown subcommand: " .. sub .. " — try " .. require("help").prefix() .. "mdt help")
  end
end

-- `on_change_cb` (optional) fires after a mutating subcommand; main.lua
-- passes its panel-refresh so an `mdt add/remove/clear` updates the Nearby
-- panel immediately, without waiting for the next room frame.
function M.register(on_change_cb)
  on_change = on_change_cb
  -- Client command: invoke as `/mdt` (default prefix) or whatever the
  -- user's `command_prefix` setting is. Subcommands are passed via m.args.
  mud.command("mdt", dispatch, {
    description = "Manage map door text (mdt) settings. Run with no arguments to list subcommands.",
    usage = "mdt [list|add|remove|clear|help] [...]",
  })
end

return M
