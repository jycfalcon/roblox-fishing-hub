-- fishing_hub.lua: the one script to run for Heavyweight Fishing. It replaces farm_loop, hunt_loop and tp_picker.
--   * Per-fish mode, tap a row to cycle:  skip (despawn: unequip rod, re-equip, recast) -> FIGHT (one skill X) -> STOP (loop stops, you fight it)
--   * Fish list = Info.FishingAreaRarity[island] + the weather bosses tied to that island; island = the water tile you stand in (or < > to pick)
--   * TP spawn / TP fish spot / Save spot (saved between runs: claude/hunt_filters.json, claude/hunt_spots.json)
--   * Weather: current weather, islands with secret bosses, timer to the next 5-minute roll (learned per server)
--   * Merchant tracker: Maoshan / Taoist arrive by chat line; the script finds the model, shows where, and TP merchant goes to it
--   * Dashboard card on Discord (claude/webhook.txt, one line): ONE message, edited in place. Updates on triggers + a 5-minute heartbeat.
-- Panel: minimize ("-") keeps everything running, X kills it fully (and posts an OFFLINE card). Log: claude/farm.log, lines tagged [hub].
-- Recon logs: claude/recon/merchant.log (what appeared around a merchant arrival).
local genv = (getgenv and getgenv()) or getfenv()
local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")
local RS = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")
local LP = Players.LocalPlayer

local FILTERS, SPOTS = "claude/hunt_filters.json", "claude/hunt_spots.json"
local HOOK, CARD, ANCHOR = "claude/webhook.txt", "claude/webhook_card.json", "claude/weather_anchor.json"
local CFG = {
    spawn_timeout = 12,
    lock_timeout = 10,
    fight_timeout = 30,
    skill_interval = 0.6,
    cleanup_timeout = 5,
    after_clean = 0.3,
    unequip_gap = 1.0,     -- unequip -> re-equip
    after_equip = 1.0,     -- re-equip -> recast
    clear_wait = 2.5,      -- wait for the fish to clear after the unequip before sending the report ourselves
    max_skips_in_row = 60, -- safety stop
    max_fails_in_row = 5,
    card_min_gap = 10,     -- seconds between card edits (triggers are coalesced)
    card_heartbeat = 60,   -- the card is refreshed at least this often (a card older than ~3 min = script down)
    stall_after = 90,      -- running but no progress for this long = STALLED
    poll_every = 30,       -- bag + quests are read this often
    weather_roll = 300,
}

-- 5x5 water grid (dev guide section 15): row = round(z/1400), column = round(x/1400)
local GRID = {
    [-2] = { [-2] = "Amber Isle", [-1] = "Amber Isle", [0] = "Amber Isle", [1] = "Amber Isle", [2] = "Amber Isle" },
    [-1] = { [-2] = "Mystic Reef Isle", [-1] = "Frost Isle", [0] = "Perch Isle", [1] = "Coconut Isle", [2] = "Coconut Isle" },
    [0]  = { [-2] = "World Angler Isle", [-1] = "Bamboo Isle", [0] = "Beginning Isle", [1] = "Battlefield Isle", [2] = "Mistpeak Isle" },
    [1]  = { [-2] = "Weather Isle", [-1] = "Sovereign Isle", [0] = "Fallout Isle", [1] = "Amber Isle", [2] = "Amber Isle" },
    [2]  = { [-2] = "Amber Isle", [-1] = "Amber Isle", [0] = "Amber Isle", [1] = "Amber Isle", [2] = "Amber Isle" },
}
local ISLANDS = { "Beginning Isle", "Bamboo Isle", "Fallout Isle", "Sovereign Isle", "Perch Isle", "Frost Isle", "Coconut Isle",
                  "Amber Isle", "Battlefield Isle", "Mistpeak Isle", "World Angler Isle", "Weather Isle", "Mystic Reef Isle" }

-- island spawn points (Workspace.Spawnpoint.<island>, dev guide section 13), on land
local SPAWNS = {
    ["Beginning Isle"] = { -201, 11, 36 }, ["Bamboo Isle"] = { -1223, 7, -24 }, ["Fallout Isle"] = { 66, 9, 1181 },
    ["Sovereign Isle"] = { -1276, 9, 1240 }, ["Perch Isle"] = { -62, 12, -1321 }, ["Frost Isle"] = { -1366, 12, -1495 },
    ["Coconut Isle"] = { 1494, 9, -1431 }, ["Amber Isle"] = { 1259, 9, 1401 }, ["Battlefield Isle"] = { 1393, 11, 170 },
    ["Mistpeak Isle"] = { 2660, 9, -87 }, ["World Angler Isle"] = { -2417, 11, -203 }, ["Weather Isle"] = { -2910, 9, 1213 },
    ["Mystic Reef Isle"] = { -2656, 9, -1302 },
}

-- weather bosses per island: { fish, weather } (from the fish descriptions "Can be found during X weather on Y isle")
local WEATHER_BOSS = {
    ["Amber Isle"]       = { { "Draconic Koi", "Blazing Sun" }, { "Sanguine Fish", "Blazing Sun" }, { "Golden Dragonfish", "Blazing Sun" } },
    ["Weather Isle"]     = { { "Flame Fish", "Blazing Sun" }, { "Aquatic Fish", "Rainy" }, { "Thunder Fish", "Thunderstorm" }, { "Wind Fish", "Windy" } },
    ["Coconut Isle"]     = { { "Heavenpiercer Turtle", "Foggy" } },
    ["Mistpeak Isle"]    = { { "Mirage Lanternfish", "Foggy" }, { "Dark Lionfish", "Rainy" } },
    ["Frost Isle"]       = { { "Reborn Puffer Beast", "Snowy" }, { "Frost Kingfish", "Snowy" } },
    ["Bamboo Isle"]      = { { "Crimson Electric Eel", "Thunderstorm" } },
    ["Mystic Reef Isle"] = { { "Colossal Bull Shark", "Thunderstorm" } },
    ["Battlefield Isle"] = { { "Mountain Dragonwhale", "Windy" } },
    ["Perch Isle"]       = { { "Flying Fish Emperor", "Windy" }, { "Flying Fish Empress", "Windy" } },
}

-- fishing spots seen with the spy (the HumanoidRootPart CFrame at the cast); saved ones in hunt_spots.json override these
local DEFAULT_SPOTS = {
    ["Battlefield Isle"] = { 1391.88232, 9.27561855, 292.029449, -0.940948546, -2.53651624e-08, -0.338549614, -2.75322787e-08, 1, 1.59886659e-09, 0.338549614, 1.08254934e-08, -0.940948546 },
    ["Mistpeak Isle"]    = { 2973.93701, 6.7767024, -14.2361231, -0.0854032338, 0, -0.996346474, 0, 1, 0, 0.996346474, 0, -0.0854032338 },
}

-- a second run replaces the first cleanly; the three older scripts are cleaned up too if they are still alive
for _, key in ipairs({ "ClaudeHub", "ClaudeHunt", "ClaudeLoop", "ClaudeTP" }) do
    if genv[key] and genv[key].cleanup then pcall(genv[key].cleanup) end
end
local H = { running = false, conns = {}, phase = "idle", last = "-", weather = "?", stopReason = "not started yet",
            rounds = 0, fought = 0, caught = 0, lost = 0, skipped = 0, targets = 0, fails = 0, skipRow = 0,
            seen = {}, caughtBy = {}, keep = {}, extra = {}, spots = {}, stopOnTarget = true, startedAt = nil, view = nil,
            lastActive = os.clock(), anchor = nil, lastChange = nil, chatBoss = nil,
            merch = { model = nil, name = nil, since = nil, arrivedAt = nil, arrivalUntil = 0 },
            bag = nil, bagSamples = {}, quests = {}, dirty = true, dirtyWhy = "start", lastSend = 0, offline = false }
genv.ClaudeHub = H
H.cleanup = function()
    H.running = false
    H.offline = true
    if H.sendCard then pcall(H.sendCard, "closed") end
    for _, c in ipairs(H.conns) do pcall(function() c:Disconnect() end) end
    H.conns = {}
    if H.gui then pcall(function() H.gui:Destroy() end) end
end

local function stamp() return os.date("%H:%M:%S") end
local function flog(msg) pcall(appendfile, "claude/farm.log", stamp() .. "  [hub] " .. msg .. "\n") end
local function markDirty(why) H.dirty = true; H.dirtyWhy = why end
local function alive() H.lastActive = os.clock() end

-- saved data
local function ensure(p)
    pcall(function()
        if isfolder then
            if not isfolder(p) then makefolder(p) end
        else
            makefolder(p)
        end
    end)
end
ensure("claude"); ensure("claude/recon")
local function loadJson(path)
    local ok, s = pcall(readfile, path)
    if ok and s and s ~= "" then
        local ok2, t = pcall(function() return HttpService:JSONDecode(s) end)
        if ok2 and type(t) == "table" then return t end
    end
    return {}
end
local function saveJson(path, t)
    local ok, err = pcall(function() writefile(path, HttpService:JSONEncode(t)) end)
    if not ok then flog("could not save " .. path .. ": " .. tostring(err)) end
end
H.keep = loadJson(FILTERS)
H.spots = loadJson(SPOTS)
local function spotFor(island) return H.spots[island] or DEFAULT_SPOTS[island] end
local function saveFilters() saveJson(FILTERS, H.keep) end

-- the weather roll grid is per server: the anchor is the time of a change seen on THIS server (game.JobId)
do
    local a = loadJson(ANCHOR)
    if a.job and a.job == game.JobId and tonumber(a.t) then H.anchor = tonumber(a.t); H.lastChange = H.anchor end
end

-- fish data: pool per island
local rarity
do
    local ok, m = pcall(function() return require(RS:WaitForChild("Info", 10):WaitForChild("FishingAreaRarity", 10)) end)
    if ok and type(m) == "table" then rarity = m else flog("could not read FishingAreaRarity: " .. tostring(m)) end
end
local function islandAt(pos)
    local row = GRID[math.floor(pos.Z / 1400 + 0.5)]
    return row and row[math.floor(pos.X / 1400 + 0.5)] or nil
end
local function shortIsle(n) return (tostring(n):gsub(" Isle", "")) end

-- helpers
local function hrp()
    local c = LP.Character
    return c and c:FindFirstChild("HumanoidRootPart")
end
local function attr(n)
    local v = LP:GetAttribute(n)
    if v == nil and LP.Character then v = LP.Character:GetAttribute(n) end
    return v
end
local function holding() return LP.Character and LP.Character:GetAttribute("Holding") end
local function waitFor(cond, timeout)
    local t = os.clock() + timeout
    while os.clock() < t do
        if not H.running then return false, "stopped" end
        if cond() then return true end
        task.wait(0.05)
    end
    return false, "timeout"
end
local function nap(sec) local _, why = waitFor(function() return false end, sec); return why ~= "stopped" end  -- true = finished the pause, false = stopped
local function fmtDur(sec)
    sec = math.max(0, math.floor(sec))
    local h, m, s = math.floor(sec / 3600), math.floor(sec % 3600 / 60), sec % 60
    if h > 0 then return ("%dh %dm"):format(h, m) end
    if m > 0 then return ("%dm %02ds"):format(m, s) end
    return ("%ds"):format(s)
end
local function notify(title, text)
    pcall(function()
        game:GetService("StarterGui"):SetCore("SendNotification", { Title = title, Text = text, Duration = 10 })
    end)
end

-- weather: one place that reacts to a change (attribute signal and popup both call it)
local function nextRoll()
    if not H.anchor then return nil end
    local n = os.time()
    local k = math.max(1, math.ceil((n - H.anchor) / CFG.weather_roll))
    return H.anchor + k * CFG.weather_roll
end
local function setWeather(w)
    w = tostring(w)
    if w == H.weather then return end
    local old = H.weather
    H.weather = w
    if old ~= "?" then  -- the first value read at load is not a change, so it must not set the anchor
        H.anchor = os.time()
        H.lastChange = H.anchor
        saveJson(ANCHOR, { job = game.JobId, t = H.anchor })
    end
    flog(("weather %s -> %s"):format(old, w))
    markDirty("weather")
end
H.weather = tostring(workspace:GetAttribute("Weather") or "?")
H.conns[#H.conns + 1] = workspace:GetAttributeChangedSignal("Weather"):Connect(function()
    setWeather(workspace:GetAttribute("Weather"))
end)
local function bossIslandList()
    local out = {}
    for _, isl in ipairs(ISLANDS) do
        for _, wb in ipairs(WEATHER_BOSS[isl] or {}) do
            if wb[2] == H.weather then out[#out + 1] = shortIsle(isl) .. " (" .. wb[1] .. ")" end
        end
    end
    return out
end
local function bossIslands()
    local out = bossIslandList()
    if #out == 0 then return "none under " .. tostring(H.weather) end
    return table.concat(out, ", ")
end
-- island names only (the panel is narrow); the card shows the fish too
local function bossIslandNames()
    local out, seen = {}, {}
    for _, isl in ipairs(ISLANDS) do
        for _, wb in ipairs(WEATHER_BOSS[isl] or {}) do
            if wb[2] == H.weather and not seen[isl] then seen[isl] = true; out[#out + 1] = shortIsle(isl) end
        end
    end
    if #out == 0 then return "none under " .. tostring(H.weather) end
    return table.concat(out, ", ")
end

-- merchant tracker (Maoshan / Taoist): arrival comes as a chat line; we look for the model in the world
local function mlog(msg) pcall(appendfile, "claude/recon/merchant.log", stamp() .. "  " .. msg .. "\n") end
local function nameIsMerchant(n)
    n = tostring(n):lower()
    return n:find("maoshan", 1, true) or n:find("taoist", 1, true) or n:find("merchant", 1, true)
end
local function modelPos(m)
    local ok, cf = pcall(function() return m:GetPivot() end)
    return ok and cf and cf.Position or nil
end
local function clearMerchant(why)
    local M = H.merch
    if M.model then
        flog(("merchant %s gone (%s)"):format(tostring(M.name), why))
        mlog(("GONE %s (%s) after %s"):format(tostring(M.name), why, M.since and fmtDur(os.time() - M.since) or "?"))
        M.model, M.name, M.since = nil, nil, nil
        markDirty("merchant left")
    end
end
local function setMerchant(model, why)
    local M = H.merch
    if M.model == model then return end
    M.model, M.name, M.since = model, model.Name, os.time()
    local p = modelPos(model)
    flog(("merchant found: %s at %s (%s)"):format(model.Name, p and ("%.0f, %.0f, %.0f"):format(p.X, p.Y, p.Z) or "?", why))
    mlog(("FOUND %s path=%s pos=%s (%s)"):format(model.Name, model:GetFullName(), p and tostring(p) or "?", why))
    H.conns[#H.conns + 1] = model.AncestryChanged:Connect(function()
        if M.model == model and not model:IsDescendantOf(workspace) then clearMerchant("removed") end
    end)
    notify("Merchant here", model.Name .. (p and (" at " .. math.floor(p.X) .. ", " .. math.floor(p.Z)) or ""))
    markDirty("merchant arrived")
end
local function scanForMerchant(why)
    local n, found = 0, nil
    for _, inst in ipairs(workspace:GetDescendants()) do
        n = n + 1
        if n % 3000 == 0 then task.wait() end
        if inst:IsA("Model") and nameIsMerchant(inst.Name) and not Players:GetPlayerFromCharacter(inst) then found = inst; break end
    end
    if found then setMerchant(found, "scan: " .. why) else mlog("scan found nothing (" .. why .. ", " .. n .. " instances)") end
    return found
end
H.conns[#H.conns + 1] = workspace.DescendantAdded:Connect(function(inst)
    if not inst:IsA("Model") then return end
    local M = H.merch
    if nameIsMerchant(inst.Name) and not Players:GetPlayerFromCharacter(inst) then
        task.defer(function() if not M.model then setMerchant(inst, "added to workspace") end end)
    elseif os.clock() < M.arrivalUntil then
        -- recon: everything new right after an arrival message
        task.defer(function()
            local p = modelPos(inst)
            mlog(("new model after arrival: %s pos=%s"):format(inst:GetFullName(), p and tostring(p) or "?"))
        end)
    end
end)

-- signals from the server's events
local sig = {}
local function resetSig() sig = { spawn = false, lock = false, ended = nil, clean = false, fish = nil, caughtName = nil } end
resetSig()
local Events = RS:WaitForChild("Events", 10)
local function on(name, fn)
    local r = Events and Events:FindFirstChild(name)
    if r then
        H.conns[#H.conns + 1] = r.OnClientEvent:Connect(function(...)
            local ok, err = pcall(fn, ...)
            if not ok then flog("handler error in " .. name .. ": " .. tostring(err)) end
        end)
    else
        flog("MISSING event " .. name)
    end
end
on("FishingMinigame", function(a, b)
    if type(a) == "table" then
        sig.spawn = true
        sig.fish = a.FishName
    elseif a == "SessionEnd" then
        sig.ended = (b == true) and "caught" or "failed"
    end
end)
on("ReadyTimeFX", function(a) if a == "LOCK" then sig.lock = true end end)
on("ReplicateFishCaught", function(plr, name)
    if plr == LP then sig.caughtName = name end
end)
on("CleanUp", function() sig.clean = true end)
on("Notification", function(msg)
    if type(msg) ~= "string" then return end
    local w = msg:match("weather has been changed to (.-)!")
    if w then setWeather(w) end
end)
on("NotifyRobloxChat", function(msg)
    if type(msg) ~= "string" then return end
    local low = msg:lower()
    if low:find("secret bosses have spawned", 1, true) then
        H.chatBoss = { text = msg, at = os.time() }
        markDirty("boss announcement")
    elseif low:find("secret bosses have been despawned", 1, true) or low:find("despawned", 1, true) then
        H.chatBoss = nil
        markDirty("boss despawn")
    end
    local who = msg:match("^(.-) has just arrived")
    if who or nameIsMerchant(msg) then
        local M = H.merch
        M.arrivedAt = os.time()
        M.arrivalUntil = os.clock() + 25
        flog("merchant message: " .. msg)
        mlog("CHAT: " .. msg)
        task.spawn(function()
            task.wait(3)
            if not M.model then scanForMerchant("3s after arrival") end
            task.wait(22)
            if not M.model then
                scanForMerchant("25s after arrival")
                if not M.model then flog("merchant arrived but no model found (maybe far away / not streamed in)") end
            end
        end)
        markDirty("merchant message")
    end
end)

-- game readers: bag and daily quests come from the game's own UI text
local function readBag()
    local ok, txt = pcall(function() return LP.PlayerGui.MainGui.Main.Inventory.Main.Limit.Text end)
    if not ok then return nil end
    local a, b = tostring(txt):gsub(",", ""):match("(%d+)%s*/%s*(%d+)")
    if a then return { n = tonumber(a), cap = tonumber(b) } end
    return nil
end
local function readQuests()
    local out = {}
    pcall(function()
        local q = LP.PlayerGui.MainGui.Menu.Quest.Menu.Daily_Quest
        for _, row in ipairs(q:GetChildren()) do
            local qq = row:FindFirstChild("Quest")
            local st = qq and qq:FindFirstChild("Stats")
            local ti = qq and qq:FindFirstChild("Title")
            if st and ti and row.Name ~= "Template" then
                local a, b = tostring(st.Text):gsub(",", ""):match("([%d%.]+)%s*/%s*([%d%.]+)")
                if a then out[#out + 1] = { title = tostring(ti.Text), a = tonumber(a), b = tonumber(b) } end
            end
        end
    end)
    table.sort(out, function(x, y) return x.title < y.title end)
    return out
end
local function pollGame()
    local bag = readBag()
    if bag then
        local oldPct = H.bag and (H.bag.n / H.bag.cap) or 0
        -- samples for the "full in" estimate; a drop (selling) resets them
        local s = H.bagSamples
        if #s > 0 and bag.n < s[#s].n then H.bagSamples = {}; s = H.bagSamples end
        s[#s + 1] = { t = os.time(), n = bag.n }
        while #s > 0 and os.time() - s[1].t > 1200 do table.remove(s, 1) end
        H.bag = bag
        local pct = bag.n / bag.cap
        for _, th in ipairs({ 0.5, 0.8, 0.9, 0.95, 1.0 }) do
            if (oldPct < th) ~= (pct < th) then markDirty("bag " .. math.floor(th * 100) .. "%") end
        end
    end
    local q = readQuests()
    local doneNow = 0
    for _, r in ipairs(q) do if r.a >= r.b then doneNow = doneNow + 1 end end
    local doneBefore = 0
    for _, r in ipairs(H.quests) do if r.a >= r.b then doneBefore = doneBefore + 1 end end
    if #q > 0 and doneNow ~= doneBefore then markDirty("quest done") end
    H.quests = q
end
local function bagEta()
    local s, bag = H.bagSamples, H.bag
    if not bag or #s < 2 then return nil end
    local span = s[#s].t - s[1].t
    local gain = s[#s].n - s[1].n
    if span < 120 or gain <= 0 then return nil end
    return (bag.cap - bag.n) / (gain / span)
end

-- despawn the current fish: unequip, make sure it cleared, wait, re-equip
local function toggleRod()
    task.spawn(function()
        local TH = Events and Events:FindFirstChild("ToggleHotbar")
        if TH then pcall(function() TH:InvokeServer("1", nil) end) end
    end)
end
local function ensureEquipped()
    if holding() == "1" then return true end
    flog("rod not held (Holding=" .. tostring(holding()) .. "), equipping")
    toggleRod()
    if not waitFor(function() return holding() == "1" end, 3) then return false end
    return nap(CFG.after_equip)  -- a cast right after the equip can be ignored
end
local function despawn(fishName)
    local FM = Events and Events:FindFirstChild("FishingMinigame")
    local guid = attr("FishID")
    local t0 = os.clock()
    local pre = ("FishID=%s Minigame=%s Fishing=%s"):format(tostring(guid), tostring(attr("Minigame")), tostring(attr("Fishing")))
    toggleRod()
    local unequipped = waitFor(function() return holding() ~= "1" end, 3)
    local cleared = waitFor(function() return sig.clean or attr("FishID") == nil or attr("Minigame") == false end, CFG.clear_wait)
    local sent = false
    if not cleared and guid and FM then
        pcall(function() FM:FireServer(false, guid, "Unequip") end)
        sent = true
        cleared = waitFor(function() return sig.clean or attr("FishID") == nil or attr("Minigame") == false end, 2)
    end
    flog(("despawn %s: before[%s] unequipped=%s cleared=%s ownReport=%s cleanUp=%s after[FishID=%s Minigame=%s] %.1fs"):format(
        tostring(fishName), pre, tostring(unequipped), tostring(cleared), tostring(sent), tostring(sig.clean),
        tostring(attr("FishID")), tostring(attr("Minigame")), os.clock() - t0))
    if not nap(CFG.unequip_gap) then return "stopped" end
    toggleRod()
    local equipped = waitFor(function() return holding() == "1" end, 3)
    flog(("re-equip: Holding=%s %s"):format(tostring(holding()), equipped and "ok" or "NOT held"))
    if not equipped and not H.running then return "stopped" end
    if not nap(CFG.after_equip) then return "stopped" end
    return equipped and "ok" or "noequip"
end

local curIsland  -- the water tile you are standing in

-- one round: cast, read the fish, then fight / despawn / hand over
local function round()
    local Fishing = Events and Events:FindFirstChild("Fishing")
    local UseSkill = Events and Events:FindFirstChild("UseSkill")
    if not (Fishing and UseSkill) then return "error", "remotes not found" end
    if H.hold then  -- the ticket quest needs us elsewhere for a moment
        H.paused = true
        H.phase = "paused (ticket quest)"
        waitFor(function() return not H.hold end, 180)
        H.paused = false
        if not H.running then return "stopped" end
    end
    if not ensureEquipped() then return H.running and "noequip" or "stopped" end
    local r = hrp()
    if not r then return "error", "no character" end
    resetSig()
    alive()
    local t0 = os.clock()
    H.phase = "cast"
    local ok, err = pcall(function() Fishing:FireServer(r.CFrame) end)
    if not ok then return "error", "cast failed: " .. tostring(err) end

    H.phase = "waiting for fish"
    local got, why = waitFor(function() return sig.spawn end, CFG.spawn_timeout)
    if not got then return why == "stopped" and "stopped" or "nospawn" end
    alive()
    local fish = sig.fish or "?"
    H.last = fish
    H.seen[fish] = (H.seen[fish] or 0) + 1
    H.rounds = H.rounds + 1
    if H.keep[fish] == nil then
        H.keep[fish] = "skip"
        H.extra[curIsland or "?"] = H.extra[curIsland or "?"] or {}
        H.extra[curIsland or "?"][fish] = true
        saveFilters()
        flog("NEW fish not in the list: " .. fish .. " (added, skip by default)")
        if H.refreshList then H.refreshList() end
    end
    local mode = H.keep[fish]
    local tSpawn = os.clock() - t0

    if mode == "skip" then
        H.phase = "skipping " .. fish
        H.skipped = H.skipped + 1
        H.skipRow = H.skipRow + 1
        local res = despawn(fish)
        alive()
        flog(("round %d: SKIP %s (spawn after %.1fs, round %.1fs)"):format(H.rounds, fish, tSpawn, os.clock() - t0))
        return res
    end

    H.skipRow = 0
    if mode == "stop" then
        H.phase = "TARGET: " .. fish
        H.targets = H.targets + 1
        flog(("round %d: TARGET %s appeared (mode STOP), loop stops, fish stays alive for you"):format(H.rounds, fish))
        notify("Hunt: target!", fish .. " spawned, fight it yourself")
        return "handover", fish
    end

    -- FIGHT: one skill, same as the old farm loop
    H.fought = H.fought + 1
    H.phase = "fighting " .. fish
    got, why = waitFor(function() return sig.lock end, CFG.lock_timeout)
    if not got and why == "stopped" then return "stopped" end
    H.phase = "fighting " .. fish
    local nextPress = 0
    got, why = waitFor(function()
        if os.clock() >= nextPress then
            pcall(function() UseSkill:FireServer("X") end)
            nextPress = os.clock() + CFG.skill_interval
        end
        return sig.ended ~= nil
    end, CFG.fight_timeout)
    if not got then return why == "stopped" and "stopped" or "nokill" end
    if sig.ended == "caught" then
        H.caught = H.caught + 1
        local nm = sig.caughtName or fish
        H.caughtBy[nm] = (H.caughtBy[nm] or 0) + 1
    else
        H.lost = H.lost + 1
    end
    H.phase = "clean-up"
    waitFor(function() return sig.clean end, CFG.cleanup_timeout)
    nap(CFG.after_clean + math.random() * 0.4)
    alive()
    flog(("round %d: FIGHT %s -> %s in %.1fs"):format(H.rounds, sig.caughtName or fish, tostring(sig.ended), os.clock() - t0))
    return "target"
end

-- ticket quest: hand in the finished "Hard Ticket Quest" and start the next one (Ticket Quest Giver, Beginning Isle)
-- calls seen with the spy 2026-11-30: ChooseDialogueOption("Ticket Quest Giver", 1, "Quest", {npc})  = talk / hand in
--                                    ChooseDialogueOption("Ticket Quest Giver", 2, "HardAcceptQuest", {npc, "Ticket Quest"}) = take the Hard quest
-- state lives in ReplicatedStorage.Data.<UserId>: Quest.Main.<quest>.<n> = progress, .Objective.<n> = "text,target,type",
-- TicketQuestCooldown = server time when the next quest may start (20 min after an accept), Ticket = ticket count, DayCycle = daily reset base
local TKFILE = "claude/ticket_state.json"
local TK = { auto = false, needTp = false, ok = 0, day = 0, fails = 0, busy = false, msg = "idle", nextTry = 0, snap = nil }
H.ticket = TK
do
    local s = loadJson(TKFILE)
    TK.auto = s.auto == true
    TK.needTp = s.needTp == true
    TK.ok, TK.day = tonumber(s.ok) or 0, tonumber(s.day) or 0
end
local function saveTk() saveJson(TKFILE, { auto = TK.auto, needTp = TK.needTp, ok = TK.ok, day = TK.day }) end
local function dataRoot()
    local d = RS:FindFirstChild("Data")
    return d and d:FindFirstChild(tostring(LP.UserId))
end
local function dayCycle()
    local r = dataRoot()
    local v = r and r:FindFirstChild("DayCycle")
    return v and tonumber(v.Value) or nil
end
local function readTicket()
    local root = dataRoot()
    if not root then return nil end
    local main = root:FindFirstChild("Quest") and root.Quest:FindFirstChild("Main")
    local folder
    if main then
        for _, c in ipairs(main:GetChildren()) do
            if c:IsA("Folder") and c.Name:lower():find("ticket quest", 1, true) then folder = c; break end
        end
    end
    local cd = root:FindFirstChild("TicketQuestCooldown")
    local left = (cd and cd:IsA("ValueBase")) and ((tonumber(cd.Value) or 0) - workspace:GetServerTimeNow()) or 0
    local tk = root:FindFirstChild("Ticket")
    local st = { folder = folder, name = folder and folder.Name, cooldownLeft = math.max(0, left), tickets = tk and tk.Value or nil, items = {}, complete = false }
    if folder then
        local obj = folder:FindFirstChild("Objective")
        if obj then
            for _, o in ipairs(obj:GetChildren()) do
                if o:IsA("StringValue") then
                    local text, target, typ = tostring(o.Value):match("^(.-),([%d%.]+),([^,]*)")  -- extra trailing fields (e.g. ",1500000") are allowed
                    local pv = folder:FindFirstChild(o.Name)
                    st.items[#st.items + 1] = { idx = tonumber(o.Name) or 0, text = text or tostring(o.Value), target = tonumber(target) or math.huge,
                                               type = typ or "?", prog = (pv and pv:IsA("ValueBase") and tonumber(pv.Value)) or 0 }
                end
            end
            table.sort(st.items, function(a, b) return a.idx < b.idx end)
        end
        local all = #st.items > 0
        for _, it in ipairs(st.items) do if it.prog < it.target then all = false end end
        st.complete = all
    end
    return st
end
local function tkNpc()
    local f = workspace:FindFirstChild("NPC")
    f = f and f:FindFirstChild("Function")
    return f and f:FindFirstChild("Ticket Quest Giver")
end
local function tkTalk(opt, kind, extra)
    local CDO = Events and Events:FindFirstChild("ChooseDialogueOption")
    local npc = tkNpc()
    if not (CDO and npc) then flog("ticket: remote or NPC missing"); return false end
    local tbl = { npc }
    if extra then tbl[2] = extra end
    local ok = pcall(function() CDO:FireServer("Ticket Quest Giver", opt, kind, tbl) end)
    flog(("ticket: ChooseDialogueOption(Ticket Quest Giver, %d, %s%s) ok=%s"):format(opt, kind, extra and (", " .. extra) or "", tostring(ok)))
    return ok
end
local function pollUntil(cond, timeout)
    local t = os.clock() + timeout
    while os.clock() < t do
        if H.offline then return false end
        if cond() then return true end
        task.wait(0.25)
    end
    return false
end
-- run fn near the NPC when the server needs us there (needTp): the hunt pauses between rounds, we hop over and back
local function viaNpc(fn)
    if not TK.needTp then return fn() end
    local r = hrp()
    local npc = tkNpc()
    if not (r and npc) then return fn() end
    local wasRunning = H.running
    H.hold = true
    if wasRunning then pollUntil(function() return H.paused or not H.running end, 45) end
    local back = r.CFrame
    r.CFrame = CFrame.new(npc:GetPivot().Position + Vector3.new(0, 3, 5))
    r.AssemblyLinearVelocity = Vector3.zero
    task.wait(1.0)
    local res = fn()
    task.wait(0.5)
    r.CFrame = back
    r.AssemblyLinearVelocity = Vector3.zero
    H.hold = false
    return res
end
local function todayCount()
    local dc = dayCycle()
    if dc and dc ~= TK.day then return 0 end
    return TK.ok
end
local function ticketCycle(manual)
    if TK.busy then return end
    TK.busy = true
    local good, err = pcall(function()
        local s = readTicket()
        if not s then TK.msg = "no player data"; return end
        if s.folder and not s.complete then
            local it = s.items[1]
            TK.msg = it and ("not complete yet (%s/%s)"):format(tostring(math.floor(it.prog)), it.target == math.huge and "?" or tostring(math.floor(it.target))) or "quest has no objective data"
            return
        end
        -- 1. hand in (a finished quest only)
        if s.folder then
            TK.msg = "handing in"
            local before = s.tickets
            local function handedIn()
                local n = readTicket()
                return n and ((not n.folder) or (not n.complete) or (before and n.tickets and n.tickets > before))
            end
            local function attempt() tkTalk(1, "Quest"); return pollUntil(handedIn, 6) end
            local done = viaNpc(attempt)
            if not done and not TK.needTp then
                flog("ticket: the call from far away changed nothing, switching to TP mode and retrying once")
                TK.needTp = true; saveTk()
                done = viaNpc(attempt)
            end
            local n = readTicket()
            flog(("ticket: hand-in %s | tickets %s -> %s | quest folder %s"):format(done and "worked" or "NO EFFECT", tostring(before), tostring(n and n.tickets),
                n and (n.folder and "still there" or "gone") or "?"))
            if not done then TK.fails = TK.fails + 1; TK.msg = "hand-in had no effect"; return end
            markDirty("ticket handed in")
        end
        -- 2. wait out the cooldown (it runs 20 min from the last accept)
        while true do
            local n = readTicket()
            if not n or n.cooldownLeft <= 0 or H.offline then break end
            TK.msg = "cooldown " .. fmtDur(n.cooldownLeft)
            task.wait(1)
        end
        if H.offline then return end
        -- 3. take the next Hard quest: open the quest list, then pick Hard
        TK.msg = "starting the next quest"
        local function accept()
            tkTalk(1, "Quest")
            task.wait(1.5)
            tkTalk(2, "HardAcceptQuest", "Ticket Quest")
            return pollUntil(function()
                local n = readTicket()
                return n and n.folder and #n.items > 0 and not n.complete
            end, 8)
        end
        local started = viaNpc(accept)
        if not started and not TK.needTp then
            flog("ticket: accept from far away changed nothing, switching to TP mode and retrying once")
            TK.needTp = true; saveTk()
            started = viaNpc(accept)
        end
        local n = readTicket()
        local it = n and n.items and n.items[1]
        flog(("ticket: accept %s | now %s | cooldown %s"):format(started and "worked" or "NO EFFECT",
            it and (it.text .. " " .. tostring(math.floor(it.prog)) .. "/" .. tostring(it.target)) or "no quest", n and fmtDur(n.cooldownLeft) or "?"))
        if started then
            local dc = dayCycle() or 0
            if dc ~= TK.day then TK.day = dc; TK.ok = 0 end
            TK.ok = TK.ok + 1
            TK.fails = 0
            TK.msg = "started: " .. (it and it.text or "?")
            saveTk()
            markDirty("ticket started")
        else
            TK.fails = TK.fails + 1
            TK.msg = "accept had no effect"
        end
    end)
    if not good then TK.msg = "error: " .. tostring(err); TK.fails = TK.fails + 1; flog("ticket error: " .. tostring(err)) end
    H.hold = false
    TK.busy = false
    TK.nextTry = os.clock() + 60
    if TK.fails >= 2 and TK.auto then
        TK.auto = false; saveTk()
        flog("ticket: auto switched OFF after 2 failures in a row")
        markDirty("ticket auto off")
    end
end
local function ticketShort()
    local s = TK.snap
    if TK.busy then return TK.msg end
    if not s then return "no data" end
    if s.folder and s.items[1] then
        local it = s.items[1]
        return ("%s %s/%s%s"):format(it.text, tostring(math.floor(it.prog)), it.target == math.huge and "?" or tostring(math.floor(it.target)),
            s.cooldownLeft > 0 and ("  cd " .. fmtDur(s.cooldownLeft)) or "")
    end
    return "none active" .. (s.cooldownLeft > 0 and ("  cd " .. fmtDur(s.cooldownLeft)) or "")
end
local function ticketField()
    local s = readTicket()
    if not s then return "no player data" end
    local lines = {}
    if s.folder and #s.items > 0 then
        for _, it in ipairs(s.items) do
            lines[#lines + 1] = ("**%s** %s/%s"):format(it.text, tostring(math.floor(it.prog)), it.target == math.huge and "?" or tostring(math.floor(it.target)))
        end
        if s.complete then lines[#lines + 1] = "complete — waiting to hand in" end
    else
        lines[#lines + 1] = "no active ticket quest"
    end
    if s.cooldownLeft > 0 then
        local at = os.time() + math.floor(s.cooldownLeft)
        lines[#lines + 1] = ("next quest allowed <t:%d:T> (<t:%d:R>)"):format(at, at)
    end
    lines[#lines + 1] = ("tickets %s · auto %s · done today %d"):format(tostring(s.tickets or "?"), TK.auto and "ON" or "OFF", todayCount())
    if TK.msg ~= "idle" then lines[#lines + 1] = TK.msg end
    return table.concat(lines, "\n")
end

-- the Discord dashboard card: one message, edited in place
local function bar(pct, n)
    n = n or 10
    local f = math.max(0, math.min(n, math.floor(pct * n + 0.5)))
    return string.rep("▰", f) .. string.rep("▱", n - f)
end
local function trunc(s, n) s = tostring(s); if #s > n then return s:sub(1, n - 3) .. "..." end return s end
local function activityText()
    local where = tostring(curIsland or "open water")
    local r, sp = hrp(), curIsland and spotFor(curIsland)
    local atSpot = false
    if r and sp then
        local dx, dz = r.Position.X - sp[1], r.Position.Z - sp[3]
        atSpot = (dx * dx + dz * dz) < 60 * 60
    end
    if H.running then
        return ("%s · %s%s"):format(H.phase, where, atSpot and " (at fishing spot)" or "")
    end
    local rod = holding() == "1" and "rod out" or "rod put away"
    return ("Idle · %s · %s"):format(where, rod)
end
local function status()
    if H.offline then return "⚫ OFFLINE", "Script was closed.", 0x555555 end
    if H.running and os.clock() - H.lastActive > CFG.stall_after then
        return "🔴 STALLED", ("No progress for %s (last phase: %s)"):format(fmtDur(os.clock() - H.lastActive), H.phase), 0xE74C3C
    end
    if H.running then return "🟢 RUNNING", activityText(), 0x2ECC71 end
    if H.phase:sub(1, 6) == "TARGET" then return "🟠 TARGET FOUND", H.phase:gsub("^TARGET: ", "") .. " is alive — fight it yourself.", 0xE67E22 end
    return "🔵 IDLE", activityText() .. " · last stop: " .. tostring(H.stopReason), 0x3498DB
end
local function buildCard()
    local title, desc, color = status()
    local fields = {}
    -- weather + roll timer
    local nr = nextRoll()
    local wv = ("**%s**\nBoss islands: %s"):format(H.weather, bossIslands())
    if H.chatBoss then wv = wv .. "\nServer said: " .. trunc(H.chatBoss.text, 150) end
    if nr then
        wv = wv .. ("\nNext roll <t:%d:T> (<t:%d:R>), weather may stay"):format(nr, nr)
    else
        wv = wv .. "\nNext roll: learning, starts after the next change"
    end
    if H.lastChange then wv = wv .. ("\nLast change <t:%d:T> (<t:%d:R>)"):format(H.lastChange, H.lastChange) end
    fields[#fields + 1] = { name = "Weather", value = trunc(wv, 1000), inline = false }
    -- session
    local up = H.startedAt and fmtDur(os.clock() - H.startedAt) or "-"
    local rate = ""
    if H.startedAt and os.clock() - H.startedAt > 120 and H.rounds > 0 then
        rate = ("\n%d spawns/h"):format(math.floor(H.rounds / ((os.clock() - H.startedAt) / 3600)))
    end
    local cl = {}
    for n, c in pairs(H.caughtBy) do cl[#cl + 1] = { n = n, c = c } end
    table.sort(cl, function(a, b) return a.c > b.c end)
    local ct = {}
    for i = 1, math.min(4, #cl) do ct[#ct + 1] = ("%s ×%d"):format(cl[i].n, cl[i].c) end
    fields[#fields + 1] = { name = "Session", value = trunc(("up %s\nspawns %d · skipped %d\nfights %d (caught %d, lost %d)\nSTOP targets spotted %d%s%s"):format(
        up, H.rounds, H.skipped, H.caught + H.lost, H.caught, H.lost, H.targets, rate,
        #ct > 0 and ("\ncaught: " .. table.concat(ct, ", ")) or ""), 1000), inline = true }
    -- bag
    local bagText = "unknown"
    if H.bag then
        local pct = H.bag.n / H.bag.cap
        bagText = ("%d/%d (%d%%)\n%s"):format(H.bag.n, H.bag.cap, math.floor(pct * 100), bar(pct))
        local eta = bagEta()
        if pct >= 1 then bagText = bagText .. "\n**FULL — sell**"
        elseif eta then bagText = bagText .. "\nfull in ~" .. fmtDur(eta) end
    end
    fields[#fields + 1] = { name = "Bag", value = bagText, inline = true }
    -- merchant
    local M = H.merch
    local mv = "none"
    if M.model and M.model:IsDescendantOf(workspace) then
        local p = modelPos(M.model)
        local since = M.since or os.time()
        mv = ("**%s** is here since <t:%d:T> (<t:%d:R>)%s"):format(tostring(M.name), since, since,
            p and (" near " .. tostring(islandAt(p) or "open water")) or "")
    elseif M.arrivedAt and os.time() - M.arrivedAt < 600 then
        mv = ("arrived <t:%d:T> (<t:%d:R>) but not located"):format(M.arrivedAt, M.arrivedAt)
    end
    fields[#fields + 1] = { name = "Merchant", value = mv, inline = true }
    -- filter
    -- only the fish of the island you are on (the saved filter also holds every island you browsed)
    local isl = curIsland
    local names = {}
    if isl then
        for n in pairs((rarity and rarity[isl]) or {}) do names[n] = true end
        for _, wb in ipairs(WEATHER_BOSS[isl] or {}) do names[wb[1]] = true end
        for n in pairs(H.extra[isl] or {}) do names[n] = true end
    end
    local f, st, sk = {}, {}, 0
    for n in pairs(names) do
        local v = H.keep[n]
        if v == "fight" then f[#f + 1] = n elseif v == "stop" then st[#st + 1] = n else sk = sk + 1 end
    end
    table.sort(f); table.sort(st)
    local fv = ("FIGHT: %s\nSTOP: %s\nskip: %d fish"):format(#f > 0 and trunc(table.concat(f, ", "), 300) or "-",
        #st > 0 and trunc(table.concat(st, ", "), 300) or "-", sk)
    fields[#fields + 1] = { name = "Filter · " .. tostring(isl or "open water"), value = trunc(fv, 1000), inline = false }
    -- ticket quest
    fields[#fields + 1] = { name = "Ticket quest", value = trunc(ticketField(), 1000), inline = false }
    -- daily quests
    local ql, done = {}, 0
    for _, r in ipairs(H.quests) do
        local ok = r.a >= r.b
        if ok then done = done + 1 end
        ql[#ql + 1] = ("%s %s  %d/%d"):format(ok and "✅" or "⬜", trunc(r.title, 40), math.floor(r.a), math.floor(r.b))
    end
    local qv = #ql > 0 and table.concat(ql, "\n") or "not readable"
    if #ql > 0 and done == #ql then qv = qv .. "\n**All dailies done — reset time**" end
    local dc = dayCycle()
    if dc then qv = qv .. ("\nnatural reset <t:%d:T> (<t:%d:R>)"):format(dc + 86400, dc + 86400) end
    fields[#fields + 1] = { name = ("Daily quests (%d/%d)"):format(done, #ql), value = trunc(qv, 1000), inline = false }
    return {
        username = "Fishing Hub",
        embeds = { {
            title = title,
            description = trunc(desc, 400),
            color = color,
            fields = fields,
            footer = { text = "updated on events + every minute · a card older than 3 min means the script is down" },
            timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
        } },
    }
end

local cardSending = false
local function sendCard(why)
    if cardSending then return false, "busy" end
    local okf, url = pcall(readfile, HOOK)
    if not okf or not url or url:gsub("%s", "") == "" then return false, "no claude/webhook.txt" end
    url = url:gsub("%s", "")
    local req = request or http_request or (syn and syn.request)
    if not req then return false, "no request function" end
    cardSending = true
    local okb, body = pcall(function() return HttpService:JSONEncode(buildCard()) end)
    if not okb then cardSending = false; flog("card build failed: " .. tostring(body)); return false, "build failed" end
    local saved = loadJson(CARD)
    local tail = url:sub(-12)
    local id = (saved.tail == tail) and saved.id or nil
    local function call(method, u)
        local ok, res = pcall(req, { Url = u, Method = method, Headers = { ["Content-Type"] = "application/json", ["User-Agent"] = "claude-fishing-hub/1.0" }, Body = body })
        if not ok then return nil, tostring(res) end
        return res
    end
    local res, err, how
    if id then
        how = "edit"
        res, err = call("PATCH", url .. "/messages/" .. id)
        local code = res and (res.StatusCode or res.Status)
        if code == 404 then id = nil; res = nil end  -- the card was deleted: post a new one
    end
    if not id then
        how = "post"
        res, err = call("POST", url .. "?wait=true")
        local code = res and (res.StatusCode or res.Status)
        if res and (code == 200 or code == 204) then
            local okj, j = pcall(function() return HttpService:JSONDecode(res.Body) end)
            if okj and j and j.id then saveJson(CARD, { id = j.id, tail = tail }) end
        end
    end
    cardSending = false
    local code = res and (res.StatusCode or res.Status)
    local good = res and (code == 200 or code == 204)
    H.lastSend = os.clock()
    H.dirty = false
    flog(("card %s (%s): %s"):format(how or "?", tostring(why), good and "ok" or ("FAILED " .. tostring(code or err))))
    return good, good and "ok" or tostring(code or err)
end
H.sendCard = sendCard

-- UI
local function guiParent()
    local ok, g = pcall(function() return gethui and gethui() end)
    if ok and g then return g end
    local ok2, cg = pcall(function() return game:GetService("CoreGui") end)
    if ok2 and cg then return cg end
    return LP:WaitForChild("PlayerGui")
end
local parent = guiParent()
local oldGui = parent:FindFirstChild("ClaudeHub")
if oldGui then oldGui:Destroy() end
local gui = Instance.new("ScreenGui")
gui.Name = "ClaudeHub"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.Parent = parent
H.gui = gui

local frame = Instance.new("Frame")
frame.Size = UDim2.new(0, 300, 0, 512)
frame.Position = UDim2.new(0.5, -150, 0, 40)
frame.BackgroundColor3 = Color3.fromRGB(24, 26, 32)
frame.BorderSizePixel = 0
frame.Parent = gui
Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 8)

local function label(y, h, color, font, size)
    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, -16, 0, h)
    l.Position = UDim2.new(0, 8, 0, y)
    l.BackgroundTransparency = 1
    l.TextColor3 = color
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.TextYAlignment = Enum.TextYAlignment.Top
    l.Font = font
    l.TextSize = size
    l.TextWrapped = true
    l.Parent = frame
    return l
end
local function mk(text, color, x, y, w, h, onClick)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(0, w, 0, h)
    b.Position = UDim2.new(0, x, 0, y)
    b.BackgroundColor3 = color
    b.Text = text
    b.TextColor3 = Color3.new(1, 1, 1)
    b.Font = Enum.Font.Gotham
    b.TextSize = 13
    b.Parent = frame
    Instance.new("UICorner", b).CornerRadius = UDim.new(0, 5)
    b.Activated:Connect(onClick)
    return b
end

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, 0, 0, 30)
title.BackgroundColor3 = Color3.fromRGB(40, 44, 54)
title.BorderSizePixel = 0
title.Text = "  Claude Fishing Hub   (drag me)"
title.TextColor3 = Color3.fromRGB(235, 235, 240)
title.TextXAlignment = Enum.TextXAlignment.Left
title.Font = Enum.Font.GothamBold
title.TextSize = 14
title.Parent = frame
Instance.new("UICorner", title).CornerRadius = UDim.new(0, 8)

do -- drag
    local dragging, startPos, startInput
    H.conns[#H.conns + 1] = title.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
            dragging, startPos, startInput = true, frame.Position, i.Position
        end
    end)
    H.conns[#H.conns + 1] = UIS.InputChanged:Connect(function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
            local d = i.Position - startInput
            frame.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
        end
    end)
    H.conns[#H.conns + 1] = UIS.InputEnded:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then dragging = false end
    end)
end

local close = Instance.new("TextButton")
close.Size = UDim2.new(0, 26, 0, 22)
close.Position = UDim2.new(1, -32, 0, 4)
close.BackgroundColor3 = Color3.fromRGB(170, 60, 60)
close.Text = "X"
close.TextColor3 = Color3.new(1, 1, 1)
close.Font = Enum.Font.GothamBold
close.TextSize = 13
close.Parent = frame
Instance.new("UICorner", close).CornerRadius = UDim.new(0, 5)
close.Activated:Connect(function() H.cleanup() end)

local mini = Instance.new("TextButton")
mini.Size = UDim2.new(0, 26, 0, 22)
mini.Position = UDim2.new(1, -62, 0, 4)
mini.BackgroundColor3 = Color3.fromRGB(90, 100, 120)
mini.Text = "-"
mini.TextColor3 = Color3.new(1, 1, 1)
mini.Font = Enum.Font.GothamBold
mini.TextSize = 16
mini.Parent = frame
Instance.new("UICorner", mini).CornerRadius = UDim.new(0, 5)
local hud = Instance.new("TextButton")
hud.Name = "Hud"
hud.Size = UDim2.new(0, 54, 0, 42)
hud.Position = UDim2.new(0, 10, 0, 90 + 1 * 50)  -- slot 1 (the loader is slot 0)
hud.BackgroundColor3 = Color3.fromRGB(40, 44, 54)
hud.Text = "><>\nhub"
hud.TextColor3 = Color3.fromRGB(120, 200, 255)
hud.Font = Enum.Font.GothamBold
hud.TextSize = 12
hud.Visible = false
hud.Parent = gui
Instance.new("UICorner", hud).CornerRadius = UDim.new(0, 10)
mini.Activated:Connect(function() frame.Visible = false; hud.Visible = true end)
hud.Activated:Connect(function() frame.Visible = true; hud.Visible = false end)

local info = label(34, 98, Color3.fromRGB(110, 220, 140), Enum.Font.Gotham, 12)
local hint = label(134, 16, Color3.fromRGB(190, 195, 205), Enum.Font.Gotham, 11)
hint.Text = "tap a fish: skip -> FIGHT -> STOP (you fight it)"

local list = Instance.new("ScrollingFrame")
list.Size = UDim2.new(1, -16, 0, 104)
list.Position = UDim2.new(0, 8, 0, 152)
list.BackgroundColor3 = Color3.fromRGB(30, 33, 40)
list.BorderSizePixel = 0
list.ScrollBarThickness = 5
list.AutomaticCanvasSize = Enum.AutomaticSize.Y
list.CanvasSize = UDim2.new(0, 0, 0, 0)
list.Parent = frame
Instance.new("UICorner", list).CornerRadius = UDim.new(0, 6)
local lay = Instance.new("UIListLayout", list)
lay.Padding = UDim.new(0, 3)
lay.SortOrder = Enum.SortOrder.LayoutOrder

local note = label(470, 38, Color3.fromRGB(190, 195, 205), Enum.Font.Code, 11)
local function say(msg) note.Text = stamp() .. "  " .. msg end
say("rod equipped? stand at your fishing spot")

local COLORS = { fight = Color3.fromRGB(50, 120, 80), skip = Color3.fromRGB(70, 74, 86), stop = Color3.fromRGB(170, 105, 30) }
local LABELS = { fight = "FIGHT", skip = "skip ", stop = "STOP " }
local NEXT = { skip = "fight", fight = "stop", stop = "skip" }
local function viewIsland() return H.view or curIsland end

local shownKey
local function refreshList()
    for _, c in ipairs(list:GetChildren()) do
        if c:IsA("TextButton") then c:Destroy() end
    end
    local view = viewIsland()
    local pool = (rarity and view and rarity[view]) or {}
    local rows, have = {}, {}
    for n, w in pairs(pool) do rows[#rows + 1] = { n = n, w = w, tag = tostring(w) }; have[n] = true end
    for _, wb in ipairs(WEATHER_BOSS[view or ""] or {}) do
        if not have[wb[1]] then rows[#rows + 1] = { n = wb[1], w = 10000, tag = wb[2], boss = true, weather = wb[2] }; have[wb[1]] = true end
    end
    for n in pairs(H.extra[view or "?"] or {}) do
        if not have[n] then rows[#rows + 1] = { n = n, w = 20000, tag = "new" }; have[n] = true end
    end
    table.sort(rows, function(a, b)
        if a.w ~= b.w then return a.w < b.w end
        return a.n < b.n
    end)
    local added = false
    for i, row in ipairs(rows) do
        local n = row.n
        if H.keep[n] == nil then
            -- defaults: weather boss = STOP (you fight it), rare pool fish (weight <= 10) = FIGHT, the rest = skip
            H.keep[n] = row.boss and "stop" or (row.w <= 10 and "fight" or "skip")
            added = true
        end
        local b = Instance.new("TextButton")
        b.Size = UDim2.new(1, -6, 0, 26)
        b.LayoutOrder = i
        b.TextColor3 = Color3.new(1, 1, 1)
        b.Font = Enum.Font.Gotham
        b.TextSize = 12
        b.TextXAlignment = Enum.TextXAlignment.Left
        b.Parent = list
        Instance.new("UICorner", b).CornerRadius = UDim.new(0, 5)
        local function paint()
            local tag = row.tag
            if row.weather and row.weather == H.weather then tag = tag .. " NOW" end
            b.Text = ("  %s  %s  (%s)"):format(LABELS[H.keep[n]] or "?", n, tag)
            b.BackgroundColor3 = COLORS[H.keep[n]] or COLORS.skip
        end
        paint()
        b.Activated:Connect(function()
            H.keep[n] = NEXT[H.keep[n]] or "skip"
            paint()
            saveFilters()
            markDirty("filter")
            flog(("filter: %s -> %s"):format(n, H.keep[n]))
        end)
    end
    if added then saveFilters() end
    shownKey = tostring(view) .. "|" .. tostring(H.weather)
end
H.refreshList = refreshList

local blue, green, red = Color3.fromRGB(70, 90, 140), Color3.fromRGB(50, 120, 80), Color3.fromRGB(150, 60, 60)
local stopBtn = mk("", blue, 8, 260, 284, 28, function() H.stopOnTarget = not H.stopOnTarget end)

local function summary()
    local parts = {}
    for n, c in pairs(H.seen) do parts[#parts + 1] = ("%s x%d"):format(n, c) end
    table.sort(parts)
    return table.concat(parts, ", ")
end
local function filterText()
    local t = {}
    for n, v in pairs(H.keep) do t[#t + 1] = n .. "=" .. v end
    table.sort(t)
    return table.concat(t, ", ")
end

local loopBtn
local function runLoop()
    H.running = true
    H.startedAt = H.startedAt or os.clock()
    H.skipRow, H.fails = 0, 0
    alive()
    flog(("hunt start on %s, filter: %s"):format(tostring(curIsland), filterText()))
    markDirty("hunt started")
    task.spawn(function()
        local reason = "stopped by you"
        while H.running do
            local res, detail = round()
            alive()
            if res == "stopped" then
                break
            elseif res == "error" then
                reason = "error: " .. tostring(detail)
                break
            elseif res == "handover" then
                reason = "TARGET " .. tostring(detail) .. " spawned: fight it yourself"
                break
            elseif res == "target" then
                H.fails = 0
                if H.stopOnTarget then reason = "target fought (stop after first target is ON)"; break end
            elseif res == "ok" then
                H.fails = 0
                if H.skipRow >= CFG.max_skips_in_row then reason = CFG.max_skips_in_row .. " skips in a row"; break end
            else -- nospawn / nokill / noequip
                H.fails = H.fails + 1
                flog("problem: " .. tostring(res) .. " (" .. H.fails .. " in a row)")
                say(tostring(res) .. " (" .. H.fails .. " in a row)")
                if H.fails >= CFG.max_fails_in_row then
                    reason = tostring(res) .. " " .. CFG.max_fails_in_row .. " times in a row (rod equipped? right spot?)"
                    break
                end
                nap(1.0)
            end
        end
        local handover = reason:sub(1, 6) == "TARGET"
        H.running = false
        H.stopReason = reason
        H.phase = handover and ("TARGET: " .. tostring(H.last)) or "idle"
        flog(("hunt stopped: %s | rounds %d fought %d (caught %d lost %d) skipped %d | seen: %s"):format(
            reason, H.rounds, H.fought, H.caught, H.lost, H.skipped, summary()))
        say("stopped: " .. reason)
        markDirty(handover and "target found" or "hunt stopped")
    end)
end
loopBtn = mk("Hunt: START", green, 8, 292, 284, 30, function()
    if H.running then
        H.running = false
        say("stopping...")
    else
        runLoop()
    end
end)

-- island row: < name > ; the name button goes back to "follow me"
local islandBtn
local function cycleView(step)
    local cur = viewIsland()
    local idx = 1
    for i, n in ipairs(ISLANDS) do if n == cur then idx = i end end
    idx = ((idx - 1 + step) % #ISLANDS) + 1
    H.view = ISLANDS[idx]
    refreshList()
    say("viewing " .. H.view)
end
mk("<", blue, 8, 326, 36, 28, function() cycleView(-1) end)
islandBtn = mk("", Color3.fromRGB(52, 58, 72), 48, 326, 204, 28, function()
    H.view = nil
    refreshList()
    say("following where you stand")
end)
mk(">", blue, 256, 326, 36, 28, function() cycleView(1) end)

-- teleports
mk("TP spawn", blue, 8, 360, 90, 28, function()
    local isl = viewIsland()
    local sp = isl and SPAWNS[isl]
    local r = hrp()
    if not r then say("no character"); return end
    if not sp then say("no spawn point for " .. tostring(isl)); return end
    r.CFrame = CFrame.new(sp[1], sp[2] + 4, sp[3])
    r.AssemblyLinearVelocity = Vector3.zero
    flog("teleport to the " .. tostring(isl) .. " spawn point")
    say("-> " .. tostring(isl) .. " spawn")
end)
mk("TP fish spot", blue, 102, 360, 90, 28, function()
    local isl = viewIsland()
    local sp = isl and spotFor(isl)
    local r = hrp()
    if not r then say("no character"); return end
    if not sp then say("no spot saved for " .. tostring(isl) .. ": stand at a fishing spot and tap Save spot"); return end
    r.CFrame = CFrame.new(table.unpack(sp))
    r.AssemblyLinearVelocity = Vector3.zero
    flog("teleport to the " .. tostring(isl) .. " fishing spot")
    say("-> " .. tostring(isl) .. " spot")
end)
mk("Save spot", blue, 196, 360, 96, 28, function()
    local r = hrp()
    if not r then say("no character"); return end
    local isl = islandAt(r.Position)
    if not isl then say("not inside a known water tile"); return end
    H.spots[isl] = { r.CFrame:GetComponents() }
    saveJson(SPOTS, H.spots)
    flog("saved fishing spot for " .. isl)
    say("saved spot for " .. isl)
end)
local merchBtn = mk("TP merchant", Color3.fromRGB(110, 80, 150), 8, 394, 140, 30, function()
    local M = H.merch
    local r = hrp()
    if not r then say("no character"); return end
    if not (M.model and M.model:IsDescendantOf(workspace)) then say("no merchant in the world right now"); return end
    local p = modelPos(M.model)
    if not p then say("merchant has no position"); return end
    r.CFrame = CFrame.new(p + Vector3.new(4, 4, 0))
    r.AssemblyLinearVelocity = Vector3.zero
    flog(("teleport to merchant %s at %.0f, %.0f, %.0f"):format(tostring(M.name), p.X, p.Y, p.Z))
    say("-> " .. tostring(M.name))
end)
mk("Update card now", blue, 152, 394, 140, 30, function()
    local ok, msg = sendCard("button")
    say("card: " .. (ok and "sent" or ("FAILED " .. tostring(msg))))
end)
local tkAutoBtn = mk("", Color3.fromRGB(90, 80, 60), 8, 430, 140, 30, function()
    TK.auto = not TK.auto
    TK.fails = 0
    saveTk()
    say("ticket auto " .. (TK.auto and "ON" or "OFF"))
    markDirty("ticket auto")
end)
mk("Ticket: run now", Color3.fromRGB(90, 80, 60), 152, 430, 140, 30, function()
    if TK.busy then say("ticket cycle already running: " .. TK.msg); return end
    say("ticket cycle started (only acts on a finished quest)")
    task.spawn(ticketCycle, true)
end)

-- background: status text, polls, card triggers, merchant check
task.spawn(function()
    local lastPoll, lastWeatherShown = 0, nil
    while gui.Parent do
        local r = hrp()
        curIsland = r and islandAt(r.Position) or curIsland
        local view = viewIsland()
        if tostring(view) .. "|" .. tostring(H.weather) ~= shownKey then refreshList() end
        -- merchant: drop it if the model left the world
        local M = H.merch
        if M.model and not M.model:IsDescendantOf(workspace) then clearMerchant("poll") end
        local nr = nextRoll()
        local rollTxt = nr and (" (roll " .. fmtDur(nr - os.time()) .. ")") or ""
        local merchTxt = (M.model and M.model:IsDescendantOf(workspace)) and (tostring(M.name) .. " HERE") or "none"
        info.Text = ("%s\ntile: %s  |  %s%s\nboss islands: %s\nspawns %d  fought %d (caught %d lost %d)  skipped %d\nlast: %s  |  merchant: %s\nticket: %s"):format(
            H.running and ("RUNNING: " .. H.phase) or H.phase, tostring(curIsland), H.weather, rollTxt, bossIslandNames(),
            H.rounds, H.caught + H.lost, H.caught, H.lost, H.skipped, H.last, merchTxt, ticketShort())
        tkAutoBtn.Text = "Ticket auto: " .. (TK.auto and "ON" or "OFF")
        tkAutoBtn.BackgroundColor3 = TK.auto and Color3.fromRGB(60, 120, 90) or Color3.fromRGB(90, 80, 60)
        islandBtn.Text = (H.view and "viewing: " or "here: ") .. tostring(view)
        loopBtn.Text = H.running and "Hunt running: tap to STOP" or "Hunt: START"
        loopBtn.BackgroundColor3 = H.running and red or green
        stopBtn.Text = "Stop after first FIGHT target: " .. (H.stopOnTarget and "ON" or "OFF")
        merchBtn.BackgroundColor3 = (M.model and M.model:IsDescendantOf(workspace)) and Color3.fromRGB(130, 90, 180) or Color3.fromRGB(70, 60, 90)
        hud.BackgroundColor3 = H.running and Color3.fromRGB(40, 110, 70) or Color3.fromRGB(40, 44, 54)

        if os.clock() - lastPoll >= CFG.poll_every then lastPoll = os.clock(); pcall(pollGame) end
        -- ticket quest: keep a snapshot for the panel, and run the cycle when auto is on and a quest is finished (or none is active)
        if os.clock() - (TK.snapAt or 0) >= 2 then
            TK.snapAt = os.clock()
            local okr, s = pcall(readTicket)
            TK.snap = okr and s or nil
            if TK.auto and not TK.busy and TK.snap and os.clock() >= TK.nextTry then
                local sn = TK.snap
                if (sn.folder and sn.complete) or ((not sn.folder) and sn.cooldownLeft <= 0) then
                    task.spawn(ticketCycle, false)
                end
            end
        end
        -- stall state change is itself a trigger
        local stalled = H.running and os.clock() - H.lastActive > CFG.stall_after
        if stalled ~= H.wasStalled then H.wasStalled = stalled; markDirty(stalled and "stalled" or "recovered") end
        -- card: coalesced triggers + heartbeat
        local since = os.clock() - H.lastSend
        if (H.dirty and since >= CFG.card_min_gap) or since >= CFG.card_heartbeat then
            local why = H.dirty and H.dirtyWhy or "heartbeat"
            pcall(sendCard, why)
            H.lastSend = os.clock()  -- also on failure, so a broken webhook is not hammered
            H.dirty = false          -- a failed or skipped send waits for the next trigger or the heartbeat
        end
        task.wait(0.5)
    end
end)

task.spawn(function() pcall(pollGame); scanForMerchant("script start") end)
flog(("fishing_hub loaded; pool data %s, weather %s, roll anchor %s, merchant %s"):format(
    rarity and "ok" or "MISSING", H.weather, H.anchor and "restored" or "none yet", H.merch.model and "present" or "none"))
