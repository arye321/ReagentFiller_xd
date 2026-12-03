-- ReagentFiller xd: the movable frame that shows list items you're low on.
local _, ns = ...
local Low = {}
ns.Low = Low

local PAD, GAP, TITLE_H, PER_ROW = 6, 4, 18, 8

-- Shown in test mode when your list has fewer than three items.
local SAMPLES = {
    { id = 17020, target = 20 }, -- Arcane Powder
    { id = 17031, target = 10 }, -- Rune of Teleportation
    { id = 17029, target = 20 }, -- Sacred Candle
}
local SAMPLE_FILL = { 0, 0.15, 0.35, 0.1, 0.25 }

local f
local buttons = {}

---------------------------------------------------------------------------
-- Position
---------------------------------------------------------------------------

local function SavePosition()
    local point, _, relPoint, x, y = f:GetPoint(1)
    ns.db.lowPos = { point, relPoint, x, y }
end

local function ApplyPosition()
    f:ClearAllPoints()
    local p = ns.db.lowPos
    if p then
        f:SetPoint(p[1], UIParent, p[2], p[3], p[4])
    else
        f:SetPoint("TOP", UIParent, "TOP", 0, -140)
    end
end

function ns.ResetLowPosition()
    ns.db.lowPos = nil
    if f then ApplyPosition() end
end

local function CanMove() return ns.testMode or not ns.db.lockLow end

local function DragStart()
    if CanMove() then f:StartMoving() end
end

local function DragStop()
    f:StopMovingOrSizing()
    SavePosition()
end

---------------------------------------------------------------------------
-- Item buttons
---------------------------------------------------------------------------

local function ShowTooltip(self)
    ns.ShowItemTooltip(self, self.id)
    local missing = math.max(0, self.target - self.have)
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(ns.TITLE, 0.2, 1, 0.6)
    GameTooltip:AddDoubleLine("In your bags", self.have, 0.8, 0.8, 0.8, 1, 0.3, 0.3)
    GameTooltip:AddDoubleLine("Keep", self.target, 0.8, 0.8, 0.8, 1, 1, 1)
    GameTooltip:AddDoubleLine("Missing", missing, 0.8, 0.8, 0.8, 1, 0.82, 0)
    GameTooltip:AddLine(("Warns below %d%% of the target."):format(ns.db.lowPercent), 0.6, 0.6, 0.6)
    if self.test then
        GameTooltip:AddLine("Test mode: these counts are examples.", 1, 0.6, 0.2)
    end
    GameTooltip:AddLine("Click to open the item list. Drag to move.", 0.5, 0.5, 0.5)
    GameTooltip:Show()
end

local function CreateButton()
    local b = CreateFrame("Button", nil, f)
    b:RegisterForClicks("LeftButtonUp")
    b:RegisterForDrag("LeftButton")
    b:SetScript("OnDragStart", DragStart)
    b:SetScript("OnDragStop", DragStop)
    b:SetScript("OnClick", function() ns.ToggleList() end)
    b:SetScript("OnEnter", ShowTooltip)
    b:SetScript("OnLeave", GameTooltip_Hide)

    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetPoint("TOP", 0, 0)
    b.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)

    local border = b:CreateTexture(nil, "BACKGROUND")
    border:SetPoint("TOPLEFT", b.icon, "TOPLEFT", -1, 1)
    border:SetPoint("BOTTOMRIGHT", b.icon, "BOTTOMRIGHT", 1, -1)
    border:SetColorTexture(0, 0, 0, 1)

    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints(b.icon)
    hl:SetColorTexture(1, 1, 1, 0.2)

    b.count = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.count:SetPoint("TOP", b.icon, "BOTTOM", 0, -2)
    return b
end

---------------------------------------------------------------------------
-- Frame
---------------------------------------------------------------------------

local function Create()
    f = CreateFrame("Frame", "ReagentFillerXDLowFrame", UIParent, "BackdropTemplate")
    f:SetFrameStrata("MEDIUM")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", DragStart)
    f:SetScript("OnDragStop", DragStop)
    f:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    f:SetBackdropColor(0, 0, 0, 0.6)
    f:SetBackdropBorderColor(0.6, 0.6, 0.6, 0.9)

    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f.title:SetPoint("TOPLEFT", 8, -5)
    f.title:SetJustifyH("LEFT")

    ApplyPosition()
    f:Hide()
end

local function SampleItems()
    local out = {}
    for _, e in ipairs(ns.char.items) do
        if #out >= 5 then break end
        out[#out + 1] = { id = e.id, target = e.target }
    end
    for _, s in ipairs(SAMPLES) do
        if #out >= 3 then break end
        if not ns.FindItem(s.id) then
            ns.RequestItem(s.id)
            out[#out + 1] = { id = s.id, target = s.target }
        end
    end
    for i, it in ipairs(out) do
        it.have = math.floor(it.target * SAMPLE_FILL[i])
    end
    return out
end

function Low.Update()
    if not f then return end
    local db = ns.db
    local items
    if ns.testMode then
        items = SampleItems()
    elseif not db.lowEnabled
        or (db.hideInCombat and ns.inCombat)
        or (db.restedOnly and not IsResting()) then
        f:Hide()
        return
    else
        items = ns.GetLowItems()
    end
    if #items == 0 then
        f:Hide()
        return
    end

    local size = db.iconSize or 36
    local cellW, cellH = math.max(size, 46), size + 16
    local n = #items
    local cols = math.min(n, PER_ROW)
    local nRows = math.ceil(n / PER_ROW)

    for i, it in ipairs(items) do
        local b = buttons[i] or CreateButton()
        buttons[i] = b
        local col, row = (i - 1) % PER_ROW, math.floor((i - 1) / PER_ROW)
        b:SetSize(cellW, cellH)
        b:ClearAllPoints()
        b:SetPoint("TOPLEFT", PAD + col * (cellW + GAP), -(TITLE_H + row * (cellH + GAP)))
        b.icon:SetSize(size, size)
        b.icon:SetTexture(ns.ItemIcon(it.id))
        b.id, b.have, b.target, b.test = it.id, it.have, it.target, ns.testMode
        b.count:SetText(("%d/%d"):format(it.have, it.target))
        if it.have == 0 then
            b.count:SetTextColor(1, 0.25, 0.25)
        else
            b.count:SetTextColor(1, 0.7, 0.2)
        end
        b:Show()
    end
    for i = n + 1, #buttons do buttons[i]:Hide() end

    f.title:SetText(ns.testMode and "Low on items |cffff9933(test)|r" or "Low on items")
    local width = PAD * 2 + cols * cellW + (cols - 1) * GAP
    f:SetSize(math.max(width, f.title:GetStringWidth() + 16), TITLE_H + nRows * cellH + (nRows - 1) * GAP + PAD)
    f:Show()
end

function ns.SetTestMode(on)
    ns.testMode = on and true or false
    Low.Update()
end

-- Through the Settings API when possible, so the options checkbox follows.
function ns.ToggleTestMode()
    local s = ns.settingObjs and ns.settingObjs.testMode
    if s then s:SetValue(not ns.testMode) else ns.SetTestMode(not ns.testMode) end
    ns.Print("Test mode %s.", ns.testMode and "|cff33ff33on|r" or "|cffff5050off|r")
end

ns.On("LOGIN", function()
    Create()
    Low.Update()
end)

local function QueueUpdate() ns.Debounce("low", 0.1, Low.Update) end
ns.On("LIST_CHANGED", QueueUpdate)
ns.On("COUNTS_CHANGED", QueueUpdate)
ns.On("ITEMS_INFO", QueueUpdate)
ns.On("SETTINGS_CHANGED", QueueUpdate)
ns.On("RESTING_CHANGED", QueueUpdate)
ns.On("COMBAT_CHANGED", Low.Update) -- immediately, so it hides as combat starts
ns.On("POSITIONS_RESET", function() if f then ApplyPosition() end end)
