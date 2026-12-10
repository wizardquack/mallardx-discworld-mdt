-- Spec for inline.lua's map-door-text rendering (mud.note rows).

local function load_inline()
  local notes = {}
  local handler
  _G.mud = {
    note = function(...) notes[#notes + 1] = table.concat({ ... }) end,
    span = function(s) return s end,
  }
  _G.gmcp = { get = function() return nil end }
  _G.settings = {
    on = function() end,
    get = function(name)
      local d = { default_score = 1, min_score = 0, max_rooms = 20 }
      return d[name]
    end,
  }
  _G.storage = { get = function() return {} end, set = function() end }
  _G.world = { on = function(_, fn) handler = fn end }
  package.loaded["inline"] = nil
  require("inline").register()
  return {
    notes = notes,
    feed = function(text) return handler({ source = "server", text = text }) end,
  }
end

describe("inline map-door-text rendering", function()
  it("aligns the score column to the widest direction", function()
    local h = load_inline()
    h.feed("A watchman is north, two cats and a dog are northeast, the limit of your vision is here.")
    assert.equals(2, #h.notes)
    assert.equals("ne [3] 2 cats, dog", h.notes[1])
    assert.equals("n  [1] watchman", h.notes[2])
  end)

  -- Regression: a payload whose rooms all have an empty direction made the
  -- column width 0, and string.format("%-0s") is an invalid conversion in
  -- Lua 5.4, so the world.on("line") handler errored (reported from inside
  -- a bank vault).
  it("does not error when every direction is empty", function()
    local h = load_inline()
    assert.has_no.errors(function()
      h.feed("A vault attendant is here, the limit of your vision is here.")
    end)
    assert.is_true(#h.notes >= 1)
  end)
end)
