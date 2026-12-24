--- Small shared helpers. Loaded first; must not depend on other FinalBoss modules.
local U = {}

local LOGGERS = {
  debug = sendDebugMessage,
  info = sendInfoMessage,
  warn = sendWarnMessage,
  error = sendErrorMessage,
}

function U.log(level, msg)
  local fn = LOGGERS[level] or sendInfoMessage
  fn(tostring(msg), 'FinalBoss')
end

--- Run fn in pcall. On error: log it and disable FinalBoss for the rest of the run.
function U.guard(name, fn, ...)
  local ok, err = pcall(fn, ...)
  if not ok then
    U.log('error', ('%s failed: %s'):format(name, tostring(err)))
    if G and G.GAME then U.state().disabled_for_run = true end
    -- Resolved at call time (util loads first): clear stage visuals that normal cleanup will never reach.
    pcall(function()
      if FinalBoss.director and FinalBoss.director.reset_stage then FinalBoss.director.reset_stage() end
    end)
  end
  return ok, err
end

--- Per-run state, saved with the run.
function U.state()
  G.GAME.FinalBoss = G.GAME.FinalBoss or {}
  return G.GAME.FinalBoss
end

function U.copy(t)
  local out = {}
  for k, v in pairs(t) do out[k] = type(v) == 'table' and U.copy(v) or v end
  return out
end

--- Fill missing keys of t from defaults (recursively). Keeps existing values.
function U.fill_defaults(t, defaults)
  for k, v in pairs(defaults) do
    if t[k] == nil then
      t[k] = type(v) == 'table' and U.copy(v) or v
    elseif type(v) == 'table' and type(t[k]) == 'table' then
      U.fill_defaults(t[k], v)
    end
  end
  return t
end

function U.dump(v, depth)
  depth = depth or 0
  if type(v) ~= 'table' then return tostring(v) end
  if depth > 4 then return '{...}' end
  local parts = {}
  for k, val in pairs(v) do parts[#parts + 1] = tostring(k) .. '=' .. U.dump(val, depth + 1) end
  table.sort(parts)
  return '{' .. table.concat(parts, ', ') .. '}'
end

function U.now()
  return love.timer.getTime()
end

--- The window in room units: {x, y, w, h}, x and y its top-left (main.lua sizes G.ROOM inside it).
function U.window()
  local R = G.ROOM and G.ROOM.T
  local s = (G.TILESIZE or 0) * (G.TILESCALE or 0)
  local ok, w, h = pcall(function() return love.graphics.getDimensions() end)
  if R and ok and type(w) == 'number' and type(h) == 'number' and s > 0 then
    return {x = -R.x, y = -R.y, w = w / s, h = h / s}
  end
  return {x = -1, y = -1, w = ((R and R.w) or 20) + 2, h = ((R and R.h) or 11.5) + 2}
end

--- The table is taller than wide: the portrait builds for phones. The game's own table is always wide,
--- whatever the window.
function U.portrait()
  local R = G.ROOM and G.ROOM.T
  return (R and R.w and R.h and R.h > R.w) and true or false
end

U.EDGE = 0.2 -- free space keep_inside leaves to the window's edge

--- Keep an aligned UIBox inside the window: its alignment offset becomes `dy` (default 0) plus what is
--- missing. Where the offset is not needed this is the plain alignment.
function U.keep_inside(box, dy)
  box:align_to_major()
  local a, r, T, win = box.alignment, box.role, box.T, U.window()
  local x = r.major.T.x + r.offset.x - a.prev_offset.x -- where it hangs without the last offset
  local y = r.major.T.y + r.offset.y - a.prev_offset.y + (dy or 0)
  local function inside(at, size, from, room)
    return math.max(from + U.EDGE, math.min(at, from + room - U.EDGE - size))
  end
  a.offset.x = inside(x, T.w, win.x, win.w) - x
  a.offset.y = inside(y, T.h, win.y, win.h) - y + (dy or 0)
end

return U
