-- Naughty or Nice: tag players with a reason, and get reminded when you meet
-- them again. The list is shared by all your characters and never sent to anyone.
local _, ns = ...

local floor, format, tinsert = math.floor, string.format, table.insert

local Non = ns.RegisterModule("non", {
    name     = "Naughty or Nice",
    title    = "Naughty or Nice: remember players and why",
    shortcut = "/non",
    defaults = {
        point    = { "CENTER", "CENTER", 0, 60 },
        cooldown = 300, -- seconds between sounds for the same player, 0 = muted
        players  = {},  -- [lowercase full name] = { name, tag, reason, t, zone }
    },
    help = {
        tips = {
            "Right-click a player and pick Mark naughty or Mark nice, then type why",
            "Tagged players show the tag and your reason in their tooltip",
            "Target a tagged player: a face shows on the target frame, and naughty ones play a sound",
            "One chat line tells you when a tagged player joins your group",
            "Right-click an item in Not My Loot to tag someone who rolled on it",
            "The list covers all your characters and is never shared",
        },
        commands = {
            { "/non",                  "show or hide the list (also /naughty)" },
            { "/non naughty <reason>", "mark your target naughty" },
            { "/non nice <reason>",    "mark your target nice" },
            { "/non remove",           "take your target off the list" },
            { "/non sound",            "change the sound cooldown" },
        },
    },
})

local TAG = {
    naughty = { text = "Naughty", color = "ffff4040", atlas = "UI-PetMad",       backup = "Interface\\RaidFrame\\ReadyCheck-NotReady" },
    nice    = { text = "Nice",    color = "ff40ff40", atlas = "UI-PetHappiness", backup = "Interface\\RaidFrame\\ReadyCheck-Ready" },
}
local COOLDOWNS = { 30, 60, 120, 300, 600, 0 }
local COOLDOWN_TEXT = { [30] = "30 sec", [60] = "1 min", [120] = "2 min", [300] = "5 min", [600] = "10 min", [0] = "Off" }
local SOUND_GAP = 5 -- at least this many seconds between any two sounds
local MAX_REASON = 120

local db

local function Print(msg) ns.Print("Naughty or Nice", msg) end

local function TagText(tag) return format("|c%s%s|r", TAG[tag].color, TAG[tag].text) end

-- The pet mood faces. A client without them gets a red cross / green check.
local function SetFace(texture, tag)
    local t = TAG[tag]
    if C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(t.atlas) then
        texture:SetAtlas(t.atlas)
    else
        texture:SetTexture(t.backup)
    end
end

-- Plain text only: no colors, links or line breaks.
local function CleanReason(s)
    s = (s or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|H.-|h(.-)|h", "%1")
    s = s:gsub("|", ""):gsub("%s+", " ")
    return s:match("^%s*(.-)%s*$")
end

-- Leave our own realm off names on Retail.
local function ShortName(name)
    if ns.UsesSurnames() then return name end
    local realm = GetNormalizedRealmName and GetNormalizedRealmName()
    local first, r = name:match("^([^%-]+)%-(.+)$")
    return first and r == realm and first or name
end

local function Find(name) return name and db.players[name:lower()] or nil end

---------------------------------------------------------------------------
-- Face on the target frame, and the naughty sound
---------------------------------------------------------------------------
local face
local lastSound = {}      -- [lowercase name] = GetTime() of their last sound
local lastAnySound = -SOUND_GAP

local function GetFace()
    if face or not TargetFrame then return face end
    face = CreateFrame("Frame", nil, TargetFrame)
    face:SetSize(26, 26)
    local box = TargetFrame.TargetFrameContainer
    local portrait = box and box.Portrait or TargetFrame.portrait
    if portrait then
        face:SetPoint("CENTER", portrait, "TOPRIGHT", -4, -4)
    else
        face:SetPoint("LEFT", TargetFrame, "RIGHT", 0, 0)
    end
    face:SetFrameLevel(TargetFrame:GetFrameLevel() + 20)
    face.icon = face:CreateTexture(nil, "OVERLAY")
    face.icon:SetAllPoints()
    face:Hide()
    return face
end

local function NaughtySound(key)
    if db.cooldown == 0 then return end
    local now = GetTime()
    if lastSound[key] and now - lastSound[key] < db.cooldown then return end
    if now - lastAnySound < SOUND_GAP then return end
    lastSound[key], lastAnySound = now, now
    PlaySound(SOUNDKIT and SOUNDKIT.RAID_WARNING or 8959, "Master")
end

local function UpdateTarget(withSound)
    local entry = ns.IsEnabled("non") and Find(ns.FullName("target")) or nil
    local f = GetFace()
    if f then
        if entry then SetFace(f.icon, entry.tag) end
        f:SetShown(entry ~= nil)
    end
    if withSound and entry and entry.tag == "naughty" then NaughtySound(entry.name:lower()) end
end

function Non:CooldownText() return COOLDOWN_TEXT[db and db.cooldown or 300] or "5 min" end

function Non:NextCooldown()
    local at = 4
    for i, v in ipairs(COOLDOWNS) do if v == db.cooldown then at = i end end
    db.cooldown = COOLDOWNS[at % #COOLDOWNS + 1]
end

---------------------------------------------------------------------------
-- Tooltip
---------------------------------------------------------------------------
local function OnUnitTooltip(tooltip)
    if tooltip ~= GameTooltip or not db or not ns.IsEnabled("non") then return end
    local _, unit = tooltip:GetUnit()
    if ns.IsSecret(unit) or not unit then unit = "mouseover" end
    local e = Find(ns.FullName(unit))
    if not e then return end
    tooltip:AddLine(TagText(e.tag))
    if e.reason ~= "" then tooltip:AddLine(e.reason, 1, 1, 1, true) end
    tooltip:AddLine(date("%b %d %Y", e.t) .. (e.zone ~= "" and (", " .. e.zone) or ""), 0.6, 0.6, 0.6)
end

---------------------------------------------------------------------------
-- Group alert
---------------------------------------------------------------------------
local inGroup = {} -- [lowercase name] = true for people already seen in this group
local retryQueued = false

local function CheckGroup(silent)
    if not ns.IsEnabled("non") then return end
    local now, unknown = {}, false
    for _, unit in ipairs(ns.GroupUnits()) do
        if not UnitIsUnit(unit, "player") then
            local name = ns.FullName(unit)
            if name then
                local key = name:lower()
                now[key] = true
                local e = db.players[key]
                if e and not inGroup[key] and not silent then
                    Print(format("%s is in your group. %s%s", ShortName(e.name), TagText(e.tag),
                        e.reason ~= "" and (": " .. e.reason) or ""))
                end
            else
                unknown = true
            end
        end
    end
    if unknown then
        -- Names can arrive a moment after the player joins: keep who we know and look again.
        for key in pairs(now) do inGroup[key] = true end
        if not retryQueued then
            retryQueued = true
            C_Timer.After(3, function() retryQueued = false; CheckGroup(silent) end)
        end
    else
        inGroup = now
    end
end

---------------------------------------------------------------------------
-- Dialog: naughty or nice, and why
---------------------------------------------------------------------------
local dlg
local RefreshList -- defined with the list window below

local function PickTag(tag)
    dlg.tag = tag
    SetFace(dlg.face, tag)
    for key, b in pairs(dlg.tagButtons) do
        b:SetText(key == tag and TagText(key) or ("|cff909090" .. TAG[key].text .. "|r"))
    end
end

local function SaveDialog()
    Non:Tag(dlg.name, dlg.tag, dlg.edit:GetText())
    dlg:Hide()
end

local function CreateDialog()
    dlg = ns.CreatePanel("FieldKitNaughtyDialog", 320, 122)
    dlg:SetFrameStrata("DIALOG")
    dlg:SetPoint("CENTER", 0, 140)
    if UISpecialFrames then tinsert(UISpecialFrames, "FieldKitNaughtyDialog") end -- Esc closes it

    dlg.face = dlg:CreateTexture(nil, "ARTWORK")
    dlg.face:SetSize(22, 22)
    dlg.face:SetPoint("TOPLEFT", 12, -10)
    dlg.title = dlg:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    dlg.title:SetPoint("LEFT", dlg.face, "RIGHT", 6, 0)

    local function Button(text, width, onClick)
        local b = CreateFrame("Button", nil, dlg, "UIPanelButtonTemplate")
        b:SetSize(width, 20)
        b:SetText(text)
        b:SetScript("OnClick", onClick)
        return b
    end
    dlg.tagButtons = {
        naughty = Button("", 70, function() PickTag("naughty") end),
        nice    = Button("", 70, function() PickTag("nice") end),
    }
    dlg.tagButtons.nice:SetPoint("TOPRIGHT", -10, -11)
    dlg.tagButtons.naughty:SetPoint("RIGHT", dlg.tagButtons.nice, "LEFT", -4, 0)

    local label = dlg:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("TOPLEFT", 14, -42)
    label:SetText("Why?")
    dlg.edit = CreateFrame("EditBox", nil, dlg, "InputBoxTemplate")
    dlg.edit:SetAutoFocus(false)
    dlg.edit:SetMaxLetters(MAX_REASON)
    dlg.edit:SetHeight(20)
    dlg.edit:SetPoint("TOPLEFT", 18, -58)
    dlg.edit:SetPoint("TOPRIGHT", -14, -58)
    dlg.edit:SetScript("OnEnterPressed", SaveDialog)
    dlg.edit:SetScript("OnEscapePressed", function() dlg:Hide() end)

    local save = Button("Save", 70, SaveDialog)
    save:SetPoint("BOTTOMRIGHT", -10, 10)
    local cancel = Button("Cancel", 70, function() dlg:Hide() end)
    cancel:SetPoint("RIGHT", save, "LEFT", -4, 0)
    dlg.remove = Button("Remove", 70, function() Non:Remove(dlg.name); dlg:Hide() end)
    dlg.remove:SetPoint("BOTTOMLEFT", 10, 10)
end

-- Open the dialog. A player already on the list keeps the old reason unless a new one is given.
function Non:Edit(name, tag, reason)
    if not name then
        Print("Couldn't tell who that is. Target them and use /non naughty or /non nice.")
        return
    end
    if not dlg then CreateDialog() end
    local e = Find(name)
    dlg.name = e and e.name or name
    dlg.title:SetText(ShortName(dlg.name))
    PickTag(tag or e and e.tag or "naughty")
    dlg.edit:SetText(reason or e and e.reason or "")
    dlg.remove:SetShown(e ~= nil)
    dlg:Show()
    dlg.edit:SetFocus()
end

function Non:Tag(name, tag, reason)
    local key = name:lower()
    db.players[key] = {
        name = name, tag = tag, reason = CleanReason(reason):sub(1, MAX_REASON),
        t = time(), zone = GetRealZoneText and GetRealZoneText() or "",
    }
    lastSound[key] = GetTime() -- you just tagged them, so no beep yet
    UpdateTarget()
    RefreshList()
    Print(format("%s is on the %s list.", ShortName(name), TagText(tag)))
end

function Non:Remove(name)
    local e = Find(name)
    if not e then return end
    db.players[name:lower()] = nil
    UpdateTarget()
    RefreshList()
    Print(ShortName(e.name) .. " is off the list.")
end

---------------------------------------------------------------------------
-- List window
---------------------------------------------------------------------------
local frame = ns.CreatePanel("FieldKitNaughtyFrame", 360, 300)
frame:SetFrameStrata("HIGH")
frame:SetToplevel(true)
frame:SetScript("OnHide", function() ns.RefreshOptions() end)

local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
title:SetPoint("TOPLEFT", 12, -11)
title:SetText("Naughty or Nice")
local count = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
count:SetPoint("LEFT", title, "RIGHT", 8, 0)
local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
close:SetPoint("TOPRIGHT", -2, -2)
close:SetScript("OnClick", function() frame:Hide() end)

local scroll = CreateFrame("ScrollFrame", "FieldKitNaughtyScroll", frame, "UIPanelScrollFrameTemplate")
scroll:SetPoint("TOPLEFT", 10, -34)
scroll:SetPoint("BOTTOMRIGHT", -30, 10)
local content = CreateFrame("Frame", nil, scroll)
content:SetSize(320, 1)
scroll:SetScrollChild(content)

local empty = frame:CreateFontString(nil, "OVERLAY", "GameFontDisable")
empty:SetPoint("CENTER", scroll, "CENTER", 0, 0)
empty:SetWidth(260)
empty:SetText("Nobody on the list yet.\nRight-click a player and pick\nMark naughty or Mark nice.")

local rows = {}
local function GetRow(i)
    if rows[i] then return rows[i] end
    local r = CreateFrame("Button", nil, content)
    r:SetSize(320, 22)
    r:SetPoint("TOPLEFT", 0, -(i - 1) * 24)
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.bg:SetColorTexture(1, 1, 1, 0.05)
    local hl = r:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.08)
    r.face = r:CreateTexture(nil, "ARTWORK")
    r.face:SetSize(18, 18)
    r.face:SetPoint("LEFT", 3, 0)
    r.name = r:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    r.name:SetPoint("LEFT", 26, 0)
    r.name:SetWidth(120)
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)
    r.reason = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.reason:SetPoint("LEFT", 150, 0)
    r.reason:SetPoint("RIGHT", -4, 0)
    r.reason:SetJustifyH("LEFT")
    r.reason:SetWordWrap(false)
    r:SetScript("OnClick", function(self) Non:Edit(self.entry.name) end)
    r:SetScript("OnEnter", function(self)
        local e = self.entry
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(ShortName(e.name))
        GameTooltip:AddLine(TagText(e.tag))
        if e.reason ~= "" then GameTooltip:AddLine(e.reason, 1, 1, 1, true) end
        GameTooltip:AddLine(date("%b %d %Y", e.t) .. (e.zone ~= "" and (", " .. e.zone) or ""), 0.6, 0.6, 0.6)
        GameTooltip:AddLine("Click to edit or remove", 0.7, 0.7, 0.7)
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    rows[i] = r
    return r
end

RefreshList = function()
    if not frame:IsShown() then return end
    local list = {}
    for _, e in pairs(db.players) do list[#list + 1] = e end
    table.sort(list, function(a, b)
        if a.t ~= b.t then return a.t > b.t end
        return a.name < b.name
    end)
    for i, e in ipairs(list) do
        local r = GetRow(i)
        r.entry = e
        SetFace(r.face, e.tag)
        r.name:SetText(ShortName(e.name))
        r.reason:SetText(e.reason)
        r:Show()
    end
    for i = #list + 1, #rows do rows[i]:Hide() end
    content:SetHeight(math.max(#list * 24, 1))
    empty:SetShown(#list == 0)
    count:SetText(#list == 1 and "1 player" or (#list .. " players"))
end

function Non:Toggle()
    frame:SetShown(not frame:IsShown())
    RefreshList()
    ns.RefreshOptions()
end
function Non:IsOpen() return frame:IsShown() end

---------------------------------------------------------------------------
-- Right-click menus: unit frames, chat names, friends, guild and enemies
---------------------------------------------------------------------------
local MENUS = {
    "PLAYER", "PARTY", "RAID_PLAYER", "RAID", "ENEMY_PLAYER", "FRIEND", "FRIEND_OFFLINE",
    "GUILD", "GUILD_OFFLINE", "CHAT_ROSTER", "COMMUNITIES_GUILD_MEMBER", "COMMUNITIES_WOW_MEMBER",
    "RECENT_ALLY", "RECENT_ALLY_OFFLINE",
}

local function AddToMenu(_, root, context)
    if not db or not context or not ns.IsEnabled("non") then return end
    local name
    if context.unit then
        name = ns.FullName(context.unit)
    else
        name = ns.JoinName(context.name, context.surname or context.server)
        -- A lone first name could be anyone on Forever.
        if name and ns.UsesSurnames() and not name:find(" ") then name = nil end
    end
    if not name or name == ns.FullName("player") then return end
    root:CreateDivider()
    root:CreateTitle("Field Kit")
    local e = Find(name)
    if e then
        root:CreateButton(TagText(e.tag) .. ": edit or remove", function() Non:Edit(name) end)
    else
        root:CreateButton("Mark naughty", function() Non:Edit(name, "naughty") end)
        root:CreateButton("Mark nice", function() Non:Edit(name, "nice") end)
    end
end

---------------------------------------------------------------------------
-- Loading and events
---------------------------------------------------------------------------
function Non:OnLoad()
    db = self.db
    frame.store = db
    ns.RestorePosition(frame, db)
    if Menu and Menu.ModifyMenu then
        for _, which in ipairs(MENUS) do Menu.ModifyMenu("MENU_UNIT_" .. which, AddToMenu) end
    end
    if TooltipDataProcessor and Enum and Enum.TooltipDataType then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Unit, OnUnitTooltip)
    end
end

function Non:OnDisable()
    frame:Hide()
    if dlg then dlg:Hide() end
    UpdateTarget()
end

function Non:OnEnable()
    UpdateTarget()
    CheckGroup(true)
end

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_TARGET_CHANGED")
events:RegisterEvent("GROUP_ROSTER_UPDATE")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:SetScript("OnEvent", function(_, event, _, isReload)
    if not db then return end
    if event == "PLAYER_TARGET_CHANGED" then
        UpdateTarget(true)
    elseif event == "GROUP_ROSTER_UPDATE" then
        CheckGroup()
    else
        CheckGroup(isReload) -- don't repeat alerts after /reload
    end
end)

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------
function Non:Slash(msg)
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = cmd:lower()
    if cmd == "" or cmd == "list" then
        self:Toggle()
    elseif cmd == "naughty" or cmd == "nice" or cmd == "remove" then
        local name = ns.FullName("target")
        if not name or UnitIsUnit("target", "player") then
            Print("Target a player first.")
        elseif cmd == "remove" then
            if Find(name) then self:Remove(name) else Print(ShortName(name) .. " isn't on the list.") end
        elseif rest == "" then
            self:Edit(name, cmd)
        else
            self:Tag(name, cmd, rest)
        end
    elseif cmd == "sound" then
        self:NextCooldown()
        ns.RefreshOptions()
        Print("Naughty sound cooldown: " .. self:CooldownText())
    else
        ns.PrintHelp(self)
    end
end

-- /naughty is a second name in case another addon also uses /non.
SLASH_FIELDKITNON1 = "/non"
SLASH_FIELDKITNON2 = "/naughty"
SlashCmdList.FIELDKITNON = function(msg) Non:Slash(msg) end
