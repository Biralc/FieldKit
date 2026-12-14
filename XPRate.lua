-- XP Rate: tracks XP per hour and estimates time to next level.
local _, ns = ...

local floor, max, min, format = math.floor, math.max, math.min, string.format

local XP = ns.RegisterModule("xp", {
    name     = "XP Rate",
    title    = "XP Rate: XP per hour and time to level",
    shortcut = "/xpr",
    defaults = {
        shown   = true,
        compact = false,
        window  = 10, -- minutes used for the "recent" rate
    },
    charDefaults = { history = {} },
    help = {
        tips = {
            "Right-click the panel: session history for this character (the last 500 sessions that gained XP: date, length, total XP)",
            "Shift + Right-click: end this session, save it to the history and start a new one",
            "-/+ button: compact or full view",
            "Drag to move; drag the bottom-right corner to resize",
            "A session is saved when you log out; /reload keeps it going",
        },
        commands = {
            { "/xpr",                "show or hide the panel" },
            { "/xpr compact | full", "switch the view" },
            { "/xpr log",            "open the session history" },
            { "/xpr reset",          "end this session and start a new one" },
            { "/xpr window <min>",   "minutes used for the recent rate (default 10)" },
            { "/xpr lock | unlock",  "lock the windows in place" },
            { "/xpr center",         "put the windows back in the middle" },
        },
    },
})

local db, cdb
local session -- { start, gained, gains = { {t, amount}, ... }, lastGain }
local lastXP, lastMax, lastLevel
local loggedIn = false

local function Print(msg) ns.Print("XP Rate", msg) end

local function Commas(n)
    n = floor((n or 0) + 0.5)
    if BreakUpLargeNumbers then return BreakUpLargeNumbers(n) end
    local out = tostring(n):reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (out:gsub("^,", ""))
end

local function FormatTime(sec)
    if not sec or sec ~= sec or sec == math.huge or sec < 0 then return "--" end
    sec = floor(sec)
    local h, m, s = floor(sec / 3600), floor(sec % 3600 / 60), sec % 60
    if h > 0 then return format("%dh %02dm", h, m) end
    if m > 0 then return format("%dm %02ds", m, s) end
    return format("%ds", s)
end

local function XPDisabled()
    if IsXPUserDisabled and IsXPUserDisabled() then return true end
    if IsPlayerAtEffectiveMaxLevel and IsPlayerAtEffectiveMaxLevel() then return true end
    return (UnitXPMax("player") or 0) == 0
end

local function NewSession()
    session = { start = GetTime(), date = time(), gained = 0, gains = {}, lastGain = 0 }
end

local function TakeBaseline()
    lastXP, lastMax, lastLevel = UnitXP("player"), UnitXPMax("player"), UnitLevel("player")
end

local MAX_HISTORY = 500
local RefreshLog -- defined with the log window below

-- Add a finished session to the log. Sessions with no XP are skipped.
local function Archive(s)
    if not s or not s.length or (s.gained or 0) <= 0 then return end
    local hist = cdb.history
    table.insert(hist, 1, {
        date   = s.date or (time() - s.length),
        length = s.length,
        xp     = s.gained,
    })
    while #hist > MAX_HISTORY do table.remove(hist) end
    if RefreshLog then RefreshLog() end
end

local function ResetSession()
    if session then
        session.length = GetTime() - session.start
        Archive(session)
    end
    NewSession()
    TakeBaseline()
end

-- Drop gains older than the rolling window and return the sum of the rest.
local function RecentGained(now)
    local cutoff = now - db.window * 60
    local total, keep = 0, {}
    for _, g in ipairs(session.gains) do
        if g[1] >= cutoff then
            keep[#keep + 1] = g
            total = total + g[2]
        end
    end
    session.gains = keep
    return total
end

---------------------------------------------------------------------------
-- Full view
---------------------------------------------------------------------------
local full = ns.CreateContent(XP, 230, 120)
XP.full = full

local bar = CreateFrame("StatusBar", nil, full)
bar:SetPoint("TOPLEFT", 10, -2)
bar:SetPoint("TOPRIGHT", -10, -2)
bar:SetHeight(10)
bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
bar:SetStatusBarColor(0.58, 0.0, 0.55)
local barBg = bar:CreateTexture(nil, "BACKGROUND")
barBg:SetAllPoints()
barBg:SetColorTexture(0.1, 0.1, 0.1, 0.8)
local barText = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
barText:SetPoint("CENTER", 0, 0)

local rows, rowY = {}, -18
local function AddRow(key, label)
    local v, l = ns.AddRow(full, rowY, label)
    rows[key] = v
    rowY = rowY - 14
    return l
end

local recentLabel = AddRow("recent", "XP/hour (recent)")
AddRow("sessionRate", "XP/hour (session)")
AddRow("ttl",         "Time to level")
AddRow("left",        "XP to level")
AddRow("kills",       "Gains to level")
AddRow("rested",      "Rested")
AddRow("session",     "This session")
full:SetHeight(-rowY + 6)

---------------------------------------------------------------------------
-- Compact view: XP gained / XP per hour / XP per hour over the session
---------------------------------------------------------------------------
local compact = ns.CreateContent(XP, 200, 48)
XP.compact = compact
local cGained = ns.AddRow(compact, -2, "XP gained")
local cRate, cRateLabel = ns.AddRow(compact, -16, "XP/hour")
local cSession = ns.AddRow(compact, -30, "XP/hour (session)")

local ToggleLog -- defined with the log window below

function XP:OnContentClick(button)
    if button ~= "RightButton" or not session then return end
    if IsShiftKeyDown() then
        ResetSession()
        self:Refresh()
        Print("Session reset and saved to the log.")
    else
        ToggleLog()
    end
end

function XP:OnContentTooltip(tt)
    tt:AddLine("XP Rate")
    tt:AddLine("Right-click for session history (last 500 sessions)", 1, 1, 1)
    tt:AddLine("Shift + Right-click to end this session and start a new one", 1, 1, 1)
    tt:AddLine("/xpr help for commands", 0.7, 0.7, 0.7)
end

local function Refresh()
    if not session then return end
    local showFull, showCompact = full:IsVisible(), compact:IsVisible()
    if not (showFull or showCompact) then return end

    if XPDisabled() then
        bar:SetMinMaxValues(0, 1); bar:SetValue(1)
        barText:SetText("No XP to gain")
        for _, v in pairs(rows) do v:SetText("--") end
        rows.session:SetText(Commas(session.gained) .. " XP")
        cGained:SetText(Commas(session.gained))
        cRate:SetText("--"); cSession:SetText("--")
        return
    end

    local now     = GetTime()
    local cur     = UnitXP("player")
    local maxXP   = UnitXPMax("player")
    local left    = maxXP - cur
    local elapsed = now - session.start

    -- At least 60s so the first kill doesn't produce an absurd rate.
    local span       = max(min(elapsed, db.window * 60), 60)
    local recentRate = RecentGained(now) / span * 3600
    local sessRate   = session.gained / max(elapsed, 60) * 3600
    local rate       = recentRate > 0 and recentRate or sessRate

    if showCompact then
        cGained:SetText("+" .. Commas(session.gained))
        cRateLabel:SetText(format("XP/hour (last %dm)", db.window))
        cRate:SetText(Commas(recentRate))
        cSession:SetText(Commas(sessRate))
    end
    if not showFull then return end

    bar:SetMinMaxValues(0, maxXP)
    bar:SetValue(cur)
    barText:SetText(format("Level %d  -  %.1f%%", UnitLevel("player"), cur / maxXP * 100))

    recentLabel:SetText(format("XP/hour (last %dm)", db.window))
    rows.recent:SetText(Commas(recentRate))
    rows.sessionRate:SetText(Commas(sessRate))
    rows.ttl:SetText(rate > 0 and FormatTime(left / rate * 3600) or "--")
    rows.left:SetText(format("%s (%.1f%%)", Commas(left), left / maxXP * 100))

    if session.lastGain > 0 then
        rows.kills:SetText(format("~%d  (at +%s)", math.ceil(left / session.lastGain), Commas(session.lastGain)))
    else
        rows.kills:SetText("--")
    end

    local rested = GetXPExhaustion and GetXPExhaustion() or nil
    rows.rested:SetText(rested and rested > 0 and format("%s (%.0f%%)", Commas(rested), rested / maxXP * 100) or "none")
    rows.session:SetText(format("+%s in %s", Commas(session.gained), FormatTime(elapsed)))
end

function XP:Refresh() Refresh() end

local function SetShown(show)
    db.shown = show
    ns.Layout()
    ns.RefreshOptions()
end

---------------------------------------------------------------------------
-- XP tracking
---------------------------------------------------------------------------
local function OnXPChanged()
    if not session then return end
    local cur, maxXP, lvl = UnitXP("player"), UnitXPMax("player"), UnitLevel("player")
    if lastXP then
        -- A level-up shows as a higher level or XP wrapping around
        -- (UnitLevel can lag behind the XP update by a moment).
        local leveled = lvl > lastLevel or cur < lastXP
        local gain = leveled and ((lastMax - lastXP) + cur) or (cur - lastXP)
        if gain > 0 then
            session.gained = session.gained + gain
            session.lastGain = gain
            table.insert(session.gains, { GetTime(), gain })
        end
        lastLevel = leveled and max(lvl, lastLevel + 1) or max(lvl, lastLevel)
    else
        lastLevel = lvl
    end
    lastXP, lastMax = cur, maxXP
    Refresh()
end

---------------------------------------------------------------------------
-- Session log window
---------------------------------------------------------------------------
local logFrame = ns.CreatePanel("FieldKitXPLogFrame", 320, 300)
logFrame:SetFrameStrata("HIGH")
logFrame:SetToplevel(true)
logFrame:SetResizable(true)
if logFrame.SetResizeBounds then
    logFrame:SetResizeBounds(260, 140, 700, 900)
elseif logFrame.SetMinResize then
    logFrame:SetMinResize(260, 140); logFrame:SetMaxResize(700, 900)
end

local logTitle = logFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
logTitle:SetPoint("TOPLEFT", 12, -11)
logTitle:SetText("XP Session Log")
local logCount = logFrame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
logCount:SetPoint("LEFT", logTitle, "RIGHT", 8, 0)

local logClose = CreateFrame("Button", nil, logFrame, "UIPanelCloseButton")
logClose:SetPoint("TOPRIGHT", -2, -2)
logClose:SetScript("OnClick", function() logFrame:Hide() end)

StaticPopupDialogs["FIELDKIT_CLEAR_XPLOG"] = {
    text = "Clear the XP session log for this character?",
    button1 = YES, button2 = NO,
    OnAccept = function() wipe(cdb.history); RefreshLog(); Print("Session log cleared.") end,
    timeout = 0, whileDead = true, hideOnEscape = true,
}
local logClear = CreateFrame("Button", nil, logFrame, "UIPanelButtonTemplate")
logClear:SetSize(56, 20)
logClear:SetPoint("RIGHT", logClose, "LEFT", -2, 0)
logClear:SetText("Clear")
logClear:SetScript("OnClick", function() StaticPopup_Show("FIELDKIT_CLEAR_XPLOG") end)

-- Column headers
local headers = {}
for i, text in ipairs({ "Date", "Length", "Total XP" }) do
    local h = logFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    h:SetText(text)
    headers[i] = h
end

local logScroll = CreateFrame("ScrollFrame", "FieldKitXPLogScroll", logFrame, "UIPanelScrollFrameTemplate")
logScroll:SetPoint("TOPLEFT", 10, -50)
logScroll:SetPoint("BOTTOMRIGHT", -30, 20)
local logContent = CreateFrame("Frame", nil, logScroll)
logContent:SetSize(280, 1)
logScroll:SetScrollChild(logContent)

local logEmpty = logFrame:CreateFontString(nil, "OVERLAY", "GameFontDisable")
logEmpty:SetPoint("CENTER", logScroll, "CENTER", 0, 0)
logEmpty:SetWidth(220)
logEmpty:SetText("No sessions logged yet.\nA session is saved when you log out,\nor when you Shift + Right-click the XP panel.")

local logGrip = CreateFrame("Button", nil, logFrame)
logGrip:SetSize(16, 16)
logGrip:SetPoint("BOTTOMRIGHT", -4, 4)
logGrip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
logGrip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
logGrip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
logGrip:SetScript("OnMouseDown", function() logFrame:StartSizing("BOTTOMRIGHT") end)
logGrip:SetScript("OnMouseUp", function()
    logFrame:StopMovingOrSizing()
    ns.SavePosition(logFrame, db.log)
    db.log.size = { logFrame:GetWidth(), logFrame:GetHeight() }
    RefreshLog()
end)
logFrame:SetScript("OnSizeChanged", function() if RefreshLog then RefreshLog() end end)

local logRows = {}
local function GetLogRow(i)
    if logRows[i] then return logRows[i] end
    local r = CreateFrame("Frame", nil, logContent)
    r:SetHeight(18)
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.bg:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.03 or 0.07)
    r.date = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.date:SetJustifyH("LEFT")
    r.len = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.len:SetJustifyH("RIGHT")
    r.xp = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.xp:SetJustifyH("RIGHT")
    logRows[i] = r
    return r
end

local function FormatDate(t)
    return date("%b %d %Y  %H:%M", t)
end

RefreshLog = function()
    if not logFrame:IsShown() or not cdb then return end
    local W = math.max(floor(logScroll:GetWidth()), 200)
    logContent:SetWidth(W)
    local lenRight = floor(W * 0.70)

    headers[1]:ClearAllPoints(); headers[1]:SetPoint("TOPLEFT", logFrame, "TOPLEFT", 16, -34)
    headers[2]:ClearAllPoints(); headers[2]:SetPoint("TOPRIGHT", logFrame, "TOPLEFT", 10 + lenRight - 4, -34)
    headers[3]:ClearAllPoints(); headers[3]:SetPoint("TOPRIGHT", logFrame, "TOPLEFT", 10 + W - 6, -34)

    -- The session in progress goes first, in green.
    local list = {}
    if session and session.gained > 0 then
        list[1] = { current = true, date = session.date, length = GetTime() - session.start, xp = session.gained }
    end
    for _, h in ipairs(cdb.history) do list[#list + 1] = h end

    for i, h in ipairs(list) do
        local r = GetLogRow(i)
        r:SetWidth(W)
        r:ClearAllPoints()
        r:SetPoint("TOPLEFT", logContent, "TOPLEFT", 0, -(i - 1) * 18)
        r.date:ClearAllPoints(); r.date:SetPoint("LEFT", r, "LEFT", 6, 0)
        r.len:ClearAllPoints();  r.len:SetPoint("RIGHT", r, "LEFT", lenRight - 4, 0)
        r.xp:ClearAllPoints();   r.xp:SetPoint("RIGHT", r, "RIGHT", -6, 0)
        r.date:SetText(h.current and ("|cff40ff40Now|r  " .. date("%H:%M", h.date) .. " start") or FormatDate(h.date))
        r.len:SetText(FormatTime(h.length))
        r.xp:SetText(Commas(h.xp))
        r:Show()
    end
    for i = #list + 1, #logRows do logRows[i]:Hide() end
    logContent:SetHeight(math.max(#list * 18, 1))
    logEmpty:SetShown(#list == 0)
    local n = #cdb.history
    logCount:SetText(n == 1 and "1 session" or (n .. " sessions"))
end

ToggleLog = function()
    if logFrame:IsShown() then
        logFrame:Hide()
    else
        logFrame:Show()
        RefreshLog()
    end
end

C_Timer.NewTicker(5, function() if logFrame:IsShown() then RefreshLog() end end)

function XP:OnLoad()
    db, cdb = self.db, self.cdb
    db.log = db.log or { point = { "CENTER", "CENTER", -300, 0 } }
    logFrame.store = db.log
    if db.log.size then logFrame:SetSize(db.log.size[1], db.log.size[2]) end
    ns.RestorePosition(logFrame, db.log)

    -- Carry over where the old XP panel was.
    local hosts = ns.ui.hosts
    if db.pos and not hosts.xp then
        hosts.xp = { left = db.pos[1], top = db.pos[2], scale = db.scale or 1 }
        if not hosts.dock then
            hosts.dock = { left = db.pos[1], top = db.pos[2], scale = db.scale or 1 }
        end
    end
    if db.locked then ns.ui.locked = true end
    db.pos, db.scale, db.point, db.locked = nil, nil, nil, nil
end

-- Turned off: save the session to the log and stop tracking.
function XP:OnDisable()
    if session then
        session.length = GetTime() - session.start
        Archive(session)
    end
    session = nil
    logFrame:Hide()
end

-- Turned on: start a fresh session and show the panel.
function XP:OnEnable()
    db.shown = true
    if loggedIn and not session then
        NewSession()
        TakeBaseline()
    end
end

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("PLAYER_XP_UPDATE")
events:RegisterEvent("PLAYER_LEVEL_UP")
events:RegisterEvent("UPDATE_EXHAUSTION")
events:RegisterEvent("PLAYER_LOGOUT")

events:SetScript("OnEvent", function(_, event, arg1, arg2)
    if not db then return end
    if event == "PLAYER_ENTERING_WORLD" then
        if loggedIn then return end
        loggedIn = true
        local isReload = arg2
        local saved = cdb.session
        cdb.session = nil -- never log the same session twice
        if ns.IsEnabled("xp") then
            -- Keep the session across /reload; GetTime() doesn't reset on reload.
            if isReload and saved and saved.start and saved.start <= GetTime() then
                session = saved
                session.gains = session.gains or {}
                session.lastGain = session.lastGain or 0
                session.date = session.date or time()
            else
                -- New login: the last session is finished, so log it.
                Archive(saved)
                NewSession()
            end
            TakeBaseline()
        else
            Archive(saved)
        end
        ns.Layout()
    elseif event == "PLAYER_XP_UPDATE" then
        if arg1 == nil or arg1 == "player" then OnXPChanged() end
    elseif event == "PLAYER_LEVEL_UP" or event == "UPDATE_EXHAUSTION" then
        Refresh()
    elseif event == "PLAYER_LOGOUT" then
        if session then session.length = GetTime() - session.start end
        cdb.session = session
    end
end)

C_Timer.NewTicker(1, Refresh)

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------
function XP:Slash(msg)
    local cmd, rest = (msg or ""):lower():match("^%s*(%S*)%s*(.-)%s*$")
    if cmd == "" or cmd == "toggle" then
        SetShown(not db.shown)
    elseif cmd == "show" then
        SetShown(true)
    elseif cmd == "hide" then
        SetShown(false)
    elseif cmd == "compact" then
        ns.SetCompact("xp", true)
    elseif cmd == "full" then
        ns.SetCompact("xp", false)
    elseif cmd == "reset" then
        ResetSession(); Refresh()
        Print("Session reset and saved to the log.")
    elseif cmd == "log" then
        ToggleLog()
    elseif cmd == "lock" then
        ns.SetLocked(true); Print("Windows locked.")
    elseif cmd == "unlock" then
        ns.SetLocked(false); Print("Windows unlocked.")
    elseif cmd == "window" then
        local n = tonumber(rest)
        if n and n >= 1 and n <= 120 then
            db.window = floor(n); Refresh()
            Print(format("Recent rate now uses the last %d minutes.", db.window))
        else
            Print("Usage: /xpr window <1-120>  (minutes)")
        end
    elseif cmd == "center" or cmd == "resetsize" then
        ns.ResetWindows()
        Print("Windows moved back to the middle of the screen at normal size.")
    else
        ns.PrintHelp(self)
    end
end

function XP:Toggle() SetShown(not db.shown) end
function XP:IsOpen() return ns.IsEnabled("xp") and db.shown end

SLASH_FIELDKITXP1 = "/xpr"
SLASH_FIELDKITXP2 = "/xprate"
SlashCmdList.FIELDKITXP = function(msg) XP:Slash(msg) end

ns.RegisterDisplay(XP)
