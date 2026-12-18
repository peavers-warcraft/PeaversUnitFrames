local addonName, PUF = ...

--------------------------------------------------------------------------------
-- UnitSettings
--
-- What a unit frame can be told to do, described once, rendered by the settings
-- page and by the Edit Mode dialog.
--
-- The machinery for that lives in PeaversCommons.SettingsSchema - this file is
-- the list. Almost none of these keys are standard Peavers settings, so unlike
-- most addons they are spelled out in full rather than resolved from
-- ConfigSchema.Common; the two that are standard, fontFace and barTexture, name
-- only their key and take their options from the collection.
--
-- Settings live per unit rather than on the config directly, which is what the
-- scope functions below are for: the same schema is rendered four times, once
-- per frame, with the unit key as its context.
--
-- `surface` decides where a setting appears. "both" is anything you judge by
-- looking at the frame while you drag it. "config" is anything picked off a
-- list once and forgotten - aura filters, text formats, fonts - which the
-- settings page can explain and a dialog with no scroll bar cannot.
--------------------------------------------------------------------------------

local PeaversCommons = _G.PeaversCommons

local SECTIONS = {
    { key = "frame", label = "Frame" },
    { key = "position", label = "Position" },
    { key = "bars", label = "Bars" },
    { key = "text", label = "Text" },
    { key = "cast", label = "Cast Bar" },
    { key = "auras", label = "Auras" },
    { key = "addon", label = "All Frames" },
}

local SOURCE_VALUES = {
    { value = "all", label = "Everyone's" },
    { value = "mine", label = "Only mine" },
    { value = "others", label = "Only other people's" },
}

-- The category dropdowns, trimmed to what this client can actually filter on.
--
-- Defensives, dispellable-by-me and crowd control are retail filter tokens. On
-- a client without them the row already falls back to every buff or debuff
-- (see Style.IsValidFilter), so offering them there would be a choice that
-- visibly does nothing. Resolved when the dropdown opens rather than at file
-- scope: AuraRow loads after this file, and by the time anyone opens a dialog
-- it is long in place. Retail keeps every option, exactly as before.
local function CategoryValues(baseFilter, options)
    return function()
        local AuraRow = PUF.AuraRow
        if not (AuraRow and AuraRow.IsCategorySupported) then return options end

        local out = {}
        for _, option in ipairs(options) do
            if AuraRow.IsCategorySupported(baseFilter, option.value) then
                out[#out + 1] = option
            end
        end
        return out
    end
end

local ENTRIES = {
    ----------------------------------------------------------------- frame ---
    {
        key = "enabled", label = "Enabled", kind = "checkbox",
        section = "frame",
        desc = "Turn this frame off entirely. It keeps its position and settings.",
    },
    {
        key = "width", label = "Width", kind = "slider",
        section = "frame",
        min = 80, max = 400, step = 2, unit = "px",
    },
    {
        key = "height", label = "Height", kind = "slider",
        section = "frame",
        min = 16, max = 100, step = 1, unit = "px",
    },
    {
        key = "tooltip", label = "Tooltip", kind = "dropdown",
        section = "frame", fallback = "always",
        values = {
            { value = "always", label = "Always show" },
            { value = "ooc", label = "Hide in combat" },
            { value = "never", label = "Never show" },
        },
    },
    {
        key = "showPortrait", label = "Show Portrait", kind = "checkbox",
        section = "frame",
        desc = "A square portrait of the unit inside the frame. It takes its room out of the bars, so the frame keeps its size.",
    },
    {
        key = "portraitSide", label = "Portrait Side", kind = "dropdown",
        section = "frame", fallback = "right",
        values = {
            { value = "left", label = "Left" },
            { value = "right", label = "Right" },
        },
        disabled = function(cfg) return not cfg.showPortrait end,
    },

 -------------------------------------------------------------- position ---
    -- Dragging gets a frame roughly where you want it; lining two frames up
    -- exactly means typing the same number twice, which is what these are for.
    -- Edit Mode's arrow keys cover the middle ground - one pixel a press, ten
    -- with shift held.
    {
        key = "x", label = "X Offset", kind = "number", section = "position",
        desc = "Pixels right of the centre of the screen. Negative is left.",
    },
    {
        key = "y", label = "Y Offset", kind = "number", section = "position",
        desc = "Pixels above the centre of the screen. Negative is below.",
    },

    ------------------------------------------------------------------ bars ---
    -- Standard settings: the label, kind and option list all come from
    -- ConfigSchema.Common.
    { key = "barTexture", section = "bars", height = 300 },
    {
        key = "healthColorMode", label = "Health Colour", kind = "dropdown",
        section = "bars", fallback = "class",
        -- Choosing "custom" reveals the colour swatch below.
        revealsOthers = true,
        values = {
            { value = "class", label = "Class / reaction" },
            { value = "custom", label = "Single colour" },
        },
    },
    {
        key = "healthColor", label = "Custom Colour", kind = "color",
        section = "bars",
        -- Nothing to pick while the bar is taking its colour from the class.
        hidden = function(cfg) return cfg.healthColorMode ~= "custom" end,
    },
    {
        key = "healthBgAlpha", label = "Empty Bar Tint", kind = "slider",
        section = "bars",
        min = 0, max = 0.6, step = 0.02, unit = "percent",
    },
    {
        key = "healthMissingColor", label = "Missing Health Colour", kind = "color",
        section = "bars",
        desc = "The colour of the empty part of the health bar - the health the "
            .. "unit has lost. The Empty Bar Tint is drawn over it; set that to "
            .. "zero to see this colour exactly.",
    },
    {
        key = "bgAlpha", label = "Background Opacity", kind = "slider",
        section = "bars",
        min = 0, max = 1, step = 0.05, unit = "percent",
    },
    {
        key = "smoothBars", label = "Smooth Bars", kind = "checkbox",
        section = "bars",
        desc = "Health and power glide to each new value instead of jumping to it.",
    },
    {
        key = "showPower", label = "Show Power Bar", kind = "checkbox",
        section = "bars",
    },
    {
        key = "powerHeight", label = "Power Bar Height", kind = "slider",
        section = "bars",
        min = 2, max = 14, step = 1, unit = "px",
        disabled = function(cfg) return not cfg.showPower end,
    },
    {
        key = "powerColorMode", label = "Power Bar Colour", kind = "dropdown",
        section = "bars", fallback = "power",
        -- Choosing "custom" reveals the colour swatch below.
        revealsOthers = true,
        values = {
            { value = "power", label = "Power type" },
            { value = "class", label = "Class / reaction" },
            { value = "custom", label = "Single colour" },
        },
        disabled = function(cfg) return not cfg.showPower end,
    },
    {
        key = "powerColor", label = "Power Custom Colour", kind = "color",
        section = "bars",
        hidden = function(cfg) return cfg.powerColorMode ~= "custom" end,
        disabled = function(cfg) return not cfg.showPower end,
    },
    {
        key = "powerTexture", label = "Power Bar Texture", kind = "dropdown",
        section = "bars", height = 300, fallback = "same",
        desc = "Give the power bar a fill of its own, or keep it matching the health bar.",
        -- "Same as health bar" first, then the collection's textures in the
        -- order the shared texture list sorts them.
        values = function()
            local out = { { value = "same", label = "Same as health bar" } }
            local ConfigManager = PeaversCommons and PeaversCommons.ConfigManager
            local textures = ConfigManager and ConfigManager.GetBarTextures
                and ConfigManager.GetBarTextures() or {}
            local sorted = {}
            for path, label in pairs(textures) do
                sorted[#sorted + 1] = { value = path, label = label }
            end
            table.sort(sorted, function(a, b) return a.label < b.label end)
            for _, option in ipairs(sorted) do out[#out + 1] = option end
            return out
        end,
        disabled = function(cfg) return not cfg.showPower end,
    },

    ------------------------------------------------------------------ text ---
    {
        key = "showName", label = "Show Unit Name", kind = "checkbox",
        section = "text",
    },
    {
        key = "fontSize", label = "Font Size", kind = "slider",
        section = "text",
        min = 6, max = 24, step = 1, unit = "pt",
    },
    {
        key = "healthText", label = "Health Text", kind = "dropdown",
        section = "text", fallback = "percent",
        values = {
            { value = "none", label = "Hidden" },
            { value = "percent", label = "Percent" },
            { value = "value", label = "Value" },
            { value = "both", label = "Value and percent" },
        },
    },
    { key = "fontFace", section = "text", height = 300 },
    -- Stored as the outline flag the font API wants, shown as a tick. The schema
    -- knows this one by name and keeps whichever shape it finds.
    { key = "fontOutline", section = "text" },
    {
        key = "fontShadow", label = "Font Shadow", kind = "checkbox",
        section = "text",
    },

    ------------------------------------------------------------------ cast ---
    {
        key = "showCastBar", label = "Show Cast Bar", kind = "checkbox",
        section = "cast",
    },
    {
        key = "castBarHeight", label = "Cast Bar Height", kind = "slider",
        section = "cast",
        min = 10, max = 40, step = 1, unit = "px",
        disabled = function(cfg) return not cfg.showCastBar end,
    },
    {
        key = "castBarIcon", label = "Show Spell Icon", kind = "checkbox",
        section = "cast",
        disabled = function(cfg) return not cfg.showCastBar end,
    },

    ----------------------------------------------------------------- auras ---
    {
        key = "showBuffs", label = "Show Buffs", kind = "checkbox",
        section = "auras",
    },
    {
        key = "maxBuffs", label = "Maximum Buffs", kind = "slider",
        section = "auras",
        min = 1, max = 16, step = 1,
        disabled = function(cfg) return not cfg.showBuffs end,
    },
    {
        key = "buffSource", label = "Buffs Cast By", kind = "dropdown",
        section = "auras", fallback = "all", values = SOURCE_VALUES,
    },
    {
        key = "buffCategory", label = "Limit Buffs To", kind = "dropdown",
        section = "auras", fallback = "any",
        values = CategoryValues("HELPFUL", {
            { value = "any", label = "Any buff" },
            { value = "cancelable", label = "Cancelable only" },
            { value = "defensive", label = "Major defensives only" },
        }),
    },
    {
        key = "showMount", label = "Show Mount", kind = "checkbox",
        section = "auras",
        desc = "A dedicated slot above the buff row that only ever holds the mount.",
    },
    {
        key = "showDebuffs", label = "Show Debuffs", kind = "checkbox",
        section = "auras",
    },
    {
        key = "maxDebuffs", label = "Maximum Debuffs", kind = "slider",
        section = "auras",
        min = 1, max = 16, step = 1,
        disabled = function(cfg) return not cfg.showDebuffs end,
    },
    {
        key = "debuffSource", label = "Debuffs Cast By", kind = "dropdown",
        section = "auras", fallback = "all", values = SOURCE_VALUES,
    },
    {
        key = "debuffCategory", label = "Limit Debuffs To", kind = "dropdown",
        section = "auras", fallback = "any",
        values = CategoryValues("HARMFUL", {
            { value = "any", label = "Any debuff" },
            { value = "dispellable", label = "Dispellable by me only" },
            { value = "crowdcontrol", label = "Crowd control only" },
        }),
    },
    {
        key = "auraSize", label = "Aura Icon Size", kind = "slider",
        section = "auras",
        min = 10, max = 40, step = 1, unit = "px",
    },
    {
        key = "auraSpacing", label = "Aura Icon Spacing", kind = "slider",
        section = "auras",
        min = 0, max = 10, step = 1, unit = "px",
    },

    ----------------------------------------------------------------- addon ---
    -- Addon-wide rather than per-frame, so `global` sends these to the config
    -- itself instead of to one frame's slice of it. They appear on every
    -- frame's panel because they are the same settings whichever frame happens
    -- to be selected, and hiding them behind one arbitrary frame would be
    -- worse than repeating them.
    {
        key = "hideBlizzardFrames", label = "Hide Blizzard Frames",
        kind = "checkbox", section = "addon", global = true,
        desc = "Turning this back on needs a reload - Blizzard's frames are "
            .. "protected and cannot be restored mid-session.",
    },
    {
        key = "refreshRate", label = "Refresh Interval", kind = "slider",
        section = "addon", global = true,
        min = 0.05, max = 0.5, step = 0.05,
        desc = "How often target-of-target is re-read. Everything else is "
            .. "driven by events.",
    },
}

--------------------------------------------------------------------------------
-- The schema
--
-- Rendered once per frame, with the unit key as its context - which is what the
-- scope functions turn back into that frame's slice of the profile.
--------------------------------------------------------------------------------

-- The settings are described here and rendered by PeaversCommons, so a Commons
-- older than the one this shipped against has nothing to render them with. Say
-- so once rather than throwing: this runs at file scope, where an error takes
-- the whole addon down, and addons reach people in whatever order their updater
-- happens to apply them.
if not PeaversCommons.SettingsSchema then
    print("|cffff0000PeaversUnitFrames|r needs a newer PeaversCommons. "
        .. "Update PeaversCommons and reload.")
    return
end

local UnitSettings = PeaversCommons.SettingsSchema:New({
    config = PUF.Config,
    sections = SECTIONS,
    entries = ENTRIES,
    scope = function(config, unitKey) return config:GetUnit(unitKey) end,
    scopeDefaults = function(config, unitKey) return config:GetUnitDefaults(unitKey) end,
    apply = function(entry, unitKey)
        if not PUF.Core then return end
        PUF.Core.lastSetting = unitKey .. "." .. entry.key
        PUF.Core.lastSettingTime = GetTime()
        PUF.Core:RefreshUnit(unitKey)
    end,
})

PUF.UnitSettings = UnitSettings

-- Kept reachable for the tests, which check the declaration against the config
-- defaults in both directions.
UnitSettings.SECTIONS = SECTIONS
UnitSettings.DECLARED = ENTRIES

return UnitSettings
