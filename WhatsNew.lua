-- What's new: a small window that shows once after an update.
-- For each release with something to say, change the version and the list below.
-- A release that leaves them alone shows nothing.
local _, ns = ...

local NEWS = {
    version = "1.7.0",
    { "Naughty or Nice", "Right-click a player to tag them and say why. You'll see the tag in their tooltip, a face when you target them, and a note when they join your group." },
    { "While I'm Here", "Keep a to-do list for your next city or zone. It pops up when you get there, with repair, bag, stock and training reminders in cities. Try /wih sell greens" },
    { "XP Rate: quest turn-ins", "The XP bar shows how far your finished quests will take you." },
    { "XP Rate: kills to level", "Now based on your average kill, so a quest turn-in doesn't throw it off." },
    { "AFK time", "XP Rate and Gold Log track it and leave it out of your hourly rates. You can turn that off in the options." },
    { "XP Rate: level splits", "Time and gold for every level, compared with your other characters. Type /xpr levels" },
}

local win
local waiting = false -- held back until combat ends

function ns.ShowWhatsNew()
    if not win then
        win = ns.CreatePanel("FieldKitWhatsNew", 360, 100)
        win:SetFrameStrata("DIALOG")
        win:SetPoint("CENTER", 0, 80)
        if UISpecialFrames then table.insert(UISpecialFrames, "FieldKitWhatsNew") end -- Esc closes it
        local title = win:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        title:SetPoint("TOPLEFT", 14, -14)
        title:SetText("What's new in Field Kit " .. NEWS.version)
        local y = -42
        for _, n in ipairs(NEWS) do
            local head = win:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            head:SetPoint("TOPLEFT", 14, y)
            head:SetText(n[1])
            local body = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            body:SetPoint("TOPLEFT", 14, y - 16)
            body:SetWidth(332)
            body:SetJustifyH("LEFT")
            body:SetText(n[2])
            y = y - 16 - body:GetStringHeight() - 10
        end
        local ok = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
        ok:SetSize(90, 22)
        ok:SetPoint("BOTTOM", 0, 12)
        ok:SetText("Got it")
        ok:SetScript("OnClick", function() win:Hide() end)
        win:SetHeight(-y + 40)
    end
    win:Show()
end

local function ShowOnce()
    if InCombatLockdown() then waiting = true; return end
    waiting = false
    ns.ui.seenNews = NEWS.version
    ns.ShowWhatsNew()
end

-- Called once at login. New users have nothing to compare with, so they don't see it.
function ns.CheckWhatsNew(firstInstall)
    if firstInstall then ns.ui.seenNews = NEWS.version end
    if ns.ui.seenNews ~= NEWS.version then C_Timer.After(4, ShowOnce) end
end

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:SetScript("OnEvent", function() if waiting then ShowOnce() end end)
