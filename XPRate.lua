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
        splits  = {}, -- [character] = { [level] = { t = seconds, g = copper, part = true if not seen from the start } }
    },
    charDefaults = { history = {} },
    help = {
        tips = {
            "Right-click the panel: session history for this character (the last 500 sessions that gained XP: date, length, total XP)",
            "Shift + Right-click: end this session, save it to the history and start a new one",
            "The lighter part of the XP bar is XP waiting in finished quests",
            "AFK time is left out of the rates (see the options). Hover a session in the history to see it",
            "Kills to level uses the average of your last 20 kills",
            "Levels: time and gold for each level. Hover one to compare your other characters",
            "-/+ button: compact or full view",
            "Drag to move; drag the bottom-right corner to resize",
            "A session is saved when you log out; /reload keeps it going",
        },
        commands = {
            { "/xpr",                "show or hide the panel" },
            { "/xpr compact | full", "switch the view" },
            { "/xpr log",            "open the session history" },
            { "/xpr levels",         "time and gold for each level" },
            { "/xpr reset",          "end this session and start a new one" },
            { "/xpr window <min>",   "minutes used for the recent rate (default 10)" },
            { "/xpr lock | unlock",  "lock the windows in place" },
            { "/xpr center",         "put the windows back in the middle" },
        },
    },
})

local db, cdb
local session -- { start, gained, gains = { {t, amount}, ... }, kills = { amount, ... } }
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
    session = { start = GetTime(), date = time(), gained = 0, gains = {}, afkStart = ns.AfkClock() }
end

local function SessionAfk(s) return ns.AfkClock() - (s.afkStart or ns.AfkClock()) end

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
        afk    = s.afk and s.afk >= 1 and floor(s.afk) or nil,
        xp     = s.gained,
    })
    while #hist > MAX_HISTORY do table.remove(hist) end
    if RefreshLog then RefreshLog() end
end

local function ResetSession()
    if session then
        session.length = GetTime() - session.start
        session.afk = SessionAfk(session)
        Archive(session)
    end
    NewSession()
    TakeBaseline()
end

---------------------------------------------------------------------------
-- Kill XP: the average of the last 20 kills, kept with the session.
---------------------------------------------------------------------------
local KILLS_KEPT = 20

local function AddKill(amount)
    if not session or not amount or amount <= 0 then return end
    session.kills = session.kills or {}
    table.insert(session.kills, amount)
    if #session.kills > KILLS_KEPT then table.remove(session.kills, 1) end
end

local function AverageKill()
    local kills = session.kills
    if not kills or #kills == 0 then return nil end
    local total = 0
    for _, v in ipairs(kills) do total = total + v end
    return total / #kills
end

-- "Kobold dies, you gain 85 experience." Built from the game's own text, so it
-- works in any language. Everything after the number (rested, group) is ignored.
local killPattern, killArg
do
    local fmt = COMBATLOG_XPGAIN_FIRSTPERSON
    local order = {}
    if type(fmt) == "string" then
        local cut = fmt:match("^(.-%%%d?%$?d)") or fmt
        -- If the number comes first, the name still has to be there to tell kills from quests.
        if not cut:find("%%%d?%$?s") then cut = fmt end
        local pat = cut:gsub("%%%d?%$?([sd])", function(kind)
            order[#order + 1] = kind
            return kind == "d" and "\1" or "\2"
        end)
        pat = pat:gsub("[%(%)%.%+%-%*%?%[%]%^%$%%]", "%%%0")
        pat = pat:gsub("\1", "([%%d%%.,]+)"):gsub("\2", "(.-)")
        for i, kind in ipairs(order) do if kind == "d" then killArg = i end end
        if killArg and #order > 1 then killPattern = "^" .. pat end
    end
end

local chatWorks = false -- true once a kill message has been read
local lastTurnIn = -10

local function OnKillMessage(text)
    if not killPattern or ns.IsSecret(text) or type(text) ~= "string" then return end
    local caps = { text:match(killPattern) }
    local amount = caps[killArg] and tonumber((caps[killArg]:gsub("[%.,]", "")))
    if amount then
        chatWorks = true
        AddKill(amount)
    end
end

---------------------------------------------------------------------------
-- XP waiting in finished quests
---------------------------------------------------------------------------
local questXP = 0
local questsAsked = {}

local function ScanQuests()
    local total = 0
    if C_QuestLog and C_QuestLog.GetNumQuestLogEntries and GetQuestLogRewardXP then
        for i = 1, C_QuestLog.GetNumQuestLogEntries() do
            local info = C_QuestLog.GetInfo(i)
            local id = info and not info.isHeader and info.questID
            if id and id > 0 and (C_QuestLog.IsComplete(id) or C_QuestLog.ReadyForTurnIn(id)) then
                local xp = GetQuestLogRewardXP(id) or 0
                total = total + xp
                -- Rewards may not be loaded yet. Ask once; the answer arrives as an event.
                if xp == 0 and not questsAsked[id] and C_QuestLog.RequestLoadQuestByID then
                    questsAsked[id] = true
                    C_QuestLog.RequestLoadQuestByID(id)
                end
            end
        end
    end
    questXP = total
end

---------------------------------------------------------------------------
-- Level splits: time played and gold made during each level
---------------------------------------------------------------------------
-- (AFK time is always left out, so characters compare fairly)
local splitBase -- ns.ActiveClock() when the running total was last brought up to date

local function StartSplit(partial)
    cdb.split = { level = UnitLevel("player"), t = 0, gold = GetMoney() or 0, part = partial or nil }
    splitBase = ns.ActiveClock()
end

local function PauseSplit()
    if cdb.split and splitBase then cdb.split.t = cdb.split.t + ns.ActiveClock() - splitBase end
    splitBase = nil
end

local function ResumeSplit()
    local s = cdb.split
    if s and s.level == UnitLevel("player") then
        splitBase = ns.ActiveClock()
    else
        -- First run, or levels gained while this was off. Only a brand new
        -- character is seen from the start of the level.
        StartSplit(not (UnitLevel("player") == 1 and UnitXP("player") == 0))
    end
end

local function MySplits()
    local me = ns.FullName("player") or UnitName("player")
    db.splits[me] = db.splits[me] or {}
    return db.splits[me], me
end

-- The fastest full run of this level by another character.
local function BestOther(level)
    local _, me = MySplits()
    local best, who
    for name, levels in pairs(db.splits) do
        local s = name ~= me and levels[level]
        if s and not s.part and (not best or s.t < best.t) then best, who = s, name end
    end
    return best, who
end

local function FinishLevel()
    local s = cdb.split
    if not s or not splitBase then return end
    PauseSplit()
    local done = { t = floor(s.t), g = (GetMoney() or s.gold) - s.gold, part = s.part }
    MySplits()[s.level] = done
    if not done.part then
        local line = format("Level %d done in %s, %s.", s.level, FormatTime(done.t),
            ns.SignedCoins and ns.SignedCoins(done.g) or done.g)
        local best, who = BestOther(s.level)
        if best then
            local diff = best.t - done.t
            line = line .. format(" %s %s than %s.", FormatTime(math.abs(diff)), diff >= 0 and "faster" or "slower", who)
        end
        Print(line)
    end
end

-- Drop gains older than the rolling window and return the sum of the rest.
-- With AFK time left out, the window counts only minutes you were playing.
local function RecentGained()
    local skip = ns.ui.skipAfk
    local cutoff = (skip and ns.ActiveClock() or GetTime()) - db.window * 60
    local total, keep = 0, {}
    for _, g in ipairs(session.gains) do
        if (skip and g[3] or g[1]) >= cutoff then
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
local barBg = full:CreateTexture(nil, "BACKGROUND")
barBg:SetAllPoints(bar)
barBg:SetColorTexture(0.1, 0.1, 0.1, 0.8)
-- Lighter bar behind the main one: where finished quests would take you.
local ghost = CreateFrame("StatusBar", nil, full)
ghost:SetAllPoints(bar)
ghost:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
ghost:SetStatusBarColor(0.9, 0.6, 0.95, 0.55)
bar:SetFrameLevel(ghost:GetFrameLevel() + 1)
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
AddRow("quests",      "Quests to turn in")
AddRow("kills",       "Kills to level")
AddRow("rested",      "Rested")
AddRow("session",     "This session")
local FULL_H = -rowY + 6
local afkLabel = AddRow("afk", "AFK") -- shown only once there is some
full:SetHeight(FULL_H)

-- Show or hide the AFK row, and refit the window when that changes.
local function ShowAfk(seconds)
    local on = seconds >= 1
    rows.afk:SetText(on and FormatTime(seconds) or "")
    afkLabel:SetShown(on)
    local height = FULL_H + (on and 14 or 0)
    if height ~= floor(full:GetHeight() + 0.5) then
        full:SetHeight(height)
        ns.FitAll()
    end
end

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
        ghost:SetMinMaxValues(0, 1); ghost:SetValue(0)
        barText:SetText("No XP to gain")
        for _, v in pairs(rows) do v:SetText("--") end
        rows.session:SetText(Commas(session.gained) .. " XP")
        ShowAfk(SessionAfk(session))
        cGained:SetText(Commas(session.gained))
        cRate:SetText("--"); cSession:SetText("--")
        return
    end

    local now     = GetTime()
    local cur     = UnitXP("player")
    local maxXP   = UnitXPMax("player")
    local left    = maxXP - cur
    local elapsed = now - session.start
    local afk     = SessionAfk(session)
    local played  = ns.ui.skipAfk and elapsed - afk or elapsed

    -- At least 60s so the first kill doesn't produce an absurd rate.
    local span       = max(min(played, db.window * 60), 60)
    local recentRate = RecentGained() / span * 3600
    local sessRate   = session.gained / max(played, 60) * 3600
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
    ghost:SetMinMaxValues(0, maxXP)
    ghost:SetValue(questXP > 0 and min(cur + questXP, maxXP) or 0)
    barText:SetText(format("Level %d  -  %.1f%%", UnitLevel("player"), cur / maxXP * 100))

    recentLabel:SetText(format("XP/hour (last %dm)", db.window))
    rows.recent:SetText(Commas(recentRate))
    rows.sessionRate:SetText(Commas(sessRate))
    rows.ttl:SetText(rate > 0 and FormatTime(left / rate * 3600) or "--")
    rows.left:SetText(format("%s (%.1f%%)", Commas(left), left / maxXP * 100))

    if questXP <= 0 then
        rows.quests:SetText("none")
    elseif questXP >= left then
        rows.quests:SetText(format("+%s  |cff40ff40level up!|r", Commas(questXP)))
    else
        rows.quests:SetText(format("+%s (%.1f%%)", Commas(questXP), questXP / maxXP * 100))
    end

    local kill = AverageKill()
    rows.kills:SetText(kill and format("~%d  (avg %s)", math.ceil(left / kill), Commas(kill)) or "--")

    local rested = GetXPExhaustion and GetXPExhaustion() or nil
    rows.rested:SetText(rested and rested > 0 and format("%s (%.0f%%)", Commas(rested), rested / maxXP * 100) or "none")
    rows.session:SetText(format("+%s in %s", Commas(session.gained), FormatTime(elapsed)))
    ShowAfk(afk)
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
            table.insert(session.gains, { GetTime(), gain, ns.ActiveClock() })
            -- If kill messages can't be read, count gains that aren't quest turn-ins.
            if not chatWorks then
                local mine, at = session, GetTime()
                C_Timer.After(0.5, function()
                    if session == mine and not chatWorks and math.abs(lastTurnIn - at) > 1 then
                        AddKill(gain)
                        Refresh()
                    end
                end)
            end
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
local logFrame = ns.CreatePanel("FieldKitXPLogFrame", 370, 300)
logFrame:SetFrameStrata("HIGH")
logFrame:SetToplevel(true)
logFrame:SetResizable(true)
if logFrame.SetResizeBounds then
    logFrame:SetResizeBounds(350, 140, 700, 900)
elseif logFrame.SetMinResize then
    logFrame:SetMinResize(350, 140); logFrame:SetMaxResize(700, 900)
end

local logTitle = logFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
logTitle:SetPoint("TOPLEFT", 12, -11)
logTitle:SetText("XP Session Log")
local logMode = "sessions" -- or "levels"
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

local logSwitch = CreateFrame("Button", nil, logFrame, "UIPanelButtonTemplate")
logSwitch:SetSize(66, 20)
logSwitch:SetPoint("RIGHT", logClear, "LEFT", -2, 0)
logSwitch:SetScript("OnClick", function()
    logMode = logMode == "levels" and "sessions" or "levels"
    RefreshLog()
end)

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
local EMPTY_SESSIONS = "No sessions logged yet.\nA session is saved when you log out,\nor when you Shift + Right-click the XP panel."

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
    r:EnableMouse(true)
    r:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        if not self.level then
            local e = self.entry
            local afk = e.afk or 0
            local skip = ns.ui.skipAfk and afk or 0
            GameTooltip:AddLine(e.current and "Current session" or "XP session")
            GameTooltip:AddDoubleLine("Length", FormatTime(e.length), 0.8, 0.8, 0.8, 1, 1, 1)
            if afk >= 1 then GameTooltip:AddDoubleLine("AFK", FormatTime(afk), 0.8, 0.8, 0.8, 1, 1, 1) end
            GameTooltip:AddDoubleLine("Total XP", Commas(e.xp), 0.8, 0.8, 0.8, 1, 1, 1)
            GameTooltip:AddDoubleLine("XP/hour", Commas(e.xp / max(e.length - skip, 60) * 3600), 0.8, 0.8, 0.8, 1, 1, 1)
            GameTooltip:Show()
            return
        end
        GameTooltip:AddLine("Level " .. self.level)
        for name, levels in pairs(db.splits) do
            local s = levels[self.level]
            if s then
                GameTooltip:AddDoubleLine(name .. (s.part and " (partial)" or ""),
                    FormatTime(s.t) .. "   " .. ns.SignedCoins(s.g), 0.8, 0.8, 0.8, 1, 1, 1)
            end
        end
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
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

    local levels = logMode == "levels"
    logTitle:SetText(levels and "Level Splits" or "XP Session Log")
    logSwitch:SetText(levels and "Sessions" or "Levels")
    logClear:SetShown(not levels)
    headers[1]:SetText(levels and "Level" or "Date")
    headers[2]:SetText(levels and "Time" or "Length")
    headers[3]:SetText(levels and "Gold" or "Total XP")
    logEmpty:SetText(levels and "No levels finished yet.\nEach level is saved when you reach the next one." or EMPTY_SESSIONS)

    -- The session (or level) in progress goes first, in green.
    local list = {}
    if levels then
        local s = cdb.split
        if s and splitBase and not XPDisabled() then
            list[1] = { current = true, level = s.level, part = s.part,
                t = s.t + ns.ActiveClock() - splitBase, g = (GetMoney() or s.gold) - s.gold }
        end
        local done = {}
        for level, d in pairs(MySplits()) do done[#done + 1] = { level = level, t = d.t, g = d.g, part = d.part } end
        table.sort(done, function(a, b) return a.level > b.level end)
        for _, d in ipairs(done) do list[#list + 1] = d end
    elseif session and session.gained > 0 then
        list[1] = { current = true, date = session.date, length = GetTime() - session.start, afk = SessionAfk(session), xp = session.gained }
    end
    if not levels then
        for _, h in ipairs(cdb.history) do list[#list + 1] = h end
    end

    for i, h in ipairs(list) do
        local r = GetLogRow(i)
        r:SetWidth(W)
        r:ClearAllPoints()
        r:SetPoint("TOPLEFT", logContent, "TOPLEFT", 0, -(i - 1) * 18)
        r.date:ClearAllPoints(); r.date:SetPoint("LEFT", r, "LEFT", 6, 0)
        r.len:ClearAllPoints();  r.len:SetPoint("RIGHT", r, "LEFT", lenRight - 4, 0)
        r.xp:ClearAllPoints();   r.xp:SetPoint("RIGHT", r, "RIGHT", -6, 0)
        r.level, r.entry = h.level, h
        if levels then
            r.date:SetText((h.current and "|cff40ff40Now|r  " or "") .. "Level " .. h.level .. (h.part and " |cff909090(partial)|r" or ""))
            r.len:SetText(FormatTime(h.t))
            r.xp:SetText(ns.SignedCoins(h.g))
        else
        r.date:SetText(h.current and ("|cff40ff40Now|r  " .. date("%H:%M", h.date) .. " start") or FormatDate(h.date))
        r.len:SetText(FormatTime(h.length))
        r.xp:SetText(Commas(h.xp))
        end
        r:Show()
    end
    for i = #list + 1, #logRows do logRows[i]:Hide() end
    logContent:SetHeight(math.max(#list * 18, 1))
    logEmpty:SetShown(#list == 0)
    local n = #cdb.history
    logCount:SetText(levels and "" or n == 1 and "1 session" or (n .. " sessions"))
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
    if db.log.size then logFrame:SetSize(max(db.log.size[1], 350), db.log.size[2]) end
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
        session.afk = SessionAfk(session)
        Archive(session)
    end
    session = nil
    -- Time while this is off can't be counted, so this level is only partial.
    PauseSplit()
    if cdb.split then cdb.split.part = true end
    logFrame:Hide()
end

-- Turned on: start a fresh session and show the panel.
function XP:OnEnable()
    db.shown = true
    if loggedIn and not session then
        NewSession()
        TakeBaseline()
        ResumeSplit()
        ScanQuests()
    end
end

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("PLAYER_XP_UPDATE")
events:RegisterEvent("PLAYER_LEVEL_UP")
events:RegisterEvent("UPDATE_EXHAUSTION")
events:RegisterEvent("PLAYER_LOGOUT")
events:RegisterEvent("QUEST_LOG_UPDATE")
events:RegisterEvent("QUEST_DATA_LOAD_RESULT")
events:RegisterEvent("QUEST_TURNED_IN")
events:RegisterEvent("CHAT_MSG_COMBAT_XP_GAIN")

-- The quest log updates in bursts: read it once per half second at most.
local scanQueued = false
local function QueueScan()
    if scanQueued or not session then return end
    scanQueued = true
    C_Timer.After(0.5, function()
        scanQueued = false
        if session then ScanQuests(); Refresh() end
    end)
end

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
                session.date = session.date or time()
                session.afkStart = session.afkStart or ns.AfkClock()
            else
                -- New login: the last session is finished, so log it.
                Archive(saved)
                NewSession()
            end
            TakeBaseline()
            ResumeSplit()
            QueueScan()
        else
            Archive(saved)
        end
        ns.Layout()
    elseif event == "PLAYER_XP_UPDATE" then
        if arg1 == nil or arg1 == "player" then OnXPChanged() end
    elseif event == "PLAYER_LEVEL_UP" then
        if session then
            FinishLevel()
            StartSplit()
            cdb.split.level = tonumber(arg1) or cdb.split.level -- UnitLevel can lag behind
            QueueScan() -- rewards change with your level
            Refresh()
        end
    elseif event == "UPDATE_EXHAUSTION" then
        Refresh()
    elseif event == "QUEST_LOG_UPDATE" or event == "QUEST_DATA_LOAD_RESULT" then
        QueueScan()
    elseif event == "QUEST_TURNED_IN" then
        lastTurnIn = GetTime()
        QueueScan()
    elseif event == "CHAT_MSG_COMBAT_XP_GAIN" then
        OnKillMessage(arg1)
        Refresh()
    elseif event == "PLAYER_LOGOUT" then
        if session then
            session.length = GetTime() - session.start
            session.afk = SessionAfk(session)
            PauseSplit()
        end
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
        logMode = "sessions"
        ToggleLog()
    elseif cmd == "levels" then
        logMode = "levels"
        if logFrame:IsShown() then RefreshLog() else ToggleLog() end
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
