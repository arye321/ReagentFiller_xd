-- ReagentFiller xd: poison recipes, so a poison on the list can be restocked by
-- buying its reagents at a poison vendor (the vendor panel does the buying).
local _, ns = ...
local R = {}
ns.Recipes = R

local POISONS_SKILL_LINE = 40
local POISONS_SPELL_ID = 2842

-- Vials are shared by most poisons and often already in your bags, so they are
-- only bought on request (+Vials button, or the "Buy vials" option).
local VIALS = {
    [3371] = true,  -- Empty Vial
    [3372] = true,  -- Leaded Vial
    [8925] = true,  -- Crystal Vial
    [18256] = true, -- Imbued Vial
}

-- Built-in WoW: Forever poison recipes: [poison item] = { reagent, count, ... }.
-- Every one makes 1 poison per craft. Opening your Poisons window reads the
-- recipes from the game and those replace these.
local BUILTIN = {
    [6947]   = { 2928, 1, 3371, 1 },          -- Instant Poison
    [6949]   = { 2928, 3, 3372, 1 },          -- Instant Poison II
    [6950]   = { 8924, 1, 3372, 1 },          -- Instant Poison III
    [8926]   = { 8924, 2, 8925, 1 },          -- Instant Poison IV
    [8927]   = { 8924, 3, 8925, 1 },          -- Instant Poison V
    [8928]   = { 8924, 4, 8925, 1 },          -- Instant Poison VI
    [2892]   = { 5173, 1, 3372, 1 },          -- Deadly Poison
    [2893]   = { 5173, 2, 3372, 1 },          -- Deadly Poison II
    [8984]   = { 5173, 3, 8925, 1 },          -- Deadly Poison III
    [8985]   = { 5173, 5, 8925, 1 },          -- Deadly Poison IV
    [20844]  = { 5173, 7, 8925, 1 },          -- Deadly Poison V
    [10918]  = { 2930, 1, 5173, 1, 3372, 1 }, -- Wound Poison
    [10920]  = { 2930, 1, 5173, 2, 3372, 1 }, -- Wound Poison II
    [10921]  = { 8923, 1, 5173, 2, 8925, 1 }, -- Wound Poison III
    [10922]  = { 8923, 2, 5173, 2, 8925, 1 }, -- Wound Poison IV
    [3775]   = { 2930, 1, 3371, 1 },          -- Crippling Poison
    [3776]   = { 8923, 3, 8925, 1 },          -- Crippling Poison II
    [5237]   = { 2928, 1, 2930, 1, 3371, 1 }, -- Mind-numbing Poison
    [6951]   = { 2928, 4, 2930, 4, 3372, 1 }, -- Mind-numbing Poison II
    [9186]   = { 8924, 2, 8923, 2, 8925, 1 }, -- Mind-numbing Poison III
    [217345] = { 8923, 4, 8925, 1 },          -- Sebacious Poison
    [217347] = { 8924, 7, 8925, 1 },          -- Atrophic Poison
    [217346] = { 8924, 3, 8923, 1, 8925, 1 }, -- Numbing Poison
    [226374] = { 5173, 5, 8923, 5, 8925, 1 }, -- Occult Poison I
    [234444] = { 5173, 7, 8925, 1 },          -- Occult Poison II
}

for id, flat in pairs(BUILTIN) do
    local reagents = {}
    for i = 1, #flat, 2 do reagents[#reagents + 1] = { id = flat[i], per = flat[i + 1] } end
    BUILTIN[id] = { yield = 1, reagents = reagents }
end

function R.IsVial(id)
    if VIALS[id] then return true end
    local name = C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
    return name ~= nil and name:lower():find("vial", 1, true) ~= nil
end

-- { yield = poisons per craft, reagents = { { id, per }, ... } } or nil.
function R.Get(id)
    local saved = ns.db and ns.db.recipes
    return (saved and saved[id]) or BUILTIN[id]
end

-- Item tooltip lines listing what one craft takes.
function R.AddTooltipLines(tt, id)
    local r = R.Get(id)
    if not r then return end
    local head = r.yield > 1 and ("Reagents (makes %d):"):format(r.yield) or "Reagents per poison:"
    tt:AddLine(head, 0.8, 0.8, 0.8)
    for _, rg in ipairs(r.reagents) do
        tt:AddDoubleLine(("|T%s:0|t %s"):format(ns.ItemIcon(rg.id), ns.ItemName(rg.id)), "x" .. rg.per,
            1, 1, 1, 1, 1, 1)
    end
end

---------------------------------------------------------------------------
-- Reading the recipes from the Poisons window
---------------------------------------------------------------------------

local function PoisonsSpellName()
    if C_Spell and C_Spell.GetSpellName then return C_Spell.GetSpellName(POISONS_SPELL_ID) end
    if GetSpellInfo then return (GetSpellInfo(POISONS_SPELL_ID)) end
end

local function IsPoisons(info)
    if type(info) ~= "table" then return false end
    if info.professionID == POISONS_SKILL_LINE or info.parentProfessionID == POISONS_SKILL_LINE then return true end
    local want = PoisonsSpellName()
    local name = info.professionName or info.parentProfessionName
    return want ~= nil and name == want
end

local function PoisonsOpen()
    local T = C_TradeSkillUI
    if not (T and T.GetAllRecipeIDs and T.GetRecipeSchematic) then return false end
    return IsPoisons(T.GetBaseProfessionInfo and T.GetBaseProfessionInfo())
        or IsPoisons(T.GetChildProfessionInfo and T.GetChildProfessionInfo())
end

-- Required basic reagents of a recipe schematic, vials last.
local function Reagents(schem)
    local list, vials = {}, {}
    local basic = Enum and Enum.CraftingReagentType and Enum.CraftingReagentType.Basic
    for _, slot in ipairs(schem.reagentSlotSchematics or {}) do
        local first = slot.reagents and slot.reagents[1]
        local isBasic = basic == nil or slot.reagentType == nil or slot.reagentType == basic
        if isBasic and slot.required ~= false and first and first.itemID then
            local rg = { id = first.itemID, per = math.max(1, slot.quantityRequired or 1) }
            table.insert(R.IsVial(rg.id) and vials or list, rg)
        end
    end
    for _, rg in ipairs(vials) do list[#list + 1] = rg end
    return list
end

local function Same(a, b)
    if not a or a.yield ~= b.yield or #a.reagents ~= #b.reagents then return false end
    for i, rg in ipairs(b.reagents) do
        if a.reagents[i].id ~= rg.id or a.reagents[i].per ~= rg.per then return false end
    end
    return true
end

function R.Scan()
    if not (ns.db and PoisonsOpen()) then return end
    local T = C_TradeSkillUI
    local saved = ns.db.recipes
    local changed = false
    for _, rid in ipairs(T.GetAllRecipeIDs() or {}) do
        local ok, schem = pcall(T.GetRecipeSchematic, rid, false)
        local out = ok and type(schem) == "table" and schem.outputItemID
        if out then
            local reagents = Reagents(schem)
            if #reagents > 0 then
                local yield = math.max(1, math.floor(tonumber(schem.quantityMin) or 1))
                local recipe = { yield = yield, reagents = reagents }
                if not Same(saved[out], recipe) then
                    saved[out] = recipe
                    changed = true
                end
            end
        end
    end
    if changed then ns.Fire("RECIPES_CHANGED") end
end

-- Drop malformed saved recipes.
ns.On("INIT", function()
    local saved = ns.db.recipes
    for id, r in pairs(saved) do
        local ok = type(id) == "number" and type(r) == "table" and type(r.reagents) == "table"
            and #r.reagents > 0 and tonumber(r.yield)
        if ok then
            for _, rg in ipairs(r.reagents) do
                if type(rg) ~= "table" or not tonumber(rg.id) or not tonumber(rg.per) then ok = false end
            end
        end
        if not ok then saved[id] = nil end
    end
end)

local function QueueScan() ns.Debounce("recipes", 0.5, R.Scan) end
ns.OnEvent("TRADE_SKILL_SHOW", QueueScan)
ns.OnEvent("TRADE_SKILL_LIST_UPDATE", QueueScan)
ns.OnEvent("TRADE_SKILL_DATA_SOURCE_CHANGED", QueueScan)
ns.OnEvent("NEW_RECIPE_LEARNED", QueueScan)

-- Load reagent names and icons for the poisons on the list.
local function RequestReagents()
    if not ns.char then return end
    for _, e in ipairs(ns.char.items) do
        local r = R.Get(e.id)
        if r then
            for _, rg in ipairs(r.reagents) do ns.RequestItem(rg.id) end
        end
    end
end
ns.On("LOGIN", RequestReagents)
ns.On("LIST_CHANGED", RequestReagents)
