-- ReagentFiller xd: planning and buying at vendors, and the panel next to the vendor window.
local _, ns = ...
local M = { open = false, busy = false, dismissed = false, gen = 0 }
ns.Merchant = M

local STEP_DELAY = 0.2 -- seconds between purchase calls
local MAX_CALLS = 100

---------------------------------------------------------------------------
-- Reading the vendor
---------------------------------------------------------------------------

local function MerchantItemID(i)
    local id = GetMerchantItemID and GetMerchantItemID(i)
    if id then return id end
    local link = GetMerchantItemLink(i)
    return link and tonumber(link:match("item:(%d+)"))
end

local function ReadItem(i)
    if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
        local info = C_MerchantFrame.GetItemInfo(i)
        if not info then return nil end
        return info.name, info.price, info.stackCount, info.numAvailable,
            info.isPurchasable, info.hasExtendedCost or info.currencyID ~= nil
    end
    local name, _, price, bundle, avail, purchasable, _, extended = GetMerchantItemInfo(i)
    return name, price, bundle, avail, purchasable, extended
end

-- itemID -> { index, price (per bundle), bundle, avail (-1 = unlimited), gold, maxStack }
function M.Stock()
    local stock = {}
    for i = 1, GetMerchantNumItems() or 0 do
        local id = MerchantItemID(i)
        local name, price, bundle, avail, purchasable, extended = ReadItem(i)
        if id and name and not stock[id] then
            local maxStack = GetMerchantItemMaxStack and GetMerchantItemMaxStack(i)
            stock[id] = {
                index = i, id = id, name = name,
                price = price or 0,
                bundle = math.max(bundle or 1, 1),
                avail = avail or -1,
                gold = purchasable ~= false and not extended,
                maxStack = math.max(maxStack or 1, 1),
            }
        end
    end
    return stock
end

local function Cost(it, units)
    return math.ceil(units * it.price / it.bundle)
end

---------------------------------------------------------------------------
-- Bag space model: books room the way the game fills it (existing stacks,
-- then matching special bags, then normal bags) so several purchases in one
-- plan don't all count on the same empty slot.
---------------------------------------------------------------------------

local function NewSpace()
    local space = { general = 0, special = {}, stackRoom = {} }
    for bag = 0, ns.LastBag() do
        local free, family = C_Container.GetContainerNumFreeSlots(bag)
        if free and free > 0 then
            if (family or 0) == 0 then
                space.general = space.general + free
            else
                space.special[#space.special + 1] = { family = family, free = free }
            end
        end
    end
    return space
end

local function StackRoom(id, maxStack)
    local room = 0
    for bag = 0, ns.LastBag() do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if info and info.itemID == id and (info.stackCount or 0) < maxStack then
                room = room + maxStack - info.stackCount
            end
        end
    end
    return room
end

local function Reserve(space, id, qty)
    if qty <= 0 then return 0 end
    local maxStack = ns.MaxStack(id)
    if not space.stackRoom[id] then space.stackRoom[id] = StackRoom(id, maxStack) end

    local fromStacks = math.min(qty, space.stackRoom[id])
    space.stackRoom[id] = space.stackRoom[id] - fromStacks
    local fit, left = fromStacks, qty - fromStacks

    local function UseSlot()
        local put = math.min(left, maxStack)
        left, fit = left - put, fit + put
        space.stackRoom[id] = space.stackRoom[id] + (maxStack - put)
    end

    local family = ns.ItemFamily(id)
    if family ~= 0 then
        for _, sp in ipairs(space.special) do
            if bit.band(sp.family, family) ~= 0 then
                while left > 0 and sp.free > 0 do
                    sp.free = sp.free - 1
                    UseSlot()
                end
            end
        end
    end
    while left > 0 and space.general > 0 do
        space.general = space.general - 1
        UseSlot()
    end
    return fit
end

---------------------------------------------------------------------------
-- Planning
---------------------------------------------------------------------------

-- One row per list item this vendor sells, in list order.
--   status: "buy" | "full" | "off" (inactive item) | "cantbuy" (not for gold)
--           | "sold out" | "no gold" | "bags full"
-- onlyID plans just that item (the Fill button), active or not.
function M.Plan(onlyID)
    local stock = M.Stock()
    local space = NewSpace()
    local money = GetMoney()
    local plan = { rows = {}, total = 0, any = false }

    for _, e in ipairs(ns.char.items) do
        local it = stock[e.id]
        if it and (not onlyID or onlyID == e.id) then
            local have = ns.Count(e.id)
            local row = {
                entry = e, item = it, have = have, target = e.target,
                need = math.max(0, e.target - have),
                active = e.enabled ~= false,
                qty = 0, cost = 0,
            }
            plan.rows[#plan.rows + 1] = row

            if not it.gold then
                row.status = "cantbuy"
            elseif row.need == 0 then
                row.status = "full"
            elseif not (onlyID or row.active) then
                row.status = "off"
            else
                local qty, limit = row.need, nil
                if it.avail >= 0 and it.avail * it.bundle < qty then
                    qty, limit = it.avail * it.bundle, "sold out"
                end
                if it.price > 0 then
                    local afford = math.floor(math.max(money, 0) * it.bundle / it.price)
                    if afford < qty then qty, limit = afford, "no gold" end
                end
                local fits = Reserve(space, e.id, qty)
                if fits < qty then qty, limit = fits, "bags full" end

                row.qty, row.limit = qty, limit
                row.cost = Cost(it, qty)
                money = money - row.cost
                if qty > 0 then
                    row.status = "buy"
                    plan.total = plan.total + row.cost
                    plan.any = true
                else
                    row.status = limit
                end
            end
        end
    end
    return plan
end

---------------------------------------------------------------------------
-- Buying
---------------------------------------------------------------------------

local function Report(run)
    if not ns.db.printSummary then return end
    local parts = {}
    for _, id in ipairs(run.order) do
        parts[#parts + 1] = ("%dx %s"):format(run.bought[id], ns.ItemLink(id))
    end
    if #parts > 0 then
        ns.Print("Bought %s for %s.", table.concat(parts, ", "), ns.Money(run.spent))
    end
    for _, row in ipairs(run.plan.rows) do
        if row.status == "buy" and row.limit then
            ns.Print("%s: only %d of %d (%s).", ns.ItemLink(row.entry.id), row.qty, row.need, row.limit)
        elseif row.status == "sold out" or row.status == "no gold" or row.status == "bags full" then
            ns.Print("%s: couldn't buy (%s).", ns.ItemLink(row.entry.id), row.status)
        end
    end
end

function M.Execute(plan)
    if M.busy or not M.open or not plan then return false end
    if not plan.any then
        Report({ plan = plan, order = {}, bought = {}, spent = 0 })
        return false
    end

    -- Split into as many calls as the vendor's per-purchase limit needs.
    local calls = {}
    for _, row in ipairs(plan.rows) do
        if row.status == "buy" then
            local it = row.item
            local perCall = math.max(it.maxStack, it.bundle)
            local left = row.qty
            while left > 0 and #calls < MAX_CALLS do
                local q = math.min(perCall, left)
                calls[#calls + 1] = { it = it, qty = q }
                left = left - q
            end
        end
    end

    local run = { plan = plan, order = {}, bought = {}, spent = 0, pos = 0 }
    M.busy = true
    M.Refresh()

    local function Finish(problem)
        M.busy = false
        if problem then ns.Print("Stopped buying: %s.", problem) end
        Report(run)
        C_Timer.After(0.5, M.Refresh)
    end

    local function Step()
        run.pos = run.pos + 1
        local call = calls[run.pos]
        if not call then return Finish() end
        if not M.open then return Finish("the vendor was closed") end
        local it = call.it
        if MerchantItemID(it.index) ~= it.id then return Finish("the vendor's list changed") end
        local cost = Cost(it, call.qty)
        if GetMoney() < cost then return Finish("out of gold") end

        BuyMerchantItem(it.index, call.qty)
        if not run.bought[it.id] then
            run.bought[it.id] = 0
            run.order[#run.order + 1] = it.id
        end
        run.bought[it.id] = run.bought[it.id] + call.qty
        run.spent = run.spent + cost
        C_Timer.After(STEP_DELAY, Step)
    end
    Step()
    return true
end

function M.BuyAll()
    if not M.open then
        ns.Print("Open a vendor first.")
        return
    end
    local plan = M.Plan()
    if not plan.any and #plan.rows > 0 then
        local any
        for _, row in ipairs(plan.rows) do
            if row.status ~= "full" and row.status ~= "off" and row.status ~= "cantbuy" then any = true end
        end
        if not any then ns.Print("Everything this vendor sells from your list is stocked.") end
    elseif #plan.rows == 0 then
        ns.Print("This vendor doesn't sell anything on your list.")
    end
    M.Execute(plan)
end

function M.Fill(id)
    if M.open then M.Execute(M.Plan(id)) end
end

---------------------------------------------------------------------------
-- The panel next to the vendor window
---------------------------------------------------------------------------

local W, ROW_H, TOP, BOTTOM = 300, 24, 26, 30
local panel
local rows = {}

local STATUS_TEXT = {
    full = "Full",
    off = "Off",
    cantbuy = "N/A",
    ["sold out"] = "Sold out",
    ["no gold"] = "No gold",
    ["bags full"] = "Bags full",
}

local function Anchor()
    if not panel then return end
    panel:ClearAllPoints()
    local o = ns.db.vendorOffset
    panel:SetPoint("TOPLEFT", MerchantFrame, "TOPRIGHT", o and o[1] or 2, o and o[2] or 0)
end

local function RowTooltip(self)
    local row = self.data
    if not row then return end
    ns.ShowItemTooltip(self, row.entry.id)
    local it = row.item
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(ns.TITLE, 0.2, 1, 0.6)
    GameTooltip:AddDoubleLine("In your bags", ("%d / %d"):format(row.have, row.target), 0.8, 0.8, 0.8, 1, 1, 1)
    if it.gold then
        local what = it.bundle > 1 and ("%d for "):format(it.bundle) or ""
        GameTooltip:AddDoubleLine("Vendor price", what .. ns.Money(it.price), 0.8, 0.8, 0.8, 1, 1, 1)
    end
    if row.status == "buy" then
        GameTooltip:AddDoubleLine("Fill buys", ("%d for %s"):format(row.qty, ns.Money(row.cost)),
            0.8, 0.8, 0.8, 0.3, 1, 0.3)
        if row.limit then GameTooltip:AddLine(("Limited: %s"):format(row.limit), 1, 0.5, 0.3) end
    elseif row.status == "off" then
        GameTooltip:AddLine("Inactive on your list: not bought by Buy All or auto-buy. "
            .. "Fill still buys it.", 0.7, 0.7, 0.7, true)
    elseif row.status == "cantbuy" then
        GameTooltip:AddLine("This vendor doesn't sell it for gold.", 1, 0.5, 0.3)
    end
    GameTooltip:Show()
end

local function CreateRow(i)
    local row = CreateFrame("Button", nil, panel.Inset)
    row:SetSize(W - 18, ROW_H)
    row:SetPoint("TOPLEFT", 4, -4 - (i - 1) * ROW_H)
    row:SetScript("OnEnter", RowTooltip)
    row:SetScript("OnLeave", GameTooltip_Hide)
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.06)

    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(18, 18)
    row.icon:SetPoint("LEFT", 2, 0)
    row.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)

    row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.name:SetPoint("LEFT", row.icon, "RIGHT", 5, 0)
    row.name:SetWidth(126)
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)

    row.count = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.count:SetPoint("LEFT", 152, 0)
    row.count:SetWidth(56)
    row.count:SetJustifyH("RIGHT")

    row.fill = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.fill:SetSize(62, 20)
    row.fill:SetPoint("RIGHT", -2, 0)
    row.fill:SetScript("OnClick", function()
        if row.data then M.Fill(row.data.entry.id) end
    end)
    row.fill:SetScript("OnEnter", function() RowTooltip(row) end)
    row.fill:SetScript("OnLeave", GameTooltip_Hide)
    return row
end

local function CreatePanel()
    panel = CreateFrame("Frame", "ReagentFillerXDVendorPanel", MerchantFrame, "ButtonFrameTemplate")
    panel:SetSize(W, 120)
    panel:SetMovable(true)
    panel:EnableMouse(true)
    panel:SetClampedToScreen(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetScript("OnDragStart", panel.StartMoving)
    panel:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        -- Remember the spot relative to the vendor window, so it follows it.
        local left, top = self:GetLeft(), self:GetTop()
        local mRight, mTop = MerchantFrame:GetRight(), MerchantFrame:GetTop()
        if left and top and mRight and mTop then
            ns.db.vendorOffset = { left - mRight, top - mTop }
        end
        Anchor()
    end)

    if ButtonFrameTemplate_HidePortrait then ButtonFrameTemplate_HidePortrait(panel) end
    ns.SetFrameTitle(panel, ns.TITLE)
    if panel.CloseButton then
        panel.CloseButton:SetScript("OnClick", function()
            M.dismissed = true -- until the next vendor visit
            panel:Hide()
        end)
    end

    local inset = panel.Inset
    if not inset then
        inset = CreateFrame("Frame", nil, panel, "InsetFrameTemplate")
        panel.Inset = inset
    end
    inset:ClearAllPoints()
    inset:SetPoint("TOPLEFT", panel, "TOPLEFT", 4, -TOP)
    inset:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -6, BOTTOM)

    panel.total = inset:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    panel.total:SetPoint("BOTTOMRIGHT", -8, 6)
    panel.total:SetJustifyH("RIGHT")

    panel.auto = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
    panel.auto:SetSize(24, 24)
    panel.auto:SetPoint("BOTTOMLEFT", 4, 3)
    panel.auto:SetScript("OnClick", function(self) ns.SetOption("autoBuy", self:GetChecked() and true or false) end)
    panel.auto:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Auto-buy", 1, 1, 1)
        GameTooltip:AddLine("Buy everything on your list as soon as you open a vendor.", nil, nil, nil, true)
        GameTooltip:Show()
    end)
    panel.auto:SetScript("OnLeave", GameTooltip_Hide)
    local autoLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    autoLabel:SetPoint("LEFT", panel.auto, "RIGHT", 0, 1)
    autoLabel:SetText("Auto-buy")

    panel.buyAll = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    panel.buyAll:SetSize(96, 22)
    panel.buyAll:SetPoint("BOTTOMRIGHT", -6, 4)
    panel.buyAll:SetText("Buy All")
    panel.buyAll:SetScript("OnClick", M.BuyAll)

    local listBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    listBtn:SetSize(64, 22)
    listBtn:SetPoint("RIGHT", panel.buyAll, "LEFT", -4, 0)
    listBtn:SetText("List")
    listBtn:SetScript("OnClick", ns.ToggleList)

    Anchor()
    panel:Hide()
end

function M.Refresh()
    if not M.open or not ns.db.vendorPanel or M.dismissed then
        if panel then panel:Hide() end
        return
    end
    local plan = M.Plan()
    if #plan.rows == 0 then
        if panel then panel:Hide() end
        return
    end
    if not panel then CreatePanel() end

    for i, data in ipairs(plan.rows) do
        local row = rows[i] or CreateRow(i)
        rows[i] = row
        row.data = data
        local id = data.entry.id
        row.icon:SetTexture(ns.ItemIcon(id))
        row.icon:SetDesaturated(not data.active)
        row.name:SetText(ns.ItemName(id))
        if data.active then row.name:SetTextColor(ns.ItemColor(id)) else row.name:SetTextColor(0.5, 0.5, 0.5) end

        row.count:SetText(("%d/%d"):format(data.have, data.target))
        if data.have >= data.target then
            row.count:SetTextColor(0.3, 1, 0.3)
        elseif data.active and ns.IsLow(data.entry, data.have) then
            row.count:SetTextColor(1, 0.3, 0.3)
        else
            row.count:SetTextColor(1, 0.82, 0)
        end

        if data.status == "buy" then
            row.fill:SetText("Fill")
            row.fill:SetEnabled(not M.busy)
        elseif data.status == "off" and data.need > 0 then
            row.fill:SetText("Fill") -- inactive items can still be filled by hand
            row.fill:SetEnabled(not M.busy)
        else
            row.fill:SetText(STATUS_TEXT[data.status] or "-")
            row.fill:SetEnabled(false)
        end
        row:Show()
    end
    for i = #plan.rows + 1, #rows do
        rows[i]:Hide()
        rows[i].data = nil
    end

    if plan.any then
        panel.total:SetText("Total: " .. ns.Money(plan.total))
    else
        panel.total:SetText("|cff33ff33All stocked|r")
    end
    panel.buyAll:SetEnabled(plan.any and not M.busy)
    panel.buyAll:SetText(M.busy and "Buying..." or "Buy All")
    panel.auto:SetChecked(ns.db.autoBuy)

    panel:SetHeight(TOP + 8 + #plan.rows * ROW_H + 18 + BOTTOM)
    panel:Show()
end

local function QueueRefresh()
    if M.open then ns.Debounce("merchant", 0.1, M.Refresh) end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

ns.OnEvent("MERCHANT_SHOW", function()
    if not ns.char then return end
    M.open = true
    M.dismissed = false
    M.gen = M.gen + 1
    local gen = M.gen
    -- Give the vendor list a moment to fill in before reading it.
    C_Timer.After(0.3, function()
        if gen ~= M.gen or not M.open then return end
        M.Refresh()
        if ns.db.autoBuy and not M.busy then
            local plan = M.Plan()
            if plan.any then M.Execute(plan) end
        end
    end)
end)

local function OnClosed()
    if not M.open then return end -- MERCHANT_CLOSED can fire twice
    M.open = false
    M.gen = M.gen + 1
    if panel then panel:Hide() end
end

ns.OnEvent("MERCHANT_CLOSED", OnClosed)
ns.OnEvent("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", function(_, kind)
    local T = Enum and Enum.PlayerInteractionType
    if T and kind == T.Merchant then OnClosed() end
end)
ns.OnEvent("MERCHANT_UPDATE", QueueRefresh)
ns.OnEvent("PLAYER_MONEY", QueueRefresh)
ns.On("COUNTS_CHANGED", QueueRefresh)
ns.On("LIST_CHANGED", QueueRefresh)
ns.On("ITEMS_INFO", QueueRefresh)
ns.On("SETTINGS_CHANGED", QueueRefresh)
ns.On("POSITIONS_RESET", Anchor)
