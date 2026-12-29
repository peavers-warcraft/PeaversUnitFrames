local addonName, PUF = ...

--------------------------------------------------------------------------------
-- Style
--
-- Colours, fonts, textures, and the Midnight "secret value" guards that every
-- unit read in this addon has to pass through.
--
-- Since 12.0 the client hands addons *secret* numbers for restricted unit data
-- (health, power, names, auras, casts). A secret can be stored, passed along, and
-- handed to a widget setter, but arithmetic, comparison, or using it as a table
-- key is a hard Lua error. So everything here either goes through
-- UnitHealthPercent / UnitPowerPercent (which return plain numbers built for
-- display) or checks IsSecret() before touching the value.
--------------------------------------------------------------------------------

local Style = {}
PUF.Style = Style

local format, floor, abs = string.format, math.floor, math.abs

--------------------------------------------------------------------------------
-- Secret value handling
--------------------------------------------------------------------------------

-- True when the client handed us a restricted value we are not allowed to
-- inspect. issecretvalue only exists from 12.0 onwards.
function Style.IsSecret(value)
    return type(issecretvalue) == "function" and issecretvalue(value) or false
end

local IsSecret = Style.IsSecret

-- A restricted aura or update payload arrives as a secret *table*, which cannot
-- be indexed at all - not even to read one field.
function Style.IsSecretTable(value)
    return type(issecrettable) == "function" and issecrettable(value) or false
end

-- Run a game API that may be restricted (or missing on an older build) without
-- letting the error escape into an OnUpdate handler and spam the user.
-- Ten results rather than a packed table: UnitCastingInfo alone returns nine, and
-- this sits on the per-tick path where allocating would show up.
function Style.Safe(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d, e, f, g, h, i, j = pcall(fn, ...)
    if ok then return a, b, c, d, e, f, g, h, i, j end
    return nil
end

local Safe = Style.Safe

-- Booleans are the sharp edge of the secret system. A secret string or number can
-- at least be truth-tested (nil is false, anything else is true), but a secret
-- *boolean* cannot be tested or compared at all - that is what takes down other
-- unit frame addons on the UNIT_AURA payload. So every boolean the client hands
-- us is funnelled through here and comes back as a plain true/false, or nil
-- meaning "not allowed to know".
--
-- Order matters: issecretvalue is safe to call on anything, so it is always asked
-- first, before any comparison against nil.
function Style.ReadBool(value)
    if IsSecret(value) then return nil end
    if value == nil then return nil end
    return value and true or false
end

local ReadBool = Style.ReadBool

-- ReadBool over an API call that might itself be missing or throw.
function Style.SafeBool(fn, ...)
    return ReadBool(Safe(fn, ...))
end

local SafeBool = Style.SafeBool

-- Truth-test a value that may be secret but is known not to be a boolean
-- (a name, an icon, a spell id). Testing those is permitted; comparing them is
-- not, so this exists to keep `~= nil` out of the call sites.
function Style.Present(value)
    if IsSecret(value) then return true end
    return value ~= nil
end

local Present = Style.Present

-- UnitExists is not on the documented restricted list, but it is boolean and it
-- gates every update in the addon, so it goes through the same funnel. An
-- unreadable answer is treated as "exists": the frame's visibility is driven by
-- RegisterUnitWatch on the client side anyway, and every read below it is
-- individually guarded.
function Style.Exists(unit)
    local exists = ReadBool(Safe(UnitExists, unit))
    if exists == nil then return true end
    return exists
end

--------------------------------------------------------------------------------
-- Capability probes
--
-- The 12.x display APIs are the only legal way to show restricted data, but the
-- addon still has to load on the older interface versions in the TOC. Probing
-- once at load keeps the hot paths free of pcall.
--------------------------------------------------------------------------------

Style.Caps = {}

do
    local probe = CreateFrame("StatusBar")

    -- 12.0 added an interpolation argument to SetValue, which is what gives the
    -- bars their smooth travel without an addon-side animation loop.
    probe:SetMinMaxValues(0, 100)
    Style.Caps.barInterpolation = pcall(probe.SetValue, probe, 0, 1)

    -- Cast bars for restricted units can only be driven by a DurationObject.
    Style.Caps.timerDuration = (type(probe.SetTimerDuration) == "function")
        and (type(C_DurationUtil) == "table")
        and (type(C_DurationUtil.CreateDuration) == "function")

    probe:Hide()
    probe:SetParent(nil)

    Style.Caps.healthPercent = (type(UnitHealthPercent) == "function")
    Style.Caps.powerPercent = (type(UnitPowerPercent) == "function")
end

--------------------------------------------------------------------------------
-- AuraContainer support
--
-- The container only carries AddAuraGroup when it is created from this template;
-- a bare CreateFrame("AuraContainer") produces something without the methods,
-- which fails quietly and drops the addon onto the scan fallback.
--
-- The probe is lazy, and a failure in combat is deliberately not cached:
-- creating a live container in lockdown raises the client's own error dialog,
-- which pcall does not catch, so a probe that happens to land mid-combat must
-- not permanently disable auras for the session.
--------------------------------------------------------------------------------

Style.AURA_CONTAINER_TEMPLATE = "CustomAuraContainerTemplate"

local auraContainerSupported
local auraContainerReason = "not probed"

-- Why the container path is or is not available. Reported by /puf debug, because
-- every failure here degrades to the scan fallback, and that fallback looks
-- identical to "working" right up until the unit's auras are restricted.
function Style.GetAuraContainerReason()
    return auraContainerReason
end

function Style.SupportsAuraContainer()
    if auraContainerSupported ~= nil then return auraContainerSupported end

    if InCombatLockdown() then
        auraContainerReason = "deferred (in combat)"
        return false
    end

    -- No interface-number threshold here. This used to require >= 120100, which
    -- is the wrong question: WoW Forever reports interface 16001 and ships the
    -- AuraContainer anyway (probed on the beta - created from the template, with
    -- a working AddAuraGroup), so the threshold took the preferred path away from
    -- a client that has it. The CreateFrame below is the real test, and on a
    -- client without the object it fails and is caught.

    local ok, container = pcall(CreateFrame, "AuraContainer", nil, UIParent,
        Style.AURA_CONTAINER_TEMPLATE)
    if not ok then
        auraContainerSupported = false
        auraContainerReason = "CreateFrame failed: " .. tostring(container)
        return false
    end
    if not container then
        auraContainerSupported = false
        auraContainerReason = "CreateFrame returned nil"
        return false
    end

    auraContainerSupported = (type(container.AddAuraGroup) == "function")
    auraContainerReason = auraContainerSupported and "ok"
        or ("template '" .. Style.AURA_CONTAINER_TEMPLATE .. "' gave no AddAuraGroup")
    pcall(container.Hide, container)

    return auraContainerSupported
end

-- Category tokens that only the retail aura filter understands. They arrived
-- alongside AuraUtil.IsValidFilterString, which is how their absence is spotted:
-- the Classic clients (Era, Anniversary and Mists alike) carry C_UnitAuras and
-- the rest of AuraUtil, but not the validator.
--
-- Without this list a client with no validator had every filter waved through,
-- so "HARMFUL|CROWD_CONTROL" reached a client that has never heard of crowd
-- control as a filter and the row came back empty - the one outcome the
-- validator exists to prevent. The tokens every client has always known
-- (HELPFUL, HARMFUL, PLAYER, CANCELABLE) are deliberately not listed.
local RETAIL_ONLY_FILTER_TOKENS = {
    BIG_DEFENSIVE = true,
    RAID_PLAYER_DISPELLABLE = true,
    CROWD_CONTROL = true,
}

local function GetFilterValidator()
    return AuraUtil and rawget(AuraUtil, "IsValidFilterString")
end

-- Reject a filter string the client would not accept, rather than letting
-- AddAuraGroup fail and silently empty the row.
--
-- Where the client can answer for itself it always does, so retail behaves
-- exactly as it did. Only a client with no validator falls back to the list
-- above, and there an unknown token means "use the base filter" rather than
-- "trust it and hope".
function Style.IsValidFilter(filter)
    local validator = GetFilterValidator()
    if validator then
        local ok, valid = pcall(validator, filter)
        if ok then return valid and true or false end
        return true
    end

    if type(filter) ~= "string" then return true end
    for token in filter:gmatch("[^|]+") do
        if RETAIL_ONLY_FILTER_TOKENS[token] then return false end
    end
    return true
end

-- Whether a single category token is worth offering in the settings at all.
-- A client with a validator is taken at its word later, at compose time, so
-- every option stays listed there exactly as before; a client without one is
-- not shown options that would only ever quietly fall back to the whole row.
function Style.SupportsFilterToken(token)
    if GetFilterValidator() then return true end
    return not RETAIL_ONLY_FILTER_TOKENS[token]
end

local INTERPOLATE = Enum and Enum.StatusBarInterpolation
    and Enum.StatusBarInterpolation.ExponentialEaseOut

--------------------------------------------------------------------------------
-- Smooth bars
--
-- Two ways of easing a bar to its new value, picked per update:
--   * a readable value -> our own short tween, an OnUpdate attached only while
--                         the bar is actually moving and dropped the moment it
--                         lands, so a bar at rest costs nothing
--   * a secret value   -> the client's own interpolation, since arithmetic on a
--                         secret is illegal and only the client may animate it
--
-- The tween exists because the client's easing alone did not read as smooth:
-- it is quick enough that a large mana spend still looks like a jump, and the
-- tween's length is ours to choose.
--------------------------------------------------------------------------------

local TWEEN_TIME = 0.35

-- The bar's OnUpdate while a tween is in flight. Ease-out cubic: most of the
-- travel happens early, so the bar answers at once and settles gently.
local function TweenStep(bar, elapsed)
    local t = (bar.pufTweenTime or 0) + elapsed
    bar.pufTweenTime = t

    local from, to = bar.pufTweenFrom, bar.pufTweenTo
    if t >= TWEEN_TIME then
        bar:SetValue(to)
        bar.pufShown = to
        bar.pufTweenTo = nil
        bar:SetScript("OnUpdate", nil)
        return
    end

    local p = 1 - (t / TWEEN_TIME)
    local value = from + (to - from) * (1 - p * p * p)
    bar:SetValue(value)
    bar.pufShown = value
end

local function StopTween(bar)
    if bar.pufTweenTo ~= nil then
        bar.pufTweenTo = nil
        bar:SetScript("OnUpdate", nil)
    end
end

-- Set a bar's value, easing it there when the frame asks for smooth bars.
--
-- The value is very often secret, and that is not a problem worth guarding
-- against: SetValue is one of the setters built to accept secrets. Only nil is
-- filtered out, and IsSecret is asked first because comparing a secret to nil
-- would itself be illegal.
function Style.SetBarValue(bar, value, smooth)
    if IsSecret(value) then
        -- What the bar shows is no longer a number we can start a tween from.
        StopTween(bar)
        bar.pufShown = nil
        if smooth and INTERPOLATE and Style.Caps.barInterpolation then
            bar:SetValue(value, INTERPOLATE)
        else
            bar:SetValue(value)
        end
        return
    end
    if value == nil then return end

    local shown = bar.pufShown
    if not smooth or shown == nil then
        StopTween(bar)
        bar:SetValue(value)
        bar.pufShown = value
        return
    end

    -- Already there, or already on the way there. The refresh ticker hands the
    -- same value over ten times a second; restarting the tween each time would
    -- keep it from ever landing.
    if bar.pufTweenTo == value then return end
    if bar.pufTweenTo == nil and shown == value then return end

    bar.pufTweenFrom = shown
    bar.pufTweenTo = value
    bar.pufTweenTime = 0
    bar:SetScript("OnUpdate", TweenStep)
end

-- How a bar is currently being driven, for /puf debug.
function Style.DescribeBarDrive(bar, smooth)
    if not smooth then return "off" end
    if bar.pufShown == nil then
        return (INTERPOLATE and Style.Caps.barInterpolation) and "client easing (secret value)"
            or "none (secret value, no client easing)"
    end
    return "tween"
end

--------------------------------------------------------------------------------
-- Palette
--------------------------------------------------------------------------------

Style.Colors = {
    -- Neutral fill for anything whose class or reaction we are not allowed to read.
    unknown = { r = 0.42, g = 0.44, b = 0.50 },
    dead = { r = 0.32, g = 0.32, b = 0.34 },
    offline = { r = 0.38, g = 0.38, b = 0.42 },
    -- Muted, warm cast fills. A saturated blue bar under a saturated class
    -- colour fought it for attention; a soft sand reads as "something is
    -- happening" without shouting over the health bar it sits under.
    cast = { r = 0.86, g = 0.82, b = 0.64 },
    castUninterruptible = { r = 0.50, g = 0.50, b = 0.52 },
    castChannel = { r = 0.60, g = 0.76, b = 0.66 },
    castFailed = { r = 0.78, g = 0.28, b = 0.28 },
    -- Near-black behind every bar. The fill is drawn over it, so this is what
    -- the missing part of a bar looks like.
    barBg = { r = 0.067, g = 0.067, b = 0.067 },
    border = { r = 0, g = 0, b = 0 },
    -- Border colour while the cursor is over a frame.
    hover = { r = 1, g = 1, b = 1 },
    text = { r = 0.94, g = 0.94, b = 0.96 },
    textMuted = { r = 0.68, g = 0.68, b = 0.74 },
}

-- Debuff border tints, keyed by the dispel type the client reports.
Style.DebuffColors = {
    Magic = { r = 0.20, g = 0.60, b = 1.00 },
    Curse = { r = 0.60, g = 0.00, b = 1.00 },
    Disease = { r = 0.60, g = 0.40, b = 0.00 },
    Poison = { r = 0.00, g = 0.60, b = 0.00 },
    Bleed = { r = 0.80, g = 0.10, b = 0.10 },
    none = { r = 0.70, g = 0.15, b = 0.15 },
}

-- Frame drawn round a buff the player can purge or steal, keyed by its dispel
-- type. Only ever shown on buffs the client itself calls stealable, which in
-- practice means an enemy's: the point is to spot what is worth dispelling.
Style.BuffHighlightColors = {
    Magic = { r = 0.25, g = 0.65, b = 1.00 },
    Enrage = { r = 1.00, g = 0.40, b = 0.10 },
    none = { r = 1.00, g = 0.82, b = 0.00 },
}

--------------------------------------------------------------------------------
-- Stealable-buff highlight (AuraContainer path)
--
-- The aura data is secret, so the addon cannot ask whether a buff is purgeable.
-- The client can: a texture registered on an AuraButton through
-- AddDispelTypeTexture is shown, hidden and tinted by the client per aura, and
-- its stealableFilter option limits that to buffs the player can remove. Built
-- once and shared by every button, because the client copies the options on
-- each registration anyway.
--
-- Returns nil on a client without the stealable filter. Without it the texture
-- would light up on every typed buff - most buffs are Magic - which is noise,
-- not a highlight.
--------------------------------------------------------------------------------

-- Dispel type ids as the client's colour curve sees them: a step curve, so each
-- colour holds until the next id.
local HIGHLIGHT_CURVE_POINTS = {
    { 0, "none" }, { 1, "Magic" }, { 2, "none" }, { 9, "Enrage" }, { 10, "none" },
}

local highlightOptions

local function BuildHighlightColors()
    local colors = Style.BuffHighlightColors
    local curveUtil = C_CurveUtil
    local curveType = Enum and Enum.LuaCurveType and Enum.LuaCurveType.Step

    if curveUtil and curveUtil.CreateColorCurve and curveType ~= nil then
        local curve = curveUtil.CreateColorCurve()
        if curve then
            curve:SetType(curveType)
            for _, point in ipairs(HIGHLIGHT_CURVE_POINTS) do
                local c = colors[point[2]]
                curve:AddPoint(point[1], CreateColor(c.r, c.g, c.b, 1))
            end
            return "customDispelColorCurve", curve
        end
    end

    local function C(c) return CreateColor(c.r, c.g, c.b, 1) end
    local none = C(colors.none)
    local map = {
        Magic = C(colors.Magic), Enrage = C(colors.Enrage),
        Curse = none, Disease = none, Poison = none, Bleed = none,
        None = none,
    }
    map[""] = none
    return "customDispelColorMap", map
end

function Style.GetStealableHighlightOptions()
    if highlightOptions ~= nil then return highlightOptions or nil end
    highlightOptions = false

    -- Retail and Forever only; Era, TBC and Mists have neither enum.
    local enum = _G.Enum
    local stealable = enum and enum.CustomAuraButtonDispelTypeStealableFilter
    local styles = enum and enum.CustomAuraButtonDispelTypeTextureStyle
    if not (stealable and stealable.Stealable ~= nil and styles and styles.PreserveAsset ~= nil) then
        return nil
    end
    if not CreateColor then return nil end

    local ok, key, colors = pcall(BuildHighlightColors)
    if not ok or not key then return nil end

    highlightOptions = {
        showWhenHarmful = false,
        showWhenHelpful = true,
        showWithoutDispelType = true,
        stealableFilter = stealable.Stealable,
        -- Keep our flat texture and only tint it, rather than swapping in the
        -- client's border art.
        style = styles.PreserveAsset,
        [key] = colors,
    }
    return highlightOptions
end

local FLAT = "Interface\\Buttons\\WHITE8x8"
Style.FLAT = FLAT

Style.BACKDROP = {
    bgFile = FLAT,
    edgeFile = FLAT,
    tile = true,
    edgeSize = 1,
}

-- One physical screen pixel, in the frame's own units.
--
-- A "1" in frame units is only one pixel at a UI scale of exactly 1. Anywhere
-- else the hairline lands between pixels and the client smears it into a soft
-- grey two-pixel line, which is the difference between a crisp flat frame and a
-- blurry one.
function Style.PixelSize(frame)
    local pixelUtil = _G.PixelUtil
    if pixelUtil and pixelUtil.GetNearestPixelSize and frame and frame.GetEffectiveScale then
        local ok, size = pcall(pixelUtil.GetNearestPixelSize, 1, frame:GetEffectiveScale(), 1)
        if ok and type(size) == "number" and size > 0 then return size end
    end
    return 1
end

-- Backdrops keyed by edge size, so frames sharing a scale share a table rather
-- than each allocating its own on every layout pass.
local backdrops = {}

local function BackdropFor(edge)
    local backdrop = backdrops[edge]
    if not backdrop then
        backdrop = { bgFile = FLAT, edgeFile = FLAT, tile = true, edgeSize = edge }
        backdrops[edge] = backdrop
    end
    return backdrop
end

-- Every frame in the addon gets the same treatment: a solid dark fill behind the
-- bars and a single black hairline one real pixel wide, which is what gives the
-- flat modern look. Returns that pixel size so callers can inset by exactly it.
function Style.ApplyBackdrop(frame, bgAlpha)
    local edge = Style.PixelSize(frame)
    frame:SetBackdrop(BackdropFor(edge))
    frame:SetBackdropColor(0, 0, 0, bgAlpha or 0.85)
    local border = frame.pufHover and Style.Colors.hover or Style.Colors.border
    frame:SetBackdropBorderColor(border.r, border.g, border.b, 1)
    return edge
end

-- Light the frame's hairline while the cursor is over it, so it is obvious which
-- frame a click will land on.
function Style.SetHover(frame, hovered)
    frame.pufHover = hovered and true or nil
    local border = hovered and Style.Colors.hover or Style.Colors.border
    frame:SetBackdropBorderColor(border.r, border.g, border.b, 1)
end

-- Every appearance getter takes the owning frame's own config table: nothing here
-- is addon-wide any more, so each frame can be styled on its own.

function Style.GetDefaultFont()
    local ConfigManager = _G.PeaversCommons and _G.PeaversCommons.ConfigManager
    if ConfigManager and ConfigManager.GetDefaultFont then
        return ConfigManager.GetDefaultFont()
    end
    return "Fonts\\FRIZQT__.TTF"
end

function Style.GetFont(cfg)
    cfg = cfg or {}
    -- Unset means "whatever suits this locale", resolved here rather than baked
    -- into the saved profile.
    local face = cfg.fontFace or Style.GetDefaultFont()
    local size = cfg.fontSize or 11
    local outline = cfg.fontOutline
    if outline == true then outline = "OUTLINE" end
    if outline == false then outline = "" end
    return face, size, outline or "OUTLINE"
end

-- `forceOutline` is for text that sits on artwork rather than on a flat bar: a
-- stack count over a spell icon needs the outline to stay legible whatever the
-- frame's own text style is.
function Style.ApplyFont(fontString, cfg, sizeDelta, forceOutline)
    local face, size, outline = Style.GetFont(cfg)
    if forceOutline then outline = "OUTLINE" end
    fontString:SetFont(face, size + (sizeDelta or 0), outline)
    if cfg and cfg.fontShadow then
        fontString:SetShadowOffset(1, -1)
        fontString:SetShadowColor(0, 0, 0, 1)
    else
        fontString:SetShadowOffset(0, 0)
    end
end

--- Size the countdown numbers the client draws on a cooldown.
---
--- Blizzard sizes those from the frame's effective scale rather than from the
--- icon they sit on. A UI pinned to a smaller scale - which is what the pack
--- does, and what anybody running a pixel-perfect scale does - therefore lands a
--- number several times too big on a 20 pixel aura, while the stack count beside
--- it is the size this addon asked for.
---
--- The font string belongs to the client and is created the first time numbers
--- are actually drawn, so this returns false when there is nothing to size yet
--- and is called again after the first cooldown is set. The signature stops it
--- doing the work on every aura update while still following a font change.
---
--- @return boolean applied
function Style.ApplyCountdownFont(cooldown, cfg)
    if not cooldown or type(cooldown.GetRegions) ~= "function" then return false end

    local face, size, outline = Style.GetFont(cfg)
    -- A countdown shares the icon with the stack count, so it takes the same
    -- step down, and never goes below legible.
    size = math.max(8, size - 2)

    local signature = tostring(face) .. ":" .. tostring(size) .. ":" .. tostring(outline)
    if cooldown.pufCountdownFont == signature then return true end

    local applied = false
    for _, region in ipairs({ cooldown:GetRegions() }) do
        if region and region.GetObjectType and region:GetObjectType() == "FontString" then
            if region:SetFont(face, size, outline) ~= false then
                applied = true
            end
        end
    end

    if applied then
        cooldown.pufCountdownFont = signature
    end
    return applied
end

-- The power bar's fill. "same" (the default) follows the health bar, so
-- changing the frame's texture still changes both.
Style.SAME_TEXTURE = "same"

function Style.GetPowerTexture(cfg)
    local texture = cfg and cfg.powerTexture
    if texture == nil or texture == Style.SAME_TEXTURE then
        return Style.GetTexture(cfg)
    end
    return texture
end

function Style.GetTexture(cfg)
    if cfg and cfg.barTexture then return cfg.barTexture end

    -- Unset means "whatever the collection uses", resolved here rather than
    -- baked into the saved profile - the same rule GetDefaultFont follows, so a
    -- change of house texture reaches every frame that never chose one.
    local ConfigManager = _G.PeaversCommons and _G.PeaversCommons.ConfigManager
    if ConfigManager and ConfigManager.GetDefaultBarTexture then
        return ConfigManager.GetDefaultBarTexture()
    end
    return "Interface\\TargetingFrame\\UI-StatusBar"
end

--------------------------------------------------------------------------------
-- Unit colours
--------------------------------------------------------------------------------

local FALLBACK_POWER = { r = 0.20, g = 0.40, b = 0.90 }
local CLASS_MODE = { healthColorMode = "class" }

-- Health bar colour. Class colour for players, faction colour for NPCs, and a
-- neutral grey whenever the client will not tell us which (unit identity is
-- secret in combat for anything that is not the player or their pet).
function Style.GetUnitColor(unit, cfg)
    cfg = cfg or {}

    if cfg.healthColorMode == "custom" then
        return cfg.healthColor or Style.Colors.unknown
    end

    if not Style.Exists(unit) then
        return Style.Colors.unknown
    end

    if SafeBool(UnitIsConnected, unit) == false then
        return Style.Colors.offline
    end

    if SafeBool(UnitIsDeadOrGhost, unit) then
        return Style.Colors.dead
    end

    if SafeBool(UnitIsPlayer, unit) then
        local class = Safe(function() return select(2, UnitClass(unit)) end)
        -- The class token has to be readable before it can be used as a key.
        if not IsSecret(class) and class then
            local color = (_G.CUSTOM_CLASS_COLORS and _G.CUSTOM_CLASS_COLORS[class])
                or (RAID_CLASS_COLORS and RAID_CLASS_COLORS[class])
            if color then return color end
        end
        return Style.Colors.unknown
    end

    local reaction = Safe(UnitReaction, unit, "player")
    if not IsSecret(reaction) and reaction and FACTION_BAR_COLORS then
        local color = FACTION_BAR_COLORS[reaction]
        if color then return color end
    end

    return Style.Colors.unknown
end

-- Power bar colour, by the frame's chosen mode:
--   "power"  the colour of the resource itself - blue mana, red rage - which is
--            the default and what every other unit frame does
--   "class"  the same class / reaction colour the health bar takes
--   "custom" one fixed colour for every unit
function Style.GetPowerColor(unit, cfg)
    local mode = cfg and cfg.powerColorMode
    if mode == "custom" then
        return cfg.powerColor or FALLBACK_POWER
    end
    if mode == "class" then
        -- Class mode alone, so a custom *health* colour does not leak in here.
        return Style.GetUnitColor(unit, CLASS_MODE)
    end

    local powerType, powerToken = Safe(UnitPowerType, unit)
    if not PowerBarColor then return FALLBACK_POWER end

    if not IsSecret(powerToken) and powerToken then
        local color = PowerBarColor[powerToken]
        if color then return color end
    end
    if not IsSecret(powerType) and powerType then
        local color = PowerBarColor[powerType]
        if color then return color end
    end

    return PowerBarColor["MANA"] or FALLBACK_POWER
end

--------------------------------------------------------------------------------
-- Unit values
--
-- The key insight, and the one this addon originally got backwards: a restricted
-- health value is never meant to become readable. UnitHealthPercent hands back a
-- secret even when given the ScaleTo100 curve, and that is fine - the client
-- supplies formatters and widget setters that accept secrets directly, so the
-- number reaches the screen without this addon ever inspecting it.
--
-- So nothing below rejects a value for being secret. It is passed straight to
-- StatusBar:SetValue, AbbreviateNumbers, or RoundToNearestString, each of which
-- is permitted to do what we are not.
--------------------------------------------------------------------------------

-- ScaleTo100 makes the percent APIs report 0-100 rather than 0-1. Falling back
-- to `true` is deliberate: the curve argument also accepts it as "use the
-- default curve" on builds without CurveConstants.
local ScaleTo100 = (CurveConstants and CurveConstants.ScaleTo100) or true

-- Formatters that accept secrets. AbbreviateNumbers turns 287431 into "287k"
-- without a single comparison on our side; RoundToNearestString does the same
-- for a percentage.
local AbbreviateNumbers = _G.AbbreviateNumbers or _G.AbbreviateLargeNumbers
local RoundToNearestString = C_StringUtil and C_StringUtil.RoundToNearestString

-- A percentage from raw values, or nil when either is secret or missing.
--
-- Worked out by hand first, ahead of the percent APIs, because a readable number
-- is one this addon can animate: the curve APIs hand back a secret even for a
-- value that was never restricted, and a secret can only be eased by the client.
-- IsSecret is asked before anything else, since even the nil test on a secret
-- would be illegal.
local function ReadablePercent(cur, max)
    if IsSecret(cur) or IsSecret(max) then return nil end
    if cur == nil or max == nil then return nil end
    if max <= 0 then return 0 end
    return (cur / max) * 100
end

-- A 0-100 health percentage. Frequently secret - display only, never compared.
function Style.GetHealthPercent(unit)
    local pct = ReadablePercent(Safe(UnitHealth, unit), Safe(UnitHealthMax, unit))
    if pct ~= nil then return pct end

    if Style.Caps.healthPercent then
        return Safe(UnitHealthPercent, unit, true, ScaleTo100)
    end
    return nil
end

-- Power takes the curve in a different argument slot to health.
function Style.GetPowerPercent(unit)
    local pct = ReadablePercent(Safe(UnitPower, unit), Safe(UnitPowerMax, unit))
    if pct ~= nil then return pct end

    if Style.Caps.powerPercent then
        return Safe(UnitPowerPercent, unit, nil, false, ScaleTo100)
    end
    return nil
end

--------------------------------------------------------------------------------
-- Driving bars
--
-- Both percent APIs are on a 0-100 scale thanks to the curve, so the bar range
-- is fixed and only the value changes.
--------------------------------------------------------------------------------

-- The range is set once rather than on every update. SetMinMaxValues takes an
-- interpolation argument of its own that defaults to Immediate, and calling it
-- ahead of each SetValue snapped the bar to its target - which is what made
-- smoothing look like it was never on.
local function EnsurePercentRange(bar)
    if bar.pufPercentRange then return end
    bar:SetMinMaxValues(0, 100)
    bar.pufPercentRange = true
end

function Style.ApplyHealthToBar(bar, unit, smooth)
    EnsurePercentRange(bar)
    Style.SetBarValue(bar, Style.GetHealthPercent(unit), smooth)
end

function Style.ApplyPowerToBar(bar, unit, smooth)
    EnsurePercentRange(bar)
    Style.SetBarValue(bar, Style.GetPowerPercent(unit), smooth)
end

--------------------------------------------------------------------------------
-- Secret-safe text
--------------------------------------------------------------------------------

-- IsSecret is always asked first: the nil comparison that follows would itself
-- be illegal on a secret.
local function PercentText(pct)
    if IsSecret(pct) then
        if RoundToNearestString then return RoundToNearestString(pct, 1) .. "%" end
        return nil
    end
    if pct == nil then return nil end
    return format("%d%%", floor(pct + 0.5))
end

local function ValueText(value)
    if IsSecret(value) then
        if AbbreviateNumbers then return AbbreviateNumbers(value) end
        -- No abbreviator: string.format still accepts the secret, so the raw
        -- number is shown rather than nothing.
        return format("%s", value)
    end
    if value == nil then return nil end
    if AbbreviateNumbers then return AbbreviateNumbers(value) end
    return Style.Abbreviate(value)
end

Style.PercentText = PercentText
Style.ValueText = ValueText


--------------------------------------------------------------------------------
-- Text
--------------------------------------------------------------------------------

function Style.Abbreviate(value)
    if IsSecret(value) or value == nil then return nil end
    local magnitude = abs(value)
    if magnitude >= 1e9 then return format("%.1fB", value / 1e9) end
    if magnitude >= 1e6 then return format("%.1fM", value / 1e6) end
    if magnitude >= 1e4 then return format("%.0fk", value / 1e3) end
    if magnitude >= 1e3 then return format("%.1fk", value / 1e3) end
    return tostring(floor(value + 0.5))
end

-- Health readout for a unit, honouring the configured mode and degrading to a
-- percentage whenever the absolute numbers are restricted.
function Style.BuildHealthText(unit, mode)
    if mode == "none" then return "" end

    if SafeBool(UnitIsConnected, unit) == false then return "Offline" end
    if SafeBool(UnitIsDeadOrGhost, unit) then return "Dead" end

    -- Both halves are built by formatters that accept secrets, so an enemy reads
    -- exactly like a party member; concatenating two secret strings is allowed.
    local pctText = PercentText(Style.GetHealthPercent(unit))
    local curText = ValueText(Safe(UnitHealth, unit))

    if mode == "percent" and pctText then return pctText end
    if mode == "value" and curText then return curText end
    if mode == "both" and curText and pctText then return curText .. " | " .. pctText end

    return pctText or curText or ""
end

-- Unit name. In combat the name of anything that is not the player or their pet
-- comes back secret; FontString:SetText accepts secrets, so the caller can still
-- display it, we just must not measure or truncate it here.
--
-- WoW Forever characters carry a surname, which UnitName hands back as its
-- second value - the same slot that holds the realm on retail, which is why it
-- is only ever read on Forever. Blizzard's own frames there show "First Last".
local IS_FOREVER = _G.PeaversCommons and _G.PeaversCommons.Client
    and _G.PeaversCommons.Client.isForever or false

-- Forever-only fields, absent from the retail API, so they are read by key.
local SEPARATOR_CONSTS = Constants and rawget(Constants, "CharacterNameSeparatorConsts")
local SURNAME_SEPARATOR = (SEPARATOR_CONSTS
    and SEPARATOR_CONSTS.CHARACTERNAME_SURNAME_SEPARATOR) or " "

-- Your own surname follows Blizzard's "My Surname" preference, like the
-- client's own frames. Everyone else's is always shown.
local function HideOwnSurname(unit)
    local shouldDisplaySurname = C_PlayerInfo and rawget(C_PlayerInfo, "ShouldDisplaySurname")
    if not shouldDisplaySurname then return false end
    if SafeBool(shouldDisplaySurname) ~= false then return false end
    return SafeBool(UnitIsUnit, unit, "player") == true
end

-- Joined names cached per pair, so the target-of-target ticker repainting the
-- same name ten times a second builds no new strings. Only readable names reach
-- the cache: a secret cannot be used as a table key.
local fullNames = {}

local function WithSurname(unit, name, surname)
    if not Present(surname) then return name end
    if HideOwnSurname(unit) then return name end

    if IsSecret(name) or IsSecret(surname) then
        -- Joining two strings is permitted on a secret even though looking at
        -- either is not, so a restricted name still shows in full. An empty
        -- secret surname would leave a trailing separator, which is a space
        -- and draws as nothing.
        local ok, joined = pcall(function() return name .. SURNAME_SEPARATOR .. surname end)
        return ok and joined or name
    end

    if type(name) ~= "string" or type(surname) ~= "string" or surname == "" then return name end

    local row = fullNames[name]
    if not row then
        row = {}
        fullNames[name] = row
    end
    local full = row[surname]
    if not full then
        local tail = SURNAME_SEPARATOR .. surname
        -- Some units already carry the surname in the first value.
        full = (name:sub(-#tail) == tail) and name or (name .. tail)
        row[surname] = full
    end
    return full
end

function Style.GetUnitName(unit)
    local name, surname = Safe(UnitName, unit)
    -- Truth-testing a secret string is permitted; comparing it is not.
    if not Present(name) then return "" end
    if IS_FOREVER then return WithSurname(unit, name, surname) end
    return name
end

--------------------------------------------------------------------------------
-- Diagnostics
--
-- Reports what the client is willing to tell us about a unit. Deliberately never
-- prints a value that might be secret - only whether it is present and whether it
-- is readable - since tostring on a secret is not a permitted operation.
--------------------------------------------------------------------------------

function Style.Diagnose(unit)
    local lines = {}
    local function add(fmt, ...) lines[#lines + 1] = format(fmt, ...) end

    add("caps: healthPercent=%s powerPercent=%s scaleTo100=%s interp=%s timerDuration=%s auraContainer=%s",
        tostring(Style.Caps.healthPercent), tostring(Style.Caps.powerPercent),
        tostring(ScaleTo100 ~= nil), tostring(Style.Caps.barInterpolation),
        tostring(Style.Caps.timerDuration), tostring(Style.SupportsAuraContainer()))

    add("caps: stealableHighlight=%s", tostring(Style.GetStealableHighlightOptions() ~= nil))

    add("unit '%s': exists=%s", unit, tostring(Style.Exists(unit)))

    -- Secret is the expected answer here, not a failure: what matters is that the
    -- value is present and that the formatters produced something.
    local pct = Style.GetHealthPercent(unit)
    add("  health percent: present=%s secret=%s", tostring(Present(pct)), tostring(IsSecret(pct)))

    local cur = Safe(UnitHealth, unit)
    add("  UnitHealth: present=%s secret=%s", tostring(Present(cur)), tostring(IsSecret(cur)))

    add("  formatters: abbreviate=%s roundToNearest=%s scaleTo100=%s",
        tostring(AbbreviateNumbers ~= nil), tostring(RoundToNearestString ~= nil),
        tostring(ScaleTo100 ~= true))

    -- Never interpolate the text itself: it may now be a secret string, and while
    -- SetText would accept it, print would not.
    local ok, text = pcall(Style.BuildHealthText, unit, PUF.Config:GetUnit(unit).healthText)
    if not ok then
        add("  health text: errored")
    elseif IsSecret(text) then
        add("  health text: <secret string, displayed but not readable>")
    else
        add("  health text: '%s'", text)
    end

    local frame = PUF.Core and PUF.Core.frames and PUF.Core.frames[unit]
    if frame then
        local minValue, maxValue = frame.health:GetMinMaxValues()
        local value = frame.health:GetValue()
        add("  bar: min=%s max=%s value=%s",
            IsSecret(minValue) and "<secret>" or tostring(minValue),
            IsSecret(maxValue) and "<secret>" or tostring(maxValue),
            IsSecret(value) and "<secret>" or tostring(value))

        local smooth = PUF.Config:GetUnit(unit).smoothBars ~= false
        add("  smoothing: health=%s power=%s",
            Style.DescribeBarDrive(frame.health, smooth),
            Style.DescribeBarDrive(frame.power, smooth))

        -- Where our own cast bar actually is. If this reports it anchored to the
        -- unit button, any stray bar on screen belongs to something else.
        local castBar = frame.castBar
        if castBar and castBar.frame then
            local point, relativeTo, relativePoint, xOfs, yOfs = castBar.frame:GetPoint(1)
            local relName = relativeTo and (relativeTo.GetName and relativeTo:GetName()) or "?"
            add("  castbar: enabled=%s shown=%s anchor=%s -> %s.%s (%s, %s)",
                tostring(castBar.enabled and true or false),
                tostring(castBar.frame:IsShown()),
                tostring(point), tostring(relName), tostring(relativePoint),
                tostring(xOfs), tostring(yOfs))
        end

        -- An unrecognised filter token makes AddAuraGroup fail, which shows up
        -- as an empty row with nothing else to explain it.
        for label, row in pairs({ buffs = frame.buffs, debuffs = frame.debuffs, mount = frame.mount }) do
            if row then
                add("  %s: filter='%s' enabled=%s path=%s max=%s",
                    label, tostring(row.filter), tostring(row.enabled and true or false),
                    row.usingContainer and "container" or "scan",
                    tostring(row.count))
                if not row.usingContainer and row.containerFailReason then
                    add("    scan because: %s", tostring(row.containerFailReason))
                end
            end
        end
    end

    if PUF.Core then
        add("refresh: count=%s deferredForCombat=%s inCombat=%s",
            tostring(PUF.Core.refreshCount or 0),
            tostring(PUF.Core.deferredForCombat and true or false),
            tostring(InCombatLockdown()))
        if PUF.Core.lastSetting then
            add("last setting: '%s' changed %.1fs ago",
                PUF.Core.lastSetting, GetTime() - (PUF.Core.lastSettingTime or 0))
        else
            add("last setting: none seen this session")
        end
        add("last layout error: %s", PUF.Core.lastError or "none")
        -- Events this client refused to register. Empty everywhere it has been
        -- tried; anything listed here is an update the frames will never see.
        add("skipped events: %s", PUF.Core.skippedEvents
            and table.concat(PUF.Core.skippedEvents, " ") or "none")
    end

    if PUF.Blizzard and PUF.Blizzard.status then
        local parts = {}
        for name, state in pairs(PUF.Blizzard.status) do
            parts[#parts + 1] = name .. "=" .. state
        end
        table.sort(parts)
        add("blizzard frames: %s", #parts > 0 and table.concat(parts, " ") or "not applied")
    end

    return lines
end

return Style
