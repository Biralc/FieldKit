-- Gold Log: tracks gold per session: date, start time, start gold,
-- hourly changes, ending gold, time spent and net change.
local _, ns = ...

local floor, max, min, abs, format = math.floor, math.max, math.min, math.abs, string.format

local Gold = ns.RegisterModule("gold", {
    name     = "Gold Log",
    title    = "Gold Log: gold per session and per hour",
    shortcut = "/gl",
    defaults = {
        shown   = true,
        compact = false,
    },
    charDefaults = { history = {} },
    help = {
        tips = {
            "Right-click the panel: session history for this character (the last 500 sessions: date, time spent, gold start, ending gold, net change)",
            "Hover a session in the history to see its start and end times and every hour's change",
            "Shift + Right-click: end this session, save it to the history and start a new one",
            "AFK time is left out of gold/hour (see the options). Hover a session in the history to see it",
            "-/+ button: compact or full view",
            "Drag to move; drag the bottom-right corner to resize",
            "A session is saved when you log out; /reload keeps it going",
        },
        commands = {
            { "/gl",                "show or hide the panel" },
            { "/gl compact | full", "switch the view" },
            { "/gl log",            "open the session history" },
            { "/gl reset",          "end this session and start a new one" },
            { "/gl lock | unlock",  "lock the windows in place" },
            { "/gl center",         "put the windows back in the middle" },
        },
    },
})

local db, cdb
local session -- { start, date, startGold, gold, hours = { {startGold, endGold}, ... } }
local loggedIn = false

local MAX_HISTORY  = 500
local HOURS_ON_PANEL = 6

local function Print(msg) ns.Print("Gold Log", msg) end

-- Our own coin formatter, so it doesn't depend on a game function
-- that some clients have moved or removed.
local GOLD_ICON   = "|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0|t"
local SILVER_ICON = "|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t"
local COPPER_ICON = "|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t"

local function Thousands(n)
    local s = tostring(n):reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (s:gsub("^,", ""))
end

local function Coins(copper)
    copper = floor(abs(tonumber(copper) or 0))
    local g, s, c = floor(copper / 10000), floor(copper / 100) % 100, copper % 100
    local parts = {}
    if g > 0 then parts[#parts + 1] = Thousands(g) .. GOLD_ICON end
    if g > 0 or s > 0 then parts[#parts + 1] = s .. SILVER_ICON end
    parts[#parts + 1] = c .. COPPER_ICON
    return table.concat(parts, " ")
end

local function ReadMoney()
    local m = GetMoney and GetMoney()
    return tonumber(m) or 0
end

-- Right after login the client can report 0 copper before your real gold
-- has arrived. If the start reads as 0, take the first real amount seen
-- in the first minute as the starting gold.
local START_GRACE = 60

-- Green with + for gains, red with - for losses.
local function Signed(copper)
    copper = floor((copper or 0) + 0.5)
    if copper > 0 then return "|cff40ff40+|r" .. Coins(copper) end
    if copper < 0 then return "|cffff4040-|r" .. Coins(copper) end
    return Coins(0)
end

ns.SignedCoins = Signed -- also used by the level splits in XP Rate

local function FormatTime(sec)
    if not sec or sec ~= sec or sec < 0 then return "--" end
    sec = floor(sec)
    local h, m, s = floor(sec / 3600), floor(sec % 3600 / 60), sec % 60
    if h > 0 then return format("%dh %02dm", h, m) end
    if m > 0 then return format("%dm %02ds", m, s) end
    return format("%ds", s)
end

---------------------------------------------------------------------------
-- Session tracking
---------------------------------------------------------------------------
local function NewSession()
    local money = ReadMoney()
    session = {
        start = GetTime(), date = time(),
        startGold = money, gold = money,
        hours = { { money, money } },
        startPending = (money == 0) or nil,
        afkStart = ns.AfkClock(),
    }
end

local function SessionAfk(s) return ns.AfkClock() - (s.afkStart or ns.AfkClock()) end

-- Record the current gold, opening a new hour slot when an hour has passed.
-- The game can briefly report 0 during loading screens and logout. A drop
-- to exactly 0 is only trusted when it comes with a real money-change event.
local function Track(fromMoneyEvent)
    if not session then return end
    local money = ReadMoney()
    if money == 0 and (session.gold or 0) > 0 and not fromMoneyEvent then return end
    local hours = session.hours
    if session.startPending then
        if GetTime() - session.start > START_GRACE then
            session.startPending = nil
        elseif money > 0 then
            session.startGold, session.startPending = money, nil
            for _, h in ipairs(hours) do h[1], h[2] = money, money end
        end
    end
    local index = floor((GetTime() - session.start) / 3600) + 1
    while #hours < index do
        local carry = hours[#hours] and hours[#hours][2] or session.startGold
        hours[#hours + 1] = { carry, carry }
    end
    hours[#hours][2] = money
    session.gold = money
end

local RefreshLog -- defined with the log window below

-- Add a finished session to the log. Very short sessions with no change are skipped.
local function Archive(s)
    if not s or not s.length or not s.startGold then return end
    local net = (s.gold or s.startGold) - s.startGold
    if s.length < 60 and net == 0 then return end
    local changes = {}
    for i, h in ipairs(s.hours or {}) do changes[i] = h[2] - h[1] end
    local hist = cdb.history
    table.insert(hist, 1, {
        date      = s.date or (time() - s.length),
        length    = s.length,
        afk       = floor(s.afk or 0),
        startGold = s.startGold,
        endGold   = s.gold or s.startGold,
        hours     = changes,
    })
    while #hist > MAX_HISTORY do table.remove(hist) end
    if RefreshLog then RefreshLog() end
end

local function ResetSession()
    if session then
        Track()
        session.length = GetTime() - session.start
        session.afk = SessionAfk(session)
        Archive(session)
    end
    NewSession()
end


---------------------------------------------------------------------------
-- Full view
---------------------------------------------------------------------------
local full = ns.CreateContent(Gold, 230, 140)
Gold.full = full

local rows, rowY = {}, -2
local function AddRow(key, label)
    rows[key] = ns.AddRow(full, rowY, label)
    rowY = rowY - 14
end

AddRow("date",  "Date")
AddRow("start", "Time start")
AddRow("startGold", "Gold start")
AddRow("gold",  "Current gold")
AddRow("spent", "Time spent")
AddRow("net",   "Net change")
AddRow("rate",  "Gold/hour")

local hoursY = rowY
local afkValue, afkLabel = ns.AddRow(full, rowY, "AFK") -- shown only once there is some

local hourHeader = full:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
hourHeader:SetText("Hourly changes")

local hourLabels = full:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
hourLabels:SetJustifyH("LEFT")
hourLabels:SetTextColor(0.8, 0.8, 0.8)
hourLabels:SetSpacing(2)

local hourValues = full:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
hourValues:SetJustifyH("RIGHT")
hourValues:SetSpacing(2)

-- The hourly list moves down a line when the AFK row is showing.
local hoursTop
local function PlaceHours(afkShown)
    local y = hoursY - (afkShown and 14 or 0)
    if hoursTop == 22 - y then return end
    hoursTop = 22 - y
    hourHeader:ClearAllPoints(); hourHeader:SetPoint("TOPLEFT", 10, y - 6)
    hourLabels:ClearAllPoints(); hourLabels:SetPoint("TOPLEFT", 10, y - 22)
    hourValues:ClearAllPoints(); hourValues:SetPoint("TOPRIGHT", -10, y - 22)
end
PlaceHours(false)

---------------------------------------------------------------------------
-- Compact view: current gold / net change
---------------------------------------------------------------------------
local compact = ns.CreateContent(Gold, 200, 34)
Gold.compact = compact
local cGold = ns.AddRow(compact, -2, "Current gold")
local cNet  = ns.AddRow(compact, -16, "Net change")

local ToggleLog -- defined with the log window below

function Gold:OnContentClick(button)
    if button ~= "RightButton" or not session then return end
    if IsShiftKeyDown() then
        ResetSession()
        self:Refresh()
        Print("Session ended and saved to the log.")
    else
        ToggleLog()
    end
end

function Gold:OnContentTooltip(tt)
    tt:AddLine("Gold Log")
    tt:AddLine("Right-click for session history (last 500 sessions)", 1, 1, 1)
    tt:AddLine("Shift + Right-click to end this session and start a new one", 1, 1, 1)
    tt:AddLine("/gl help for commands", 0.7, 0.7, 0.7)
end

local function Refresh()
    if not session then return end
    local showFull, showCompact = full:IsVisible(), compact:IsVisible()
    if not (showFull or showCompact) then return end
    Track()
    local elapsed = GetTime() - session.start
    local net = session.gold - session.startGold
    local afk = SessionAfk(session)
    local played = ns.ui.skipAfk and elapsed - afk or elapsed

    if showCompact then
        cGold:SetText(Coins(session.gold))
        cNet:SetText(Signed(net))
    end
    if not showFull then return end

    rows.date:SetText(date("%b %d %Y", session.date))
    rows.start:SetText(date("%H:%M", session.date))
    rows.startGold:SetText(Coins(session.startGold))
    rows.gold:SetText(Coins(session.gold))
    rows.spent:SetText(FormatTime(elapsed))
    rows.net:SetText(Signed(net))
    -- At least 60s so the first sale doesn't produce an absurd rate.
    rows.rate:SetText(Signed(net / max(played, 60) * 3600))
    afkValue:SetText(afk >= 1 and FormatTime(afk) or "")
    afkLabel:SetShown(afk >= 1)
    PlaceHours(afk >= 1)

    -- Most recent hours, newest last.
    local hours = session.hours
    local first = max(1, #hours - HOURS_ON_PANEL + 1)
    local labels, values = {}, {}
    for i = first, #hours do
        labels[#labels + 1] = (i == #hours) and format("Hour %d |cff40ff40(now)|r", i) or format("Hour %d", i)
        values[#values + 1] = Signed(hours[i][2] - hours[i][1])
    end
    hourLabels:SetText(table.concat(labels, "\n"))
    hourValues:SetText(table.concat(values, "\n"))

    -- The full view grows by one line per hour; refit the window when it does.
    local height = floor(hoursTop + hourLabels:GetStringHeight() + 6)
    if height ~= floor(full:GetHeight() + 0.5) then
        full:SetHeight(height)
        ns.FitAll()
    end
end

function Gold:Refresh() Refresh() end

local function SetShown(show)
    db.shown = show
    ns.Layout()
    ns.RefreshOptions()
end

---------------------------------------------------------------------------
-- Session log window
---------------------------------------------------------------------------
local logFrame = ns.CreatePanel("FieldKitGoldLogFrame", 600, 300)
logFrame:SetFrameStrata("HIGH")
logFrame:SetToplevel(true)
logFrame:SetResizable(true)
if logFrame.SetResizeBounds then
    logFrame:SetResizeBounds(560, 140, 900, 900)
elseif logFrame.SetMinResize then
    logFrame:SetMinResize(560, 140); logFrame:SetMaxResize(900, 900)
end

local logTitle = logFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
logTitle:SetPoint("TOPLEFT", 12, -11)
logTitle:SetText("Gold Session Log")
local logCount = logFrame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
logCount:SetPoint("LEFT", logTitle, "RIGHT", 8, 0)

local logClose = CreateFrame("Button", nil, logFrame, "UIPanelCloseButton")
logClose:SetPoint("TOPRIGHT", -2, -2)
logClose:SetScript("OnClick", function() logFrame:Hide() end)

StaticPopupDialogs["FIELDKIT_CLEAR_GOLDLOG"] = {
    text = "Clear the gold session log for this character?",
    button1 = YES, button2 = NO,
    OnAccept = function() wipe(cdb.history); RefreshLog(); Print("Session log cleared.") end,
    timeout = 0, whileDead = true, hideOnEscape = true,
}
local logClear = CreateFrame("Button", nil, logFrame, "UIPanelButtonTemplate")
logClear:SetSize(56, 20)
logClear:SetPoint("RIGHT", logClose, "LEFT", -2, 0)
logClear:SetText("Clear")
logClear:SetScript("OnClick", function() StaticPopup_Show("FIELDKIT_CLEAR_GOLDLOG") end)

-- Columns: Date | Time spent | AFK | Gold start | Ending gold | Net change
local COLS = { 0, 0.36, 0.46, 0.64, 0.82, 1 } -- right edges (fractions of width); first is left-aligned
local openDays = {}
local headers = {}
for i, text in ipairs({ "Date", "Time spent", "AFK", "Gold start", "Ending gold", "Net change" }) do
    local h = logFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    h:SetText(text)
    headers[i] = h
end

local logScroll = CreateFrame("ScrollFrame", "FieldKitGoldLogScroll", logFrame, "UIPanelScrollFrameTemplate")
logScroll:SetPoint("TOPLEFT", 10, -50)
logScroll:SetPoint("BOTTOMRIGHT", -30, 20)
local logContent = CreateFrame("Frame", nil, logScroll)
logContent:SetSize(440, 1)
logScroll:SetScrollChild(logContent)

local logEmpty = logFrame:CreateFontString(nil, "OVERLAY", "GameFontDisable")
logEmpty:SetPoint("CENTER", logScroll, "CENTER", 0, 0)
logEmpty:SetWidth(260)
logEmpty:SetText("No sessions logged yet.\nA session is saved when you log out,\nor when you Shift + Right-click the Gold panel.")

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

-- Full breakdown on hover, including every hour.
local function ShowEntryTooltip(owner, h)
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    GameTooltip:AddLine(h.current and "Current session" or "Gold session")
    GameTooltip:AddDoubleLine("Date", date("%b %d %Y", h.date), 0.8, 0.8, 0.8, 1, 1, 1)
    GameTooltip:AddDoubleLine("Time start", date("%H:%M", h.date), 0.8, 0.8, 0.8, 1, 1, 1)
    if not h.current then
        GameTooltip:AddDoubleLine("Time end", date("%H:%M", h.date + h.length), 0.8, 0.8, 0.8, 1, 1, 1)
    end
    GameTooltip:AddDoubleLine("Gold start", Coins(h.startGold), 0.8, 0.8, 0.8, 1, 1, 1)
    GameTooltip:AddDoubleLine(h.current and "Current gold" or "Ending gold", Coins(h.endGold), 0.8, 0.8, 0.8, 1, 1, 1)
    GameTooltip:AddDoubleLine("Time spent", FormatTime(h.length), 0.8, 0.8, 0.8, 1, 1, 1)
    if h.afk and h.afk >= 1 then
        GameTooltip:AddDoubleLine("AFK", FormatTime(h.afk), 0.8, 0.8, 0.8, 1, 1, 1)
    end
    GameTooltip:AddDoubleLine("Net change", Signed(h.endGold - h.startGold), 0.8, 0.8, 0.8, 1, 1, 1)
    if h.hours and #h.hours > 0 then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Hourly changes")
        for i, change in ipairs(h.hours) do
            GameTooltip:AddDoubleLine("Hour " .. i, Signed(change), 0.8, 0.8, 0.8, 1, 1, 1)
        end
    end
    GameTooltip:Show()
end

local logRows = {}
local function GetLogRow(i)
    if logRows[i] then return logRows[i] end
    local r = CreateFrame("Button", nil, logContent)
    r:SetHeight(18)
    r:SetScript("OnClick", function(self)
        if not self.day then return end
        openDays[self.day] = not openDays[self.day] or nil
        GameTooltip:Hide()
        RefreshLog()
    end)
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.shade = i % 2 == 0 and 0.03 or 0.07
    r.bg:SetColorTexture(1, 1, 1, r.shade)
    r.cells = {}
    for c = 1, #COLS do
        local fs = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetJustifyH(c == 1 and "LEFT" or "RIGHT")
        r.cells[c] = fs
    end
    r:SetScript("OnEnter", function(self)
        self.bg:SetColorTexture(1, 1, 1, 0.12)
        if self.day then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(self.entry.count .. " sessions")
            GameTooltip:AddLine("Click to show or hide each session", 0.7, 0.7, 0.7)
            GameTooltip:Show()
        elseif self.entry then
            ShowEntryTooltip(self, self.entry)
        end
    end)
    r:SetScript("OnLeave", function(self)
        self.bg:SetColorTexture(1, 1, 1, self.shade)
        GameTooltip:Hide()
    end)
    logRows[i] = r
    return r
end

-- Totals for a day: from the first session's start to the last one's end.
local function SumDay(items) -- newest first
    local t = { length = 0, net = 0, startGold = items[#items].startGold, endGold = items[1].endGold }
    for _, h in ipairs(items) do
        t.length, t.net = t.length + h.length, t.net + h.endGold - h.startGold
        if h.afk then t.afk = (t.afk or 0) + h.afk end
    end
    return t
end

RefreshLog = function()
    if not logFrame:IsShown() or not cdb then return end
    local W = max(floor(logScroll:GetWidth()), 300)
    logContent:SetWidth(W)

    headers[1]:ClearAllPoints()
    headers[1]:SetPoint("TOPLEFT", logFrame, "TOPLEFT", 16, -34)
    for c = 2, #COLS do
        headers[c]:ClearAllPoints()
        headers[c]:SetPoint("TOPRIGHT", logFrame, "TOPLEFT", 10 + floor(W * COLS[c]) - 6, -34)
    end

    -- The session in progress goes first, in green.
    local list = {}
    if session then
        Track()
        local changes = {}
        for i, h in ipairs(session.hours) do changes[i] = h[2] - h[1] end
        list[1] = {
            current = true, date = session.date, length = GetTime() - session.start, afk = SessionAfk(session),
            startGold = session.startGold, endGold = session.gold, hours = changes,
        }
    end
    for _, h in ipairs(cdb.history) do list[#list + 1] = h end

    list = ns.GroupByDay(list, openDays, SumDay)
    for i, row in ipairs(list) do
        local r, h = GetLogRow(i), row.session
        r.entry, r.day = h, row.day
        r:SetWidth(W)
        r:ClearAllPoints()
        r:SetPoint("TOPLEFT", logContent, "TOPLEFT", 0, -(i - 1) * 18)
        local cells = r.cells
        cells[1]:ClearAllPoints(); cells[1]:SetPoint("LEFT", r, "LEFT", 6, 0)
        for c = 2, #COLS do
            cells[c]:ClearAllPoints()
            cells[c]:SetPoint("RIGHT", r, "LEFT", floor(W * COLS[c]) - 6, 0)
        end
        cells[1]:SetText(ns.SessionDateText(row))
        cells[2]:SetText(FormatTime(h.length))
        cells[3]:SetText(h.afk and FormatTime(h.afk) or "--")
        cells[4]:SetText(Coins(h.startGold))
        cells[5]:SetText(Coins(h.endGold))
        cells[6]:SetText(Signed(h.net or h.endGold - h.startGold))
        r:Show()
    end
    for i = #list + 1, #logRows do logRows[i]:Hide() end
    logContent:SetHeight(max(#list * 18, 1))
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

function Gold:OnLoad()
    db, cdb = self.db, self.cdb
    db.log = db.log or { point = { "CENTER", "CENTER", -300, -100 } }
    logFrame.store = db.log
    if db.log.size then logFrame:SetSize(max(db.log.size[1], 560), db.log.size[2]) end
    ns.RestorePosition(logFrame, db.log)

    -- Carry over where the old Gold panel was.
    if db.pos and not ns.ui.hosts.gold then
        ns.ui.hosts.gold = { left = db.pos[1], top = db.pos[2], scale = db.scale or 1 }
    end
    db.pos, db.scale, db.point, db.locked = nil, nil, nil, nil
end

-- Turned off: save the session to the log and stop tracking.
function Gold:OnDisable()
    if session then
        session.length = GetTime() - session.start
        session.afk = SessionAfk(session)
        Archive(session)
    end
    session = nil
    logFrame:Hide()
end

-- Turned on: start a fresh session and show the panel.
function Gold:OnEnable()
    db.shown = true
    if loggedIn and not session then NewSession() end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("PLAYER_MONEY")
events:RegisterEvent("PLAYER_LOGOUT")

events:SetScript("OnEvent", function(_, event, _, isReload)
    if not db then return end
    if event == "PLAYER_ENTERING_WORLD" then
        if loggedIn then return end
        loggedIn = true
        local saved = cdb.session
        cdb.session = nil -- never log the same session twice
        if ns.IsEnabled("gold") then
            -- Keep the session across /reload; GetTime() doesn't reset on reload.
            if isReload and saved and saved.start and saved.start <= GetTime() and saved.hours then
                session = saved
                session.afkStart = session.afkStart or ns.AfkClock()
            else
                -- New login: the last session is finished, so log it.
                Archive(saved)
                NewSession()
            end
            Track()
        else
            Archive(saved)
        end
        ns.Layout()
    elseif event == "PLAYER_MONEY" then
        Track(true)
        Refresh()
        if logFrame:IsShown() then RefreshLog() end
    elseif event == "PLAYER_LOGOUT" then
        if session then
            -- Keep the last good reading; gold isn't reliable during logout.
            session.length = GetTime() - session.start
            session.afk = SessionAfk(session)
        end
        cdb.session = session
    end
end)

C_Timer.NewTicker(1, Refresh)

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------
function Gold:Slash(msg)
    local cmd = (msg or ""):lower():match("^%s*(%S*)")
    if cmd == "" or cmd == "toggle" then
        SetShown(not db.shown)
    elseif cmd == "show" then
        SetShown(true)
    elseif cmd == "hide" then
        SetShown(false)
    elseif cmd == "compact" then
        ns.SetCompact("gold", true)
    elseif cmd == "full" then
        ns.SetCompact("gold", false)
    elseif cmd == "log" then
        ToggleLog()
    elseif cmd == "reset" then
        ResetSession(); Refresh()
        Print("Session ended and saved to the log.")
    elseif cmd == "lock" then
        ns.SetLocked(true); Print("Windows locked.")
    elseif cmd == "unlock" then
        ns.SetLocked(false); Print("Windows unlocked.")
    elseif cmd == "center" or cmd == "resetsize" then
        ns.ResetWindows()
        Print("Windows moved back to the middle of the screen at normal size.")
    else
        ns.PrintHelp(self)
    end
end

function Gold:Toggle() SetShown(not db.shown) end
function Gold:IsOpen() return ns.IsEnabled("gold") and db.shown end

SLASH_FIELDKITGOLD1 = "/gl"
SLASH_FIELDKITGOLD2 = "/goldlog"
SlashCmdList.FIELDKITGOLD = function(msg) Gold:Slash(msg) end

ns.RegisterDisplay(Gold)
