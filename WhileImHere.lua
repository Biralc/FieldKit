-- While I'm Here: a personal to-do list that pops up when you arrive somewhere,
-- plus repair, bag, stock and training reminders in major cities.
local _, ns = ...

local floor, format, tinsert, tremove = math.floor, string.format, table.insert, table.remove

local Wih = ns.RegisterModule("wih", {
    name     = "While I'm Here",
    title    = "While I'm Here: to-do list and city checks",
    shortcut = "/wih",
    defaults = { point = { "CENTER", "CENTER", 0, 180 } },
    charDefaults = {
        todo  = {}, -- { text, place = nil for any city, every = true to repeat, done }
        stock = {}, -- { id, name, want }
    },
    help = {
        tips = {
            "Pops up once per visit when you reach a place that has something on your list",
            "Items with no place show in any major city",
            "Cities also remind you about repairs, full bags, low stock and training",
            "Never opens in combat or on a flight path, or when there's nothing to show",
            "Click an item's text to edit it",
        },
        commands = {
            { "/wih",                          "show or hide the whole list" },
            { "/wih sell greens",              "add an item for any major city" },
            { "/wih tanaris: accept quest",    "add an item for one place" },
            { "/wih stormwind: sell AH, train", "add several at once" },
            { "/wih every buy arrows",         "add an item that comes back every visit" },
            { "/wih stock 20 [item]",          "remind me in cities below 20 (0 to stop)" },
        },
    },
})

local AWAY        = 300 -- seconds away before coming back counts as a new visit
local LOW_REPAIR  = 50  -- percent
local LOW_BAGS    = 4   -- free slots
local LEVELS_DUE  = 2   -- new ranks come every two levels
local CITY        = "\1city:"

local cdb
local here   = {}  -- places we're in now: [lowercase name] = true, plus CITY..zone in a city
local left   = {}  -- [place] = GetTime() when we left it
local ready  = false
local frame, Refresh

local function Print(msg) ns.Print("While I'm Here", msg) end

---------------------------------------------------------------------------
-- Places
---------------------------------------------------------------------------
local function Norm(s)
    s = (s or ""):lower():match("^%s*(.-)%s*$")
    return (s:gsub("^the ", ""))
end

-- "stormwind" matches "Stormwind City"; "barrens" matches "The Barrens".
local function SamePlace(want, name)
    return name == want or name:sub(1, #want + 1) == want .. " "
end

-- Used only if the client's own city check is missing.
local CITY_MAPS = {
    [84] = true, [85] = true, [87] = true, [88] = true, [89] = true, [90] = true,
    [1453] = true, [1454] = true, [1455] = true, [1456] = true, [1457] = true, [1458] = true,
}

local function InCity()
    local id = C_Map.GetBestMapForUnit("player")
    for _ = 1, 3 do
        if not id then return false end
        if C_Map.IsCityMap then
            if C_Map.IsCityMap(id) then return true end
        elseif CITY_MAPS[id] then
            return true
        end
        -- Inside a building or cave with its own map: check the map around it.
        local info = C_Map.GetMapInfo(id)
        if not info or (info.mapType or 0) <= 3 then return false end -- 3 = zone
        id = info.parentMapID
    end
    return false
end

local function CurrentPlaces()
    local zone = Norm(GetRealZoneText())
    if zone == "" then return nil end
    local places = { [zone] = true }
    local sub = Norm(GetSubZoneText())
    if sub ~= "" then places[sub] = true end
    if InCity() then places[CITY .. zone] = true end
    return places
end

-- Does an item belong to one of these places?
local function Belongs(item, places)
    local want = item.place and Norm(item.place)
    for p in pairs(places) do
        local isCity = p:sub(1, #CITY) == CITY
        if want then
            if not isCity and SamePlace(want, p) then return true end
        elseif isCity then
            return true
        end
    end
    return false
end

local function CityIn(places)
    for p in pairs(places) do if p:sub(1, #CITY) == CITY then return true end end
    return false
end

-- Every zone name the client knows, to catch typos.
local zoneNames
local function KnownPlace(place)
    local want = Norm(place)
    for p in pairs(here) do if SamePlace(want, p) then return true end end
    if not zoneNames then
        zoneNames = {}
        local world = C_Map.GetFallbackWorldMapID and C_Map.GetFallbackWorldMapID()
        for _, m in ipairs(world and C_Map.GetMapChildrenInfo(world, nil, true) or {}) do
            zoneNames[Norm(m.name)] = true
        end
    end
    for z in pairs(zoneNames) do if SamePlace(want, z) then return true end end
    return false
end

---------------------------------------------------------------------------
-- City checks: only the ones that need something
---------------------------------------------------------------------------
local function ItemCount(id)
    return (C_Item and C_Item.GetItemCount or GetItemCount)(id) or 0
end

local function CityChecks()
    local out = {}

    local low
    for slot = 1, 18 do
        local cur, most = GetInventoryItemDurability(slot)
        if cur and most and most > 0 then
            local pct = floor(cur / most * 100)
            if not low or pct < low then low = pct end
        end
    end
    if low and low <= LOW_REPAIR then
        out[#out + 1] = low == 0 and "Repair: something is broken" or format("Repair: lowest item at %d%%", low)
    end

    local free = 0
    for bag = 0, 4 do
        local n, kind = C_Container.GetContainerNumFreeSlots(bag)
        if n and (kind or 0) == 0 then free = free + n end -- skip quivers and the like
    end
    if free == 0 then
        out[#out + 1] = "Bags: full"
    elseif free <= LOW_BAGS then
        out[#out + 1] = format("Bags: %d %s free", free, free == 1 and "slot" or "slots")
    end

    for _, s in ipairs(cdb.stock) do
        local have = ItemCount(s.id)
        if have < s.want then out[#out + 1] = format("Buy %s: %d of %d", s.name, have, s.want) end
    end

    local gained = UnitLevel("player") - (cdb.trainerLevel or UnitLevel("player"))
    if gained >= LEVELS_DUE then
        out[#out + 1] = format("Skills: %d levels since your last trainer visit", gained)
    end
    return out
end

---------------------------------------------------------------------------
-- The list
---------------------------------------------------------------------------
local justDone = {} -- checked off while the window is open, so a slip can be undone

local function Purge()
    wipe(justDone)
    for i = #cdb.todo, 1, -1 do
        local item = cdb.todo[i]
        if item.done and not item.every then tremove(cdb.todo, i) end
    end
end

local function HereItems()
    local list = {}
    for _, item in ipairs(cdb.todo) do
        if (not item.done or justDone[item]) and Belongs(item, here) then list[#list + 1] = item end
    end
    return list
end

-- "tanaris: accept quest" -> "tanaris", "accept quest". Digits don't count
-- as a place, so "raid at 8:00" stays one item.
local function SplitPlace(text)
    local place, rest = text:match("^%s*([^:|%d]+)%s*:%s*(.+)$")
    if place then return place:match("^(.-)%s*$"), rest end
    return nil, text
end

local function Add(text, place, every)
    local added = {}
    for part in (text .. ","):gmatch("(.-),") do
        part = part:match("^%s*(.-)%s*$")
        if part ~= "" then
            tinsert(cdb.todo, { text = part, place = place, every = every or nil })
            added[#added + 1] = part
        end
    end
    return added
end

---------------------------------------------------------------------------
-- Window. "here" shows what's for this place; "all" shows and edits everything.
---------------------------------------------------------------------------
local WIDTH, ROW_H, MAX_ROWS = 330, 22, 12
local mode = "here"
local newPlace, editing -- place picked for the add box, item being edited

frame = ns.CreatePanel("FieldKitHereFrame", WIDTH, 100)
frame:SetFrameStrata("HIGH")
frame:SetToplevel(true)

local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
title:SetPoint("TOPLEFT", 12, -11)
local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
close:SetPoint("TOPRIGHT", -2, -2)
close:SetScript("OnClick", function() frame:Hide() end)

local modeBtn = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
modeBtn:SetSize(66, 20)
modeBtn:SetPoint("RIGHT", close, "LEFT", -2, 0)
modeBtn:SetScript("OnClick", function()
    mode = mode == "all" and "here" or "all"
    Refresh()
end)

local alerts = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
alerts:SetPoint("TOPLEFT", 14, -36)
alerts:SetWidth(WIDTH - 28)
alerts:SetJustifyH("LEFT")
alerts:SetSpacing(3)
alerts:SetTextColor(1, 0.6, 0.2)

local scroll = CreateFrame("ScrollFrame", "FieldKitHereScroll", frame, "UIPanelScrollFrameTemplate")
local content = CreateFrame("Frame", nil, scroll)
content:SetSize(WIDTH - 44, 1)
scroll:SetScrollChild(content)

local empty = frame:CreateFontString(nil, "OVERLAY", "GameFontDisable")
empty:SetWidth(WIDTH - 40)

-- Add box
local box = CreateFrame("Frame", nil, frame)
box:SetSize(WIDTH, 58)
box:SetPoint("BOTTOMLEFT", 0, 8)
local edit = CreateFrame("EditBox", nil, box, "InputBoxTemplate")
edit:SetAutoFocus(false)
edit:SetMaxLetters(200)
edit:SetHeight(20)
edit:SetPoint("TOPLEFT", 18, -4)
edit:SetPoint("TOPRIGHT", -14, -4)
local placeBtn = CreateFrame("Button", nil, box, "UIPanelButtonTemplate")
placeBtn:SetSize(130, 20)
placeBtn:SetPoint("BOTTOMLEFT", 10, 4)
local every = CreateFrame("CheckButton", nil, box, "UICheckButtonTemplate")
every:SetSize(22, 22)
every:SetPoint("LEFT", placeBtn, "RIGHT", 6, 0)
local everyText = every:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
everyText:SetPoint("LEFT", every, "RIGHT", 1, 1)
everyText:SetText("Every visit")
local addBtn = CreateFrame("Button", nil, box, "UIPanelButtonTemplate")
addBtn:SetSize(56, 20)
addBtn:SetPoint("BOTTOMRIGHT", -10, 4)

local function ResetBox()
    editing, newPlace = nil, nil
    edit:SetText("")
    edit:ClearFocus()
    every:SetChecked(false)
end

local function SubmitBox()
    local text = edit:GetText()
    if not text:find("%S") then return end
    local place, rest = SplitPlace(text)
    place = place or newPlace
    local repeats = every:GetChecked() and true or nil
    if editing then
        editing.text = rest:match("^%s*(.-)%s*$")
        editing.place, editing.every, editing.done = place, repeats, nil
    else
        Add(rest, place, repeats)
    end
    if place and not KnownPlace(place) then
        Print(format("I don't know a zone called \"%s\". It will only show if the game uses that name.", place))
    end
    ResetBox()
    Refresh()
end
addBtn:SetScript("OnClick", SubmitBox)
edit:SetScript("OnEnterPressed", SubmitBox)
edit:SetScript("OnEscapePressed", function() ResetBox(); Refresh() end)

placeBtn:SetScript("OnClick", function(self)
    if not (MenuUtil and MenuUtil.CreateContextMenu) then return end
    MenuUtil.CreateContextMenu(self, function(_, root)
        local function Pick(label, place)
            root:CreateButton(label, function() newPlace = place; Refresh() end)
        end
        root:CreateTitle("Show this in")
        Pick("Any city", nil)
        local zone = GetRealZoneText()
        Pick("Here (" .. zone .. ")", zone)
        local seen = { [Norm(zone)] = true }
        for _, item in ipairs(cdb.todo) do
            if item.place and not seen[Norm(item.place)] then
                seen[Norm(item.place)] = true
                Pick(item.place, item.place)
            end
        end
    end)
end)

local rows = {}
local function GetRow(i)
    if rows[i] then return rows[i] end
    local r = CreateFrame("Button", nil, content)
    r:SetSize(WIDTH - 44, ROW_H)
    r:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H)
    r.check = CreateFrame("CheckButton", nil, r, "UICheckButtonTemplate")
    r.check:SetSize(22, 22)
    r.check:SetPoint("LEFT", 0, 0)
    r.check:SetScript("OnClick", function(self)
        local item = r.item
        item.done = self:GetChecked() and true or nil
        justDone[item] = item.done
        Refresh()
    end)
    r.del = CreateFrame("Button", nil, r, "UIPanelCloseButton")
    r.del:SetSize(20, 20)
    r.del:SetPoint("RIGHT", 0, 0)
    r.del:SetScript("OnClick", function()
        for k, item in ipairs(cdb.todo) do
            if item == r.item then tremove(cdb.todo, k); break end
        end
        if editing == r.item then ResetBox() end
        Refresh()
    end)
    r.place = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    r.place:SetPoint("RIGHT", r.del, "LEFT", -4, 0)
    r.text = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.text:SetPoint("LEFT", r.check, "RIGHT", 2, 0)
    r.text:SetPoint("RIGHT", r.place, "LEFT", -6, 0)
    r.text:SetJustifyH("LEFT")
    r.text:SetWordWrap(false)
    -- Click the text to edit it.
    r:SetScript("OnClick", function()
        mode, editing, newPlace = "all", r.item, r.item.place
        edit:SetText(r.item.text)
        every:SetChecked(r.item.every and true or false)
        Refresh()
        edit:SetFocus()
    end)
    r:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(self.item.text, 1, 1, 1, true)
        GameTooltip:AddLine((self.item.place or "Any city") .. (self.item.every and ", every visit" or ""), 0.7, 0.7, 0.7)
        GameTooltip:AddLine("Click to edit", 0.7, 0.7, 0.7)
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    rows[i] = r
    return r
end

Refresh = function()
    if not frame:IsShown() then return end
    local all = mode == "all"
    title:SetText(all and "While I'm Here" or ("While I'm in " .. GetRealZoneText()))
    modeBtn:SetText(all and "Just here" or "All / Add")

    local checks = CityIn(here) and CityChecks() or {}
    alerts:SetText(table.concat(checks, "\n"))
    local y = 36
    if #checks > 0 then y = y + alerts:GetStringHeight() + 10 end

    local list = all and cdb.todo or HereItems()
    for i, item in ipairs(list) do
        local r = GetRow(i)
        r.item = item
        r.check:SetChecked(item.done and true or false)
        r.text:SetText(item.text)
        if item.done then r.text:SetTextColor(0.5, 0.5, 0.5) else r.text:SetTextColor(1, 1, 1) end
        r.place:SetText(all and ((item.place or "Any city") .. (item.every and " *" or "")) or "")
        r.del:SetShown(all)
        r:Show()
    end
    for i = #list + 1, #rows do rows[i]:Hide() end
    content:SetHeight(math.max(#list * ROW_H, 1))

    local listH = math.min(#list, MAX_ROWS) * ROW_H
    scroll:ClearAllPoints()
    scroll:SetPoint("TOPLEFT", 10, -y)
    scroll:SetSize(WIDTH - 44, math.max(listH, 1))
    if scroll.ScrollBar then scroll.ScrollBar:SetShown(#list > MAX_ROWS) end

    empty:SetShown(#list == 0)
    if #list == 0 then
        empty:ClearAllPoints()
        empty:SetPoint("TOP", 0, -y - 4)
        empty:SetText(all and "Nothing on your list yet. Add something below." or "Nothing on your list for this place.")
        listH = 24
    end
    y = y + listH + 6

    box:SetShown(all)
    placeBtn:SetText(newPlace or "Any city")
    addBtn:SetText(editing and "Save" or "Add")
    frame:SetHeight(y + (all and 70 or 8))
end

frame:SetScript("OnHide", function()
    if cdb then Purge(); ResetBox() end
    ns.RefreshOptions()
end)

local function Open(which)
    mode = which
    frame:Show()
    Refresh()
    ns.RefreshOptions()
end

function Wih:Toggle() if frame:IsShown() then frame:Hide() else Open("all") end end
function Wih:IsOpen() return frame:IsShown() end

---------------------------------------------------------------------------
-- Arriving
---------------------------------------------------------------------------
local pending = false

local function TryOpen()
    if not pending or not ns.IsEnabled("wih") then return end
    if InCombatLockdown() then return end -- PLAYER_REGEN_ENABLED tries again
    pending = false
    if frame:IsShown() then Refresh(); return end
    if #HereItems() > 0 or (CityIn(here) and #CityChecks() > 0) then Open("here") end
end

local checkQueued = false
local QueueCheck

local function CheckPlace(silent)
    if not ready or not ns.IsEnabled("wih") then return end
    -- Zones passing under a flight path don't count. Look again after landing.
    if UnitOnTaxi("player") then QueueCheck(2); return end
    local now = CurrentPlaces()
    if not now then QueueCheck(2); return end

    local t, old, arrived = GetTime(), here, {}
    for p in pairs(now) do
        if not old[p] and (not left[p] or t - left[p] >= AWAY) then arrived[p] = true end
    end
    for p in pairs(old) do if not now[p] then left[p] = t end end
    here = now
    if silent then return end

    local show = CityIn(arrived) and #CityChecks() > 0
    for _, item in ipairs(cdb.todo) do
        -- Not again when walking around inside a place we were already in.
        -- (Any-city items do come up again when going straight from city to city.)
        if Belongs(item, arrived) and not (item.place and Belongs(item, old)) then
            if item.every and not justDone[item] then item.done = nil end
            if not item.done then show = true end
        end
    end
    if show then pending = true; TryOpen() elseif frame:IsShown() then Refresh() end
end

-- Zone events come in bursts, and the map can lag behind them by a moment.
QueueCheck = function(delay)
    if checkQueued then return end
    checkQueued = true
    C_Timer.After(delay or 1, function() checkQueued = false; CheckPlace() end)
end

function Wih:OnLoad()
    cdb = self.cdb
    frame.store = self.db
    ns.RestorePosition(frame, self.db)
    Purge()
end

function Wih:OnDisable()
    pending = false
    frame:Hide()
end

function Wih:OnEnable()
    if not cdb.trainerLevel then cdb.trainerLevel = UnitLevel("player") end
    CheckPlace(true)
end

local events = CreateFrame("Frame")
for _, e in ipairs({
    "PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA", "ZONE_CHANGED", "ZONE_CHANGED_INDOORS",
    "PLAYER_REGEN_ENABLED", "TRAINER_SHOW",
}) do events:RegisterEvent(e) end
events:SetScript("OnEvent", function(_, event, _, isReload)
    if not cdb then return end
    if event == "PLAYER_REGEN_ENABLED" then
        TryOpen()
    elseif event == "TRAINER_SHOW" then
        -- Wait for the trainer's details, then ignore profession trainers.
        C_Timer.After(0.3, function()
            if IsTradeskillTrainer and IsTradeskillTrainer() then return end
            cdb.trainerLevel = UnitLevel("player")
            Refresh()
        end)
    elseif event == "PLAYER_ENTERING_WORLD" then
        if not cdb.trainerLevel then cdb.trainerLevel = UnitLevel("player") end
        ready = true
        if isReload then CheckPlace(true) else QueueCheck(3) end
    elseif ns.IsEnabled("wih") then
        QueueCheck()
    end
end)

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------
local function SetStock(want, what)
    local id = tonumber(what:match("item:(%d+)"))
    if not id then
        local info = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant
        id = what ~= "" and info(what) or nil
    end
    if not id then
        Print("Shift-click the item to link it: /wih stock 20 [item]")
        return
    end
    local name = what:match("%[(.-)%]") or what
    for i, s in ipairs(cdb.stock) do
        if s.id == id then tremove(cdb.stock, i); break end
    end
    if want > 0 then
        tinsert(cdb.stock, { id = id, name = name, want = want })
        Print(format("I'll remind you in cities when you have fewer than %d %s.", want, name))
    else
        Print("No more reminders for " .. name .. ".")
    end
    Refresh()
end

function Wih:Slash(msg)
    msg = (msg or ""):match("^%s*(.-)%s*$")
    local low = msg:lower()
    if low == "" then self:Toggle(); return end
    if low == "help" or low == "?" then ns.PrintHelp(self); return end

    local want, what = msg:match("^[Ss][Tt][Oo][Cc][Kk]%s+(%d+)%s*(.*)$")
    if want then SetStock(tonumber(want), what); return end
    if low == "stock" then
        if #cdb.stock == 0 then Print("No stock reminders. Add one with /wih stock 20 [item]") end
        for _, s in ipairs(cdb.stock) do Print(format("%s: %d of %d", s.name, ItemCount(s.id), s.want)) end
        return
    end

    local repeats = false
    if low:match("^every%s+%S") then
        repeats = true
        msg = msg:match("^%S+%s+(.+)$")
    end
    local place, rest = SplitPlace(msg)
    local added = Add(rest, place, repeats)
    if #added == 0 then return end
    Print(format("Added for %s: %s%s", place or "any city", table.concat(added, ", "), repeats and " (every visit)" or ""))
    if place and not KnownPlace(place) then
        Print(format("I don't know a zone called \"%s\". It will only show if the game uses that name.", place))
    end
    Refresh()
end

SLASH_FIELDKITWIH1 = "/wih"
SLASH_FIELDKITWIH2 = "/whileimhere"
SlashCmdList.FIELDKITWIH = function(msg) Wih:Slash(msg) end
