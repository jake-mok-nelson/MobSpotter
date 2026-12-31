-- Luacheck config for Lua 5.1 / WoW Forever (## Interface: 16001)
std = "lua51"
max_line_length = false

ignore = {
    "212", -- unused argument (common in WoW event/hook callbacks)
}

globals = {
    "BINDING_HEADER_MOBSPOTTER",
    "MobSpotterDB",
    "SLASH_MOBSPOTTER1",
    "SLASH_MOBSPOTTER2",
    "SlashCmdList",
}

read_globals = {
    "BackdropTemplateMixin",
    "C_AddOns",
    "C_NamePlate",
    "C_Timer",
    "CreateFrame",
    "DEFAULT_CHAT_FRAME",
    "EnumerateFrames",
    "EventUtil",
    "GameTooltip",
    "GetCursorPosition",
    "GetMinimapShape",
    "GetMouseFoci",
    "GetRaidTargetIndex",
    "GetTime",
    "InCombatLockdown",
    "Minimap",
    "PlaySound",
    "ReloadUI",
    "SetRaidTargetIconTexture",
    "UIParent",
    "UISpecialFrames",
    "UnitExists",
    "UnitGUID",
    "UnitIsDead",
    "UnitIsPlayer",
    "UnitName",
    "hooksecurefunc",
    "issecretvalue",
    "strsplit",
    "strtrim",
    "tinsert",
    "wipe",
}
