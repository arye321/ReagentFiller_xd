-- ReagentFiller xd: shared state, saved data, events, item helpers and bag counting.
local addonName, ns = ...
_G.ReagentFillerXD = ns -- handy for /dump while debugging

ns.TITLE = "ReagentFiller"
ns.ICON = "Interface\\Icons\\INV_Misc_Bag_08"
ns.DEFAULT_TARGET = 20

-- Account-wide settings. The item list itself is per character (ReagentFillerXDCharDB).
ns.DEFAULTS = {
    autoBuy = true,       -- buy the list as soon as a vendor opens
    vendorPanel = true,   -- show the panel next to the vendor window
    printSummary = true,  -- print what was bought to chat
    buyVials = false,     -- poisons: Buy All / auto-buy / Fill also buy vials
    lowEnabled = true,    -- show the low-stock frame
    lowPercent = 50,      -- an item is "low" below this % of its target
    hideInCombat = true,
    restedOnly = false,   -- only show the low-stock frame in cities / inns
    lockLow = false,
    iconSize = 36,
    minimap = { hide = false },
    recipes = {},         -- poison recipes read from the Poisons window (Recipes.lua)
}

---------------------------------------------------------------------------
-- Printing and money
---------------------------------------------------------------------------

local PREFIX = "|cff33ff99ReagentFiller:|r "

function ns.Print(msg, ...)
    if select("#", ...) > 0 then msg = msg:format(...) end
    DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. msg)
end

function ns.Money(copper)
    copper = math.max(0, math.floor(copper or 0))
    if GetCoinTextureString then return GetCoinTextureString(copper) end
    return ("%dg %ds %dc"):format(copper / 10000, (copper / 100) % 100, copper % 100)
end

---------------------------------------------------------------------------
-- Internal messages (ns.On / ns.Fire) and game events (ns.OnEvent)
---------------------------------------------------------------------------

local listeners = {}

function ns.On(name, fn)
    listeners[name] = listeners[name] or {}
    table.insert(listeners[name], fn)
end

function ns.Fire(name, ...)
    local list = listeners[name]
    if not list then return end
    for _, fn in ipairs(list) do fn(...) end
end

local eventFrame = CreateFrame("Frame")
local handlers = {}

function ns.OnEvent(event, fn)
    if not handlers[event] then
        -- pcall: RegisterEvent errors on events this client doesn't have.
        if not pcall(eventFrame.RegisterEvent, eventFrame, event) then return end
        handlers[event] = {}
    end
    table.insert(handlers[event], fn)
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
    for _, fn in ipairs(handlers[event]) do fn(event, ...) end
end)

local timers = {}

-- Runs fn once, `delay` seconds after the last call with this key.
function ns.Debounce(key, delay, fn)
    if timers[key] then timers[key]:Cancel() end
    timers[key] = C_Timer.NewTimer(delay, function()
        timers[key] = nil
        fn()
    end)
end

---------------------------------------------------------------------------
-- Item helpers
---------------------------------------------------------------------------

local GetItemInfo = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
ns.GetItemInfo = GetItemInfo

local QUESTION_MARK = "Interface\\Icons\\INV_Misc_QuestionMark"

function ns.ItemName(id)
    local name = C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
    if not name then name = (GetItemInfo(id)) end
    return name or ("Item #" .. id)
end

function ns.ItemIcon(id)
    local icon = C_Item.GetItemIconByID and C_Item.GetItemIconByID(id)
    if not icon then icon = select(10, GetItemInfo(id)) end
    return icon or QUESTION_MARK
end

function ns.ItemColor(id)
    local quality = select(3, GetItemInfo(id))
    local c = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
    if c then return c.r, c.g, c.b end
    return 1, 1, 1
end

function ns.ItemLink(id)
    local _, link = GetItemInfo(id)
    return link or ("[" .. ns.ItemName(id) .. "]")
end

function ns.MaxStack(id)
    local n = C_Item.GetItemMaxStackSizeByID and C_Item.GetItemMaxStackSizeByID(id)
    if not n then n = select(8, GetItemInfo(id)) end
    return (n and n > 0) and n or 1
end

function ns.ItemFamily(id)
    local get = (C_Item and C_Item.GetItemFamily) or _G.GetItemFamily
    return (get and get(id)) or 0
end

function ns.RequestItem(id)
    if C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
end

-- True when the id is a real item (works even when the item isn't cached yet).
function ns.IsValidItem(id)
    if not id then return false end
    if C_Item.GetItemInfoInstant then return C_Item.GetItemInfoInstant(id) ~= nil end
    return true
end

---------------------------------------------------------------------------
-- Bag counting (cached until the bags change)
---------------------------------------------------------------------------

function ns.LastBag()
    return NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4
end

local counts

function ns.InvalidateCounts() counts = nil end

local function BuildCounts()
    counts = {}
    for bag = 0, ns.LastBag() do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if info and info.itemID then
                counts[info.itemID] = (counts[info.itemID] or 0) + (info.stackCount or 1)
            end
        end
    end
end

function ns.Count(id)
    if not counts then BuildCounts() end
    return counts[id] or 0
end

---------------------------------------------------------------------------
-- Turning user text into an item ID: links, IDs, "Name" or "[Name]"
---------------------------------------------------------------------------

local function NameFromLink(link)
    return link and link:match("%[(.-)%]")
end

function ns.ResolveItem(text)
    text = strtrim(text or "")
    if text == "" then return nil end

    local id = tonumber(text:match("item:(%d+)"))
    if id then return id end
    id = tonumber(text)
    if id then return id end

    local name = strtrim(text:match("^%[(.-)%]$") or text)
    local lname = name:lower()

    -- 1. The game's item cache knows anything seen recently.
    local _, link = GetItemInfo(name)
    id = link and tonumber(link:match("item:(%d+)"))
    if id then return id end

    -- 2. Your bags.
    for bag = 0, ns.LastBag() do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local n = info and (info.itemName or NameFromLink(info.hyperlink))
            if n and n:lower() == lname then return info.itemID end
        end
    end

    -- 3. The open vendor.
    if ns.Merchant and ns.Merchant.open then
        for i = 1, GetMerchantNumItems() or 0 do
            local mlink = GetMerchantItemLink(i)
            local n = NameFromLink(mlink)
            if n and n:lower() == lname then return tonumber(mlink:match("item:(%d+)")) end
        end
    end

    -- 4. Items already on the list.
    for _, e in ipairs(ns.char.items) do
        if ns.ItemName(e.id):lower() == lname then return e.id end
    end
    return nil
end

---------------------------------------------------------------------------
-- The item list
---------------------------------------------------------------------------

function ns.FindItem(id)
    for i, e in ipairs(ns.char.items) do
        if e.id == id then return e, i end
    end
end

function ns.AddItem(id, target)
    if not ns.IsValidItem(id) then
        ns.Print("Item #%s doesn't exist.", tostring(id))
        return false
    end
    ns.RequestItem(id)
    target = math.floor(tonumber(target) or 0)
    if target < 1 then
        -- No quantity given: keep one full stack of the item.
        local stack = C_Item.GetItemMaxStackSizeByID and C_Item.GetItemMaxStackSizeByID(id)
        if not stack then stack = select(8, GetItemInfo(id)) end
        target = (stack and stack > 0) and stack or ns.DEFAULT_TARGET
    end
    target = math.min(target, 99999)

    local e = ns.FindItem(id)
    if e then
        e.target = target
        ns.Print("%s is already on the list; target set to %d.", ns.ItemLink(id), target)
    else
        table.insert(ns.char.items, { id = id, target = target, enabled = true })
        ns.Print("Added %s (keep %d).", ns.ItemLink(id), target)
    end
    ns.Fire("LIST_CHANGED")
    return true
end

function ns.RemoveItem(id)
    local _, i = ns.FindItem(id)
    if i then
        table.remove(ns.char.items, i)
        ns.Fire("LIST_CHANGED")
    end
end

function ns.SetTarget(id, target)
    local e = ns.FindItem(id)
    target = math.floor(tonumber(target) or 0)
    if not e or target < 1 or e.target == target then return end
    e.target = math.min(target, 99999)
    ns.Fire("LIST_CHANGED")
end

function ns.SetEnabled(id, enabled)
    local e = ns.FindItem(id)
    if not e then return end
    e.enabled = enabled and true or false
    ns.Fire("LIST_CHANGED")
end

function ns.WarnAt(e)
    return e.target * (ns.db.lowPercent or 50) / 100
end

function ns.IsLow(e, have)
    return (have or ns.Count(e.id)) < ns.WarnAt(e)
end

-- Active list items below their warning level: { {id, have, target}, ... }
function ns.GetLowItems()
    local out = {}
    for _, e in ipairs(ns.char.items) do
        if e.enabled ~= false then
            local have = ns.Count(e.id)
            if ns.IsLow(e, have) then
                out[#out + 1] = { id = e.id, have = have, target = e.target }
            end
        end
    end
    return out
end

-- Changes a saved setting through the Settings API when it's registered there,
-- so the options page and its callbacks stay in step.
function ns.SetOption(key, value)
    local s = ns.settingObjs and ns.settingObjs[key]
    if s then
        s:SetValue(value)
    else
        ns.db[key] = value
        ns.Fire("SETTINGS_CHANGED")
    end
end

---------------------------------------------------------------------------
-- Saved variables
---------------------------------------------------------------------------

local function CopyDefaults(src, dst)
    for k, v in pairs(src) do
        if type(v) == "table" then
            if type(dst[k]) ~= "table" then dst[k] = {} end
            CopyDefaults(v, dst[k])
        elseif dst[k] == nil then
            dst[k] = v
        end
    end
end

ns.OnEvent("ADDON_LOADED", function(_, name)
    if name ~= addonName then return end

    ReagentFillerXDDB = ReagentFillerXDDB or {}
    CopyDefaults(ns.DEFAULTS, ReagentFillerXDDB)
    ns.db = ReagentFillerXDDB

    ReagentFillerXDCharDB = ReagentFillerXDCharDB or {}
    local char = ReagentFillerXDCharDB
    char.items = type(char.items) == "table" and char.items or {}
    -- Drop anything malformed.
    for i = #char.items, 1, -1 do
        local e = char.items[i]
        if type(e) ~= "table" or not tonumber(e.id) then
            table.remove(char.items, i)
        else
            e.id = tonumber(e.id)
            e.target = math.max(1, math.floor(tonumber(e.target) or ns.DEFAULT_TARGET))
        end
    end
    ns.char = char

    ns.Fire("INIT")
end)

ns.OnEvent("PLAYER_LOGIN", function()
    for _, e in ipairs(ns.char.items) do ns.RequestItem(e.id) end
    ns.inCombat = InCombatLockdown() and true or false
    ns.Fire("LOGIN")
end)

ns.OnEvent("PLAYER_ENTERING_WORLD", function()
    ns.InvalidateCounts()
    C_Timer.After(1, function() ns.Fire("COUNTS_CHANGED") end)
end)

ns.OnEvent("BAG_UPDATE_DELAYED", function()
    ns.InvalidateCounts()
    ns.Fire("COUNTS_CHANGED")
end)

ns.OnEvent("GET_ITEM_INFO_RECEIVED", function()
    ns.Debounce("iteminfo", 0.2, function() ns.Fire("ITEMS_INFO") end)
end)

ns.OnEvent("PLAYER_REGEN_DISABLED", function()
    ns.inCombat = true
    ns.Fire("COMBAT_CHANGED")
end)

ns.OnEvent("PLAYER_REGEN_ENABLED", function()
    ns.inCombat = false
    ns.Fire("COMBAT_CHANGED")
end)

ns.OnEvent("PLAYER_UPDATE_RESTING", function() ns.Fire("RESTING_CHANGED") end)
ns.OnEvent("ZONE_CHANGED_NEW_AREA", function() ns.Fire("RESTING_CHANGED") end)

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------

SLASH_REAGENTFILLERXD1 = "/rf"
SLASH_REAGENTFILLERXD2 = "/reagentfiller"
SlashCmdList.REAGENTFILLERXD = function(msg)
    local cmd, rest = strtrim(msg or ""):match("^(%S*)%s*(.-)$")
    cmd = (cmd or ""):lower()
    if cmd == "options" or cmd == "config" or cmd == "settings" then
        ns.OpenOptions()
    elseif cmd == "test" then
        ns.ToggleTestMode()
    elseif cmd == "buy" then
        ns.Merchant.BuyAll()
    elseif cmd == "add" and rest ~= "" then
        local text, qty = rest:match("^(.-)%s+(%d+)$")
        local id = ns.ResolveItem(text or rest)
        if id then ns.AddItem(id, qty) else ns.Print("Couldn't find \"%s\".", text or rest) end
    elseif cmd == "reset" then
        ns.db.lowPos, ns.db.vendorOffset, ns.db.listPos = nil, nil, nil
        ns.Fire("POSITIONS_RESET")
        ns.Print("Window positions reset.")
    elseif cmd == "help" then
        ns.Print("/rf - item list, /rf options, /rf test, /rf buy, /rf add <item> [qty], /rf reset")
    else
        ns.ToggleList()
    end
end
