-- ReagentFiller xd: planning and buying at vendors, and the panel next to the vendor window.
local _, ns = ...
local M = { open = false, busy = false, dismissed = false, gen = 0 }
ns.Merchant = M

local STEP_DELAY = 0.2 -- seconds between purchase calls
local MAX_CALLS = 100

local LIMITS = { ["sold out"] = true, ["no gold"] = true, ["bags full"] = true }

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

local function CopySpace(space)
    local copy = { general = space.general, special = {}, stackRoom = {} }
    for i, sp in ipairs(space.special) do copy.special[i] = { family = sp.family, free = sp.free } end
    for id, room in pairs(space.stackRoom) do copy.stackRoom[id] = room end
    return copy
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

local function EnsureStackRoom(space, id)
    if not space.stackRoom[id] then space.stackRoom[id] = StackRoom(id, ns.MaxStack(id)) end
end

local function Reserve(space, id, qty)
    if qty <= 0 then return 0 end
    local maxStack = ns.MaxStack(id)
    EnsureStackRoom(space, id)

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

-- A vendor can restock a poison when it sells every reagent except the vials
-- for gold (vials are optional: they are often in your bags already).
local function SellsReagents(recipe, stock)
    local any = false
    for _, rg in ipairs(recipe.reagents) do
        if not ns.Recipes.IsVial(rg.id) then
            local it = stock[rg.id]
            if not (it and it.gold) then return false end
            any = true
        end
    end
    return any
end

-- One row per list item this vendor can restock, in list order: items it
-- sells, and poisons whose reagents it sells (row.recipe, with row.parts).
--   status: "buy" | "full" | "off" (inactive item) | "cantbuy" (not for gold)
--           | "ready" (a poison's reagents are all in your bags)
--           | "vials" (a poison only lacks vials, which this plan doesn't buy)
--           | "sold out" | "no gold" | "bags full"
-- onlyID plans just that item (the Fill buttons), active or not. Other poisons
-- are ignored then: it may use all the reagents in your bags.
-- vials: poisons also buy their missing vials (default: the buyVials option).
function M.Plan(onlyID, vials)
    if vials == nil then vials = ns.db.buyVials and true or false end
    local stock = M.Stock()
    local space = NewSpace()
    local money = GetMoney()
    local plan = { rows = {}, total = 0, any = false, vials = vials }
    local taken = {} -- units of each vendor item already in this plan
    local pool = {}  -- reagents in your bags not yet set aside for an earlier poison

    local function Left(it)
        if it.avail < 0 then return math.huge end
        return it.avail * it.bundle - (taken[it.id] or 0)
    end

    -- Bag stock of a reagent is shared between poisons in list order, so a
    -- vial counts once, not once per poison. A reagent that is on the list
    -- itself keeps its own target back.
    local function FromBags(id, want, take)
        if not pool[id] then
            local own = ns.FindItem(id)
            pool[id] = math.max(0, ns.Count(id) - (own and own.target or 0))
        end
        local got = math.min(want, pool[id])
        if take then pool[id] = pool[id] - got end
        return got
    end

    local function Commit(row, buys, cost)
        row.buys, row.cost = buys, cost
        money = money - cost
        for _, b in ipairs(buys) do taken[b.item.id] = (taken[b.item.id] or 0) + b.qty end
        if #buys > 0 then
            row.status = "buy"
            plan.total = plan.total + cost
            plan.any = true
        else
            row.status = row.limit
        end
    end

    local function PlanItem(e, it)
        local have = ns.Count(e.id)
        local row = {
            entry = e, item = it, have = have, target = e.target,
            need = math.max(0, e.target - have),
            active = e.enabled ~= false,
            qty = 0, cost = 0, buys = {},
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
            local left = Left(it)
            if left < qty then qty, limit = math.max(0, left), "sold out" end
            if it.price > 0 then
                local afford = math.floor(math.max(money, 0) * it.bundle / it.price)
                if afford < qty then qty, limit = afford, "no gold" end
            end
            local fits = Reserve(space, e.id, qty)
            if fits < qty then qty, limit = fits, "bags full" end

            row.qty, row.limit = qty, limit
            Commit(row, qty > 0 and { { item = it, qty = qty } } or {}, Cost(it, qty))
        end
    end

    local function PlanRecipe(e, recipe)
        local active = e.enabled ~= false
        local have = ns.Count(e.id)
        local need = math.max(0, e.target - have)
        local yield = math.max(1, recipe.yield or 1)
        local crafts = math.ceil(need / yield)
        local row = {
            entry = e, recipe = recipe, have = have, target = e.target, need = need,
            active = active, crafts = crafts, parts = {},
            qty = 0, cost = 0, buys = {},
            baseShort = 0, vialShort = 0, hasVial = false,
        }
        -- Inactive poisons don't claim bag stock from the ones after them
        -- (they aren't restocked automatically).
        for _, rg in ipairs(recipe.reagents) do
            local total = crafts * rg.per
            local bags = FromBags(rg.id, total, active)
            local sold = stock[rg.id]
            local p = {
                id = rg.id, per = rg.per, total = total, bags = bags, short = total - bags,
                vial = ns.Recipes.IsVial(rg.id),
                item = (sold and sold.gold) and sold or nil, -- nil: not sold here
            }
            row.parts[#row.parts + 1] = p
            if p.vial then
                row.hasVial = true
                if p.item then row.vialShort = row.vialShort + p.short end
            else
                row.baseShort = row.baseShort + p.short
            end
        end
        plan.rows[#plan.rows + 1] = row

        local function Wanted(p) return p.item ~= nil and (vials or not p.vial) end
        local toBuy, vialsMissing = false, false
        for _, p in ipairs(row.parts) do
            if p.short > 0 then
                if Wanted(p) then toBuy = true elseif p.vial then vialsMissing = true end
            end
        end
        if crafts == 0 then
            row.status = "full"
            return
        elseif not toBuy then
            row.status = vialsMissing and "vials" or "ready"
            return
        elseif not (onlyID or active) then
            row.status = "off"
            return
        end

        -- Buy reagents for as many of the crafts as gold, stock and bag space allow.
        for _, p in ipairs(row.parts) do EnsureStackRoom(space, p.id) end
        local function Try(n)
            local buys, cost = {}, 0
            for _, p in ipairs(row.parts) do
                local q = Wanted(p) and math.max(0, n * p.per - p.bags) or 0
                if q > 0 then
                    if q > Left(p.item) then return nil, "sold out" end
                    buys[#buys + 1] = { item = p.item, qty = q }
                    cost = cost + Cost(p.item, q)
                end
            end
            if cost > money then return nil, "no gold" end
            local trial = CopySpace(space)
            for _, b in ipairs(buys) do
                if Reserve(trial, b.item.id, b.qty) < b.qty then return nil, "bags full" end
            end
            return { buys = buys, cost = cost, space = trial }
        end

        local made = crafts
        local res, limit = Try(crafts)
        if not res then
            local lo, hi = 0, crafts - 1 -- Try(0) always works
            while lo < hi do
                local mid = math.ceil((lo + hi) / 2)
                if Try(mid) then lo = mid else hi = mid - 1 end
            end
            made, res = lo, Try(lo)
        end
        space = res.space
        row.limit = limit
        row.qty = math.min(made * yield, need) -- poisons the reagents will cover
        Commit(row, res.buys, res.cost)
    end

    for _, e in ipairs(ns.char.items) do
        if not onlyID or onlyID == e.id then
            local it = stock[e.id]
            if it then
                PlanItem(e, it)
            else
                local recipe = ns.Recipes.Get(e.id)
                if recipe and SellsReagents(recipe, stock) then PlanRecipe(e, recipe) end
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

    local vialsLeft, vialOrder = {}, {}
    for _, row in ipairs(run.plan.rows) do
        local link = ns.ItemLink(row.entry.id)
        if row.status == "buy" and row.limit then
            ns.Print("%s: %s %d of %d (%s).", link, row.recipe and "reagents for only" or "only",
                row.qty, row.need, row.limit)
        elseif LIMITS[row.status] then
            ns.Print("%s: couldn't buy (%s).", link, row.status)
        end
        if row.recipe and row.status == "buy" and not run.plan.vials then
            for _, p in ipairs(row.parts) do
                if p.vial and p.item and p.short > 0 then
                    if not vialsLeft[p.id] then
                        vialsLeft[p.id] = 0
                        vialOrder[#vialOrder + 1] = p.id
                    end
                    vialsLeft[p.id] = vialsLeft[p.id] + p.short
                end
            end
        end
    end
    for _, id in ipairs(vialOrder) do
        ns.Print("Your poisons still need %dx %s (not bought: use +Vials).", vialsLeft[id], ns.ItemLink(id))
    end
end

function M.Execute(plan)
    if M.busy or not M.open or not plan then return false end
    if not plan.any then
        Report({ plan = plan, order = {}, bought = {}, spent = 0 })
        return false
    end

    -- Add up each item over all rows (poisons share reagents), then split it
    -- into as many calls as the vendor's per-purchase limit needs.
    local totals, items = {}, {}
    for _, row in ipairs(plan.rows) do
        if row.status == "buy" then
            for _, b in ipairs(row.buys) do
                local id = b.item.id
                if not totals[id] then
                    totals[id] = 0
                    items[#items + 1] = b.item
                end
                totals[id] = totals[id] + b.qty
            end
        end
    end
    local calls = {}
    for _, it in ipairs(items) do
        local perCall = math.max(it.maxStack, it.bundle)
        local left = totals[it.id]
        while left > 0 and #calls < MAX_CALLS do
            local q = math.min(perCall, left)
            calls[#calls + 1] = { it = it, qty = q }
            left = left - q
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
    if #plan.rows == 0 then
        ns.Print("This vendor doesn't sell anything on your list.")
    elseif not plan.any then
        local limited, vials, ready
        for _, row in ipairs(plan.rows) do
            if LIMITS[row.status] then limited = true end
            if row.status == "vials" then vials = true end
            if row.status == "ready" then ready = true end
        end
        if limited then
            -- Execute's report says what stopped it.
        elseif vials then
            ns.Print("Your poisons only need vials: click +Vials, or tick Vials so Buy All buys them.")
        elseif ready then
            ns.Print("Nothing to buy: your bags have the reagents for your poisons. Craft them in your Poisons window.")
        else
            ns.Print("Everything this vendor sells from your list is stocked.")
        end
    end
    M.Execute(plan)
end

-- vials: also buy a poison's missing vials (default: the buyVials option).
function M.Fill(id, vials)
    if M.open then M.Execute(M.Plan(id, vials)) end
end

---------------------------------------------------------------------------
-- The panel next to the vendor window
---------------------------------------------------------------------------

local W, ROW_H, SUB_H, TOP, BOTTOM = 340, 24, 16, 26, 30
local panel
local rows, subs = {}, {}

local STATUS_TEXT = {
    full = "Full",
    off = "Off",
    cantbuy = "N/A",
    ready = "Ready",
    vials = "Fill",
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

local function IconText(id)
    return ("|T%s:0|t %s"):format(ns.ItemIcon(id), ns.ItemName(id))
end

local GREY, WHITE = { 0.8, 0.8, 0.8 }, { 1, 1, 1 }

local function Pair(left, right, rc)
    rc = rc or WHITE
    GameTooltip:AddDoubleLine(tostring(left), tostring(right), GREY[1], GREY[2], GREY[3], rc[1], rc[2], rc[3])
end

local function Note(text, r, g, b)
    GameTooltip:AddLine(text, r or 0.7, g or 0.7, b or 0.7, true)
end

-- Why a poison row has nothing to buy, or what holds it back.
local function RecipeStatusNote(row)
    local s = row.status
    if s == "ready" then
        Note(("Your bags have the reagents for the remaining %d. Craft them in your Poisons window."):format(row.need),
            0.3, 1, 0.3)
    elseif s == "vials" then
        local sold = false
        for _, p in ipairs(row.parts) do
            if p.vial and p.short > 0 and p.item then sold = true end
        end
        if sold then
            Note("Only vials are missing: +Vials buys them.", 1, 0.82, 0)
        else
            Note("Only vials are missing, and this vendor doesn't sell them.", 1, 0.5, 0.3)
        end
    elseif LIMITS[s] then
        Note(("Can't buy any reagents (%s)."):format(s), 1, 0.5, 0.3)
    end
end

local function RowTooltip(self)
    local row = self.data
    if not row then return end
    ns.ShowItemTooltip(self, row.entry.id)
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(ns.TITLE, 0.2, 1, 0.6)
    Pair("In your bags", ("%d / %d"):format(row.have, row.target))

    if row.recipe then
        Note("Restocked by buying its reagents here; then craft it in your Poisons window.")
        ns.Recipes.AddTooltipLines(GameTooltip, row.entry.id)
        local f = row.fill
        if f.status == "buy" then
            Pair("Fill buys", ns.Money(f.cost), { 0.3, 1, 0.3 })
            for _, b in ipairs(f.buys) do Pair("   " .. IconText(b.item.id), "x" .. b.qty) end
            if f.limit then
                Note(("Limited (%s): enough for %d of %d."):format(f.limit, f.qty, f.need), 1, 0.5, 0.3)
            end
            if not ns.db.buyVials and f.vialShort > 0 then
                Note("Vials not included: +Vials buys them too.")
            end
        else
            RecipeStatusNote(f)
        end
        if row.status == "off" then
            Note("Inactive on your list: not bought by Buy All or auto-buy. Fill still buys it.")
        end
        GameTooltip:Show()
        return
    end

    local it = row.item
    if it.gold then
        local what = it.bundle > 1 and ("%d for "):format(it.bundle) or ""
        Pair("Vendor price", what .. ns.Money(it.price))
    end
    if row.status == "buy" then
        Pair("Fill buys", ("%d for %s"):format(row.qty, ns.Money(row.cost)), { 0.3, 1, 0.3 })
        if row.limit then GameTooltip:AddLine(("Limited: %s"):format(row.limit), 1, 0.5, 0.3) end
    elseif row.status == "off" then
        Note("Inactive on your list: not bought by Buy All or auto-buy. Fill still buys it.")
    elseif row.status == "cantbuy" then
        GameTooltip:AddLine("This vendor doesn't sell it for gold.", 1, 0.5, 0.3)
    end
    GameTooltip:Show()
end

-- Tooltip of a poison's Fill / +Vials button: exactly what a click buys now.
local function BuyTooltip(owner, row, vials)
    local r = M.Plan(row.entry.id, vials).rows[1]
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    GameTooltip:SetText(vials and "Fill with vials" or "Fill", 1, 1, 1)
    if r and r.status == "buy" then
        for _, b in ipairs(r.buys) do Pair(IconText(b.item.id), "x" .. b.qty) end
        Pair("Cost", ns.Money(r.cost))
        if r.limit then
            Note(("Limited (%s): enough for %d of %d."):format(r.limit, r.qty, r.need), 1, 0.5, 0.3)
        end
    elseif r and r.status == "full" then
        Note("Already stocked.", 0.3, 1, 0.3)
    elseif r then
        RecipeStatusNote(r)
    end
    Note("Uses the reagents in your bags for this poison first, ignoring your other poisons.")
    if not vials and row.hasVial then Note("Doesn't buy vials.") end
    GameTooltip:Show()
end

local function SubTooltip(self)
    local p, row = self.part, self.row
    if not p then return end
    ns.ShowItemTooltip(self, p.id)
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(ns.TITLE, 0.2, 1, 0.6)
    Pair(("For %d %s"):format(row.need, ns.ItemName(row.entry.id)), p.total)
    Pair("From your bags", p.bags)
    Pair("Still needed", p.short, p.short > 0 and { 1, 0.82, 0 } or { 0.3, 1, 0.3 })
    Note("Amounts for Buy All, which shares the reagents in your bags between your poisons in list order. "
        .. "Fill uses them all for this poison.")
    if p.short > 0 then
        if not p.item then
            Note("This vendor doesn't sell it.", 1, 0.5, 0.3)
        elseif p.vial and not ns.db.buyVials then
            Note("Not bought by Fill or Buy All: use +Vials, or tick Vials.", 1, 0.82, 0)
        end
    end
    GameTooltip:Show()
end

local function CreateRow()
    local row = CreateFrame("Button", nil, panel.Inset)
    row:SetSize(W - 18, ROW_H)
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
    row.name:SetWidth(140)
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)

    row.count = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.count:SetPoint("LEFT", 166, 0)
    row.count:SetWidth(42)
    row.count:SetJustifyH("RIGHT")

    -- +Vials sits at the right edge; Fill moves left of it when it's shown.
    row.vials = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.vials:SetSize(52, 20)
    row.vials:SetPoint("RIGHT", -2, 0)
    row.vials:SetText("+Vials")
    row.vials:SetScript("OnClick", function()
        if row.data then M.Fill(row.data.entry.id, true) end
    end)
    row.vials:SetScript("OnEnter", function(self)
        if row.data then BuyTooltip(self, row.data, true) end
    end)
    row.vials:SetScript("OnLeave", GameTooltip_Hide)

    row.fill = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.fill:SetScript("OnClick", function()
        if row.data then M.Fill(row.data.entry.id) end
    end)
    row.fill:SetScript("OnEnter", function(self)
        if not row.data then return end
        if row.data.recipe then
            BuyTooltip(self, row.data, ns.db.buyVials and true or false)
        else
            RowTooltip(row)
        end
    end)
    row.fill:SetScript("OnLeave", GameTooltip_Hide)
    return row
end

-- A reagent line under a poison row.
local function CreateSub()
    local sub = CreateFrame("Button", nil, panel.Inset)
    sub:SetSize(W - 18, SUB_H)
    sub:SetScript("OnEnter", SubTooltip)
    sub:SetScript("OnLeave", GameTooltip_Hide)
    local hl = sub:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.04)

    sub.icon = sub:CreateTexture(nil, "ARTWORK")
    sub.icon:SetSize(14, 14)
    sub.icon:SetPoint("LEFT", 26, 0)
    sub.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)

    sub.name = sub:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sub.name:SetPoint("LEFT", sub.icon, "RIGHT", 5, 0)
    sub.name:SetWidth(170)
    sub.name:SetJustifyH("LEFT")
    sub.name:SetWordWrap(false)

    sub.count = sub:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sub.count:SetPoint("RIGHT", -8, 0)
    sub.count:SetWidth(110)
    sub.count:SetJustifyH("RIGHT")
    return sub
end

local function UpdateSub(sub, row, p)
    sub.row, sub.part = row, p
    sub.icon:SetTexture(ns.ItemIcon(p.id))
    sub.name:SetText(ns.ItemName(p.id))
    local excluded = p.vial and not ns.db.buyVials
    if excluded then sub.name:SetTextColor(0.55, 0.55, 0.55) else sub.name:SetTextColor(0.85, 0.85, 0.85) end

    if p.short <= 0 then
        sub.count:SetText(("in bags (%d)"):format(p.total))
        sub.count:SetTextColor(0.3, 1, 0.3)
    elseif not p.item then
        sub.count:SetText(("need %d, not sold"):format(p.short))
        sub.count:SetTextColor(1, 0.3, 0.3)
    else
        sub.count:SetText(("buy %d"):format(p.short))
        if excluded then sub.count:SetTextColor(0.55, 0.55, 0.55) else sub.count:SetTextColor(1, 1, 1) end
    end
end

local function UpdateButtons(row, data)
    local f = data.fill or data -- poisons: what Fill itself would do
    local withVials = data.recipe and data.hasVial and not ns.db.buyVials
    row.vials:SetShown(withVials)
    row.fill:ClearAllPoints()
    if withVials then
        row.fill:SetSize(56, 20)
        row.fill:SetPoint("RIGHT", row.vials, "LEFT", -2, 0)
        row.vials:SetEnabled(not M.busy and f.crafts > 0 and f.vialShort > 0)
    else
        row.fill:SetSize(62, 20)
        row.fill:SetPoint("RIGHT", -2, 0)
    end

    -- "off": inactive items can still be filled by hand.
    if f.status == "buy" or f.status == "off" then
        row.fill:SetText("Fill")
        row.fill:SetEnabled(not M.busy)
    else
        row.fill:SetText(STATUS_TEXT[f.status] or "-")
        row.fill:SetEnabled(false)
    end
end

local function CheckTooltip(title, text)
    return function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(title, 1, 1, 1)
        GameTooltip:AddLine(text, nil, nil, nil, true)
        GameTooltip:Show()
    end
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
    panel.auto:SetScript("OnEnter", CheckTooltip("Auto-buy",
        "Buy everything on your list as soon as you open a vendor."))
    panel.auto:SetScript("OnLeave", GameTooltip_Hide)
    local autoLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    autoLabel:SetPoint("LEFT", panel.auto, "RIGHT", 0, 1)
    autoLabel:SetText("Auto-buy")

    -- Only shown when a poison on the list uses vials.
    panel.vials = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
    panel.vials:SetSize(24, 24)
    panel.vials:SetPoint("LEFT", autoLabel, "RIGHT", 6, -1)
    panel.vials:SetScript("OnClick", function(self) ns.SetOption("buyVials", self:GetChecked() and true or false) end)
    panel.vials:SetScript("OnEnter", CheckTooltip("Buy vials",
        "Buy All, auto-buy and Fill also buy the vials your poisons need. Vials already in your bags "
        .. "are counted: Buy All shares them between your poisons, Fill uses them for that poison.\n\nWhen off, each poison has a +Vials button instead."))
    panel.vials:SetScript("OnLeave", GameTooltip_Hide)
    panel.vialsLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    panel.vialsLabel:SetPoint("LEFT", panel.vials, "RIGHT", 0, 1)
    panel.vialsLabel:SetText("Vials")

    panel.buyAll = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    panel.buyAll:SetSize(90, 22)
    panel.buyAll:SetPoint("BOTTOMRIGHT", -6, 4)
    panel.buyAll:SetText("Buy All")
    panel.buyAll:SetScript("OnClick", M.BuyAll)

    local listBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    listBtn:SetSize(56, 22)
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

    local y, nSubs, anyVials = 4, 0, false
    for i, data in ipairs(plan.rows) do
        local row = rows[i] or CreateRow()
        rows[i] = row
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", 4, -y)
        y = y + ROW_H
        row.data = data
        local id = data.entry.id
        -- Fill ignores the other poisons, so it can differ from the Buy All plan.
        if data.recipe then data.fill = M.Plan(id).rows[1] end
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
        UpdateButtons(row, data)
        row:Show()

        -- A poison lists its reagents underneath: what to buy for the rest.
        if data.recipe then
            anyVials = anyVials or data.hasVial
            if data.crafts > 0 then
                for _, p in ipairs(data.parts) do
                    nSubs = nSubs + 1
                    local sub = subs[nSubs] or CreateSub()
                    subs[nSubs] = sub
                    sub:ClearAllPoints()
                    sub:SetPoint("TOPLEFT", 4, -y)
                    y = y + SUB_H
                    UpdateSub(sub, data, p)
                    sub:Show()
                end
                y = y + 3
            end
        end
    end
    for i = #plan.rows + 1, #rows do
        rows[i]:Hide()
        rows[i].data = nil
    end
    for i = nSubs + 1, #subs do
        subs[i]:Hide()
        subs[i].row, subs[i].part = nil, nil
    end

    if plan.any then
        panel.total:SetText("Total: " .. ns.Money(plan.total))
    else
        panel.total:SetText("|cff33ff33Nothing to buy|r")
    end
    panel.buyAll:SetEnabled(plan.any and not M.busy)
    panel.buyAll:SetText(M.busy and "Buying..." or "Buy All")
    panel.auto:SetChecked(ns.db.autoBuy)
    panel.vials:SetShown(anyVials)
    panel.vialsLabel:SetShown(anyVials)
    panel.vials:SetChecked(ns.db.buyVials)

    panel:SetHeight(TOP + y + 4 + 18 + BOTTOM)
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
ns.On("RECIPES_CHANGED", QueueRefresh)
ns.On("POSITIONS_RESET", Anchor)
