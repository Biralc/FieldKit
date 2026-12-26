-- Not My Loot: logs group-loot items, who picked Need/Greed/Pass, their rolls and the winner.
local _, ns = ...

local floor, format, tinsert, tremove = math.floor, string.format, table.insert, table.remove

local Loot = ns.RegisterModule("loot", {
    name     = "Not My Loot",
    title    = "Not My Loot: group loot roll log",
    shortcut = "/nml",
    defaults = {
        point      = { "CENTER", "CENTER", 320, 0 },
        shown      = false,
        maxEntries = 200,
        compact    = false,
        autoOpen   = false,
    },
    charDefaults = { log = {}, logVersion = 0 },
    help = {
        tips = {
            "Logs every group loot roll for this character (the last 200 items): who picked Need, Greed or Pass, their rolls and the winner",
            "Hover an item for its tooltip; Shift-click links it in chat, Ctrl-click previews it",
            "Right-click an item to mark one of its rollers naughty or nice",
            "Compact / Detailed button: one line per item, or the full roll breakdown",
            "Can open by itself when a loot roll starts (see the options)",
        },
        commands = {
            { "/nml",                  "show or hide the loot log" },
            { "/nml compact | detailed", "switch the layout" },
            { "/nml auto",             "open automatically when a loot roll starts (on/off)" },
            { "/nml test",             "add example rolls to try the window" },
            { "/nml clear",            "erase the log" },
            { "/nml resetsize",        "default window size" },
            { "/nml center",           "move the window to the middle" },
        },
    },
})

local CHOICE_ORDER = { "Need", "Greed", "Disenchant", "Transmog", "Pass" }
local CHOICE_COLOR = {
    Need = "ff40ff40", Greed = "ffffd100", Disenchant = "ffb070ff",
    Transmog = "ff60c0ff", Pass = "ff909090",
}
local OPEN_TIMEOUT = 600 -- seconds an item stays open for new roll messages

local function Print(msg) ns.Print("Not My Loot", msg) end

-- Since Midnight some chat text can be hidden from addons ("secret").
local function IsSecret(v)
    return issecretvalue and issecretvalue(v) or false
end

---------------------------------------------------------------------------
-- Chat parsing. Patterns are built from the game's own message strings,
-- so they work in any client language.
---------------------------------------------------------------------------
local function Compile(fmt)
    if type(fmt) ~= "string" then return nil end
    local order, isId, n = {}, {}, 0
    local p = fmt:gsub("()%%(%d?)%$?([sd])", function(at, pos, kind)
        n = n + 1
        local argPos = tonumber(pos) or n
        order[n] = argPos
        -- Modern clients start each line with a hidden |HlootHistory:<id>|h[Loot]|h link.
        if fmt:sub(math.max(1, at - 12), at - 1) == "lootHistory:" then isId[argPos] = true end
        return kind == "d" and "\1" or "\2"
    end)
    p = p:gsub("[%(%)%.%+%-%*%?%[%]%^%$%%]", "%%%0")
    p = p:gsub("\1", "(%%d+)")
    p = p:gsub("\2", "(.+)")
    return "^" .. p .. "$", order, isId, n
end

local RULES = {}
local function Rule(globalName, kind, choice)
    local pat, order, isId, n = Compile(_G[globalName])
    if pat then
        RULES[#RULES + 1] = { pat = pat, order = order, isId = isId, n = n, kind = kind, choice = choice }
    end
end

-- Most specific messages first.
Rule("LOOT_ROLL_YOU_WON_NO_SPAM_NEED",     "won", "Need")
Rule("LOOT_ROLL_YOU_WON_NO_SPAM_GREED",    "won", "Greed")
Rule("LOOT_ROLL_YOU_WON_NO_SPAM_DE",       "won", "Disenchant")
Rule("LOOT_ROLL_YOU_WON_NO_SPAM_TRANSMOG", "won", "Transmog")
Rule("LOOT_ROLL_WON_NO_SPAM_NEED",         "won", "Need")
Rule("LOOT_ROLL_WON_NO_SPAM_GREED",        "won", "Greed")
Rule("LOOT_ROLL_WON_NO_SPAM_DE",           "won", "Disenchant")
Rule("LOOT_ROLL_WON_NO_SPAM_TRANSMOG",     "won", "Transmog")
Rule("LOOT_ROLL_YOU_WON",                  "won")
Rule("LOOT_ROLL_ALL_PASSED",               "allpassed")
Rule("LOOT_ROLL_NEED_SELF",                "choice", "Need")
Rule("LOOT_ROLL_GREED_SELF",               "choice", "Greed")
Rule("LOOT_ROLL_DISENCHANT_SELF",          "choice", "Disenchant")
Rule("LOOT_ROLL_TRANSMOG_SELF",            "choice", "Transmog")
Rule("LOOT_ROLL_PASSED_SELF_AUTO",         "choice", "Pass")
Rule("LOOT_ROLL_PASSED_SELF",              "choice", "Pass")
Rule("LOOT_ROLL_ROLLED_NEED",              "roll", "Need")
Rule("LOOT_ROLL_ROLLED_GREED",             "roll", "Greed")
Rule("LOOT_ROLL_ROLLED_DE",                "roll", "Disenchant")
Rule("LOOT_ROLL_ROLLED_TRANSMOG",          "roll", "Transmog")
Rule("LOOT_ROLL_PASSED_AUTO",              "choice", "Pass")
Rule("LOOT_ROLL_PASSED_AUTO_FEMALE",       "choice", "Pass")
Rule("LOOT_ROLL_NEED",                     "choice", "Need")
Rule("LOOT_ROLL_GREED",                    "choice", "Greed")
Rule("LOOT_ROLL_DISENCHANT",               "choice", "Disenchant")
Rule("LOOT_ROLL_TRANSMOG",                 "choice", "Transmog")
Rule("LOOT_ROLL_PASSED",                   "choice", "Pass")
Rule("LOOT_ROLL_WON",                      "won")

-- Each piece is identified by what it looks like, not by its position,
-- so this works no matter how a client orders the message.
local function Parse(msg)
    for _, r in ipairs(RULES) do
        local caps = { msg:match(r.pat) }
        if caps[1] then
            local out = { kind = r.kind, choice = r.choice }
            for i, v in ipairs(caps) do
                local pos = r.order[i] or i
                if r.isId[pos] then
                    out.id = tonumber(v)
                elseif v:find("|Hitem:") or v:find("|Hbattlepet:") then
                    out.item = v
                elseif v:match("^%d+$") then
                    out.roll = v
                else
                    out.name = v
                end
            end
            if out.item then return out end
        end
    end
end

local function CleanName(name)
    if not name then return nil end
    name = name:gsub("|H.-|h(.-)|h", "%1")
    name = name:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    name = name:gsub("^%[(.*)%]$", "%1")
    -- Drop trailing extras such as "(Greed - 47)" or "+ Role Bonus".
    name = name:gsub("%s*%b()%s*$", ""):gsub("%s+%+.*$", "")
    name = name:match("^%s*(.-)%s*$")
    if name == YOU or name:lower() == "you" then return UnitName("player") end
    if Ambiguate then name = Ambiguate(name, "short") end
    return name
end

local function ItemKey(link)
    return link and (link:match("|H(item:[%-%d:]+)") or link)
end

---------------------------------------------------------------------------
-- Log entries (newest first)
---------------------------------------------------------------------------
local function FindOpen(key, id)
    local now = time()
    local log = Loot.cdb.log
    if id then
        for _, e in ipairs(log) do
            if now - e.t > OPEN_TIMEOUT then break end
            if e.histID == id then return e end
        end
    end
    for _, e in ipairs(log) do
        if now - e.t > OPEN_TIMEOUT then break end
        if e.key == key and not e.done and (not id or not e.histID) then return e end
    end
end

local function NewEntry(link)
    local log = Loot.cdb.log
    local e = {
        t = time(), link = link, key = ItemKey(link),
        zone = GetRealZoneText and GetRealZoneText() or "",
        players = {}, order = {},
    }
    tinsert(log, 1, e)
    while #log > Loot.db.maxEntries do tremove(log) end
    return e
end

-- Same player written two ways ("Name" and "Name-Realm") counts once.
local function SameName(a, b)
    if a == b then return true end
    local short, long = a, b
    if #short > #long then short, long = long, short end
    local nextChar = long:sub(#short + 1, #short + 1)
    return long:sub(1, #short) == short and (nextChar == "-" or nextChar == " ")
end

local function GetPlayer(e, name)
    if not e.players[name] then
        for _, existing in ipairs(e.order) do
            if SameName(existing, name) then name = existing; break end
        end
    end
    local p = e.players[name]
    if not p then
        -- Keep the full name while the player is still in the group.
        local full, unit = ns.ResolveName(name)
        local _, class = UnitClass(unit or name)
        p = { class = class, full = full }
        e.players[name] = p
        tinsert(e.order, name)
    end
    return p
end

function Loot:OnLootMessage(msg)
    if IsSecret(msg) or type(msg) ~= "string" then return end
    local info = Parse(msg)
    if not info or not info.item then return end

    local e = FindOpen(ItemKey(info.item), info.id) or NewEntry(info.item)
    if info.id then e.histID = info.id end
    local name = info.name and CleanName(info.name) or UnitName("player")

    if info.kind == "choice" then
        GetPlayer(e, name).choice = info.choice
    elseif info.kind == "roll" then
        local p = GetPlayer(e, name)
        p.choice = p.choice or info.choice
        p.roll = tonumber(info.roll)
    elseif info.kind == "won" then
        local p = GetPlayer(e, name)
        for n, q in pairs(e.players) do if q == p then name = n end end
        e.winner, e.done = name, true
        p.choice = p.choice or info.choice
        if info.roll then p.roll = tonumber(info.roll) end
    elseif info.kind == "allpassed" then
        e.allPassed, e.done = true, true
    end
    self:QueueRefresh()
end

---------------------------------------------------------------------------
-- UI
---------------------------------------------------------------------------
local frame = ns.CreatePanel("FieldKitLootFrame", 380, 440)
frame:SetFrameStrata("HIGH")
frame:SetToplevel(true)
frame:SetResizable(true)
if frame.SetResizeBounds then
    frame:SetResizeBounds(280, 150, 1000, 1000)
elseif frame.SetMinResize then
    frame:SetMinResize(280, 150); frame:SetMaxResize(1000, 1000)
end

local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
title:SetPoint("TOPLEFT", 12, -11)
title:SetText("Not My Loot")

local count = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
count:SetPoint("LEFT", title, "RIGHT", 8, 0)

local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
close:SetPoint("TOPRIGHT", -2, -2)
close:SetScript("OnClick", function() Loot:SetShown(false) end)

StaticPopupDialogs["FIELDKIT_CLEAR_LOOT"] = {
    text = "Clear the Not My Loot log?",
    button1 = YES, button2 = NO,
    OnAccept = function() Loot:Clear() end,
    timeout = 0, whileDead = true, hideOnEscape = true,
}

local clear = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
clear:SetSize(56, 20)
clear:SetPoint("RIGHT", close, "LEFT", -2, 0)
clear:SetText("Clear")
clear:SetScript("OnClick", function() StaticPopup_Show("FIELDKIT_CLEAR_LOOT") end)

local modeBtn = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
modeBtn:SetSize(76, 20)
modeBtn:SetPoint("RIGHT", clear, "LEFT", -4, 0)
modeBtn:SetScript("OnClick", function() Loot:SetCompact(not Loot.db.compact) end)

local scroll = CreateFrame("ScrollFrame", "FieldKitLootScroll", frame, "UIPanelScrollFrameTemplate")
scroll:SetPoint("TOPLEFT", 10, -34)
scroll:SetPoint("BOTTOMRIGHT", -30, 20)
local content = CreateFrame("Frame", nil, scroll)
content:SetSize(330, 1)
scroll:SetScrollChild(content)

local empty = frame:CreateFontString(nil, "OVERLAY", "GameFontDisable")
empty:SetPoint("CENTER", scroll, "CENTER", 0, 0)
empty:SetWidth(240)
empty:SetText("No group loot rolls yet.\nItems show up here as soon as a Need/Greed roll starts.\n\nType /nml test to see an example.")

-- Drag the bottom-right corner to resize.
local grip = CreateFrame("Button", nil, frame)
grip:SetSize(16, 16)
grip:SetPoint("BOTTOMRIGHT", -4, 4)
grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
grip:SetScript("OnMouseDown", function() frame:StartSizing("BOTTOMRIGHT") end)
grip:SetScript("OnMouseUp", function()
    frame:StopMovingOrSizing()
    ns.SavePosition(frame, Loot.db)
    Loot.db.size = { frame:GetWidth(), frame:GetHeight() }
    Loot:Refresh()
end)
frame:SetScript("OnSizeChanged", function() Loot:QueueRefresh() end)

local function ColorName(name, class)
    local c = class and ((C_ClassColor and C_ClassColor.GetClassColor(class)) or (RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]))
    if not c then return name end
    if c.WrapTextInColorCode then return c:WrapTextInColorCode(name) end
    return format("|cff%02x%02x%02x%s|r", floor(c.r * 255), floor(c.g * 255), floor(c.b * 255), name)
end

local function ColorChoice(choice)
    return format("|c%s%s|r", CHOICE_COLOR[choice] or "ffffffff", choice)
end

local function ItemIcon(link)
    local id = link and tonumber(link:match("item:(%d+)"))
    local icon
    if id then
        if C_Item and C_Item.GetItemIconByID then icon = C_Item.GetItemIconByID(id)
        elseif GetItemIcon then icon = GetItemIcon(id) end
    end
    return icon or 134400 -- question mark
end

-- Players grouped by choice, highest roll first.
local function Group(e)
    local groups = {}
    for _, name in ipairs(e.order) do
        local p = e.players[name]
        local choice = p.choice or "Pass"
        groups[choice] = groups[choice] or {}
        tinsert(groups[choice], { name = name, p = p })
    end
    for _, list in pairs(groups) do
        table.sort(list, function(a, b) return (a.p.roll or -1) > (b.p.roll or -1) end)
    end
    return groups
end

-- "Winner: Rodrigo Erva Need 27" (sep is "" for detailed, ", " for compact)
local function WinnerText(e, sep)
    if e.allPassed then return "|cff909090Everyone passed|r" end
    if not e.winner then
        if time() - e.t > OPEN_TIMEOUT then return "|cff909090No result seen|r" end
        return "|cff909090Rolling...|r"
    end
    local p = e.players[e.winner] or {}
    local s = "|cffffd100Winner:|r " .. ColorName(e.winner, p.class)
    if p.choice then s = s .. (sep ~= "" and sep or " ") .. ColorChoice(p.choice) end
    if p.roll then s = s .. " |cffffffff" .. p.roll .. "|r" end
    return s
end

local function DetailText(e)
    local groups, lines = Group(e), {}
    for _, choice in ipairs(CHOICE_ORDER) do
        local list = groups[choice]
        if list then
            local parts = {}
            for _, x in ipairs(list) do
                local s = ColorName(x.name, x.p.class)
                if x.p.roll then s = s .. " |cffffffff" .. x.p.roll .. "|r" end
                parts[#parts + 1] = s
            end
            lines[#lines + 1] = ColorChoice(choice) .. ": " .. table.concat(parts, ", ")
        end
    end
    lines[#lines + 1] = WinnerText(e, "")
    return table.concat(lines, "\n")
end

-- "Winner: Rodrigo Erva, Need 27, N:2, G:3, P:1"
local SHORT = { Need = "N", Greed = "G", Disenchant = "D", Transmog = "T", Pass = "P" }
local function CompactText(e)
    local groups = Group(e)
    local parts = { WinnerText(e, ", ") }
    for _, choice in ipairs(CHOICE_ORDER) do
        local n = groups[choice] and #groups[choice] or 0
        if n > 0 or choice == "Need" or choice == "Greed" then
            parts[#parts + 1] = format("|c%s%s:%d|r", CHOICE_COLOR[choice], SHORT[choice], n)
        end
    end
    return table.concat(parts, ", ")
end

local DID = {
    Need = "Needed on %s", Greed = "Rolled greed on %s", Disenchant = "Rolled disenchant on %s",
    Transmog = "Rolled transmog on %s", Pass = "Passed on %s",
}

function Loot:ShowTagMenu(owner, e)
    local non = ns.GetModule("non")
    if not (non and ns.IsEnabled("non") and MenuUtil and MenuUtil.CreateContextMenu) then return end
    local item = e.link and e.link:match("%[(.-)%]") or "an item"
    local me = UnitName("player")
    GameTooltip:Hide()
    MenuUtil.CreateContextMenu(owner, function(_, root)
        root:CreateTitle("Naughty or Nice")
        for _, name in ipairs(e.order) do
            if not SameName(name, me) then
                local p = e.players[name]
                local reason = format(DID[p.choice or "Pass"] or "Rolled on %s", item)
                local sub = root:CreateButton(ColorName(name, p.class))
                sub:CreateButton("Mark naughty", function() non:Edit(p.full or ns.ResolveName(name), "naughty", reason) end)
                sub:CreateButton("Mark nice", function() non:Edit(p.full or ns.ResolveName(name), "nice", reason) end)
            end
        end
    end)
end

local rows = {}
local function GetRow(i)
    if rows[i] then return rows[i] end
    local r = CreateFrame("Button", nil, content)

    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.bg:SetColorTexture(1, 1, 1, 0.04)

    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)

    -- Detailed mode
    r.meta = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    r.meta:SetPoint("TOPRIGHT", -6, -7)
    r.meta:SetJustifyH("RIGHT")

    r.name = r:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    r.name:SetPoint("TOPLEFT", r.icon, "TOPRIGHT", 7, -1)
    r.name:SetPoint("RIGHT", r.meta, "LEFT", -6, 0)
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)

    r.rolls = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.rolls:SetPoint("TOPLEFT", r.name, "BOTTOMLEFT", 0, -5)
    r.rolls:SetJustifyH("LEFT")
    r.rolls:SetSpacing(3)

    -- Compact mode
    r.line = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.line:SetPoint("LEFT", r.icon, "RIGHT", 6, 0)
    r.line:SetPoint("RIGHT", r, "RIGHT", -6, 0)
    r.line:SetJustifyH("LEFT")
    r.line:SetWordWrap(false)

    r:SetScript("OnEnter", function(self)
        self.bg:SetColorTexture(1, 1, 1, 0.09)
        if not self.entry then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        if self.entry.link then GameTooltip:SetHyperlink(self.entry.link) end
        if Loot.db.compact then
            -- Compact rows show the full roll breakdown on hover.
            GameTooltip:AddLine(" ")
            for line in DetailText(self.entry):gmatch("[^\n]+") do
                GameTooltip:AddLine(line, 1, 1, 1, true)
            end
        end
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function(self)
        self.bg:SetColorTexture(1, 1, 1, 0.04)
        GameTooltip:Hide()
    end)
    -- Shift-click links the item in chat, Ctrl-click opens the dressing room.
    -- Right-click picks a player to mark in Naughty or Nice.
    r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    r:SetScript("OnClick", function(self, button)
        if button == "RightButton" then
            if self.entry then Loot:ShowTagMenu(self, self.entry) end
            return
        end
        if self.entry and self.entry.link and HandleModifiedItemClick then
            HandleModifiedItemClick(self.entry.link)
        end
    end)

    rows[i] = r
    return r
end

function Loot:Refresh()
    if not frame:IsShown() then return end
    local log = self.cdb.log
    local compact = self.db.compact
    local W = math.max(floor(scroll:GetWidth()), 200)
    local today = date("%x")
    content:SetWidth(W)
    modeBtn:SetText(compact and "Detailed" or "Compact")

    local y = 0
    for i, e in ipairs(log) do
        local r = GetRow(i)
        r.entry = e
        r:SetWidth(W)
        r.icon:SetTexture(e.icon or ItemIcon(e.link))
        r.icon:ClearAllPoints()
        local h
        if compact then
            r.icon:SetSize(18, 18)
            r.icon:SetPoint("LEFT", 4, 0)
            r.name:Hide(); r.meta:Hide(); r.rolls:Hide()
            r.line:SetText(e.link .. "  " .. CompactText(e))
            r.line:Show()
            h = 24
        else
            r.icon:SetSize(30, 30)
            r.icon:SetPoint("TOPLEFT", 5, -5)
            r.line:Hide()
            local when = date("%x", e.t) == today and date("%H:%M", e.t) or date("%b %d %H:%M", e.t)
            r.meta:SetText(e.zone ~= "" and (when .. " - " .. e.zone) or when)
            r.name:SetText(e.link)
            r.rolls:SetWidth(W - 50)
            r.rolls:SetText(DetailText(e))
            r.name:Show(); r.meta:Show(); r.rolls:Show()
            h = math.max(40, 6 + r.name:GetStringHeight() + 5 + r.rolls:GetStringHeight() + 8)
        end
        r:SetHeight(h)
        r:ClearAllPoints()
        r:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
        r:Show()
        y = y + h + (compact and 2 or 4)
    end
    for i = #log + 1, #rows do rows[i]:Hide() end
    content:SetHeight(math.max(y, 1))
    empty:SetShown(#log == 0)
    count:SetText(#log == 1 and "1 item" or (#log .. " items"))
end

local refreshQueued = false
function Loot:QueueRefresh()
    if refreshQueued then return end
    refreshQueued = true
    C_Timer.After(0.1, function()
        refreshQueued = false
        Loot:Refresh()
    end)
end

function Loot:SetShown(show)
    self.db.shown = show
    if show then frame:Show(); self:Refresh() else frame:Hide() end
    ns.RefreshOptions()
end

function Loot:SetCompact(on)
    self.db.compact = on and true or false
    self:Refresh()
end

function Loot:Clear()
    wipe(self.cdb.log)
    self:Refresh()
    Print("Log cleared.")
end

function Loot:OnLoad()
    if self.cdb.logVersion ~= 2 then
        wipe(self.cdb.log)
        self.cdb.logVersion = 2
    end
    frame.store = self.db
    if self.db.size then frame:SetSize(self.db.size[1], self.db.size[2]) end
    ns.RestorePosition(frame, self.db)
    if self.db.shown and ns.IsEnabled("loot") then self:SetShown(true) end
end

-- Turned off: hide the window. Rolls are not logged while off.
function Loot:OnDisable()
    frame:Hide()
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local events = CreateFrame("Frame")
events:RegisterEvent("START_LOOT_ROLL")
events:RegisterEvent("CHAT_MSG_LOOT")
events:SetScript("OnEvent", function(_, event, arg1)
    if not Loot.cdb or not ns.IsEnabled("loot") then return end
    if event == "CHAT_MSG_LOOT" then
        Loot:OnLootMessage(arg1)
    elseif event == "START_LOOT_ROLL" then
        local rollID = arg1
        local link = GetLootRollItemLink and GetLootRollItemLink(rollID)
        if not link or IsSecret(link) then return end
        local e = FindOpen(ItemKey(link))
        if not e or (e.rollID and e.rollID ~= rollID) then e = NewEntry(link) end
        e.rollID = rollID
        if GetLootRollItemInfo then
            local texture = GetLootRollItemInfo(rollID)
            if texture and not IsSecret(texture) then e.icon = texture end
        end
        if Loot.db.autoOpen and not frame:IsShown() then Loot:SetShown(true) end
        Loot:QueueRefresh()
    end
end)

---------------------------------------------------------------------------
-- Test data, so the window can be tried without a group
---------------------------------------------------------------------------
function Loot:Test()
    local me = UnitName("player")
    local function LinkFor(id)
        local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        local _, link = getInfo(id)
        return link or format("|cffffffff|Hitem:%d::::::::::::|h[Item %d]|h|r", id, id)
    end
    local feed, histID = {}, 900000
    -- Forever's messages carry a hidden loot ID first; Classic's don't.
    local function add(globalName, ...)
        local f = _G[globalName]
        if not f then return end
        if f:find("lootHistory:") then
            feed[#feed + 1] = format(f, histID, ...)
        else
            feed[#feed + 1] = format(f, ...)
        end
    end

    local a = LinkFor(4306) -- Silk Cloth
    add("LOOT_ROLL_NEED", "Grommash", a)
    add("LOOT_ROLL_GREED", "Jaina", a)
    add("LOOT_ROLL_GREED_SELF", a)
    add("LOOT_ROLL_PASSED", "Thrall", a)
    add("LOOT_ROLL_ROLLED_NEED", 87, a, "Grommash")
    add("LOOT_ROLL_ROLLED_GREED", 54, a, "Jaina")
    add("LOOT_ROLL_ROLLED_GREED", 31, a, me)
    add("LOOT_ROLL_WON", "Grommash", a)

    histID = histID + 1
    local b = LinkFor(4338) -- Mageweave Cloth
    add("LOOT_ROLL_GREED", "Jaina", b)
    add("LOOT_ROLL_GREED_SELF", b)
    add("LOOT_ROLL_PASSED", "Thrall", b)
    add("LOOT_ROLL_ROLLED_GREED", 12, b, "Jaina")
    add("LOOT_ROLL_ROLLED_GREED", 77, b, me)
    add("LOOT_ROLL_YOU_WON", b)

    histID = histID + 1
    local c = LinkFor(2589) -- Linen Cloth
    add("LOOT_ROLL_PASSED_SELF", c)
    add("LOOT_ROLL_PASSED", "Jaina", c)
    add("LOOT_ROLL_GREED", "Grommash", c)
    add("LOOT_ROLL_ROLLED_GREED", 64, c, "Grommash")
    add("LOOT_ROLL_PASSED", "Thrall", c)
    add("LOOT_ROLL_WON", "Grommash", c)

    for _, m in ipairs(feed) do self:OnLootMessage(m) end
    self:SetShown(true)
    Print("Added 3 example items. Use /nml clear to remove them.")
end

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------
function Loot:Slash(msg)
    local cmd = (msg or ""):lower():match("^%s*(%S*)")
    if cmd == "" or cmd == "toggle" then
        self:SetShown(not frame:IsShown())
    elseif cmd == "show" then
        self:SetShown(true)
    elseif cmd == "hide" then
        self:SetShown(false)
    elseif cmd == "clear" then
        StaticPopup_Show("FIELDKIT_CLEAR_LOOT")
    elseif cmd == "compact" then
        self:SetCompact(true); self:SetShown(true)
    elseif cmd == "detailed" then
        self:SetCompact(false); self:SetShown(true)
    elseif cmd == "resetsize" then
        self.db.size = nil
        frame:SetSize(380, 440); self:Refresh()
    elseif cmd == "test" then
        self:Test()
    elseif cmd == "center" then
        self.db.point = { "CENTER", "CENTER", 0, 0 }
        ns.RestorePosition(frame, self.db)
    elseif cmd == "auto" then
        self:SetAutoOpen(not self.db.autoOpen)
    else
        ns.PrintHelp(self)
    end
end

function Loot:Toggle() self:SetShown(not frame:IsShown()) end
function Loot:IsOpen() return frame:IsShown() end

function Loot:SetAutoOpen(on)
    self.db.autoOpen = on and true or false
    Print(self.db.autoOpen and "Will open by itself when a loot roll starts." or "Will no longer open by itself.")
    ns.RefreshOptions()
end

SLASH_FIELDKITLOOT1 = "/nml"
SLASH_FIELDKITLOOT2 = "/notmyloot"
SlashCmdList.FIELDKITLOOT = function(msg) Loot:Slash(msg) end
