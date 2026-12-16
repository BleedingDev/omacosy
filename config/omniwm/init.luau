--!strict
-- Omacosy dynamic rules for OmniWM 0.9.5 (OmniFlex).
-- Static per-app rules live in settings.luau.

local function findMonitor(e, nameNeedle)
    local needle = string.lower(nameNeedle)
    for _, monitor in e.monitors or {} do
        if monitor.name and string.find(string.lower(monitor.name), needle, 1, true) then
            return monitor
        end
    end
end

local function mainMonitor(e)
    for _, monitor in e.monitors or {} do
        if monitor.main then return monitor end
    end
end

-- A newly opened IINA window joins the CR9 monitor's currently visible
-- workspace, keeping the player on the display the user is watching.
omniwm.on("window.open", function(e)
    local cr9 = findMonitor(e, "c49rg9")
    if not cr9 then return end
    for _, workspace in e.workspaces or {} do
        if workspace.monitor == cr9.id and workspace.visible then
            omniwm.dispatch("window", "move-to-workspace", e.id, workspace.name)
            return
        end
    end
end, {
    filter = { bundleId = "com.colliderli.iina" },
    reads = { "workspaces", "monitors", "details" },
})

-- WoW owns a floating, display-filling window on CR9 (workspace 12), or
-- on the built-in display (workspace 2) when CR9 is absent.
local function placeWoW(e, id)
    local target = findMonitor(e, "c49rg9") or mainMonitor(e)
    if not target then return end
    local workspace = "2"
    if target.name and string.find(string.lower(target.name), "c49rg9", 1, true) then
        workspace = "12"
    end
    if target.frame then
        omniwm.dispatch("window", "set-floating-frame", id, {
            x = target.frame.x,
            y = target.frame.y,
            width = target.frame.width,
            height = target.frame.height,
        })
    end
    omniwm.dispatch("window", "move-to-workspace", id, workspace)
end

omniwm.on("window.open", function(e)
    placeWoW(e, e.id)
end, {
    filter = { bundleId = "com.blizzard.worldofwarcraft" },
    reads = { "monitors", "workspaces", "frames", "details" },
})

omniwm.on("app.activated", function(e)
    for _, window in e.windows or {} do
        if window.bundleId == "com.blizzard.worldofwarcraft" then
            placeWoW(e, window.id)
        end
    end
end, {
    filter = { bundleId = "com.blizzard.worldofwarcraft" },
    reads = { "windows", "monitors", "workspaces", "frames", "details" },
})

-- Every window lives in OmniWM's floating layer: normal windows are placed
-- by the zones helper, while dialogs and other non-zone windows stay
-- native floating above their parent instead of being tiled underneath the
-- full-size zone windows (which hid modal dialogs).
local function isExcludedBundle(bundle)
    return bundle ~= nil
        and (string.find(bundle, "omacosy", 1, true) or bundle == "com.barut.OmniWM")
end

local function floatTiledWindows(e)
    for _, w in e.windows or {} do
        if w.mode == "tiling" and w.id and not isExcludedBundle(w.bundleId) then
            omniwm.dispatch("window", "toggle-floating", w.id)
        end
    end
end

omniwm.on("window.open", function(e)
    local id = e.id
    if not id then return end
    for _, w in e.windows or {} do
        if w.id == id then
            if w.mode == "tiling" then
                omniwm.dispatch("window", "toggle-floating", id)
            end
            return
        end
    end
end, { reads = { "windows" } })

-- If a window still lands tiled (for example after a coalesced event or a
-- mode toggle), float it immediately. Only explicit mode:floating=false is
-- acted on, so already-floating dialogs are never toggled back into tiling.
omniwm.on("window.update_state", function(e)
    if not e.id or e.floating then return end
    if isExcludedBundle(e.bundleId) then return end
    omniwm.dispatch("window", "toggle-floating", e.id)
end, { reads = {} })

omniwm.on("config.reloaded", floatTiledWindows, { reads = { "windows" } })

-- Each workspace switch re-runs the zones helper against the now-visible
-- workspace and floats anything still tiled (dialogs included) before the
-- helper restores the zone frames.
omniwm.on("workspace.active", function(e)
    floatTiledWindows(e)
    omniwm.launch({ "/bin/sh", "-c", "exec \"$HOME/.local/bin/omacosy-helper\" zones sync >/dev/null 2>&1" })
end, { reads = { "windows" } })
