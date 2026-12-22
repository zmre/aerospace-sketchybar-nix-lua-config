-- Workspace widget for the Rift trial (see README "Rift (trial)").  Loaded
-- instead of aerospaces.lua when sketchybarrc-rift sets the global wm = "rift".
--
-- It reproduces what aerospaces.lua shows:
--    Only workspaces that have windows, or are visible (up on a monitor), are drawn.
--    Each monitor only shows the workspaces that are on that monitor.
--    The visible workspace on each monitor is highlighted (red text, white border).
--    On a workspace change the new one is highlighted and the old one unhighlighted
--    immediately, then the real state is fetched and any mistakes are fixed up.
--    The menu toggle (swap_menus_and_spaces) hides everything except the visible
--    workspace on each monitor.
--    A red error item shows while the window manager can't be reached.
--
-- What's different underneath:
--    No forks.  aerospaces.lua shells out to the aerospace CLI for every snapshot.
--    Here rift.lua (a C module loaded into this process, see flake.nix) talks to
--    Rift over Mach IPC: one get_workspaces request returns every workspace with
--    its display, visibility and windows, and Rift pushes workspace_changed /
--    windows_changed events to us, so there's no exec, no JSON stitching, and no
--    update lock to babysit.
--
--    No sticky-window emulation.  Picture-in-Picture and Music's MiniPlayer are
--    `manage = false` in rift.toml, so Rift never hides them on a workspace
--    switch and there's nothing to chase around.
--
--    Rift reports displays by UUID.  SketchyBar's `display = N` is an
--    arrangement position (see aerospaces.lua for the gory details), but
--    `sbar.query("displays")` lists each display's UUID next to its arrangement
--    id, and both programs derive that UUID the same way
--    (CGDisplayCreateUUIDFromDisplayID), so the mapping is exact.  Anything
--    unmapped lands on display 1 rather than silently disappearing.
--
--    Events can't tell us Rift died, so a cheap periodic resync doubles as a
--    liveness probe; it also catches anything an event didn't cover (an app rule
--    dropping a window onto a workspace that isn't visible, for one).

local colors = require("sbar-config-libs/colors")
local icons = require("sbar-config-libs/icons")
local settings = require("sbar-config-libs/settings")
local app_icons = require("sbar-config-libs/helpers.app_icons")

local rift_loaded, rift = pcall(require, "rift")

local GET_WORKSPACES = '{"get_workspaces":{"space_id":null}}'
local RIFT_EVENTS = { "workspace_changed", "windows_changed", "config_changed" }

-- Same trailing throttle as aerospaces.lua: at most one fetch per window, and a
-- burst of events keeps it running rather than starving it.
local UPDATE_DEBOUNCE_SECONDS = 0.25
-- Liveness probe + resync while connected.  One Mach round trip, no fork.
local PROBE_SECONDS = 10
-- Reconnect backoff while Rift is unreachable.  A request to a hung Rift costs
-- up to ~3s of blocked lua (rift.lua's reply timeout), so don't hammer it.
local RECONNECT_MIN_SECONDS = 1
local RECONNECT_MAX_SECONDS = 30

local configured_names = type(rift_workspace_names) == "table" and rift_workspace_names or {}

local spaces = {}
local brackets = {}
local space_paddings = {}
local item_keys = {} -- workspace name -> sanitized item name suffix
local errorMessageItem = nil

local state = {
  workspaces = {}, -- name -> { index, uuid, monitor, active, empty, appicons }
  menubar_on = false,
  bar_dirty = false, -- a quick highlight painted outside of state; force next repaint
  active_by_display = {}, -- display UUID -> name of the workspace visible there
}

local conn = {
  client = nil,
  subscribed = false, -- our callback is registered with rift.lua (so reconnect resubscribes it)
  healthy = false, -- the last request succeeded
  needs_reconnect = false, -- the last failure may have been a dead server port
  retry_armed = false,
  retry_delay = RECONNECT_MIN_SECONDS,
  last_error = nil,
}

-- Workspace names come from rift.toml; anything Rift invents (it auto-creates a
-- workspace for a display that has none) could contain characters sketchybar
-- item names shouldn't.
local function itemKeyFor(name)
  local key = item_keys[name]
  if key then
    return key
  end
  key = tostring(name):gsub("[^%w_-]", "_")
  local taken = {}
  for _, existing in pairs(item_keys) do
    taken[existing] = true
  end
  local candidate, n = key, 1
  while taken[candidate] do
    n = n + 1
    candidate = key .. "_" .. n
  end
  item_keys[name] = candidate
  return candidate
end

-- Display handling ------------------------------------------------------------

-- by_uuid maps Rift's display UUID (uppercased) to sketchybar's arrangement id.
-- signature stays nil until the first successful query; until then we have no
-- idea what exists and validation is skipped rather than guessed at.
local displays = {
  by_uuid = {},
  valid_ids = {},
  signature = nil,
}

-- sbar.query is a synchronous mach roundtrip to sketchybar (no fork), and is
-- safe during config load (SbarLua commits and reopens the open transaction).
-- When sketchybar is too busy to answer in time SbarLua hands back the argument
-- string instead of a table -- treat that as "ask again shortly", never as
-- "nothing changed".
local function readDisplays()
  local ok, result = pcall(sbar.query, "displays")
  if not ok or type(result) ~= "table" then
    return nil
  end
  local by_uuid, valid_ids, parts = {}, {}, {}
  for _, display in ipairs(result) do
    local id = tonumber(display["arrangement-id"])
    local uuid = display["UUID"]
    if id then
      valid_ids[id] = true
      if type(uuid) == "string" then
        by_uuid[string.upper(uuid)] = id
      end
      parts[#parts + 1] = id .. ":" .. tostring(uuid)
    end
  end
  if #parts == 0 then
    return nil
  end
  return { by_uuid = by_uuid, valid_ids = valid_ids, signature = table.concat(parts, ",") }
end

-- Returns "changed", "unchanged", or "failed" (kept distinct for the same
-- reason as aerospaces.lua: a failed probe during a dock event must retry).
local function refreshDisplays()
  local current = readDisplays()
  if current == nil then
    return "failed"
  end
  local changed = displays.signature ~= nil and displays.signature ~= current.signature
  displays.by_uuid = current.by_uuid
  displays.valid_ids = current.valid_ids
  displays.signature = current.signature
  return changed and "changed" or "unchanged"
end

-- An item assigned to a display that doesn't exist is silently never drawn, so
-- anything we can't place goes to the main display instead.
local function monitorFor(uuid)
  local id = type(uuid) == "string" and displays.by_uuid[string.upper(uuid)] or nil
  if id == nil or (displays.signature ~= nil and not displays.valid_ids[id]) then
    return 1
  end
  return id
end

-- Bar items -------------------------------------------------------------------

local onWorkspaceClicked -- defined with the Rift plumbing below

-- Creates the bar items (space + bracket + padding) and mouse handlers for one
-- workspace.  Called at init for every configured workspace and again from
-- paintBarFromState when Rift reports one we've never seen.
-- Caveat: items created post-startup append at the end of the bar's left
-- section rather than in sorted order.
local function createWorkspaceItem(name, display)
  local key = itemKeyFor(name)
  local space = sbar.add("item", "space." .. key, {
    drawing = false, -- default to not showing the space -- we'll show if it has windows or is activated
    updates = "when_shown",
    display = display,
    icon = {
      font = { family = settings.font.numbers, size = 12.0 },
      string = name,
      padding_left = 12,
      padding_right = 6,
      color = colors.white,
      highlight_color = colors.red,
    },
    label = {
      padding_right = 12,
      color = colors.grey,
      highlight_color = colors.white,
      font = "sketchybar-app-font:Regular:14.0",
      y_offset = -1,
    },
    padding_right = 1,
    padding_left = 1,
    background = {
      color = colors.bg1,
      border_width = 1,
      height = 26,
      border_color = colors.black,
    },
  })
  spaces[name] = space

  -- Single item bracket for space items to achieve double border on highlight
  local space_bracket = sbar.add("bracket", "bracket." .. key, { space.name }, {
    display = display,
    updates = "when_shown",
    background = {
      color = colors.transparent,
      border_color = colors.bg2,
      height = 28,
      border_width = 2,
    },
  })
  brackets[name] = space_bracket

  space:subscribe("mouse.clicked", function(_)
    onWorkspaceClicked(name)
  end)

  space:subscribe("mouse.entered", function(_)
    sbar.animate("tanh", 10, function()
      space_bracket:set({
        background = { border_color = colors.grey },
      })
    end)
  end)

  space:subscribe("mouse.exited", function(_)
    -- restore the active highlight on the focused workspace instead of
    -- unconditionally clearing the border
    local ws = state.workspaces[name]
    local border = (ws and ws.active) and colors.grey or colors.bg2
    sbar.animate("tanh", 10, function()
      space_bracket:set({
        background = { border_color = border },
      })
    end)
  end)

  -- Padding space
  space_paddings[name] = sbar.add("space", "space.padding." .. space.name, {
    drawing = false,
    updates = "when_shown",
    display = display,
    script = "",
    width = settings.group_paddings,
  })

  return space
end

local function paintBarFromState()
  for name, ws in pairs(state.workspaces) do
    local visible = (not state.menubar_on and not ws.empty) or ws.active
    if spaces[name] == nil and visible then
      -- workspace appeared after init; create its bar items on the fly
      createWorkspaceItem(name, ws.monitor)
    end
    if spaces[name] == nil then
      -- hidden workspace with no bar item; nothing to draw
    elseif visible then
      spaces[name]:set({
        drawing = true,
        display = ws.monitor,
        label = {
          string = ws.appicons,
          highlight = ws.active,
        },
        icon = {
          highlight = ws.active,
        },
        background = { border_color = ws.active and colors.black or colors.bg2 },
      })
      -- aerospaces.lua only moves the space item; move its bracket and padding
      -- with it so a workspace that changes monitors keeps its border.
      space_paddings[name]:set({ drawing = true, display = ws.monitor })
      brackets[name]:set({
        drawing = true,
        display = ws.monitor,
        background = { border_color = ws.active and colors.grey or colors.bg2 },
      })
    else
      spaces[name]:set({
        drawing = false,
        display = ws.monitor,
        label = ws.appicons,
      })
      space_paddings[name]:set({ drawing = false, display = ws.monitor })
      brackets[name]:set({ drawing = false, display = ws.monitor })
    end
  end
end

-- Pass animated = false to snap instead of tween.
local function syncBarToGlobalState(animated)
  if animated == false then
    paintBarFromState()
  else
    sbar.animate("tanh", 10, paintBarFromState)
  end
end

local function highlightWorkspace(name, selected, display)
  local space, space_padding, space_bracket = spaces[name], space_paddings[name], brackets[name]
  if not (space and space_padding and space_bracket) then
    return
  end
  space:set({
    drawing = true, -- if we go to a space, make it visible
    display = display,
    icon = { highlight = selected },
    label = { highlight = selected },
    background = { border_color = selected and colors.black or colors.bg2 },
  })
  space_padding:set({ drawing = true, display = display })
  space_bracket:set({
    drawing = true, -- show immediately on quick-switch to a hidden workspace
    display = display,
    background = { border_color = selected and colors.grey or colors.bg2 },
  })
end

-- State from Rift -------------------------------------------------------------

local function appIconsFor(apps)
  -- sorted and unique list of app names to minimize updates to the screen
  local appkeys = {}
  for app in pairs(apps) do
    appkeys[#appkeys + 1] = app
  end
  if #appkeys == 0 then
    return " —"
  end
  table.sort(appkeys)
  local out = ""
  for _, app in ipairs(appkeys) do
    local lookup = app_icons[app]
    out = out .. " " .. ((lookup == nil) and app_icons["Default"] or lookup)
  end
  return out
end

local function blankWorkspace(previous)
  return {
    index = previous and previous.index,
    uuid = previous and previous.uuid,
    monitor = previous and previous.monitor or 1,
    active = false,
    empty = true,
    appicons = " —",
  }
end

-- Workspaces Rift no longer reports (its display went to a fullscreen Space,
-- say) are kept as hidden entries so their items get hidden too.
local function buildState(data)
  local newstate = {}
  for name in pairs(spaces) do
    newstate[name] = blankWorkspace(state.workspaces[name])
  end
  for _, ws in ipairs(data) do
    local name = ws.name
    if type(name) == "string" and name ~= "" then
      local entry = newstate[name] or blankWorkspace(state.workspaces[name])
      newstate[name] = entry
      entry.index = tonumber(ws.index) or entry.index
      entry.uuid = ws.display_uuid
      entry.monitor = monitorFor(ws.display_uuid)
      entry.active = ws.is_active == true
      local apps, count = {}, 0
      for _, window in ipairs(ws.windows or {}) do
        count = count + 1
        if type(window.app_name) == "string" and window.app_name ~= "" then
          apps[window.app_name] = true
        end
      end
      entry.empty = count == 0 and (tonumber(ws.window_count) or 0) == 0
      entry.appicons = appIconsFor(apps)
    end
  end
  return newstate
end

-- Compare only the fields paintBarFromState actually paints; when nothing
-- changed the repaint can be skipped.
local function workspacesEqual(a, b)
  for name, wa in pairs(a) do
    local wb = b[name]
    if wb == nil
        or wa.monitor ~= wb.monitor
        or wa.active ~= wb.active
        or wa.empty ~= wb.empty
        or wa.appicons ~= wb.appicons then
      return false
    end
  end
  for name in pairs(b) do
    if a[name] == nil then
      return false
    end
  end
  return true
end

-- Rift plumbing ---------------------------------------------------------------

local function riftClient()
  if conn.client then
    return conn.client
  end
  if not rift_loaded then
    return nil, "rift.lua not loadable: " .. tostring(rift)
  end
  local ok, client, err = pcall(rift.connect)
  if not ok then
    return nil, tostring(client)
  end
  if client == nil then
    return nil, err or "Rift is not running"
  end
  conn.client = client
  conn.subscribed = false
  conn.needs_reconnect = false
  return client
end

-- Returns data on success; otherwise nil, message, kind where kind is "ipc"
-- (Rift unreachable) or "rift" (Rift answered with an error).
local function riftRequest(json)
  local client, err = riftClient()
  if not client then
    return nil, err, "ipc"
  end
  local ok, resp, rerr = pcall(client.send_request, client, json)
  if not ok then
    return nil, tostring(resp), "ipc"
  end
  if type(resp) ~= "table" then
    return nil, rerr or "no reply from Rift", "ipc"
  end
  if resp.error ~= nil then
    local e = resp.error
    return nil, type(e) == "table" and (e.message or "Rift error") or tostring(e), "rift"
  end
  return resp.data or {}
end

local requestStateUpdate -- forward declarations; these call into each other
local scheduleReconnect

local function onRiftUnreachable(reason)
  conn.needs_reconnect = conn.client ~= nil
  if conn.healthy or conn.last_error == nil then
    print("rift unreachable: " .. tostring(reason))
  else
    -- still down (a reconnect got through but the request didn't): back off
    conn.retry_delay = math.min(conn.retry_delay * 2, RECONNECT_MAX_SECONDS)
  end
  conn.healthy = false
  conn.last_error = reason

  if errorMessageItem ~= nil then
    errorMessageItem:set({
      drawing = true,
      label = { string = "rift unreachable" },
    })
  end

  for _, ws in pairs(state.workspaces) do
    ws.active = false
    ws.empty = true
  end
  state.active_by_display = {}
  syncBarToGlobalState()
  scheduleReconnect()
end

local function onRiftReachable()
  if not conn.healthy and conn.last_error ~= nil then
    print("rift reachable again")
  end
  conn.healthy = true
  conn.last_error = nil
  conn.retry_delay = RECONNECT_MIN_SECONDS
  if errorMessageItem ~= nil then
    errorMessageItem:set({ drawing = false })
  end
end

local function updateCurrentStateAndSync()
  local data, err, kind = riftRequest(GET_WORKSPACES)
  if data == nil then
    if kind == "ipc" then
      onRiftUnreachable(err)
    else
      print("rift get_workspaces failed: " .. tostring(err))
    end
    return
  end
  local was_healthy = conn.healthy
  onRiftReachable()

  local newstate = buildState(data)
  local changed = not workspacesEqual(state.workspaces, newstate)
  state.workspaces = newstate
  state.active_by_display = {}
  for name, ws in pairs(newstate) do
    if ws.active and ws.uuid then
      state.active_by_display[string.upper(ws.uuid)] = name
    end
  end
  -- skip the repaint when nothing changed, unless a quick highlight painted
  -- the bar outside of state (or we just came back from an outage)
  if changed or state.bar_dirty or not was_healthy then
    state.bar_dirty = false
    syncBarToGlobalState()
  end
end

-- Only one timer is ever in flight, and events during the wait ride along with
-- it.  Unlike aerospaces.lua (whose fetch is an async fork, so events can land
-- mid-fetch) the fetch here is a synchronous Mach round trip on the only lua
-- thread: rift.lua can't deliver an event while it runs, so the fetch already
-- reflects everything that arrived during the wait, and anything later arms a
-- fresh timer.
local debounce_armed = false

local function onDebounceExpired()
  debounce_armed = false
  updateCurrentStateAndSync()
end

requestStateUpdate = function()
  if debounce_armed then
    return
  end
  debounce_armed = true
  sbar.delay(UPDATE_DEBOUNCE_SECONDS, onDebounceExpired)
end

-- workspace_changed carries the new workspace's name and display, which is all
-- the quick highlight needs.  The previous workspace on that display is the one
-- we last saw active there.
local function onRiftWorkspaceChanged(data)
  local name = data.workspace_name
  if type(name) ~= "string" or spaces[name] == nil then
    return
  end
  local key = type(data.display_uuid) == "string" and string.upper(data.display_uuid) or "?"
  local previous = state.active_by_display[key]
  state.active_by_display[key] = name
  if previous == name then
    return
  end
  local display = monitorFor(data.display_uuid)
  state.bar_dirty = true
  sbar.animate("tanh", 10, function()
    highlightWorkspace(name, true, display)
    if previous ~= nil then
      highlightWorkspace(previous, false, display)
    end
  end)
end

local function handleRiftEvent(env)
  local data = type(env) == "table" and env.DATA or nil
  if env and env.EVENT == "workspace_changed" and type(data) == "table" then
    onRiftWorkspaceChanged(data)
  end
  requestStateUpdate()
end

-- rift.lua calls this from its mach-receive dispatch source on the main queue,
-- outside any SbarLua callback, so never let an error escape into the C pump.
local function onRiftEvent(env)
  local ok, err = pcall(handleRiftEvent, env)
  if not ok then
    print("rift event handler error: " .. tostring(err))
  end
end

local function subscribeEvents()
  local client, err = riftClient()
  if not client then
    return false, err
  end
  local ok, res, serr = pcall(client.subscribe, client, RIFT_EVENTS, onRiftEvent)
  -- Only a literal true is success; see patches/rift-lua-ipc-hardening.patch.
  if ok and res == true then
    conn.subscribed = true
    return true
  end
  return false, ok and serr or res
end

local function tryReconnect()
  conn.retry_armed = false
  if conn.client ~= nil and conn.needs_reconnect then
    -- Fresh bootstrap lookup (Rift may have restarted under a new port) plus a
    -- new event port, resubscribing our callback if it was registered.
    local ok, res, err = pcall(conn.client.reconnect, conn.client)
    if not (ok and res ~= nil) then
      conn.last_error = ok and err or res
      conn.retry_delay = math.min(conn.retry_delay * 2, RECONNECT_MAX_SECONDS)
      scheduleReconnect()
      return
    end
    conn.needs_reconnect = false
  end
  if not conn.subscribed then
    local ok, err = subscribeEvents()
    if not ok then
      conn.needs_reconnect = conn.client ~= nil
      conn.last_error = err
      conn.retry_delay = math.min(conn.retry_delay * 2, RECONNECT_MAX_SECONDS)
      scheduleReconnect()
      return
    end
  end
  -- The real proof is a request; on failure this lands back in
  -- onRiftUnreachable, which schedules the next attempt.
  state.bar_dirty = true
  updateCurrentStateAndSync()
end

scheduleReconnect = function()
  if conn.retry_armed then
    return
  end
  conn.retry_armed = true
  sbar.delay(conn.retry_delay, tryReconnect)
end

local function onProbe()
  if conn.healthy then
    requestStateUpdate()
  end
  sbar.delay(PROBE_SECONDS, onProbe)
end

-- Clicks go straight over IPC instead of forking rift-cli.  switch_to_workspace
-- takes the catalog index; for configured workspaces that's also their position
-- in rift.toml's workspace_names, which covers the case where we haven't heard
-- from Rift yet.
onWorkspaceClicked = function(name)
  local ws = state.workspaces[name]
  local index = ws and ws.index
  if index == nil then
    for i, configured in ipairs(configured_names) do
      if configured == name then
        index = i - 1
        break
      end
    end
  end
  if index == nil then
    return
  end
  local _, err, kind = riftRequest(string.format(
    '{"execute_command":{"command":{"layout":{"switch_to_workspace":%d}}}}', index))
  if err ~= nil then
    if kind == "ipc" then
      onRiftUnreachable(err)
    else
      print("rift switch_to_workspace " .. tostring(name) .. " failed: " .. tostring(err))
    end
  end
end

-- Display changes (same settle logic as aerospaces.lua) ----------------------

-- Docking is a burst, not an event, so wait for the arrangement to go quiet
-- before touching anything.  display_change also fires whenever the *active*
-- display changes (mouse crossing monitors); the UUID signature comparison is
-- what keeps normal use from triggering resyncs.
local DISPLAY_SETTLE_SECONDS = 2.0
local DISPLAY_MAX_RETRIES = 8
-- Within a few seconds of a good read a failed probe is almost certainly an
-- echo of the change we already handled; each failed probe blocks lua ~1s.
local DISPLAY_ECHO_RETRIES = 1
local DISPLAY_ECHO_QUIET_SECONDS = 8
local display_last_read_at = 0
local display_settle_armed = false
local display_settle_dirty = false
local display_retries = 0
local onDisplaySettled

local function onDisplayChange()
  if display_settle_armed then
    display_settle_dirty = true
    return
  end
  display_settle_armed = true
  display_settle_dirty = false
  sbar.delay(DISPLAY_SETTLE_SECONDS, onDisplaySettled)
end

onDisplaySettled = function()
  display_settle_armed = false
  if display_settle_dirty then
    -- events still arriving; wait out another quiet window before acting
    display_settle_dirty = false
    onDisplayChange()
    return
  end

  local status = refreshDisplays()
  if status == "failed" then
    local echoing = os.time() - display_last_read_at < DISPLAY_ECHO_QUIET_SECONDS
    local budget = echoing and DISPLAY_ECHO_RETRIES or DISPLAY_MAX_RETRIES
    if display_retries < budget then
      display_retries = display_retries + 1
      print("displays not queryable yet, retry " .. display_retries .. "/" .. budget)
      onDisplayChange()
    else
      if not echoing then
        print("gave up re-reading displays after " .. budget .. " attempts")
      end
      display_retries = 0
    end
    return
  end

  display_last_read_at = os.time()
  display_retries = 0
  if status == "unchanged" then
    -- active display moved, but the same monitors are still attached
    return
  end

  print("monitor arrangement changed: " .. tostring(displays.signature))

  -- Re-home from cached state right away, before asking Rift anything: we
  -- already know each workspace's display UUID, so map it onto the new
  -- arrangement (anything whose display is gone lands on 1).  Snap, don't
  -- tween -- sketchybar is still rebuilding its bars.  The fetch below then
  -- picks up wherever Rift moved things.
  for _, ws in pairs(state.workspaces) do
    ws.monitor = monitorFor(ws.uuid)
  end
  syncBarToGlobalState(false)

  state.bar_dirty = true
  requestStateUpdate()
end

local function onSystemWoke()
  -- The wake notification can precede the display layout change, so run the
  -- settle path either way, and resync regardless since windows move around
  -- while we're asleep.
  onDisplayChange()
  requestStateUpdate()
end

-- Startup ---------------------------------------------------------------------

local function initialize()
  sbar.add("event", "swap_menus_and_spaces")
  -- Fired by rift.toml after moving a workspace between displays and by service
  -- mode's reset; also handy by hand: sketchybar --trigger rift_refresh
  sbar.add("event", "rift_refresh")

  -- Learn the arrangement before any items are created, so the first items
  -- already land on real displays.
  refreshDisplays()

  errorMessageItem = sbar.add("item", "error", {
    drawing = false,
    updates = "when_shown",
    scroll_texts = true,
    icon = {
      font = { family = settings.font.numbers, size = 16.0 },
      string = icons.error,
      padding_left = 12,
      padding_right = 1,
      color = colors.white,
    },
    label = {
      padding_right = 12,
      color = colors.white,
      font = "sketchybar-app-font:Regular:14.0",
      string = "",
      max_chars = 35,
    },
    padding_right = 2,
    padding_left = 2,
    background = {
      color = colors.red,
      border_width = 1,
      height = 26,
      border_color = colors.black,
    },
  })

  -- First contact is synchronous: we're inside sbar.begin_config, so items
  -- created here ship in the initial bundle.  Subscribing first means nothing
  -- that happens between the snapshot and the subscription is missed.
  local subscribed, sub_err = subscribeEvents()
  local data, err, kind = riftRequest(GET_WORKSPACES)
  local reported = {}
  for _, ws in ipairs(data or {}) do
    if type(ws.name) == "string" then
      reported[ws.name] = ws
    end
  end

  -- Configured workspaces first, in rift.toml order, so the bar order is
  -- stable even if Rift isn't up yet.
  for _, name in ipairs(configured_names) do
    local ws = reported[name]
    createWorkspaceItem(name, monitorFor(ws and ws.display_uuid))
  end
  for _, ws in ipairs(data or {}) do
    if type(ws.name) == "string" and spaces[ws.name] == nil then
      createWorkspaceItem(ws.name, monitorFor(ws.display_uuid))
    end
  end

  local space_window_observer = sbar.add("item", {
    drawing = false,
    updates = true,
  })

  local spaces_indicator = sbar.add("item", {
    padding_left = -3,
    padding_right = 0,
    icon = {
      padding_left = 8,
      padding_right = 9,
      color = colors.grey,
      string = icons.switch.on,
    },
    label = {
      width = 0,
      padding_left = 0,
      padding_right = 8,
      string = "Spaces",
      color = colors.bg1,
    },
    background = {
      color = colors.with_alpha(colors.grey, 0.0),
      border_color = colors.with_alpha(colors.bg1, 0.0),
    },
  })

  space_window_observer:subscribe("rift_refresh", function(_)
    state.bar_dirty = true
    if conn.healthy then
      requestStateUpdate()
    else
      -- someone is asking for a resync while we're backed off; try now (a
      -- still-armed retry timer just makes one more harmless attempt)
      conn.retry_delay = RECONNECT_MIN_SECONDS
      tryReconnect()
    end
  end)

  -- Rift's windows_changed covers its own bookkeeping; this is macOS noticing a
  -- window was created or destroyed, a cheap second opinion now that a resync
  -- costs one mach round trip.
  space_window_observer:subscribe("space_windows_change", requestStateUpdate)
  space_window_observer:subscribe("system_woke", onSystemWoke)
  -- Fires on monitor connect/disconnect as well as active-display changes (see
  -- aerospaces.lua for why this works despite the docs).
  space_window_observer:subscribe("display_change", onDisplayChange)

  spaces_indicator:subscribe("swap_menus_and_spaces", function(_)
    local currently_on = spaces_indicator:query().icon.value == icons.switch.on
    spaces_indicator:set({
      icon = currently_on and icons.switch.off or icons.switch.on,
    })
    state.menubar_on = currently_on

    sbar.animate("tanh", 10, function()
      for name, space in pairs(spaces) do
        -- state.workspaces may not have this one yet if the first sync hasn't
        -- completed; treat unknown as hidden
        local ws = state.workspaces[name]
        local vis = ws ~= nil and ((not currently_on and not ws.empty) or ws.active)
        space:set({ drawing = vis })
        space_paddings[name]:set({ drawing = vis })
        brackets[name]:set({ drawing = vis })
      end
    end)
  end)

  spaces_indicator:subscribe("mouse.entered", function(_)
    sbar.animate("tanh", 10, function()
      spaces_indicator:set({
        background = {
          color = { alpha = 1.0 },
          border_color = { alpha = 1.0 },
        },
        icon = { color = colors.bg1 },
        label = { width = "dynamic" },
      })
    end)
  end)

  spaces_indicator:subscribe("mouse.exited", function(_)
    sbar.animate("tanh", 10, function()
      spaces_indicator:set({
        background = {
          color = { alpha = 0.0 },
          border_color = { alpha = 0.0 },
        },
        icon = { color = colors.grey },
        label = { width = 0 },
      })
    end)
  end)

  spaces_indicator:subscribe("mouse.clicked", function(_)
    sbar.trigger("swap_menus_and_spaces")
  end)

  if data ~= nil then
    onRiftReachable()
    state.workspaces = buildState(data)
    for name, ws in pairs(state.workspaces) do
      if ws.active and ws.uuid then
        state.active_by_display[string.upper(ws.uuid)] = name
      end
    end
    syncBarToGlobalState(false)
    if not subscribed then
      -- Rift answered but the subscription didn't take; retry it in the
      -- background while the probe keeps the bar current.
      print("rift event subscription failed: " .. tostring(sub_err))
      conn.needs_reconnect = true
      scheduleReconnect()
    end
  elseif kind == "ipc" then
    onRiftUnreachable(err)
  else
    print("rift get_workspaces failed: " .. tostring(err))
    requestStateUpdate()
  end

  sbar.delay(PROBE_SECONDS, onProbe)
end

initialize()
