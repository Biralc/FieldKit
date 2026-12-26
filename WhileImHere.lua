-- While I'm Here: reminders written as a sentence:
--   "When I'm in [Major Cities], [every time], remind me to [note]"
-- They pop up as a short checklist when you arrive.
local _, ns = ...

local format, tinsert, tremove, max = string.format, table.insert, table.remove, math.max

local Wih = ns.RegisterModule("wih", {
    name     = "While I'm Here",
    title    = "While I'm Here: reminders for when you arrive somewhere",
    shortcut = "/wih",
    defaults = {
        point = { "CENTER", "CENTER", 0, 60 },              -- the menu
        pop   = { point = { "CENTER", "CENTER", 0, 200 } }, -- the checklist
    },
    charDefaults = {
        todo     = {}, -- { text, map = zone's map ID or nil for Major Cities, once = true for just once, done, fresh = true until you next arrive there }
        standing = { repair = true, food = true, reagents = false, train = false, bags = false },
        recent   = {}, -- map IDs of the last few zones picked
    },
    help = {
        tips = {
            "Fill in the sentence: where, how often, and what to remind you about",
            "A checklist pops up when you get there, once per visit",
            "Check something off when it's done. Every time reminders come back on your next visit",
            "The X on a line means don't remind me again",
            "Never pops up in combat or on a flight path",
        },
        commands = {
            { "/wih",             "open the menu" },
            { "/wih here",        "show the checklist for where you are" },
            { "/wih <note>",      "quick add: Major Cities, every time" },
            { "/wih <zone>: <note>", "quick add for one zone, every time" },
        },
    },
})

-- Plain reminders for every major city.
local STANDING = {
    { key = "repair",   label = "Repair",         text = "Repair" },
    { key = "food",     label = "Food and water", text = "Get food and water" },
    { key = "reagents", label = "Reagents",       text = "Buy reagents" },
    { key = "train",    label = "Train skills",   text = "Train skills" },
    { key = "bags",     label = "Empty bags",     text = "Empty your bags" },
}

local AWAY       = 300 -- seconds away before coming back counts as a new visit
local MAX_RECENT = 3
local CITY       = "\1city:"
local MAJOR      = "Major Cities"

local cdb
local here  = {} -- places we're in now: [map name] = true, plus CITY..name in a major city
local left  = {} -- [place] = GetTime() when we left it
local ready = false
local menu, pop, RefreshMenu, RefreshPop

local function Print(msg) ns.Print("While I'm Here", msg) end

---------------------------------------------------------------------------
-- Places. Reminders save a map ID. Some zones have more than one ID for the
-- same place, so matching compares the names the game gives those IDs.
---------------------------------------------------------------------------
local ZONE = 3 -- Enum.UIMapType.Zone; higher types are dungeons, caves and buildings

local function MapName(id)
    local info = id and C_Map.GetMapInfo(id)
    return info and info.name or nil
end

-- The capitals (Retail IDs, then Forever's). The client's own city check is
-- asked too, but it may not know every city.
local CITY_MAPS = {
    [84] = true, [85] = true, [87] = true, [88] = true, [89] = true, [90] = true,
    [1453] = true, [1454] = true, [1455] = true, [1456] = true, [1457] = true, [1458] = true,
}
local function IsCity(id)
    return CITY_MAPS[id] or (C_Map.IsCityMap and C_Map.IsCityMap(id)) or false
end

-- Where the player is, from a cave or building out to its zone.
-- Returns the places and the zone's map ID, or nil if the map isn't ready.
local function CurrentPlaces()
    local id = C_Map.GetBestMapForUnit("player")
    if not id then return nil end
    local places, zone, city = {}, nil, false
    for _ = 1, 4 do
        local info = id and id > 0 and C_Map.GetMapInfo(id)
        if not info or info.mapType < ZONE then break end
        places[info.name] = true
        zone = id
        if IsCity(id) then city = true end
        if info.mapType == ZONE then break end
        id = info.parentMapID
    end
    if city then places[CITY .. MapName(zone)] = true end
    return places, zone
end

local function CityIn(places)
    for p in pairs(places) do if p:sub(1, #CITY) == CITY then return true end end
    return false
end

local function Belongs(item, places)
    if not item.map then return CityIn(places) end
    local name = MapName(item.map)
    return name and places[name] or false
end

-- The game's own zone list, by continent: { { name, zones = { { id, name } } } }
local continents
local function Continents()
    if continents then return continents end
    local byID, list = {}, {}
    local world = C_Map.GetFallbackWorldMapID and C_Map.GetFallbackWorldMapID() or 947
    for _, m in ipairs(C_Map.GetMapChildrenInfo(world, ZONE, true) or {}) do
        local parent = C_Map.GetMapInfo(m.parentMapID)
        while parent and parent.mapType > 2 do parent = C_Map.GetMapInfo(parent.parentMapID) end
        local name = parent and parent.mapType == 2 and parent.name or "Other"
        local c = byID[name]
        if not c then
            c = { name = name, zones = {}, seen = {} }
            byID[name] = c
            list[#list + 1] = c
        end
        if not c.seen[m.name] then
            c.seen[m.name] = true
            tinsert(c.zones, { id = m.mapID, name = m.name })
        end
    end
    local function byName(a, b) return a.name < b.name end
    for _, c in ipairs(list) do table.sort(c.zones, byName) end
    table.sort(list, byName)
    if #list > 0 then continents = list end -- not ready yet: try again next time
    return list
end

-- "stormwind" finds Stormwind City, "barrens" finds The Barrens.
local function Norm(s) return (s:lower():match("^%s*(.-)%s*$"):gsub("^the ", "")) end
local function FindZone(text)
    local want, partial = Norm(text), nil
    if want == "" then return nil end
    for _, c in ipairs(Continents()) do
        for _, z in ipairs(c.zones) do
            local name = Norm(z.name)
            if name == want then return z.id end
            if name:sub(1, #want + 1) == want .. " " then partial = partial or z.id end
        end
    end
    return partial
end

local function PlaceText(map) return map and (MapName(map) or "Unknown zone") or MAJOR end
local function OftenText(once) return once and "just once" or "every time" end

---------------------------------------------------------------------------
-- Shared bits of window
---------------------------------------------------------------------------
local function Tip(frame, head, body)
    frame:SetScript("OnEnter", function(self)
        local h, b = head, body
        if type(head) == "function" then h, b = head() end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(h, nil, nil, nil, true)
        if b then GameTooltip:AddLine(b, 1, 1, 1, true) end
        GameTooltip:Show()
    end)
    frame:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

local function Label(parent, text, font)
    local fs = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlight")
    fs:SetText(text)
    return fs
end

local function Button(parent, text, width, onClick)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, 22)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    return b
end

local function CloseButton(parent)
    local b = CreateFrame("Button", nil, parent, "UIPanelCloseButton")
    b:SetPoint("TOPRIGHT", -2, -2)
    b:SetScript("OnClick", function() parent:Hide() end)
end

local function RemoveItem(item)
    for i, v in ipairs(cdb.todo) do
        if v == item then tremove(cdb.todo, i); return end
    end
end

---------------------------------------------------------------------------
-- The menu: a sentence to fill in, the city checkboxes and your reminders
---------------------------------------------------------------------------
local WIDTH, ROW_H, MAX_ROWS = 380, 20, 10
local newMap, newOnce, editing -- the sentence being filled in

menu = ns.CreatePanel("FieldKitHereFrame", WIDTH, 200)
menu:SetFrameStrata("HIGH")
menu:SetToplevel(true)
Label(menu, "While I'm Here", "GameFontNormal"):SetPoint("TOPLEFT", 12, -11)
CloseButton(menu)

local s1 = Label(menu, "When I'm in")
s1:SetPoint("TOPLEFT", 14, -42)
local placeBtn, oftenBtn
placeBtn = Button(menu, MAJOR, 140, function(self)
    if not (MenuUtil and MenuUtil.CreateContextMenu) then return end
    MenuUtil.CreateContextMenu(self, function(_, root)
        local function Pick(parent, label, map)
            parent:CreateButton(label, function() newMap = map; RefreshMenu() end)
        end
        Pick(root, MAJOR, nil)
        local _, zone = CurrentPlaces()
        if zone then Pick(root, "Here (" .. MapName(zone) .. ")", zone) end
        if #cdb.recent > 0 then
            root:CreateDivider()
            for _, id in ipairs(cdb.recent) do
                if MapName(id) then Pick(root, MapName(id), id) end
            end
        end
        root:CreateDivider()
        for _, c in ipairs(Continents()) do
            local sub = root:CreateButton(c.name)
            if sub.SetScrollMode then sub:SetScrollMode(400) end
            for _, z in ipairs(c.zones) do Pick(sub, z.name, z.id) end
        end
    end)
end)
placeBtn:SetPoint("LEFT", s1, "RIGHT", 6, 0)
Tip(placeBtn, "Where", "Click to choose a place. Towns inside a zone use the zone: for Razor Hill, pick Durotar.")
oftenBtn = Button(menu, "every time", 90, function(self)
    if not (MenuUtil and MenuUtil.CreateContextMenu) then return end
    MenuUtil.CreateContextMenu(self, function(_, root)
        root:CreateButton("every time", function() newOnce = nil; RefreshMenu() end)
        root:CreateButton("just once", function() newOnce = true; RefreshMenu() end)
    end)
end)
oftenBtn:SetPoint("LEFT", placeBtn, "RIGHT", 6, 0)
Tip(oftenBtn, "How often", "Every time: comes back on each visit. Just once: gone after you check it off.")

local s2 = Label(menu, "remind me to")
s2:SetPoint("TOPLEFT", 14, -72)
local edit = CreateFrame("EditBox", nil, menu, "InputBoxTemplate")
edit:SetAutoFocus(false)
edit:SetMaxLetters(150)
edit:SetHeight(20)
edit:SetPoint("LEFT", s2, "RIGHT", 12, 0)
edit:SetPoint("RIGHT", menu, "TOPRIGHT", -72, -78)

local function ResetSentence()
    newMap, newOnce, editing = nil, nil, nil
    edit:SetText("")
    edit:ClearFocus()
end

local function Remember(map)
    if not map then return end
    for i = #cdb.recent, 1, -1 do
        if cdb.recent[i] == map then tremove(cdb.recent, i) end
    end
    tinsert(cdb.recent, 1, map)
    while #cdb.recent > MAX_RECENT do tremove(cdb.recent) end
end

local function Submit()
    local text = edit:GetText():match("^%s*(.-)%s*$")
    if text == "" then edit:SetFocus(); return end
    local item = editing
    if not item then
        item = {}
        tinsert(cdb.todo, item)
    end
    item.text, item.map, item.once, item.done = text, newMap, newOnce, nil
    item.fresh = not Belongs(item, here) or nil
    Remember(newMap)
    ResetSentence()
    RefreshMenu()
    RefreshPop()
end
local addBtn = Button(menu, "Add", 52, Submit)
addBtn:SetPoint("TOPRIGHT", -12, -67)
edit:SetScript("OnEnterPressed", Submit)
edit:SetScript("OnEscapePressed", function() ResetSentence(); RefreshMenu() end)

Label(menu, "In every major city, remind me about", "GameFontNormalSmall"):SetPoint("TOPLEFT", 14, -104)
local boxes = {}
for i, s in ipairs(STANDING) do
    local cb = CreateFrame("CheckButton", nil, menu, "UICheckButtonTemplate")
    cb:SetSize(22, 22)
    cb:SetPoint("TOPLEFT", 12 + ((i - 1) % 3) * 120, -118 - math.floor((i - 1) / 3) * 22)
    Label(cb, s.label, "GameFontHighlightSmall"):SetPoint("LEFT", cb, "RIGHT", 1, 1)
    cb:SetScript("OnClick", function(self)
        cdb.standing[s.key] = self:GetChecked() and true or false
        RefreshPop()
    end)
    boxes[s.key] = cb
end

local LIST_TOP = 172
Label(menu, "My reminders", "GameFontNormalSmall"):SetPoint("TOPLEFT", 14, -LIST_TOP)
local scroll = CreateFrame("ScrollFrame", "FieldKitHereScroll", menu, "UIPanelScrollFrameTemplate")
scroll:SetPoint("TOPLEFT", 12, -(LIST_TOP + 16))
local content = CreateFrame("Frame", nil, scroll)
content:SetSize(WIDTH - 44, 1)
scroll:SetScrollChild(content)
local empty = Label(menu, "None yet. Fill in the sentence and click Add.", "GameFontDisableSmall")
empty:SetPoint("TOPLEFT", 14, -(LIST_TOP + 18))

local rows = {}
local function GetRow(i)
    if rows[i] then return rows[i] end
    local r = CreateFrame("Button", nil, content)
    r:SetSize(WIDTH - 44, ROW_H)
    r:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H)
    local hl = r:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.08)
    r.del = CreateFrame("Button", nil, r, "UIPanelCloseButton")
    r.del:SetSize(18, 18)
    r.del:SetPoint("RIGHT", 0, 0)
    r.del:SetScript("OnClick", function()
        if editing == r.item then ResetSentence() end
        RemoveItem(r.item)
        RefreshMenu()
        RefreshPop()
    end)
    Tip(r.del, "Don't remind me again")
    r.text = Label(r, "", "GameFontHighlightSmall")
    r.text:SetPoint("LEFT", 2, 0)
    r.text:SetPoint("RIGHT", r.del, "LEFT", -4, 0)
    r.text:SetJustifyH("LEFT")
    r.text:SetWordWrap(false)
    r:SetScript("OnClick", function()
        editing, newMap, newOnce = r.item, r.item.map, r.item.once
        edit:SetText(r.item.text)
        RefreshMenu()
        edit:SetFocus()
    end)
    Tip(r, function() return r.item.text, "Click to change it" end)
    rows[i] = r
    return r
end

RefreshMenu = function()
    if not menu:IsShown() then return end
    placeBtn:SetText(PlaceText(newMap))
    oftenBtn:SetText(OftenText(newOnce))
    addBtn:SetText(editing and "Save" or "Add")
    for key, cb in pairs(boxes) do cb:SetChecked(cdb.standing[key] and true or false) end

    for i, item in ipairs(cdb.todo) do
        local r = GetRow(i)
        r.item = item
        r.text:SetText(format("|cffffd100%s, %s:|r %s", PlaceText(item.map), OftenText(item.once), item.text))
        r:Show()
    end
    for i = #cdb.todo + 1, #rows do rows[i]:Hide() end
    content:SetHeight(max(#cdb.todo * ROW_H, 1))
    local shown = max(math.min(#cdb.todo, MAX_ROWS), 1)
    scroll:SetSize(WIDTH - 44, shown * ROW_H)
    if scroll.ScrollBar then scroll.ScrollBar:SetShown(#cdb.todo > MAX_ROWS) end
    empty:SetShown(#cdb.todo == 0)
    menu:SetHeight(LIST_TOP + 16 + shown * ROW_H + 12)
end
menu:SetScript("OnHide", function()
    if cdb then ResetSentence() end
    ns.RefreshOptions()
end)

---------------------------------------------------------------------------
-- The checklist that pops up when you arrive
---------------------------------------------------------------------------
local POP_W = 270
local standDone = {} -- [key] = true once checked off, until the next visit
local justDone  = {} -- checked while the checklist is open, so a slip can be undone

pop = ns.CreatePanel("FieldKitHerePopup", POP_W, 100)
pop:SetFrameStrata("HIGH")
pop:SetToplevel(true)
local popTitle = Label(pop, "", "GameFontNormal")
popTitle:SetPoint("TOPLEFT", 12, -11)
CloseButton(pop)
local editBtn = Button(pop, "Edit", 56, function() menu:Show(); RefreshMenu(); ns.RefreshOptions() end)
editBtn:SetPoint("BOTTOMRIGHT", -8, 8)

-- One entry per line: { text, item } or { text, key }
local function Checklist()
    local list = {}
    if CityIn(here) then
        for _, s in ipairs(STANDING) do
            if cdb.standing[s.key] and (not standDone[s.key] or justDone[s.key]) then
                list[#list + 1] = { text = s.text, key = s.key }
            end
        end
    end
    for _, item in ipairs(cdb.todo) do
        if Belongs(item, here) and (not item.done or justDone[item]) then
            list[#list + 1] = { text = item.text, item = item }
        end
    end
    return list
end

local popRows = {}
local function GetPopRow(i)
    if popRows[i] then return popRows[i] end
    local r = CreateFrame("Frame", nil, pop)
    r:SetSize(POP_W - 16, 22)
    r:SetPoint("TOPLEFT", 8, -32 - (i - 1) * 22)
    r.check = CreateFrame("CheckButton", nil, r, "UICheckButtonTemplate")
    r.check:SetSize(22, 22)
    r.check:SetPoint("LEFT", 0, 0)
    r.check:SetScript("OnClick", function(self)
        local e, on = r.entry, self:GetChecked() and true or nil
        if e.item then e.item.done = on else standDone[e.key] = on end
        justDone[e.item or e.key] = on
        GameTooltip:Hide() -- its text is for the old state
        RefreshPop()
    end)
    Tip(r.check, function()
        local e = r.entry
        if justDone[e.item or e.key] then return "Done", "Uncheck to put it back." end
        if e.item and e.item.once then return "Mark as done", "It's gone when you close this list." end
        return "Mark as done", "It comes back on your next visit."
    end)
    r.del = CreateFrame("Button", nil, r, "UIPanelCloseButton")
    r.del:SetSize(18, 18)
    r.del:SetPoint("RIGHT", 0, 0)
    r.del:SetScript("OnClick", function()
        local e = r.entry
        if e.item then
            if editing == e.item then ResetSentence() end
            RemoveItem(e.item)
        else
            cdb.standing[e.key] = false
        end
        GameTooltip:Hide()
        RefreshPop()
        RefreshMenu()
    end)
    Tip(r.del, "Don't remind me again")
    r.text = Label(r, "", "GameFontHighlight")
    r.text:SetPoint("LEFT", r.check, "RIGHT", 2, 0)
    r.text:SetPoint("RIGHT", r.del, "LEFT", -4, 0)
    r.text:SetJustifyH("LEFT")
    r.text:SetWordWrap(false)
    popRows[i] = r
    return r
end

RefreshPop = function()
    if not pop:IsShown() then return end
    local list = Checklist()
    if #list == 0 then pop:Hide(); return end
    popTitle:SetText("While I'm in " .. (GetRealZoneText() or "town"))
    for i, e in ipairs(list) do
        local r = GetPopRow(i)
        r.entry = e
        local done = justDone[e.item or e.key] and true or false
        r.check:SetChecked(done)
        r.text:SetText(e.text)
        if done then r.text:SetTextColor(0.5, 0.5, 0.5) else r.text:SetTextColor(1, 1, 1) end
        r:Show()
    end
    for i = #list + 1, #popRows do popRows[i]:Hide() end
    pop:SetHeight(32 + #list * 22 + 38)
end

-- Just once reminders that were checked off are finished.
local function Purge()
    wipe(justDone)
    for i = #cdb.todo, 1, -1 do
        if cdb.todo[i].done and cdb.todo[i].once then tremove(cdb.todo, i) end
    end
end
pop:SetScript("OnHide", function() if cdb then Purge(); RefreshMenu() end end)

---------------------------------------------------------------------------
-- Arriving
---------------------------------------------------------------------------
local pending = false

local function TryOpen()
    if not pending or not ns.IsEnabled("wih") or InCombatLockdown() then return end
    pending = false
    if #Checklist() > 0 then pop:Show(); RefreshPop() end
end

local checkQueued, tries = false, 0
local QueueCheck

local function CheckPlace(silent)
    if not ready or not ns.IsEnabled("wih") then return end
    -- Zones passing under a flight path don't count. Look again after landing.
    if UnitOnTaxi("player") then QueueCheck(2); return end
    local now = CurrentPlaces()
    if not now then
        -- The map can be late after a loading screen. Some dungeons never have one.
        tries = tries + 1
        if tries <= 5 then QueueCheck(2); return end
        now = {}
    end
    tries = 0

    local t, old, entered, arrived = GetTime(), here, {}, {}
    for p in pairs(now) do
        if not old[p] then entered[p] = true end
        if not old[p] and (not left[p] or t - left[p] >= AWAY) then arrived[p] = true end
    end
    for p in pairs(old) do if not now[p] then left[p] = t end end
    here = now
    if silent then return end

    local show = false
    if CityIn(arrived) then
        wipe(standDone)
        for _, s in ipairs(STANDING) do if cdb.standing[s.key] then show = true end end
    end
    for _, item in ipairs(cdb.todo) do
        if Belongs(item, arrived) then
            if not item.once then item.done, justDone[item] = nil, nil end
            if not item.done then show = true end
        elseif item.fresh and Belongs(item, entered) then
            show = true -- added since you were last here, so a quick return still counts
        end
        if Belongs(item, entered) then item.fresh = nil end
    end
    if show then pending = true; TryOpen() else RefreshPop() end
end

-- Zone events come in bursts, and the map can lag behind them by a moment.
QueueCheck = function(delay)
    if checkQueued then return end
    checkQueued = true
    C_Timer.After(delay or 1, function() checkQueued = false; CheckPlace() end)
end

-- After a portal the map can still show the old zone for a few seconds, and no
-- second event comes when it catches up. So look again a bit later.
local laterQueued = false
local function QueueLater()
    if laterQueued then return end
    laterQueued = true
    C_Timer.After(5, function() laterQueued = false; CheckPlace() end)
end

-- Reminders from the first version had a typed place and an "every" mark.
local function Convert()
    if cdb.version == 2 then return end
    for _, item in ipairs(cdb.todo) do
        item.map = item.place and FindZone(item.place) or nil
        item.once = not item.every or nil
        item.place, item.every = nil, nil
    end
    cdb.stock, cdb.trainerLevel = nil, nil
    cdb.version = 2
end

function Wih:OnLoad()
    cdb = self.cdb
    menu.store = self.db
    pop.store = self.db.pop
    ns.RestorePosition(menu, self.db)
    ns.RestorePosition(pop, self.db.pop)
    Purge()
end

function Wih:OnDisable()
    pending = false
    menu:Hide()
    pop:Hide()
end

function Wih:OnEnable()
    CheckPlace(true)
end

function Wih:Toggle()
    menu:SetShown(not menu:IsShown())
    RefreshMenu()
    ns.RefreshOptions()
end
function Wih:IsOpen() return menu:IsShown() end

local events = CreateFrame("Frame")
for _, e in ipairs({
    "PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA", "ZONE_CHANGED", "ZONE_CHANGED_INDOORS", "PLAYER_REGEN_ENABLED",
}) do events:RegisterEvent(e) end
events:SetScript("OnEvent", function(_, event, _, isReload)
    if not cdb then return end
    if event == "PLAYER_REGEN_ENABLED" then
        TryOpen()
    elseif event == "PLAYER_ENTERING_WORLD" then
        Convert()
        ready = true
        if isReload then CheckPlace(true) else QueueCheck(3) end
    elseif ns.IsEnabled("wih") then
        QueueCheck()
        QueueLater()
    end
end)

---------------------------------------------------------------------------
-- Slash commands: a shortcut, never needed
---------------------------------------------------------------------------
function Wih:Slash(msg)
    msg = (msg or ""):match("^%s*(.-)%s*$")
    local low = msg:lower()
    if low == "" then self:Toggle(); return end
    if low == "help" or low == "?" then ns.PrintHelp(self); return end
    if low == "here" then
        wipe(standDone) -- asked for, so show the city reminders again
        if #Checklist() == 0 then Print("Nothing for this place."); return end
        pop:Show()
        RefreshPop()
        return
    end
    -- "tanaris: accept quest" works when the part before the colon is a zone.
    local place, rest = msg:match("^([^:|]+):%s*(.+)$")
    local map = place and FindZone(place)
    local item = { text = map and rest or msg, map = map }
    item.fresh = not Belongs(item, here) or nil
    tinsert(cdb.todo, item)
    Remember(map)
    Print(format("%s, every time: %s", PlaceText(map), map and rest or msg))
    RefreshMenu()
    RefreshPop()
end

SLASH_FIELDKITWIH1 = "/wih"
SLASH_FIELDKITWIH2 = "/whileimhere"
SlashCmdList.FIELDKITWIH = function(msg) Wih:Slash(msg) end
