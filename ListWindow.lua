-- ReagentFiller xd: the item list window (minimap left-click, /rf).
local _, ns = ...
local LW = {}
ns.List = LW

local W, H = 430, 470
local ROW_H = 26
local CONTENT_W = W - 10 - 30 -- inset width minus the scroll bar

local SOUND_OPEN = (SOUNDKIT and SOUNDKIT.IG_CHARACTER_INFO_OPEN) or 839
local SOUND_CLOSE = (SOUNDKIT and SOUNDKIT.IG_CHARACTER_INFO_CLOSE) or 840

local f -- the window
local rows = {}

---------------------------------------------------------------------------
-- Small shared helpers for Blizzard frame templates
---------------------------------------------------------------------------

function ns.SetFrameTitle(frame, text)
    if frame.SetTitle then
        frame:SetTitle(text)
        return
    end
    local t = frame.TitleText or (frame.TitleContainer and frame.TitleContainer.TitleText)
    if t then t:SetText(text) end
end

local function SetPortrait(frame, texture)
    if frame.SetPortraitToAsset then
        frame:SetPortraitToAsset(texture)
        return
    end
    local p = frame.portrait or (frame.PortraitContainer and frame.PortraitContainer.portrait)
    if p then
        if SetPortraitToTexture then SetPortraitToTexture(p, texture) else p:SetTexture(texture) end
    end
end

function ns.ShowItemTooltip(owner, id)
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    if GameTooltip.SetItemByID then
        GameTooltip:SetItemByID(id)
    else
        GameTooltip:SetHyperlink("item:" .. id)
    end
    if GameTooltip:NumLines() == 0 then GameTooltip:SetText(ns.ItemName(id)) end
end

local function InsertChatLink(id)
    local link = ns.ItemLink(id)
    if ChatEdit_InsertLink then
        ChatEdit_InsertLink(link)
    elseif ChatFrameUtil and ChatFrameUtil.InsertLink then
        ChatFrameUtil.InsertLink(link)
    end
end

---------------------------------------------------------------------------
-- Adding items
---------------------------------------------------------------------------

local function TryAdd()
    local text = f.addBox:GetText()
    if strtrim(text or "") == "" then
        f.addBox:SetFocus()
        return
    end
    local id = ns.ResolveItem(text)
    if not id then
        ns.Print("Couldn't find \"%s\". The item has to be in your bags, at the open vendor or seen recently. "
            .. "Shift-click it, drag it here, or use its item ID.", strtrim(text))
        return
    end
    if ns.AddItem(id, f.qtyBox:GetText()) then
        f.addBox:SetText("")
        f.addBox:ClearFocus()
    end
end

-- Dropping an item from the bags (or anywhere) onto the window adds it straight away.
local function AcceptCursorItem()
    local kind, id = GetCursorInfo()
    if kind ~= "item" or not id then return false end
    ClearCursor()
    ns.AddItem(id, f.qtyBox:GetText())
    return true
end

-- Shift-clicking an item while the window is open puts its link in the add box.
-- Accepted when the add box has focus, or when no chat edit box is open (so the
-- link isn't meant for chat).
local function OnInsertLink(text)
    if not (f and f:IsShown() and text) then return end
    if not text:find("|Hitem:") then return end
    local getActive = ChatEdit_GetActiveWindow or (ChatFrameUtil and ChatFrameUtil.GetActiveWindow)
    local chatOpen = getActive and getActive()
    if f.addBox:HasFocus() or not chatOpen then
        f.addBox:SetText(text)
        f.addBox:SetFocus()
        f.addBox:SetCursorPosition(#text)
        -- With no chat box open, shift-clicking a bag stack also opens the
        -- split-stack dialog; close it, the click was meant for us.
        C_Timer.After(0, function()
            if StackSplitFrame and StackSplitFrame:IsShown() then StackSplitFrame:Hide() end
        end)
    end
end

if ChatEdit_InsertLink then hooksecurefunc("ChatEdit_InsertLink", OnInsertLink) end
if ChatFrameUtil and ChatFrameUtil.InsertLink then hooksecurefunc(ChatFrameUtil, "InsertLink", OnInsertLink) end

---------------------------------------------------------------------------
-- Rows
---------------------------------------------------------------------------

local function CommitTarget(row)
    local box = row.target
    local n = tonumber(box:GetText())
    if row.entry and n and n >= 1 then
        ns.SetTarget(row.entry.id, n)
    end
    if row.entry then box:SetText(row.entry.target) end
end

local function CreateRow(i)
    local row = CreateFrame("Frame", nil, f.content)
    row:SetSize(CONTENT_W, ROW_H)
    row:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H)

    local bg = row:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(1, 1, 1, (i % 2 == 0) and 0.04 or 0)

    row.check = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
    row.check:SetSize(24, 24)
    row.check:SetPoint("LEFT", 0, 0)
    row.check:SetScript("OnClick", function(self)
        if row.entry then ns.SetEnabled(row.entry.id, self:GetChecked()) end
    end)
    row.check:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Active", 1, 1, 1)
        GameTooltip:AddLine("When unchecked, the item is not bought automatically and doesn't trigger "
            .. "low-stock warnings. You can still fill it from the vendor panel.", nil, nil, nil, true)
        GameTooltip:Show()
    end)
    row.check:SetScript("OnLeave", GameTooltip_Hide)

    -- Icon + name share one button for the item tooltip and shift-click linking.
    row.item = CreateFrame("Button", nil, row)
    row.item:SetPoint("LEFT", 26, 0)
    row.item:SetSize(218, ROW_H)
    row.icon = row.item:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(20, 20)
    row.icon:SetPoint("LEFT", 0, 0)
    row.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    row.name = row.item:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    row.name:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
    row.name:SetWidth(190)
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)
    local hl = row.item:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.06)
    row.item:SetScript("OnEnter", function(self)
        if not row.entry then return end
        ns.ShowItemTooltip(self, row.entry.id)
        if ns.Recipes.Get(row.entry.id) then
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine(ns.TITLE, 0.2, 1, 0.6)
            GameTooltip:AddLine("At a poison vendor, its reagents are bought so you can craft up to your target.",
                0.7, 0.7, 0.7, true)
            ns.Recipes.AddTooltipLines(GameTooltip, row.entry.id)
        end
        GameTooltip:Show()
    end)
    row.item:SetScript("OnLeave", GameTooltip_Hide)
    row.item:SetScript("OnClick", function()
        if row.entry and IsModifiedClick("CHATLINK") then InsertChatLink(row.entry.id) end
    end)
    row.item:SetScript("OnReceiveDrag", AcceptCursorItem)

    row.have = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    row.have:SetPoint("LEFT", 246, 0)
    row.have:SetWidth(44)
    row.have:SetJustifyH("RIGHT")

    row.target = CreateFrame("EditBox", nil, row, "InputBoxTemplate")
    row.target:SetSize(44, 20)
    row.target:SetPoint("LEFT", 306, 0)
    row.target:SetAutoFocus(false)
    row.target:SetNumeric(true)
    row.target:SetMaxLetters(5)
    row.target:SetJustifyH("CENTER")
    row.target:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    row.target:SetScript("OnEditFocusLost", function() CommitTarget(row) end)
    row.target:SetScript("OnEscapePressed", function(self)
        if row.entry then self:SetText(row.entry.target) end
        self:ClearFocus()
    end)

    row.del = CreateFrame("Button", nil, row)
    row.del:SetSize(20, 20)
    row.del:SetPoint("RIGHT", -2, 0)
    row.del:SetNormalTexture("Interface\\Buttons\\UI-GroupLoot-Pass-Up")
    row.del:SetPushedTexture("Interface\\Buttons\\UI-GroupLoot-Pass-Down")
    row.del:SetHighlightTexture("Interface\\Buttons\\UI-GroupLoot-Pass-Highlight", "ADD")
    row.del:SetScript("OnClick", function()
        if row.entry then ns.RemoveItem(row.entry.id) end
    end)
    row.del:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Remove from the list", 1, 1, 1)
        GameTooltip:Show()
    end)
    row.del:SetScript("OnLeave", GameTooltip_Hide)

    return row
end

---------------------------------------------------------------------------
-- Window
---------------------------------------------------------------------------

local function SavePosition()
    local point, _, relPoint, x, y = f:GetPoint(1)
    ns.db.listPos = { point, relPoint, x, y }
end

local function ApplyPosition()
    f:ClearAllPoints()
    local p = ns.db.listPos
    if p then
        f:SetPoint(p[1], UIParent, p[2], p[3], p[4])
    else
        f:SetPoint("CENTER", UIParent, "CENTER", 0, 40)
    end
end

local function Label(parent, text, template)
    local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontNormalSmall")
    fs:SetText(text)
    return fs
end

local function Create()
    f = CreateFrame("Frame", "ReagentFillerXDListFrame", UIParent, "ButtonFrameTemplate")
    f:SetSize(W, H)
    f:SetFrameStrata("HIGH")
    f:SetToplevel(true)
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        SavePosition()
    end)
    f:SetScript("OnReceiveDrag", AcceptCursorItem)
    f:HookScript("OnMouseUp", function() if GetCursorInfo() then AcceptCursorItem() end end)

    ns.SetFrameTitle(f, ns.TITLE .. " - Item List")
    SetPortrait(f, ns.ICON)
    if f.CloseButton then
        f.CloseButton:SetScript("OnClick", function() f:Hide() end)
    end

    f:HookScript("OnShow", function()
        PlaySound(SOUND_OPEN)
        LW.Refresh()
    end)
    f:HookScript("OnHide", function()
        PlaySound(SOUND_CLOSE)
        f.addBox:ClearFocus()
    end)
    tinsert(UISpecialFrames, f:GetName()) -- closes with Escape

    -- Add section ---------------------------------------------------------
    local addTitle = Label(f, "Add an item", "GameFontNormal")
    addTitle:SetPoint("TOPLEFT", 64, -34)

    f.addBox = CreateFrame("EditBox", "ReagentFillerXDAddBox", f, "InputBoxTemplate")
    f.addBox:SetSize(250, 22)
    f.addBox:SetPoint("TOPLEFT", 22, -60)
    f.addBox:SetAutoFocus(false)
    f.addBox:SetMaxLetters(255)
    f.addBox:SetScript("OnEnterPressed", TryAdd)
    f.addBox:SetScript("OnEscapePressed", function(self)
        self:SetText("")
        self:ClearFocus()
    end)
    f.addBox:SetScript("OnReceiveDrag", AcceptCursorItem)
    f.addBox:HookScript("OnMouseUp", function() if GetCursorInfo() then AcceptCursorItem() end end)

    local qtyLabel = Label(f, "Keep")
    qtyLabel:SetPoint("LEFT", f.addBox, "RIGHT", 6, 0)

    f.qtyBox = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    f.qtyBox:SetSize(40, 22)
    f.qtyBox:SetPoint("LEFT", qtyLabel, "RIGHT", 8, 0)
    f.qtyBox:SetAutoFocus(false)
    f.qtyBox:SetNumeric(true)
    f.qtyBox:SetMaxLetters(5)
    f.qtyBox:SetJustifyH("CENTER")
    f.qtyBox:SetText("")
    f.qtyBox:SetScript("OnEnterPressed", TryAdd)
    f.qtyBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

    -- Empty box means "one full stack"; show that as a placeholder.
    local qtyHint = f.qtyBox:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    qtyHint:SetPoint("CENTER")
    qtyHint:SetText("stack")
    local function UpdateQtyHint(self)
        qtyHint:SetShown(self:GetText() == "" and not self:HasFocus())
    end
    f.qtyBox:HookScript("OnTextChanged", UpdateQtyHint)
    f.qtyBox:HookScript("OnEditFocusGained", UpdateQtyHint)
    f.qtyBox:HookScript("OnEditFocusLost", UpdateQtyHint)

    local addBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    addBtn:SetSize(56, 22)
    addBtn:SetPoint("LEFT", f.qtyBox, "RIGHT", 6, 0)
    addBtn:SetText(ADD or "Add")
    addBtn:SetScript("OnClick", TryAdd)

    local hint = Label(f, "Shift-click or drag an item, or type its name (with or without [ ]) or item ID.",
        "GameFontDisableSmall")
    hint:SetPoint("TOPLEFT", 18, -88)
    hint:SetWidth(W - 30)
    hint:SetJustifyH("LEFT")

    -- List ------------------------------------------------------------------
    local inset = f.Inset
    if not inset then
        inset = CreateFrame("Frame", nil, f, "InsetFrameTemplate")
        f.Inset = inset
    end
    inset:ClearAllPoints()
    inset:SetPoint("TOPLEFT", f, "TOPLEFT", 4, -106)
    inset:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -6, 28)

    local hItem = Label(inset, "Item")
    hItem:SetPoint("TOPLEFT", 34, -6)
    local hHave = Label(inset, "In bags")
    hHave:SetPoint("TOPRIGHT", inset, "TOPLEFT", 4 + 290, -6)
    local hTarget = Label(inset, "Keep")
    hTarget:SetPoint("TOPLEFT", 4 + 312, -6)

    local scroll = CreateFrame("ScrollFrame", nil, inset, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 4, -22)
    scroll:SetPoint("BOTTOMRIGHT", -26, 4)
    f.content = CreateFrame("Frame", nil, scroll)
    f.content:SetSize(CONTENT_W, 1)
    scroll:SetScrollChild(f.content)
    scroll:SetScript("OnReceiveDrag", AcceptCursorItem)

    f.empty = Label(inset, "Your list is empty.\n\nAdd items above: shift-click or drag them\nfrom your bags, "
        .. "or type their name.", "GameFontDisable")
    f.empty:SetPoint("CENTER", 0, 10)

    -- Bottom bar --------------------------------------------------------------
    local settingsBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    settingsBtn:SetSize(100, 22)
    settingsBtn:SetPoint("BOTTOMLEFT", 4, 4)
    settingsBtn:SetText(SETTINGS or "Settings")
    settingsBtn:SetScript("OnClick", function()
        f:Hide()
        ns.OpenOptions()
    end)

    f.summary = Label(f, "", "GameFontHighlightSmall")
    f.summary:SetPoint("BOTTOM", 0, 10)

    local closeBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    closeBtn:SetSize(80, 22)
    closeBtn:SetPoint("BOTTOMRIGHT", -6, 4)
    closeBtn:SetText(CLOSE or "Close")
    closeBtn:SetScript("OnClick", function() f:Hide() end)

    ApplyPosition()
    f:Hide()
end

function LW.Refresh()
    if not (f and f:IsShown()) then return end
    local items = ns.char.items
    local low = 0
    for i, e in ipairs(items) do
        local row = rows[i] or CreateRow(i)
        rows[i] = row
        row.entry = e
        local active = e.enabled ~= false
        local have = ns.Count(e.id)

        row.check:SetChecked(active)
        row.icon:SetTexture(ns.ItemIcon(e.id))
        row.icon:SetDesaturated(not active)
        row.name:SetText(ns.ItemName(e.id))
        if active then
            row.name:SetTextColor(ns.ItemColor(e.id))
        else
            row.name:SetTextColor(0.5, 0.5, 0.5)
        end

        row.have:SetText(have)
        if have >= e.target then
            row.have:SetTextColor(0.3, 1, 0.3)
        elseif active and ns.IsLow(e, have) then
            row.have:SetTextColor(1, 0.3, 0.3)
            low = low + 1
        else
            row.have:SetTextColor(1, 0.82, 0)
        end

        if not row.target:HasFocus() then row.target:SetText(e.target) end
        row:Show()
    end
    for i = #items + 1, #rows do
        rows[i]:Hide()
        rows[i].entry = nil
    end
    f.content:SetHeight(math.max(1, #items * ROW_H))
    f.empty:SetShown(#items == 0)

    if #items == 0 then
        f.summary:SetText("")
    elseif low > 0 then
        f.summary:SetText(("%d items, |cffff5050%d low|r"):format(#items, low))
    else
        f.summary:SetText(("%d items"):format(#items))
    end
end

function LW.Show()
    if not f then Create() end
    f:Show()
end

function ns.ToggleList()
    if not ns.char then return end
    if not f then Create() end
    f:SetShown(not f:IsShown())
end

ns.ShowList = LW.Show

local function QueueRefresh() ns.Debounce("list", 0.05, LW.Refresh) end
ns.On("LIST_CHANGED", QueueRefresh)
ns.On("COUNTS_CHANGED", QueueRefresh)
ns.On("ITEMS_INFO", QueueRefresh)
ns.On("SETTINGS_CHANGED", QueueRefresh)
ns.On("POSITIONS_RESET", function() if f then ApplyPosition() end end)
