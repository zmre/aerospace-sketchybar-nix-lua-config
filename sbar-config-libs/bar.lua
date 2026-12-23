local colors = require("sbar-config-libs/colors")

-- Displays that get no bar, by UUID.  sketchybarrc-rift sets the global
-- no_bar_display_uuids from flake.nix (riftNoBarDisplays); the AeroSpace
-- sketchybarrc leaves it unset, so that bar stays on every display.
local excluded, any_excluded = {}, false
for _, uuid in ipairs(type(no_bar_display_uuids) == "table" and no_bar_display_uuids or {}) do
  if type(uuid) == "string" then
    excluded[string.upper(uuid)] = true
    any_excluded = true
  end
end

-- SketchyBar's `display` is a list of 1-based arrangement ids, and those
-- renumber whenever a display comes or goes, so the list is worked out from
-- `sbar.query("displays")` (each display's UUID next to its arrangement id)
-- at startup and again after display changes.  Returns nil when the query
-- gives nothing usable: SketchyBar too busy to answer (SbarLua hands back the
-- argument string), or every display asleep (SketchyBar then lists none).
-- Never returns an empty list: with every attached display excluded, or none
-- of them, it's "all".
local function barDisplays()
  local ok, result = pcall(sbar.query, "displays")
  if not ok or type(result) ~= "table" then
    return nil
  end
  local keep, total = {}, 0
  for _, display in ipairs(result) do
    local id = tonumber(display["arrangement-id"])
    if id then
      total = total + 1
      local uuid = display["UUID"]
      if not (type(uuid) == "string" and excluded[string.upper(uuid)]) then
        keep[#keep + 1] = id
      end
    end
  end
  if total == 0 then
    return nil
  end
  if #keep == 0 or #keep == total then
    return "all"
  end
  table.sort(keep)
  return table.concat(keep, ",")
end

local initial = any_excluded and barDisplays() or nil
local applied = initial or "all"

-- Equivalent to the --bar domain
sbar.bar({
  height = 40,
  color = colors.bar.bg,
  display = applied,
  topmost = "window",
  padding_right = 2,
  padding_left = 2,
})

if not any_excluded then
  return
end

-- Same settle approach as rifts.lua: docking is a burst of display_change
-- events, so wait for a quiet moment, then read the arrangement once.
-- display_change also fires when the active display changes (mouse crossing
-- monitors); that costs one query, and the bar is only touched when the list
-- actually changes, since every change rebuilds all the bars.
local SETTLE_SECONDS = 2.0
local MAX_RETRIES = 8
local settle_armed, settle_dirty, retries = false, false, 0
local onSettled

local function onDisplayChange()
  if settle_armed then
    settle_dirty = true
    return
  end
  settle_armed, settle_dirty = true, false
  sbar.delay(SETTLE_SECONDS, onSettled)
end

onSettled = function()
  settle_armed = false
  if settle_dirty then
    onDisplayChange()
    return
  end
  local value = barDisplays()
  if value == nil then
    -- Asleep or busy.  Waking fires display_change/system_woke again, so a
    -- spent budget just waits for that.
    if retries < MAX_RETRIES then
      retries = retries + 1
      onDisplayChange()
    else
      retries = 0
    end
    return
  end
  retries = 0
  if value ~= applied then
    applied = value
    sbar.bar({ display = value })
  end
end

local observer = sbar.add("item", "bar_displays", { drawing = false, updates = true })
observer:subscribe({ "display_change", "system_woke" }, onDisplayChange)

if initial == nil then
  -- Couldn't read the displays during startup; the bar is on all of them
  -- until a read works.
  onDisplayChange()
end
