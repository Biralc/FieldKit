-- Field Kit core: shared helpers, saved variables, the module list,
-- module on/off, the shared XP/Gold windows, options and the minimap button.
local ADDON_NAME, ns = ...

ns.modules  = {}
ns.displays = {} -- modules that live in the shared windows, in tab order

local floor, max, min, format = math.floor, math.max, math.min, string.format

function ns.Print(prefix, msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99" .. prefix .. "|r: " .. msg)
end

---------------------------------------------------------------------------
-- Player names. Forever players have a first name and a surname
-- ("Jon Doe"); on Retail a full name is "Name-Realm".
---------------------------------------------------------------------------
-- The game can hide some values from addons ("secret"). Never use those.
function ns.IsSecret(v)
    return issecretvalue and issecretvalue(v) or false
end

function ns.UsesSurnames()
    return RegionalUniqueNamesEnabled and RegionalUniqueNamesEnabled() or false
end

-- second: the surname on Forever, the realm (or nil for our own) on Retail.
function ns.JoinName(first, second)
    if ns.IsSecret(first) or ns.IsSecret(second) then return nil end
    if type(first) ~= "string" or first == "" or first == UNKNOWNOBJECT then return nil end
    if ns.UsesSurnames() then
        if first:find(" ") or not second or second == "" then return first end
        return first .. " " .. second
    end
    if first:find("-", 1, true) then return first end
    if not second or second == "" then
        second = GetNormalizedRealmName and GetNormalizedRealmName() or ""
    end
    return second ~= "" and (first .. "-" .. second) or first
end

-- Full name of a player unit, or nil if it isn't a player or isn't known yet.
function ns.FullName(unit)
    if not unit or ns.IsSecret(unit) or not UnitExists(unit) or not UnitIsPlayer(unit) then return nil end
    return ns.JoinName((UnitNameUnmodified or UnitName)(unit))
end

function ns.GroupUnits()
    local units = {}
    if IsInRaid() then
        for i = 1, GetNumGroupMembers() do units[i] = "raid" .. i end
    elseif IsInGroup() then
        for i = 1, GetNumGroupMembers() - 1 do units[i] = "party" .. i end
    end
    return units
end

-- Turn a name from chat into a full name, using the group when only part of
-- the name is given. Returns the full name (nil if it can't be sure) and unit.
function ns.ResolveName(name)
    if not name or name == "" then return nil end
    local want, found, foundUnit = name:lower(), nil, nil
    for _, unit in ipairs(ns.GroupUnits()) do
        local full = ns.FullName(unit)
        if full then
            local low = full:lower()
            if low == want then return full, unit end
            if low:match("^[^ %-]+") == want then
                if found and found ~= full then return nil end -- two people share it
                found, foundUnit = full, unit
            end
        end
    end
    if found then return found, foundUnit end
    if ns.UsesSurnames() and not name:find(" ") then return nil end
    return ns.JoinName(name)
end

---------------------------------------------------------------------------
-- AFK clock, shared by XP Rate and Gold Log so they always agree.
-- It counts from the moment the game marks you AFK.
---------------------------------------------------------------------------
local afkTotal, afkSince = 0, nil

-- Seconds this character has been AFK. Only ever goes up, so the AFK time of
-- a session is the clock now minus the clock when it started.
function ns.AfkClock()
    return afkTotal + (afkSince and GetTime() - afkSince or 0)
end

-- GetTime() with AFK time taken out: it stands still while you're AFK.
function ns.ActiveClock()
    return GetTime() - ns.AfkClock()
end

local function UpdateAfk()
    local away = UnitIsAFK("player")
    if ns.IsSecret(away) then away = false end -- hidden in some dungeons and raids
    if away and not afkSince then
        afkSince = GetTime()
    elseif not away and afkSince then
        afkTotal, afkSince = ns.AfkClock(), nil
    end
end

local afkEvents = CreateFrame("Frame")
afkEvents:RegisterEvent("PLAYER_FLAGS_CHANGED")
afkEvents:RegisterEvent("PLAYER_ENTERING_WORLD")
afkEvents:RegisterEvent("PLAYER_LOGOUT")
afkEvents:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGOUT" then
        FieldKitCharDB.afkTotal = ns.AfkClock()
    else
        UpdateAfk()
    end
end)

-- "Field Kit 1.7.0". The number comes from the TOC, which is filled in when a
-- release is built. A working copy has no number yet, so it says "dev".
local function TitleText()
    local get = C_AddOns and C_AddOns.GetAddOnMetadata or GetAddOnMetadata
    local v = get and get(ADDON_NAME, "Version") or ""
    v = v:match("^v?(%d.*)$") or "dev"
    return "Field Kit |cff909090" .. v .. "|r"
end

-- Modules call this when their file loads; settings are attached on ADDON_LOADED.
function ns.RegisterModule(key, mod)
    mod.key = key
    ns.modules[#ns.modules + 1] = mod
    return mod
end

function ns.GetModule(key)
    for _, mod in ipairs(ns.modules) do
        if mod.key == key then return mod end
    end
end

local function ApplyDefaults(t, defaults)
    for k, v in pairs(defaults) do
        if t[k] == nil then
            if type(v) == "table" then
                local copy = {}
                ApplyDefaults(copy, v)
                t[k] = copy
            else
                t[k] = v
            end
        elseif type(v) == "table" and type(t[k]) == "table" then
            ApplyDefaults(t[k], v)
        end
    end
end

function ns.SavePosition(frame, store)
    local point, _, relPoint, x, y = frame:GetPoint()
    store.point = { point, relPoint, x, y }
end

function ns.RestorePosition(frame, store)
    local p = store.point
    frame:ClearAllPoints()
    frame:SetPoint(p[1], UIParent, p[2], p[3], p[4])
end

-- A dark, movable panel used by every module.
function ns.CreatePanel(name, width, height)
    local f = CreateFrame("Frame", name, UIParent, BackdropTemplateMixin and "BackdropTemplate")
    f:SetSize(width, height)
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetBackdrop({
        bgFile   = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 14,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    f:SetBackdropColor(0, 0, 0, 0.8)
    f:SetBackdropBorderColor(0.4, 0.4, 0.4, 1)
    f:SetScript("OnDragStart", function(self)
        if not (self.IsLocked and self:IsLocked()) then self:StartMoving() end
    end)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        if self.store then ns.SavePosition(self, self.store) end
    end)
    f:Hide()
    return f
end

-- One "label ........ value" line. Returns the value and label font strings.
function ns.AddRow(frame, y, label)
    local l = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    l:SetPoint("TOPLEFT", 10, y)
    l:SetTextColor(0.8, 0.8, 0.8)
    l:SetText(label)
    local v = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    v:SetPoint("TOPRIGHT", -10, y)
    v:SetJustifyH("RIGHT")
    return v, l
end

-- Session logs: put the sessions of a day under one row. Takes sessions
-- newest first; returns rows to show. A day with one session stays a plain row.
-- open: [day] = true for days that are opened. sum(items) returns the day's totals.
function ns.GroupByDay(list, open, sum)
    local days, order = {}, {}
    for _, h in ipairs(list) do
        local day = date("%Y-%m-%d", h.date) -- the day it started
        if not days[day] then
            days[day] = {}
            order[#order + 1] = day
        end
        table.insert(days[day], h)
    end
    local out = {}
    for _, day in ipairs(order) do
        local items = days[day]
        if #items == 1 then
            out[#out + 1] = { session = items[1] }
        else
            local total = sum(items)
            total.date, total.count = items[1].date, #items
            out[#out + 1] = { session = total, day = day, open = open[day] }
            if open[day] then
                for _, h in ipairs(items) do out[#out + 1] = { session = h, inDay = true } end
            end
        end
    end
    return out
end

function ns.SessionDateText(row)
    local h = row.session
    if row.day then
        return format("|cffffd100%s|r  %s |cff909090(%d sessions)|r", row.open and "-" or "+", date("%b %d", h.date), h.count)
    elseif h.current then
        return (row.inDay and "      " or "") .. "|cff40ff40Now|r  " .. date("%H:%M", h.date)
    elseif row.inDay then
        return "      " .. date("%H:%M", h.date)
    end
    return date("%b %d %Y  %H:%M", h.date)
end

---------------------------------------------------------------------------
-- Module on/off
---------------------------------------------------------------------------
function ns.IsEnabled(key)
    return not (ns.ui and ns.ui.enabled[key] == false)
end

function ns.SetEnabled(key, on)
    local mod = ns.GetModule(key)
    on = on and true or false
    if not mod or ns.IsEnabled(key) == on then return end
    ns.ui.enabled[key] = on
    if on then
        if mod.OnEnable then mod:OnEnable() end
    else
        if mod.OnDisable then mod:OnDisable() end
    end
    ns.Layout()
    ns.RefreshOptions()
    ns.Print("Field Kit", format("%s turned %s.", mod.name or key, on and "on" or "off"))
end

function ns.SetCompact(key, on)
    local mod = ns.GetModule(key)
    if not (mod and mod.db) then return end
    mod.db.compact = on and true or false
    ns.Layout()
    ns.RefreshOptions()
end

function ns.SetLocked(on)
    ns.ui.locked = on and true or false
    ns.RefreshOptions()
end

---------------------------------------------------------------------------
-- Shared windows for XP Rate and Gold Log.
-- Each display module makes two content frames (mod.full, mod.compact) with
-- ns.CreateContent. Windows ("hosts") hold them: one "dock" window with tabs,
-- or one window per module when split apart.
---------------------------------------------------------------------------
local HEADER_H = 24
local hosts = {}
local SaveHost

function ns.RegisterDisplay(mod)
    ns.displays[#ns.displays + 1] = mod
end

local function VisibleDisplays()
    local list = {}
    for _, mod in ipairs(ns.displays) do
        if ns.IsEnabled(mod.key) and mod.db and mod.db.shown then list[#list + 1] = mod end
    end
    return list
end

function ns.CreateContent(mod, width, height)
    local f = CreateFrame("Frame", nil, UIParent)
    f.baseWidth = width
    f:SetSize(width, height)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    -- Dragging the content moves the window it sits in.
    f:SetScript("OnDragStart", function(self)
        local h = self:GetParent()
        if h and h.isHost and not ns.ui.locked then h:StartMoving() end
    end)
    f:SetScript("OnDragStop", function(self)
        local h = self:GetParent()
        if h and h.isHost then h:StopMovingOrSizing(); SaveHost(h) end
    end)
    f:SetScript("OnMouseUp", function(_, button)
        if mod.OnContentClick then mod:OnContentClick(button) end
    end)
    f:SetScript("OnEnter", function(self)
        if not mod.OnContentTooltip then return end
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        mod:OnContentTooltip(GameTooltip)
        GameTooltip:AddLine("Drag to move" .. (ns.ui.locked and " (locked)" or ""), 1, 1, 1)
        GameTooltip:AddLine("Drag the bottom-right corner to resize", 1, 1, 1)
        GameTooltip:AddLine("/fk options - turn modules on or off", 0.7, 0.7, 0.7)
        GameTooltip:Show()
    end)
    f:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f:Hide()
    return f
end

-- Window positions are saved by the top-left corner (in UIParent units)
-- so resizing and growing never move the window.
local function HostStore(id)
    local s = ns.ui.hosts[id]
    if not s then s = {}; ns.ui.hosts[id] = s end
    return s
end

SaveHost = function(h)
    local s = h:GetScale()
    local st = HostStore(h.id)
    st.left, st.top, st.scale = h:GetLeft() * s, h:GetTop() * s, s
end

local function PlaceHost(h, left, top, scale)
    h:SetScale(scale)
    h:ClearAllPoints()
    h:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left / scale, top / scale)
end

local function RestoreHost(h)
    local st = HostStore(h.id)
    if not st.left then
        st.left = UIParent:GetWidth() / 2 - 115 + (h.id == "gold" and 250 or 0)
        st.top = UIParent:GetHeight() / 2 + 260
    end
    PlaceHost(h, st.left, st.top, st.scale or 1)
end

local function SmallButton(parent, width)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, 16)
    if b.SetNormalFontObject then
        b:SetNormalFontObject("GameFontHighlightSmall")
        b:SetHighlightFontObject("GameFontHighlightSmall")
    end
    b:SetScript("OnEnter", function(self)
        if not self.tip then return end
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(self.tip, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return b
end

local Fit -- defined below

local function GetTab(h, i)
    if h.tabs[i] then return h.tabs[i] end
    local t = CreateFrame("Button", nil, h)
    t:SetHeight(18)
    t.text = t:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    t.text:SetPoint("CENTER", 0, 1)
    t.line = t:CreateTexture(nil, "ARTWORK")
    t.line:SetColorTexture(1, 0.82, 0, 1)
    t.line:SetPoint("BOTTOMLEFT", 3, 0)
    t.line:SetPoint("BOTTOMRIGHT", -3, 0)
    t.line:SetHeight(2)
    local hl = t:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.08)
    t:RegisterForDrag("LeftButton")
    t:SetScript("OnClick", function(self)
        ns.ui.activeTab = self.key
        ns.Layout()
    end)
    t:SetScript("OnDragStart", function() end)
    -- Dropping a tab outside the window splits it off into its own window.
    t:SetScript("OnDragStop", function(self)
        if not h:IsMouseOver() then ns.Split(self.key) end
    end)
    t:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(self.text:GetText())
        GameTooltip:AddLine("Click to show", 1, 1, 1)
        GameTooltip:AddLine("Drag out of the window to split it off", 1, 1, 1)
        GameTooltip:Show()
    end)
    t:SetScript("OnLeave", function() GameTooltip:Hide() end)
    h.tabs[i] = t
    return t
end

local function CreateHost(id)
    local h = ns.CreatePanel("FieldKitWindow_" .. id, 230, 100)
    h.id, h.isHost, h.tabs = id, true, {}
    h.IsLocked = function() return ns.ui.locked end
    h:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        SaveHost(self)
    end)

    h.title = h:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    h.title:SetPoint("TOPLEFT", 10, -8)

    h.splitBtn = SmallButton(h, 36)
    h.splitBtn:SetPoint("TOPRIGHT", -6, -5)
    h.splitBtn:SetScript("OnClick", function()
        if h.id == "dock" then ns.Split() else ns.Join(h.id) end
    end)

    h.modeBtn = SmallButton(h, 20)
    h.modeBtn:SetScript("OnClick", function()
        local mods = h.shownMods or {}
        local target = not (mods[1] and mods[1].db.compact)
        for _, m in ipairs(mods) do m.db.compact = target end
        ns.Layout()
        ns.RefreshOptions()
    end)

    -- Opens the module's own settings, for modules that have some.
    h.setupBtn = SmallButton(h, 20)
    h.setupBtn:SetText("...")
    h.setupBtn:SetPoint("RIGHT", h.modeBtn, "LEFT", -2, 0)
    h.setupBtn:SetScript("OnClick", function()
        local m = h.shownMods and h.shownMods[1]
        if m and m.OpenSetup then m:OpenSetup() end
    end)

    -- Drag the bottom-right corner to make the whole window bigger or smaller.
    local grip = CreateFrame("Button", nil, h)
    grip:SetSize(14, 14)
    grip:SetPoint("BOTTOMRIGHT", -3, 3)
    grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    grip:SetScript("OnMouseDown", function(self)
        if ns.ui.locked then return end
        local s0 = h:GetScale()
        local left, top = h:GetLeft() * s0, h:GetTop() * s0
        local uiScale = UIParent:GetEffectiveScale()
        local startX = GetCursorPosition() / uiScale
        local startW = h:GetWidth() * s0
        self:SetScript("OnUpdate", function()
            local x = GetCursorPosition() / uiScale
            local s = max(0.6, min(2.5, s0 * (startW + x - startX) / startW))
            PlaceHost(h, left, top, s)
        end)
    end)
    grip:SetScript("OnMouseUp", function(self)
        self:SetScript("OnUpdate", nil)
        SaveHost(h)
    end)
    h.grip = grip

    hosts[id] = h
    return h
end

Fit = function(h)
    local members = h.members
    if not members or #members == 0 then return end

    -- Which modules' content is visible in this window right now.
    local shown
    if h.mode == "tabs" then
        local active = members[1]
        for _, m in ipairs(members) do
            if m.key == ns.ui.activeTab then active = m end
        end
        shown = { active }
    else
        shown = members
    end
    h.shownMods = shown

    -- Header: tabs, or a title.
    for _, t in ipairs(h.tabs) do t:Hide() end
    if h.mode == "tabs" then
        h.title:Hide()
        local x = 6
        for i, m in ipairs(members) do
            local t = GetTab(h, i)
            t.key = m.key
            t.text:SetText(m.name)
            t:SetWidth(t.text:GetStringWidth() + 14)
            t:ClearAllPoints()
            t:SetPoint("TOPLEFT", x, -4)
            x = x + t:GetWidth() + 2
            local on = (m == shown[1])
            t.line:SetShown(on)
            if on then t.text:SetTextColor(1, 0.82, 0) else t.text:SetTextColor(0.6, 0.6, 0.6) end
            t:Show()
        end
    else
        h.title:SetText(h.mode == "stack" and "Field Kit" or members[1].name)
        h.title:Show()
    end

    -- Content, stacked under the header.
    local width = 0
    for _, m in ipairs(shown) do
        local c = m.db.compact and m.compact or m.full
        width = max(width, c.baseWidth)
    end
    h:SetWidth(width)

    local isShown = {}
    for _, m in ipairs(shown) do isShown[m] = true end
    for _, m in ipairs(members) do
        if not isShown[m] then m.full:Hide(); m.compact:Hide() end
    end

    local y = HEADER_H
    for _, m in ipairs(shown) do
        local c = m.db.compact and m.compact or m.full
        local other = m.db.compact and m.full or m.compact
        other:Hide()
        if c:GetParent() ~= h then c:SetParent(h) end
        c:ClearAllPoints()
        c:SetPoint("TOPLEFT", h, "TOPLEFT", 0, -y)
        c:SetWidth(width)
        c:Show()
        y = y + c:GetHeight()
    end
    h:SetHeight(y + 6)

    -- Buttons.
    local compactNow = shown[1].db.compact
    h.modeBtn:SetText(compactNow and "+" or "-")
    h.modeBtn.tip = compactNow and "Switch to the full view" or "Switch to the compact view"
    if h.id == "dock" then
        h.splitBtn:SetText("Split")
        h.splitBtn.tip = "Split XP Rate and Gold Log into two windows (or drag a tab out of the window)"
        h.splitBtn:Show()
    elseif #VisibleDisplays() >= 2 then
        h.splitBtn:SetText("Join")
        h.splitBtn.tip = "Put XP Rate and Gold Log back in one window"
        h.splitBtn:Show()
    else
        h.splitBtn:Hide()
    end
    h.setupBtn.tip = shown[1].setupTip
    h.setupBtn:SetShown(shown[1].OpenSetup ~= nil and not compactNow)
    h.modeBtn:ClearAllPoints()
    if h.splitBtn:IsShown() then
        h.modeBtn:SetPoint("RIGHT", h.splitBtn, "LEFT", -2, 0)
    else
        h.modeBtn:SetPoint("TOPRIGHT", -6, -5)
    end
    h.grip:SetFrameLevel(h:GetFrameLevel() + 20)
end

function ns.FitAll()
    for _, h in pairs(hosts) do
        if h:IsShown() and h.members then Fit(h) end
    end
end

function ns.Layout()
    if not ns.ui or not hosts.dock then return end
    for _, h in pairs(hosts) do h.members = nil; h:Hide() end
    for _, mod in ipairs(ns.displays) do mod.full:Hide(); mod.compact:Hide() end

    local list = VisibleDisplays()
    if ns.ui.together and #list >= 2 then
        local h = hosts.dock
        local allCompact = true
        for _, m in ipairs(list) do
            if not m.db.compact then allCompact = false end
        end
        h.members, h.mode = list, allCompact and "stack" or "tabs"
        RestoreHost(h)
        h:Show()
    else
        for _, m in ipairs(list) do
            local h = hosts[m.key]
            h.members, h.mode = { m }, "single"
            RestoreHost(h)
            h:Show()
        end
    end
    ns.FitAll()
    for _, m in ipairs(list) do
        if m.Refresh then m:Refresh() end
    end
    ns.FitAll()
end

-- Split the shared window into one window per module. If a tab was dragged
-- out, that module's window goes where the mouse is.
function ns.Split(dragKey)
    local dock = hosts.dock
    if dock and dock:IsShown() then SaveHost(dock) end
    local d = HostStore("dock")
    local left, top, scale = d.left, d.top, d.scale or 1
    if left then
        local offset = 0
        local width = (dock and dock:GetWidth() or 230) * scale
        for _, m in ipairs(VisibleDisplays()) do
            local st = HostStore(m.key)
            st.scale = scale
            if dragKey == m.key then
                local x, y = GetCursorPosition()
                local ui = UIParent:GetEffectiveScale()
                st.left, st.top = x / ui - 40, y / ui + 10
            elseif dragKey then
                st.left, st.top = left, top
            else
                st.left, st.top = left + offset, top
                offset = offset + width + 8
            end
        end
    end
    ns.ui.together = false
    ns.Layout()
    ns.RefreshOptions()
end

-- Join both modules back into one window, where the clicked window was.
function ns.Join(fromKey)
    local h = fromKey and hosts[fromKey]
    if h and h:IsShown() then
        SaveHost(h)
        local st, d = HostStore(fromKey), HostStore("dock")
        d.left, d.top, d.scale = st.left, st.top, st.scale
    end
    ns.ui.together = true
    if fromKey then ns.ui.activeTab = fromKey end
    ns.Layout()
    ns.RefreshOptions()
end

-- Put every window back to its default spot and size.
function ns.ResetWindows()
    wipe(ns.ui.hosts)
    ns.Layout()
end

---------------------------------------------------------------------------
-- Options: shown in a small window (minimap button / /fk options)
-- and in the game's AddOns settings.
---------------------------------------------------------------------------
---------------------------------------------------------------------------
-- Help: each module lists tips and commands in its definition (mod.help).
---------------------------------------------------------------------------
local FK_COMMANDS = {
    { "/fk options",      "turn modules on or off, compact views" },
    { "/fk help",         "list every Field Kit command" },
    { "/fk split | join", "XP Rate and Gold Log in two windows or one" },
    { "/fk minimap",      "show or hide the minimap button" },
    { "/fk new",          "show what's new in this version" },
}

function ns.PrintHelp(mod)
    local prefix = mod and mod.name or "Field Kit"
    local list = mod and mod.help and mod.help.commands or FK_COMMANDS
    for _, c in ipairs(list) do
        ns.Print(prefix, "|cff66ff99" .. c[1] .. "|r - " .. c[2])
    end
end

function ns.ShowHelpTooltip(owner, mod)
    local help = mod.help or {}
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    GameTooltip:AddLine(mod.name or mod.key)
    for _, t in ipairs(help.tips or {}) do
        GameTooltip:AddLine("- " .. t, 1, 1, 1, true)
    end
    if help.commands then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Commands")
        for _, c in ipairs(help.commands) do
            GameTooltip:AddDoubleLine(c[1], c[2], 0.4, 1, 0.6, 1, 1, 1)
        end
    end
    GameTooltip:Show()
end

-- Every command, for the Commands list in the AddOns settings page.
local function CommandsText()
    local lines = {}
    local function add(list)
        for _, c in ipairs(list) do
            lines[#lines + 1] = "|cff66ff99" .. c[1] .. "|r  " .. c[2]
        end
    end
    lines[#lines + 1] = "|cffffd100Field Kit|r"
    add(FK_COMMANDS)
    for _, mod in ipairs(ns.modules) do
        if mod.help and mod.help.commands then
            lines[#lines + 1] = " "
            lines[#lines + 1] = "|cffffd100" .. (mod.name or mod.key) .. "|r"
            add(mod.help.commands)
        end
    end
    return table.concat(lines, "\n")
end

local function ModuleOption(key, label)
    return {
        label = label,
        key = key, -- gets an Open button and a ? help button
        get = function() return ns.IsEnabled(key) end,
        set = function(v) ns.SetEnabled(key, v) end,
    }
end

local function CompactOption(key, label)
    return {
        label = label,
        get = function() local m = ns.GetModule(key); return m and m.db and m.db.compact end,
        set = function(v) ns.SetCompact(key, v) end,
    }
end

local OPTIONS = {
    { header = "Modules" },
    ModuleOption("xp",   "XP Rate"),
    ModuleOption("gold", "Gold Log"),
    ModuleOption("loot", "Not My Loot"),
    ModuleOption("non",  "Naughty or Nice"),
    ModuleOption("wih",  "While I'm Here"),
    { header = "XP Rate and Gold Log" },
    {
        choice = true,
        label = "XP Rate rows",
        text = function() return "Choose" end,
        next = function() local m = ns.GetModule("xp"); if m and ns.IsEnabled("xp") then m:OpenSetup() end end,
    },
    CompactOption("xp",   "Compact XP Rate"),
    CompactOption("gold", "Compact Gold Log"),
    {
        label = "Show both in one window",
        get = function() return ns.ui.together end,
        set = function(v) if v then ns.Join() else ns.Split() end end,
    },
    {
        label = "Lock windows in place",
        get = function() return ns.ui.locked end,
        set = function(v) ns.SetLocked(v) end,
    },
    {
        label = "Leave AFK time out of rates",
        get = function() return ns.ui.skipAfk end,
        set = function(v)
            ns.ui.skipAfk = v and true or false
            for _, m in ipairs(ns.displays) do if m.Refresh then m:Refresh() end end
        end,
    },
    { header = "Other" },
    {
        -- A button that steps through the choices, one per click.
        choice = true,
        label = "Naughty sound cooldown",
        text = function() local m = ns.GetModule("non"); return m and m.CooldownText and m:CooldownText() or "" end,
        next = function() local m = ns.GetModule("non"); if m and m.NextCooldown then m:NextCooldown() end end,
    },
    {
        label = "Open Not My Loot when a roll starts",
        get = function() local m = ns.GetModule("loot"); return m and m.db and m.db.autoOpen end,
        set = function(v) local m = ns.GetModule("loot"); if m and m.SetAutoOpen then m:SetAutoOpen(v) end end,
    },
    {
        label = "Show minimap button",
        get = function() return not ns.ui.minimap.hide end,
        set = function(v) ns.SetMinimapShown(v) end,
    },
}

local optionSets = {}

local function BuildOptions(parent, x, y)
    local checks, choices = {}, {}
    for _, o in ipairs(OPTIONS) do
        if o.choice then
            local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            fs:SetPoint("TOPLEFT", x + 4, y - 5)
            fs:SetText(o.label)
            local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
            b:SetSize(76, 20)
            b:SetPoint("TOPLEFT", x + 182, y - 2)
            b:SetScript("OnClick", function() o.next(); ns.RefreshOptions() end)
            b.opt = o
            choices[#choices + 1] = b
            y = y - 24
        elseif o.header then
            if #checks > 0 then y = y - 6 end
            local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            fs:SetPoint("TOPLEFT", x, y)
            fs:SetText(o.header)
            y = y - 20
        else
            local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
            cb:SetSize(24, 24)
            cb:SetPoint("TOPLEFT", x, y)
            local fs = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            fs:SetPoint("LEFT", cb, "RIGHT", 2, 1)
            fs:SetText(o.label)
            cb.opt = o
            cb:SetScript("OnClick", function(self)
                o.set(self:GetChecked() and true or false)
                ns.RefreshOptions()
            end)
            checks[#checks + 1] = cb

            if o.key then
                local mod = ns.GetModule(o.key)
                -- Show / Hide the module's window.
                local open = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
                open:SetSize(52, 18)
                open:SetPoint("TOPLEFT", x + 150, y - 3)
                open:SetText("Show")
                open:SetScript("OnClick", function()
                    if mod and mod.Toggle and ns.IsEnabled(o.key) then mod:Toggle() end
                    ns.RefreshOptions()
                end)
                cb.open = open

                -- ?: tips and commands for the module.
                local q = CreateFrame("Button", nil, parent)
                q:SetSize(18, 18)
                q:SetPoint("LEFT", open, "RIGHT", 6, 0)
                local qt = q:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                qt:SetPoint("CENTER", 0, 0)
                qt:SetText("?")
                local qh = q:CreateTexture(nil, "HIGHLIGHT")
                qh:SetAllPoints()
                qh:SetColorTexture(1, 1, 1, 0.15)
                q:SetScript("OnEnter", function(self) if mod then ns.ShowHelpTooltip(self, mod) end end)
                q:SetScript("OnLeave", function() GameTooltip:Hide() end)
            end
            y = y - 24
        end
    end
    local set = { checks = checks, choices = choices, bottom = y }
    optionSets[#optionSets + 1] = set
    return set
end

function ns.RefreshOptions()
    if not ns.ui then return end
    for _, set in ipairs(optionSets) do
        for _, b in ipairs(set.choices) do b:SetText(b.opt.text()) end
        for _, cb in ipairs(set.checks) do
            cb:SetChecked(cb.opt.get() and true or false)
            if cb.open then
                local mod = ns.GetModule(cb.opt.key)
                local isOpen = mod and mod.IsOpen and mod:IsOpen()
                cb.open:SetText(isOpen and "Hide" or "Show")
                if ns.IsEnabled(cb.opt.key) then cb.open:Enable() else cb.open:Disable() end
            end
        end
    end
end

local optWin
function ns.ToggleOptionsWindow()
    if not optWin then
        optWin = ns.CreatePanel("FieldKitOptionsWindow", 290, 100)
        optWin:SetFrameStrata("DIALOG")
        optWin:SetToplevel(true)
        optWin.store = ns.ui.optionsWindow
        local title = optWin:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        title:SetPoint("TOPLEFT", 12, -11)
        title:SetText(TitleText())
        local close = CreateFrame("Button", nil, optWin, "UIPanelCloseButton")
        close:SetPoint("TOPRIGHT", -2, -2)
        close:SetScript("OnClick", function() optWin:Hide() end)
        local set = BuildOptions(optWin, 12, -32)
        optWin:SetHeight(-set.bottom + 10)
        ns.RestorePosition(optWin, ns.ui.optionsWindow)
        if UISpecialFrames then tinsert(UISpecialFrames, "FieldKitOptionsWindow") end -- Esc closes it
    end
    if optWin:IsShown() then
        optWin:Hide()
    else
        ns.RefreshOptions()
        optWin:Show()
    end
end

local function RegisterSettings()
    local panel = CreateFrame("Frame")
    panel.name = "Field Kit"
    local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText(TitleText())
    local sub = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
    sub:SetText("Turn modules on or off and choose how the XP Rate and Gold Log windows look.")
    BuildOptions(panel, 16, -60)

    -- Every command, in a column to the right of the options.
    local cmdTitle = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    cmdTitle:SetPoint("TOPLEFT", 330, -60)
    cmdTitle:SetText("Commands")
    local cmdScroll = CreateFrame("ScrollFrame", "FieldKitCommandsScroll", panel, "UIPanelScrollFrameTemplate")
    cmdScroll:SetPoint("TOPLEFT", cmdTitle, "BOTTOMLEFT", 0, -8)
    cmdScroll:SetPoint("BOTTOM", panel, "BOTTOM", 0, 10)
    cmdScroll:SetWidth(310)
    local cmdBox = CreateFrame("Frame", nil, cmdScroll)
    cmdBox:SetSize(300, 1)
    cmdScroll:SetScrollChild(cmdBox)
    local cmdText = cmdBox:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    cmdText:SetPoint("TOPLEFT")
    cmdText:SetWidth(300)
    cmdText:SetJustifyH("LEFT")
    cmdText:SetSpacing(2)
    cmdText:SetText(CommandsText())
    cmdBox:SetHeight(cmdText:GetStringHeight() + 10)

    panel:SetScript("OnShow", ns.RefreshOptions)

    if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
        local category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
        Settings.RegisterAddOnCategory(category)
        ns.settingsCategory = category
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(panel)
    end
    ns.settingsPanel = panel
end

function ns.OpenSettings()
    if ns.settingsCategory and Settings and Settings.OpenToCategory then
        Settings.OpenToCategory(ns.settingsCategory:GetID())
    elseif InterfaceOptionsFrame_OpenToCategory and ns.settingsPanel then
        -- Called twice: the first call can land on the wrong page on older clients.
        InterfaceOptionsFrame_OpenToCategory(ns.settingsPanel)
        InterfaceOptionsFrame_OpenToCategory(ns.settingsPanel)
    else
        ns.ToggleOptionsWindow()
    end
end

---------------------------------------------------------------------------
-- Minimap button
---------------------------------------------------------------------------
local mmb

local function PlaceMinimapButton()
    local a = math.rad(ns.ui.minimap.angle or 200)
    local r = Minimap:GetWidth() / 2 + 10
    mmb:ClearAllPoints()
    mmb:SetPoint("CENTER", Minimap, "CENTER", math.cos(a) * r, math.sin(a) * r)
end

local function CreateMinimapButton()
    mmb = CreateFrame("Button", "FieldKitMinimapButton", Minimap)
    mmb:SetSize(31, 31)
    mmb:SetFrameStrata("MEDIUM")
    mmb:SetFrameLevel(8)
    mmb:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    mmb:RegisterForDrag("LeftButton")
    mmb:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local bg = mmb:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    bg:SetSize(20, 20)
    bg:SetPoint("CENTER")
    local icon = mmb:CreateTexture(nil, "ARTWORK")
    icon:SetTexture("Interface\\Icons\\INV_Misc_Bag_08")
    icon:SetSize(18, 18)
    icon:SetPoint("CENTER")
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    local border = mmb:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT")

    mmb:SetScript("OnClick", function(_, button)
        if button == "RightButton" then ns.OpenSettings() else ns.ToggleOptionsWindow() end
    end)
    mmb:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local s = Minimap:GetEffectiveScale()
            local cx, cy = GetCursorPosition()
            ns.ui.minimap.angle = math.deg(math.atan2(cy / s - my, cx / s - mx))
            PlaceMinimapButton()
        end)
    end)
    mmb:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
    mmb:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine(TitleText())
        GameTooltip:AddLine("Left-click: turn modules on or off", 1, 1, 1)
        GameTooltip:AddLine("Right-click: open in the game's AddOn settings", 1, 1, 1)
        GameTooltip:AddLine("Drag to move this button", 0.7, 0.7, 0.7)
        GameTooltip:Show()
    end)
    mmb:SetScript("OnLeave", function() GameTooltip:Hide() end)

    PlaceMinimapButton()
    mmb:SetShown(not ns.ui.minimap.hide)
end

function ns.SetMinimapShown(show)
    ns.ui.minimap.hide = not show
    if mmb then mmb:SetShown(show and true or false) end
    ns.RefreshOptions()
end

---------------------------------------------------------------------------
-- Loading
---------------------------------------------------------------------------
local UI_DEFAULTS = {
    enabled   = {},
    together  = true,
    locked    = false,
    skipAfk   = true, -- leave AFK time out of XP/hour and gold/hour
    activeTab = "xp",
    hosts     = {},
    minimap   = { hide = false, angle = 200 },
    optionsWindow = { point = { "CENTER", "CENTER", 0, 0 } },
}

local loader = CreateFrame("Frame")
loader:RegisterEvent("ADDON_LOADED")
loader:SetScript("OnEvent", function(self, _, name)
    if name ~= ADDON_NAME then return end
    self:UnregisterEvent("ADDON_LOADED")
    local firstInstall = FieldKitDB == nil
    FieldKitDB = FieldKitDB or {}
    FieldKitCharDB = FieldKitCharDB or {}
    afkTotal = FieldKitCharDB.afkTotal or 0
    FieldKitDB.ui = FieldKitDB.ui or {}
    ApplyDefaults(FieldKitDB.ui, UI_DEFAULTS)
    ns.ui = FieldKitDB.ui

    for _, mod in ipairs(ns.modules) do
        FieldKitDB[mod.key] = FieldKitDB[mod.key] or {}
        FieldKitCharDB[mod.key] = FieldKitCharDB[mod.key] or {}
        ApplyDefaults(FieldKitDB[mod.key], mod.defaults or {})
        ApplyDefaults(FieldKitCharDB[mod.key], mod.charDefaults or {})
        mod.db, mod.cdb = FieldKitDB[mod.key], FieldKitCharDB[mod.key]

        -- A module that is turned off ignores its commands.
        if mod.Slash then
            local slash = mod.Slash
            mod.Slash = function(m, msg)
                if not ns.IsEnabled(m.key) then
                    ns.Print("Field Kit", (m.name or m.key) .. " is turned off. Turn it on with /fk options or the minimap button.")
                    return
                end
                return slash(m, msg)
            end
        end
        if mod.OnLoad then mod:OnLoad() end
    end

    CreateHost("dock")
    for _, mod in ipairs(ns.displays) do CreateHost(mod.key) end
    CreateMinimapButton()
    RegisterSettings()
    if ns.CheckWhatsNew then ns.CheckWhatsNew(firstInstall) end
end)

SLASH_FIELDKIT1 = "/fk"
SLASH_FIELDKIT2 = "/fieldkit"
SlashCmdList.FIELDKIT = function(msg)
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = cmd:lower()
    if cmd == "options" or cmd == "config" or cmd == "settings" then
        ns.ToggleOptionsWindow()
        return
    elseif cmd == "split" then
        ns.Split(); return
    elseif cmd == "join" then
        ns.Join(); return
    elseif cmd == "minimap" then
        ns.SetMinimapShown(ns.ui.minimap.hide); return
    elseif cmd == "new" then
        ns.ShowWhatsNew(); return
    elseif cmd == "help" then
        ns.PrintHelp()
        for _, mod in ipairs(ns.modules) do ns.PrintHelp(mod) end
        return
    end
    for _, mod in ipairs(ns.modules) do
        if cmd == mod.key and mod.Slash then
            mod:Slash(rest)
            return
        end
    end
    ns.Print("Field Kit", "Modules:")
    for _, mod in ipairs(ns.modules) do
        local off = ns.IsEnabled(mod.key) and "" or " |cff909090(off)|r"
        ns.Print("Field Kit", format("%s  (or /fk %s) - %s%s", mod.shortcut, mod.key, mod.title, off))
    end
    ns.PrintHelp()
end
