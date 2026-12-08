-- Battle Isle Farm loader: asks for your key, checks it with the server, then runs the script.
-- One key = one player at a time. The key is tied to the Roblox account that uses it.
local URL = "https://bifarm-gate.jycfalcon.workers.dev"
local genv = (getgenv and getgenv()) or getfenv()
if genv.BIFARM_LOADER_CLEANUP then pcall(genv.BIFARM_LOADER_CLEANUP) end

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local LP = Players.LocalPlayer
local req = (syn and syn.request) or http_request or request
local KEYFILE = "bifarm/key.txt"
pcall(function() makefolder("bifarm") end)

local gui = Instance.new("ScreenGui")
gui.Name = "BifarmLogin"; gui.ResetOnSpawn = false; gui.IgnoreGuiInset = true
local ok, par = pcall(function() return gethui and gethui() end)
gui.Parent = (ok and par) or game:GetService("CoreGui")
local fr = Instance.new("Frame", gui)
fr.Size = UDim2.new(0, 270, 0, 160); fr.Position = UDim2.new(0.5, -135, 0.3, 0)
fr.BackgroundColor3 = Color3.fromRGB(24, 26, 32); fr.BorderSizePixel = 0
Instance.new("UICorner", fr).CornerRadius = UDim.new(0, 8)
local function mk(cls, size, pos, text)
    local o = Instance.new(cls, fr)
    o.Size, o.Position, o.Text = size, pos, text or ""
    o.Font = Enum.Font.Gotham; o.TextSize = 13; o.TextColor3 = Color3.new(1, 1, 1)
    if cls ~= "TextLabel" then o.BackgroundColor3 = Color3.fromRGB(45, 80, 140); Instance.new("UICorner", o).CornerRadius = UDim.new(0, 5) else o.BackgroundTransparency = 1 end
    return o
end
local title = mk("TextLabel", UDim2.new(1, -40, 0, 26), UDim2.new(0, 10, 0, 4), "Battle Isle Farm - login")
title.Font = Enum.Font.GothamBold; title.TextXAlignment = Enum.TextXAlignment.Left
local xb = mk("TextButton", UDim2.new(0, 26, 0, 24), UDim2.new(1, -32, 0, 5), "X"); xb.BackgroundColor3 = Color3.fromRGB(160, 40, 40)
local box = mk("TextBox", UDim2.new(1, -20, 0, 32), UDim2.new(0, 10, 0, 36), "")
box.PlaceholderText = "paste your key"; box.ClearTextOnFocus = false; box.BackgroundColor3 = Color3.fromRGB(40, 44, 60)
pcall(function() if isfile(KEYFILE) then box.Text = readfile(KEYFILE):gsub("%s", "") end end)
local go = mk("TextButton", UDim2.new(1, -20, 0, 32), UDim2.new(0, 10, 0, 76), "Enter"); go.BackgroundColor3 = Color3.fromRGB(40, 130, 60)
local st = mk("TextLabel", UDim2.new(1, -20, 0, 40), UDim2.new(0, 10, 0, 114), "one key, one player at a time")
st.TextWrapped = true; st.TextSize = 12; st.TextColor3 = Color3.fromRGB(190, 200, 215); st.TextYAlignment = Enum.TextYAlignment.Top

local function cleanup() pcall(function() gui:Destroy() end); genv.BIFARM_LOADER_CLEANUP = nil end
genv.BIFARM_LOADER_CLEANUP = cleanup
xb.MouseButton1Click:Connect(cleanup)

local busy = false
go.MouseButton1Click:Connect(function()
    if busy then return end
    local key = box.Text:gsub("%s", "")
    if key == "" then st.Text = "enter your key first"; return end
    if not req then st.Text = "this executor has no http request function"; return end
    busy = true
    st.Text = "checking..."
    local ok2, res = pcall(req, { Url = URL .. "/auth", Method = "POST", Headers = { ["Content-Type"] = "application/json" },
        Body = HttpService:JSONEncode({ key = key, uid = LP.UserId, name = LP.Name }) })
    if not ok2 or not res then st.Text = "could not reach the server"; busy = false; return end
    local d = {}
    pcall(function() d = HttpService:JSONDecode(res.Body) end)
    if not d.ok then st.Text = tostring(d.error or ("error " .. tostring(res.StatusCode))); busy = false; return end
    pcall(function() writefile(KEYFILE, key) end)
    local fn, err = loadstring(d.script)
    if not fn then st.Text = "script error: " .. tostring(err); busy = false; return end
    genv.BIFARM_AUTH = { url = URL, key = key, sid = d.sid, hb = d.hb or 60 }
    cleanup()
    fn()
end)
