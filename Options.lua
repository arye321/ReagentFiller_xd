-- ReagentFiller xd: Options > AddOns > ReagentFiller, built with the game's Settings API.
local _, ns = ...

ns.settingObjs = {}

local function Register()
    if not (Settings and Settings.RegisterVerticalLayoutCategory) then return end
    local VT = Settings.VarType or { Boolean = "boolean", Number = "number" }
    local category, layout = Settings.RegisterVerticalLayoutCategory(ns.TITLE)
    ns.settingsCategory = category

    local function Changed() ns.Fire("SETTINGS_CHANGED") end

    local function AddSetting(key, label, varType)
        local s = Settings.RegisterAddOnSetting(category, "RFXD_" .. key, key, ns.db, varType, label, ns.DEFAULTS[key])
        s:SetValueChangedCallback(Changed)
        ns.settingObjs[key] = s
        return s
    end

    local function Check(key, label, tooltip)
        return Settings.CreateCheckbox(category, AddSetting(key, label, VT.Boolean), tooltip)
    end

    local function Slider(key, label, tooltip, min, max, step, fmt)
        local s = AddSetting(key, label, VT.Number)
        local options = Settings.CreateSliderOptions(min, max, step)
        if MinimalSliderWithSteppersMixin and MinimalSliderWithSteppersMixin.Label then
            options:SetLabelFormatter(MinimalSliderWithSteppersMixin.Label.Right, fmt)
        end
        return Settings.CreateSlider(category, s, options, tooltip)
    end

    local function Header(text)
        if CreateSettingsListSectionHeaderInitializer then
            layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(text))
        end
    end

    local function Button(label, buttonText, onClick, tooltip)
        if CreateSettingsButtonInitializer then
            layout:AddInitializer(CreateSettingsButtonInitializer(label, buttonText, onClick, tooltip, false))
        end
    end

    local function Child(init, parent, isOn)
        if init and init.SetParentInitializer and parent then init:SetParentInitializer(parent, isOn) end
    end

    -- General -----------------------------------------------------------------
    Button("Item list", "Open", function()
        if not InCombatLockdown() and SettingsPanel and SettingsPanel:IsShown() and HideUIPanel then
            HideUIPanel(SettingsPanel)
        end
        ns.ShowList()
    end, "Open the list of items to keep in your bags. Also: left-click the minimap button or type /rf.")

    local minimap = Settings.RegisterProxySetting(category, "RFXD_minimap", VT.Boolean,
        "Show minimap button", true,
        function() return not ns.db.minimap.hide end,
        function(value) ns.SetMinimapShown(value) end)
    Settings.CreateCheckbox(category, minimap, "Left-click opens the item list, right-click opens these settings.")

    -- Vendor ------------------------------------------------------------------
    Header("Vendor")
    Check("autoBuy", "Auto-buy when opening a vendor",
        "As soon as you talk to a vendor, buy whatever it sells from your list to bring each active item up to its target.")
    Check("vendorPanel", "Show the vendor panel",
        "Show a panel to the right of the vendor window with the list items it sells, a Fill button for each and a Buy All button.")
    Check("buyVials", "Buy vials for poisons",
        "Poisons on your list are restocked at a poison vendor by buying their reagents. With this on, Buy All, "
        .. "auto-buy and Fill also buy the vials they need (vials already in your bags are counted: "
        .. "Buy All shares them between your poisons, Fill uses them for that poison).\n\nWhen off, vials are only bought with a poison's +Vials button.")
    Check("printSummary", "Print purchases to chat",
        "After buying, print what was bought and what it cost.")

    -- Low-stock frame ---------------------------------------------------------
    Header("Low-stock frame")
    local lowOn = Check("lowEnabled", "Show the low-stock frame",
        "Show a movable frame with the icons of active list items you are low on, as have/target (for example 3/20).")
    local function IsLowOn() return ns.db.lowEnabled end

    Child(Slider("lowPercent", "Warn below", "An item counts as low when you have less than this percentage of its target.\n\n"
        .. "At 100% any item below its target shows.", 5, 100, 5, function(v) return v .. "%" end), lowOn, IsLowOn)
    Child(Check("hideInCombat", "Hide in combat", "Hide the low-stock frame while you are in combat."), lowOn, IsLowOn)
    Child(Check("restedOnly", "Only in cities and inns",
        "Only show the low-stock frame in rested areas, where vendors usually are."), lowOn, IsLowOn)
    Child(Check("lockLow", "Lock position", "Stop the frame from being dragged. Test mode can still move it."),
        lowOn, IsLowOn)
    Child(Slider("iconSize", "Icon size", nil, 24, 64, 2, function(v) return tostring(v) end), lowOn, IsLowOn)

    local test = Settings.RegisterProxySetting(category, "RFXD_testMode", VT.Boolean,
        "Test mode (show an example)", false,
        function() return ns.testMode == true end,
        function(value) ns.SetTestMode(value) end)
    ns.settingObjs.testMode = test
    Settings.CreateCheckbox(category, test,
        "Show the low-stock frame with example counts so you can see how it looks and drag it into place. "
        .. "Turns itself off when you log out or reload.")

    Button("Frame position", "Reset", ns.ResetLowPosition, "Move the low-stock frame back to its default spot.")

    Settings.RegisterAddOnCategory(category)
end

ns.On("INIT", Register)

function ns.OpenOptions()
    if not (ns.settingsCategory and Settings and Settings.OpenToCategory) then
        ns.Print("The options page isn't available on this client.")
        return
    end
    if InCombatLockdown() then
        ns.Print("The options can't be opened in combat.")
        return
    end
    Settings.OpenToCategory(ns.settingsCategory:GetID())
end
