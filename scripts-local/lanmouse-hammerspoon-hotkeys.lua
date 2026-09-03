-- lan-mouse switcher, mirroring the K860's Easy-Switch 1/2/3.
local LM = "/usr/local/bin/lan-mouse"

local function lm(...)
  hs.task.new(LM, nil, {"cli", ...}):start()
end

-- Warp the pointer onto a screen edge so lan-mouse's capture triggers.
local function warpTo(edge)
  local f = hs.screen.primaryScreen():fullFrame()
  local pos = {
    top    = {x = f.x + f.w / 2, y = f.y + 1},
    left   = {x = f.x + 1,       y = f.y + f.h / 2},
    right  = {x = f.x + f.w - 2, y = f.y + f.h / 2},
    bottom = {x = f.x + f.w / 2, y = f.y + f.h - 2},
  }
  hs.mouse.absolutePosition(pos[edge])
end

-- cmd-ctrl-1: back to lando. Deactivate both so no edge is live.
hs.hotkey.bind({"cmd", "ctrl"}, "1", function()
  lm("deactivate", "newton")
  lm("deactivate", "artoo")
  hs.alert.show("lando")
end)

-- NOTE: client handles come from `lan-mouse cli list` and may be numeric,
-- not hostnames. The warpTo() calls are commented out above pending testing.
