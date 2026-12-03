-- ReagentFiller xd: minimap button (LibDataBroker + LibDBIcon).
local addonName, ns = ...

local LDBIcon = LibStub("LibDBIcon-1.0")

local broker = LibStub("LibDataBroker-1.1"):NewDataObject(addonName, {
    type = "launcher",
    text = ns.TITLE,
    icon = ns.ICON,
    OnClick = function(_, button)
        if button == "RightButton" then
            ns.OpenOptions()
        else
            ns.ToggleList()
        end
    end,
    OnTooltipShow = function(tip)
        tip:AddLine(ns.TITLE, 0.2, 1, 0.6)
        if ns.char then
            local low = ns.GetLowItems()
            if #low > 0 then
                tip:AddLine(" ")
                for _, it in ipairs(low) do
                    tip:AddDoubleLine(ns.ItemName(it.id), ("%d/%d"):format(it.have, it.target),
                        1, 1, 1, 1, 0.3, 0.3)
                end
            elseif #ns.char.items > 0 then
                tip:AddLine("Everything is stocked.", 0.3, 1, 0.3)
            end
        end
        tip:AddLine(" ")
        tip:AddLine("|cffffd200Left-click:|r item list", 1, 1, 1)
        tip:AddLine("|cffffd200Right-click:|r settings", 1, 1, 1)
    end,
})

function ns.SetMinimapShown(shown)
    ns.db.minimap.hide = not shown
    if shown then LDBIcon:Show(addonName) else LDBIcon:Hide(addonName) end
end

ns.On("INIT", function()
    LDBIcon:Register(addonName, broker, ns.db.minimap)
end)
