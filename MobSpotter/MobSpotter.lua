local ADDON_NAME = ...

BINDING_HEADER_MOBSPOTTER = "MobSpotter"
_G["BINDING_NAME_CLICK MobSpotterButton:LeftButton"] = "Find & Mark Mob"

local DEFAULT_SOUND_ID = 8959 -- SOUNDKIT.RAID_WARNING
local DEFAULT_MARK = 8 -- Skull
local MARK_NAMES = { "Star", "Circle", "Diamond", "Triangle", "Moon", "Square", "Cross", "Skull" }
local LIST_WIDTH = 268
local ROW_HEIGHT = 24
local LIST_MAX_VISIBLE = 6

local db
local holder
local btn
local plateTargetBtn
local listFrame
local minimapBtn
local pendingMacroUpdate = false
local flashUntil = 0
local spottedGUIDs = {}
local lastTargetedGUID
local fallbackCycleIndex = 0
local lastFallbackSawTappedPlate = false

local function IsSecret(v)
  return issecretvalue ~= nil and issecretvalue(v) or false
end

local function Plain(v)
  if IsSecret(v) then return nil end
  return v
end

local function NormalizeMobName(raw)
  if type(raw) ~= "string" then return nil end
  local trimmed = raw:match("^%s*(.-)%s*$")
  if trimmed == "" then return nil end
  return trimmed
end

local function IsPartialMatch(partialMatches, name)
  return type(partialMatches) == "table" and type(name) == "string" and partialMatches[name:lower()] == true
end

local function IsNameMatch(mob, name, partialMatches)
  if type(mob) ~= "string" or mob == "" or type(name) ~= "string" or name == "" then return false end
  local mobLower = mob:lower()
  local needle = name:lower()
  return mobLower == needle or (IsPartialMatch(partialMatches, mob) and needle:find(mobLower, 1, true) ~= nil)
end

local function IsTrackedName(mobs, name, partialMatches)
  if type(mobs) ~= "table" or type(name) ~= "string" or name == "" then return false end
  for _, mob in ipairs(mobs) do
    if IsNameMatch(mob, name, partialMatches) then
      return true
    end
  end
  return false
end

local function AddMobToList(mobs, raw)
  local name = NormalizeMobName(raw)
  if not name then return false, "empty" end
  if IsTrackedName(mobs, name) then return false, "exists", name end
  table.insert(mobs, name)
  return true, "added", name
end

local function RemoveMobFromList(mobs, raw, partialMatches)
  local name = NormalizeMobName(raw)
  if not name then return false, "empty" end
  local needle = name:lower()
  for i, mob in ipairs(mobs) do
    if type(mob) == "string" and mob:lower() == needle then
      table.remove(mobs, i)
      if type(partialMatches) == "table" then partialMatches[needle] = nil end
      return true, "removed", mob
    end
  end
  return false, "missing", name
end

local function SetRaidIcon(tex, idx)
  if not tex then return end
  local mark = tonumber(idx)
  if not mark or mark < 1 or mark > 8 then mark = DEFAULT_MARK end
  tex:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcon_" .. mark)
  tex:SetTexCoord(0, 1, 0, 1)
end

local function IsTapDenied(unit)
  if not unit or not UnitIsTapDenied then return false end
  local ok, tapped = pcall(UnitIsTapDenied, unit)
  return ok and Plain(tapped) == true
end

local function BuildMarkLines(markIndex)
  local mark = markIndex or DEFAULT_MARK
  -- Use Blizzard's native /tm slash command inside the secure macro instead of SetRaidTarget().
  return {
    "/tm [@target,exists,nodead] 0",
    "/tm [@target,exists,nodead] " .. mark,
  }
end

local function BuildMacroText(mobs, markIndex, preferredIndex, partialMatches)
  if type(mobs) ~= "table" or #mobs == 0 then return "" end
  local count = #mobs
  local lines = { "/cleartarget" }
  -- Rotate so preferredIndex runs last, since the last matching target line wins.
  local startIdx = (preferredIndex and preferredIndex >= 1 and preferredIndex <= count) and ((preferredIndex % count) + 1) or 1
  for offset = 0, count - 1 do
    local idx = ((startIdx - 1 + offset) % count) + 1
    local mob = mobs[idx]
    local cmd = IsPartialMatch(partialMatches, mob) and "/target " or "/targetexact "
    lines[#lines + 1] = cmd .. mob
  end
  for _, line in ipairs(BuildMarkLines(markIndex)) do
    lines[#lines + 1] = line
  end
  return table.concat(lines, "\n")
end

local function BuildPlateMacroText(markIndex)
  local lines = { "/click MobSpotterPlateTargetButton LeftButton 0" }
  for _, line in ipairs(BuildMarkLines(markIndex)) do
    lines[#lines + 1] = line
  end
  return table.concat(lines, "\n")
end

local function GetFallbackMobs(mobs, candidates, partialMatches)
  if type(mobs) ~= "table" or #mobs == 0 then return {} end
  if type(candidates) ~= "table" or #candidates == 0 then return mobs end
  local unseen = {}
  for _, mob in ipairs(mobs) do
    local seen = false
    for _, c in ipairs(candidates) do
      if c.unit and not c.dead and IsNameMatch(mob, c.name, partialMatches) then
        seen = true
        break
      end
    end
    if not seen then
      unseen[#unseen + 1] = mob
    end
  end
  return #unseen > 0 and unseen or mobs
end

local function SelectNextMatch(mobs, candidates, lastGUID, skipTapped, partialMatches)
  local eligible = {}
  local sawTrackedPlate = false
  if type(mobs) ~= "table" or #mobs == 0 or type(candidates) ~= "table" then
    return nil, false
  end
  for _, c in ipairs(candidates) do
    if c.unit and not c.dead and IsTrackedName(mobs, c.name, partialMatches) then
      sawTrackedPlate = true
      if not (skipTapped and c.tapDenied) then
        eligible[#eligible + 1] = c
      end
    end
  end
  if #eligible == 0 then
    return nil, sawTrackedPlate
  end
  table.sort(eligible, function(a, b)
    local ka = a.guid or a.unit or ""
    local kb = b.guid or b.unit or ""
    if ka ~= kb then return ka < kb end
    return (a.unit or "") < (b.unit or "")
  end)
  if lastGUID then
    for i, c in ipairs(eligible) do
      if c.guid == lastGUID then
        return eligible[(i % #eligible) + 1], sawTrackedPlate
      end
    end
  end
  return eligible[1], sawTrackedPlate
end

local function Print(msg)
  DEFAULT_CHAT_FRAME:AddMessage("|cff4fd1c5MobSpotter:|r " .. msg)
end

local function PlayAlertSound()
  if db and db.soundEnabled and PlaySound then
    pcall(PlaySound, DEFAULT_SOUND_ID, "Master")
  end
end

local function StyleBackdrop(frame)
  if not frame.SetBackdrop then return end
  frame:SetBackdrop({
    bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true,
    tileSize = 16,
    edgeSize = 12,
    insets = { left = 3, right = 3, top = 3, bottom = 3 },
  })
  frame:SetBackdropColor(0.08, 0.1, 0.14, 0.92)
  frame:SetBackdropBorderColor(0.35, 0.75, 0.7, 0.9)
end

local RefreshListFrame

local function GetButtonLabelText(mobs)
  local count = type(mobs) == "table" and #mobs or 0
  if count == 1 then
    return mobs[1]
  end
  return string.format("Find Mob (%d)", count)
end

local function UpdateButtonVisual()
  if holder then
    holder.label:SetText(GetButtonLabelText(db and db.mobs))
    if pendingMacroUpdate then
      holder.label:SetTextColor(1, 0.78, 0.3)
    else
      holder.label:SetTextColor(1, 0.82, 0)
    end
    if db then
      SetRaidIcon(holder.icon, db.markIndex or DEFAULT_MARK)
    end
  end
  if minimapBtn and minimapBtn.icon and db then
    minimapBtn.icon:SetAlpha(db.buttonShown == false and 0.45 or 1)
  end
  if RefreshListFrame and listFrame and listFrame:IsShown() then
    RefreshListFrame()
  end
end

local function ApplyMacro(targetPlateUnit, fallbackMobs)
  if not btn then return end
  if InCombatLockdown() then
    pendingMacroUpdate = true
    UpdateButtonVisual()
    return
  end
  pendingMacroUpdate = false
  -- Scope macro attributes to LeftButton (1) so MiddleButton clicks never clear the target.
  btn:SetAttribute("type1", "macro")
  if targetPlateUnit and plateTargetBtn then
    plateTargetBtn:SetAttribute("unit", targetPlateUnit)
    btn:SetAttribute("macrotext1", BuildPlateMacroText(db.markIndex))
  else
    local list = fallbackMobs or db.mobs
    btn:SetAttribute("macrotext1", BuildMacroText(list, db.markIndex, fallbackCycleIndex > 0 and fallbackCycleIndex or nil, db.partialMatches))
  end
  UpdateButtonVisual()
end

local RefreshAllNameplates

local function AddCurrentTarget()
  local targetName = UnitExists("target") and not UnitIsPlayer("target") and Plain(UnitName("target"))
  if not targetName then
    return false, "no_target"
  end
  local ok, reason, resolved = AddMobToList(db.mobs, targetName)
  if ok then
    ApplyMacro()
    Print("Added: " .. resolved .. (InCombatLockdown() and " (queued until combat ends)" or ""))
    return true, "added", resolved
  end
  return false, reason, resolved
end

local function SetButtonShown(shown)
  if not holder then return end
  if InCombatLockdown() then
    Print("Cannot show or hide button during combat.")
    return
  end
  db.buttonShown = shown and true or false
  holder:SetShown(db.buttonShown)
  UpdateButtonVisual()
end

local function CreateCheckBox(parent, labelText, onClick)
  local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
  cb:SetSize(22, 22)
  cb.label = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  cb.label:SetPoint("LEFT", cb, "RIGHT", 2, 0)
  cb.label:SetText(labelText)
  cb:SetScript("OnClick", function(self)
    onClick(self:GetChecked() and true or false)
  end)
  return cb
end

local function PositionListFrame()
  if not listFrame then return end
  listFrame:ClearAllPoints()
  if holder and holder:IsShown() then
    local top = holder:GetTop() or 0
    local screenTop = UIParent:GetTop() or 768
    if top > screenTop * 0.55 then
      listFrame:SetPoint("TOP", holder, "BOTTOM", 0, -6)
    else
      listFrame:SetPoint("BOTTOM", holder, "TOP", 0, 6)
    end
  elseif minimapBtn then
    listFrame:SetPoint("TOPRIGHT", minimapBtn, "BOTTOMLEFT", -6, -6)
  else
    listFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
  end
end

RefreshListFrame = function()
  if not listFrame then return end
  local mobs = db and db.mobs or {}
  local count = #mobs
  local visibleRows = math.max(1, math.min(LIST_MAX_VISIBLE, count))
  local scrollHeight = visibleRows * ROW_HEIGHT
  local contentHeight = math.max(1, count) * ROW_HEIGHT

  listFrame.emptyText:SetShown(count == 0)
  listFrame.clearBtn:SetEnabled(count > 0)
  listFrame.soundCB:SetChecked(db and db.soundEnabled ~= false)
  listFrame.lockCB:SetChecked(db and db.locked == true)
  listFrame.skipTappedCB:SetChecked(db and db.skipTapped ~= false)

  for i, markBtn in ipairs(listFrame.markButtons) do
    markBtn.selected:SetShown(db and db.markIndex == i)
  end

  local scrollChild = listFrame.scrollChild
  for i, mobName in ipairs(mobs) do
    local row = listFrame.rows[i]
    if not row then
      row = CreateFrame("Frame", nil, scrollChild)
      row:SetSize(LIST_WIDTH - 24, ROW_HEIGHT - 2)
      row:SetPoint("TOPLEFT", scrollChild, "TOPLEFT", 0, -(i - 1) * ROW_HEIGHT)

      row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      row.text:SetPoint("LEFT", row, "LEFT", 0, 0)
      row.text:SetPoint("RIGHT", row, "RIGHT", -24, 0)
      row.text:SetJustifyH("LEFT")
      row.text:SetWordWrap(false)

      row.del = CreateFrame("Button", nil, row, "UIPanelCloseButton")
      row.del:SetSize(20, 20)
      row.del:SetPoint("RIGHT", row, "RIGHT", 0, 0)
      row.del:SetScript("OnClick", function(self)
        local ok, _, removed = RemoveMobFromList(db.mobs, self.mobName, db.partialMatches)
        if ok then
          ApplyMacro()
          RefreshAllNameplates()
          Print("Removed: " .. removed .. (InCombatLockdown() and " (queued until combat ends)" or ""))
        end
      end)

      row.partialBtn = CreateFrame("Button", nil, row)
      row.partialBtn:SetSize(46, 18)
      row.partialBtn:SetPoint("RIGHT", row.del, "LEFT", -2, 0)
      row.partialBtn.bg = row.partialBtn:CreateTexture(nil, "BACKGROUND")
      row.partialBtn.bg:SetAllPoints()
      local pHl = row.partialBtn:CreateTexture(nil, "HIGHLIGHT")
      pHl:SetAllPoints()
      pHl:SetColorTexture(1, 1, 1, 0.15)
      row.partialBtn.label = row.partialBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      row.partialBtn.label:SetAllPoints()
      row.partialBtn:SetScript("OnClick", function(self)
        local key = self.mobName:lower()
        if db.partialMatches[key] then
          db.partialMatches[key] = nil
        else
          db.partialMatches[key] = true
        end
        ApplyMacro()
        RefreshAllNameplates()
      end)
      row.partialBtn:SetScript("OnEnter", function(self)
        local isPartial = IsPartialMatch(db and db.partialMatches, self.mobName)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(isPartial and "Partial match: On" or "Exact match: On")
        GameTooltip:AddLine("Partial: substring match on nameplates; prefix /target fallback.", 0.85, 0.85, 0.85, true)
        GameTooltip:Show()
      end)
      row.partialBtn:SetScript("OnLeave", function()
        GameTooltip:Hide()
      end)

      row.text:ClearAllPoints()
      row.text:SetPoint("LEFT", row, "LEFT", 0, 0)
      row.text:SetPoint("RIGHT", row.partialBtn, "LEFT", -4, 0)
      listFrame.rows[i] = row
    end
    local isPartial = IsPartialMatch(db and db.partialMatches, mobName)
    row.text:SetText(mobName)
    row.del.mobName = mobName
    row.partialBtn.mobName = mobName
    row.partialBtn.label:SetText(isPartial and "Partial" or "Exact")
    if isPartial then
      row.partialBtn.bg:SetColorTexture(0.31, 0.82, 0.77, 0.35)
      row.partialBtn.label:SetTextColor(0.85, 1, 0.98)
    else
      row.partialBtn.bg:SetColorTexture(0.2, 0.22, 0.26, 0.6)
      row.partialBtn.label:SetTextColor(0.7, 0.7, 0.7)
    end
    row:Show()
  end

  for i = count + 1, #listFrame.rows do
    listFrame.rows[i]:Hide()
  end

  listFrame.scrollFrame:SetHeight(scrollHeight)
  scrollChild:SetHeight(contentHeight)
  listFrame.contentHeight = contentHeight
  local maxScroll = math.max(0, contentHeight - scrollHeight)
  local curScroll = listFrame.scrollFrame:GetVerticalScroll() or 0
  if curScroll > maxScroll then
    listFrame.scrollFrame:SetVerticalScroll(maxScroll)
  end

  listFrame.scrollHint:SetShown(count > LIST_MAX_VISIBLE)
  listFrame:SetHeight(170 + scrollHeight)
end

local function ToggleListFrame()
  if not listFrame then
    local bgTemplate = BackdropTemplateMixin and "BackdropTemplate" or nil
    listFrame = CreateFrame("Frame", "MobSpotterListFrame", UIParent, bgTemplate)
    listFrame:SetWidth(LIST_WIDTH)
    listFrame:SetFrameStrata("DIALOG")
    listFrame:SetClampedToScreen(true)
    StyleBackdrop(listFrame)
    table.insert(UISpecialFrames, "MobSpotterListFrame")

    local title = listFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    title:SetPoint("TOPLEFT", listFrame, "TOPLEFT", 10, -9)
    title:SetText("Tracked Mobs")
    title:SetTextColor(0.31, 0.82, 0.77)

    local scrollHint = listFrame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    scrollHint:SetPoint("LEFT", title, "RIGHT", 6, 0)
    scrollHint:SetText("(scroll)")
    scrollHint:Hide()
    listFrame.scrollHint = scrollHint

    local close = CreateFrame("Button", nil, listFrame, "UIPanelCloseButton")
    close:SetSize(22, 22)
    close:SetPoint("TOPRIGHT", listFrame, "TOPRIGHT", -3, -3)

    local scrollFrame = CreateFrame("ScrollFrame", nil, listFrame)
    scrollFrame:SetPoint("TOPLEFT", listFrame, "TOPLEFT", 10, -28)
    scrollFrame:SetPoint("RIGHT", listFrame, "RIGHT", -10, 0)
    scrollFrame:SetHeight(ROW_HEIGHT)
    scrollFrame:EnableMouseWheel(true)

    local scrollChild = CreateFrame("Frame", nil, scrollFrame)
    scrollChild:SetSize(LIST_WIDTH - 20, ROW_HEIGHT)
    scrollFrame:SetScrollChild(scrollChild)

    scrollFrame:SetScript("OnMouseWheel", function(self, delta)
      local cur = self:GetVerticalScroll() or 0
      local maxScroll = math.max(0, (listFrame.contentHeight or 0) - self:GetHeight())
      local nextScroll = math.max(0, math.min(maxScroll, cur - delta * ROW_HEIGHT))
      self:SetVerticalScroll(nextScroll)
    end)

    listFrame.scrollFrame = scrollFrame
    listFrame.scrollChild = scrollChild

    local emptyText = scrollFrame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    emptyText:SetPoint("TOPLEFT", scrollFrame, "TOPLEFT", 0, -4)
    emptyText:SetText("No mobs added yet.")
    listFrame.emptyText = emptyText

    local nameBox = CreateFrame("EditBox", nil, listFrame, "InputBoxTemplate")
    nameBox:SetHeight(20)
    nameBox:SetPoint("BOTTOMLEFT", listFrame, "BOTTOMLEFT", 15, 110)
    nameBox:SetPoint("RIGHT", listFrame, "RIGHT", -56, 0)
    nameBox:SetAutoFocus(false)

    local function SubmitMobName()
      local ok, reason, resolved = AddMobToList(db.mobs, nameBox:GetText())
      if ok then
        nameBox:SetText("")
        ApplyMacro()
        Print("Added: " .. resolved .. (InCombatLockdown() and " (queued until combat ends)" or ""))
      elseif reason == "exists" then
        Print("Already tracking: " .. resolved)
      else
        Print("Enter a mob name first.")
      end
      nameBox:ClearFocus()
    end

    nameBox:SetScript("OnEnterPressed", SubmitMobName)
    nameBox:SetScript("OnEscapePressed", function(self)
      self:ClearFocus()
    end)

    local addNameBtn = CreateFrame("Button", nil, listFrame, "UIPanelButtonTemplate")
    addNameBtn:SetSize(42, 20)
    addNameBtn:SetPoint("BOTTOMRIGHT", listFrame, "BOTTOMRIGHT", -10, 110)
    addNameBtn:SetText("Add")
    addNameBtn:SetScript("OnClick", SubmitMobName)

    local addBtn = CreateFrame("Button", nil, listFrame, "UIPanelButtonTemplate")
    addBtn:SetSize(76, 20)
    addBtn:SetPoint("BOTTOMLEFT", listFrame, "BOTTOMLEFT", 10, 84)
    addBtn:SetText("+ Target")
    addBtn:SetScript("OnClick", function()
      local ok, reason, resolved = AddCurrentTarget()
      if not ok then
        if reason == "exists" then
          Print("Already tracking: " .. resolved)
        else
          Print("Target a non-player mob first.")
        end
      end
    end)

    local clearBtn = CreateFrame("Button", nil, listFrame, "UIPanelButtonTemplate")
    clearBtn:SetSize(60, 20)
    clearBtn:SetPoint("LEFT", addBtn, "RIGHT", 6, 0)
    clearBtn:SetText("Clear")
    clearBtn:SetScript("OnClick", function()
      wipe(db.mobs)
      wipe(db.partialMatches)
      lastTargetedGUID = nil
      fallbackCycleIndex = 0
      ApplyMacro()
      Print("Cleared tracked mobs." .. (InCombatLockdown() and " (queued until combat ends)" or ""))
    end)
    listFrame.clearBtn = clearBtn

    listFrame.markButtons = {}
    for i = 1, 8 do
      local mb = CreateFrame("Button", nil, listFrame)
      mb:SetSize(22, 22)
      mb:SetPoint("BOTTOMLEFT", listFrame, "BOTTOMLEFT", 10 + (i - 1) * 32, 56)
      mb.selected = mb:CreateTexture(nil, "BACKGROUND")
      mb.selected:SetAllPoints()
      mb.selected:SetColorTexture(0.31, 0.82, 0.77, 0.45)
      mb.selected:Hide()
      local hl = mb:CreateTexture(nil, "HIGHLIGHT")
      hl:SetAllPoints()
      hl:SetColorTexture(1, 1, 1, 0.2)
      mb.icon = mb:CreateTexture(nil, "ARTWORK")
      mb.icon:SetPoint("TOPLEFT", 3, -3)
      mb.icon:SetPoint("BOTTOMRIGHT", -3, 3)
      SetRaidIcon(mb.icon, i)
      mb:SetScript("OnClick", function()
        db.markIndex = i
        ApplyMacro()
        if RefreshAllNameplates then RefreshAllNameplates() end
      end)
      mb:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(MARK_NAMES[i] or ("Mark " .. i))
        GameTooltip:Show()
      end)
      mb:SetScript("OnLeave", function()
        GameTooltip:Hide()
      end)
      listFrame.markButtons[i] = mb
    end

    local skipTappedCB = CreateCheckBox(listFrame, "Skip tapped mobs", function(checked)
      db.skipTapped = checked
    end)
    skipTappedCB:SetPoint("BOTTOMLEFT", listFrame, "BOTTOMLEFT", 8, 30)
    listFrame.skipTappedCB = skipTappedCB

    local soundCB = CreateCheckBox(listFrame, "Sound", function(checked)
      db.soundEnabled = checked
    end)
    soundCB:SetPoint("BOTTOMLEFT", listFrame, "BOTTOMLEFT", 8, 8)
    listFrame.soundCB = soundCB

    local lockCB = CreateCheckBox(listFrame, "Lock button", function(checked)
      db.locked = checked
    end)
    lockCB:SetPoint("LEFT", soundCB.label, "RIGHT", 14, 0)
    listFrame.lockCB = lockCB

    listFrame.rows = {}
    listFrame:Hide()
  end

  if listFrame:IsShown() then
    listFrame:Hide()
  else
    PositionListFrame()
    RefreshListFrame()
    listFrame:Show()
  end
end

local function GetPlateUnit(plate)
  if not plate then return nil end
  return plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
end

local function HasRaidMark(unit)
  local idx = GetRaidTargetIndex(unit)
  return IsSecret(idx) or idx ~= nil
end

local function EnsurePlateIcon(plate)
  if plate.mobSpotterIcon then return plate.mobSpotterIcon end
  local f = CreateFrame("Frame", nil, plate)
  f:SetSize(26, 26)
  f:SetPoint("BOTTOM", plate, "TOP", 0, 4)
  f:SetFrameLevel(plate:GetFrameLevel() + 10)
  local bg = f:CreateTexture(nil, "BACKGROUND")
  bg:SetPoint("TOPLEFT", -2, 2)
  bg:SetPoint("BOTTOMRIGHT", 2, -2)
  bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  bg:SetVertexColor(0, 0, 0, 0.7)
  local tex = f:CreateTexture(nil, "OVERLAY")
  tex:SetAllPoints(f)
  f.tex = tex
  f:Hide()
  plate.mobSpotterIcon = f
  return f
end

local function RefreshPlate(plate, unit)
  if not plate then return end
  unit = unit or GetPlateUnit(plate)
  local show = false
  if unit and UnitExists(unit) and not UnitIsDead(unit) then
    local guid = Plain(UnitGUID(unit))
    if guid and spottedGUIDs[guid] and not HasRaidMark(unit) then
      show = true
    end
  end
  if show then
    local f = EnsurePlateIcon(plate)
    SetRaidIcon(f.tex, db.markIndex or DEFAULT_MARK)
    f:Show()
  elseif plate.mobSpotterIcon then
    plate.mobSpotterIcon:Hide()
  end
end

RefreshAllNameplates = function()
  if not (C_NamePlate and C_NamePlate.GetNamePlates) then return end
  for _, plate in ipairs(C_NamePlate.GetNamePlates() or {}) do
    RefreshPlate(plate, nil)
  end
end

local function CollectNameplateCandidates()
  local candidates = {}
  if not (C_NamePlate and C_NamePlate.GetNamePlates) then return candidates end
  for _, plate in ipairs(C_NamePlate.GetNamePlates() or {}) do
    local unit = GetPlateUnit(plate)
    if unit and UnitExists(unit) then
      candidates[#candidates + 1] = {
        unit = unit,
        guid = Plain(UnitGUID(unit)),
        name = Plain(UnitName(unit)),
        dead = Plain(UnitIsDead(unit)) == true,
        tapDenied = IsTapDenied(unit),
      }
    end
  end
  return candidates
end

local function SavePosition(frame)
  local point, _, relPoint, x, y = frame:GetPoint(1)
  if point then
    db.point = { point, relPoint, x, y }
  end
end

local function RestorePosition(frame)
  frame:ClearAllPoints()
  if type(db.point) == "table" and db.point[1] then
    frame:SetPoint(db.point[1], UIParent, db.point[2] or "CENTER", db.point[3] or 0, db.point[4] or 0)
  else
    frame:SetPoint("CENTER", UIParent, "CENTER", 0, -160)
  end
end

local function CreateSpotterButton()
  local bgTemplate = BackdropTemplateMixin and "BackdropTemplate" or nil
  holder = CreateFrame("Frame", "MobSpotterFrame", UIParent, bgTemplate)
  holder:SetSize(136, 30)
  holder:SetMovable(true)
  holder:SetClampedToScreen(true)

  StyleBackdrop(holder)

  local icon = holder:CreateTexture(nil, "ARTWORK")
  icon:SetSize(18, 18)
  icon:SetPoint("LEFT", holder, "LEFT", 7, 0)
  holder.icon = icon

  local label = holder:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  label:SetPoint("LEFT", icon, "RIGHT", 6, 0)
  label:SetPoint("RIGHT", holder, "RIGHT", -6, 0)
  label:SetJustifyH("LEFT")
  label:SetWordWrap(false)
  holder.label = label

  holder:SetScript("OnUpdate", function(self)
    if flashUntil > 0 and self.SetBackdropBorderColor then
      if GetTime() < flashUntil then
        self:SetBackdropBorderColor(0.35, 1.0, 0.55, 1)
      else
        flashUntil = 0
        self:SetBackdropBorderColor(0.35, 0.75, 0.7, 0.9)
      end
    end
  end)

  -- Keep SecureActionButtonTemplate pure without BackdropTemplate or SetMovable to avoid UI taint.
  plateTargetBtn = CreateFrame("Button", "MobSpotterPlateTargetButton", UIParent, "SecureActionButtonTemplate")
  plateTargetBtn:SetSize(1, 1)
  plateTargetBtn:Hide()
  plateTargetBtn:RegisterForClicks("LeftButtonUp")
  plateTargetBtn:SetAttribute("useOnKeyDown", false)
  plateTargetBtn:SetAttribute("type", "target")

  btn = CreateFrame("Button", "MobSpotterButton", holder, "SecureActionButtonTemplate")
  btn:SetAllPoints(holder)
  btn:SetAttribute("useOnKeyDown", false)
  btn:RegisterForClicks("LeftButtonUp", "LeftButtonDown", "MiddleButtonUp")
  btn:RegisterForDrag("RightButton")

  local hl = btn:CreateTexture(nil, "HIGHLIGHT")
  hl:SetAllPoints()
  hl:SetColorTexture(0.35, 0.75, 0.7, 0.15)

  btn:HookScript("OnMouseDown", function(_, mouseButton)
    if mouseButton == "LeftButton" or mouseButton == "MiddleButton" then
      icon:SetPoint("LEFT", holder, "LEFT", 8, -1)
    end
  end)
  btn:HookScript("OnMouseUp", function()
    icon:SetPoint("LEFT", holder, "LEFT", 7, 0)
  end)

  btn:HookScript("OnDragStart", function()
    if not db.locked and not InCombatLockdown() then holder:StartMoving() end
  end)
  btn:HookScript("OnDragStop", function()
    holder:StopMovingOrSizing()
    SavePosition(holder)
  end)

  btn:HookScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("MobSpotter", 0.31, 0.82, 0.77)
    GameTooltip:AddLine("Left-Click: Find & mark tracked mob", 1, 1, 1)
    GameTooltip:AddLine("Middle-Click: Add target / Tracked list", 1, 1, 1)
    GameTooltip:AddLine(db.locked and "Right-Drag: Move button (Locked)" or "Right-Drag: Move button", 0.8, 0.8, 0.8)
    GameTooltip:AddLine(" ", 1, 1, 1)
    local count = #db.mobs
    if count == 0 then
      GameTooltip:AddLine("Tracking: (none)", 0.65, 0.65, 0.65)
    else
      local preview = {}
      for i = 1, math.min(5, count) do
        preview[i] = db.mobs[i]
      end
      local suffix = count > 5 and string.format(" (+%d more)", count - 5) or ""
      GameTooltip:AddLine("Tracking: " .. table.concat(preview, ", ") .. suffix, 0.9, 0.9, 0.9, true)
    end
    local markName = MARK_NAMES[db.markIndex] or tostring(db.markIndex)
    GameTooltip:AddLine(string.format("Mark: %s | Sound: %s", markName, db.soundEnabled and "On" or "Off"), 0.8, 0.8, 0.8)
    if pendingMacroUpdate then
      GameTooltip:AddLine("Macro update queued until combat ends", 1, 0.78, 0.3)
    end
    GameTooltip:Show()
  end)
  btn:HookScript("OnLeave", function()
    GameTooltip:Hide()
  end)

  btn:HookScript("PreClick", function(_, mouseButton, down)
    if down or mouseButton ~= "LeftButton" then return end
    lastFallbackSawTappedPlate = false
    if InCombatLockdown() or #db.mobs == 0 then return end
    local skipTapped = db.skipTapped ~= false
    local candidates = CollectNameplateCandidates()
    local chosen, sawTrackedPlate = SelectNextMatch(db.mobs, candidates, lastTargetedGUID, skipTapped, db.partialMatches)
    if chosen then
      lastTargetedGUID = chosen.guid
      ApplyMacro(chosen.unit)
    else
      -- Don't suppress /targetexact when only tapped nameplates are visible; untagged mobs may be off-nameplate.
      local fallbackMobs = (sawTrackedPlate and skipTapped) and GetFallbackMobs(db.mobs, candidates, db.partialMatches) or db.mobs
      lastFallbackSawTappedPlate = sawTrackedPlate and skipTapped
      fallbackCycleIndex = (fallbackCycleIndex % #fallbackMobs) + 1
      ApplyMacro(nil, fallbackMobs)
    end
  end)

  btn:HookScript("PostClick", function(_, mouseButton, down)
    if down then return end
    if mouseButton == "MiddleButton" then
      local ok, reason = AddCurrentTarget()
      if not ok and reason ~= "added" then
        ToggleListFrame()
      end
      return
    end
    if mouseButton ~= "LeftButton" then return end
    if #db.mobs == 0 then
      Print("No mobs configured. Middle-click with a mob targeted or use /ms add <name>.")
      return
    end
    if not UnitExists("target") or UnitIsDead("target") then return end

    local rawName = UnitName("target")
    if not IsSecret(rawName) and not IsTrackedName(db.mobs, rawName, db.partialMatches) then return end

    if db.skipTapped ~= false and IsTapDenied("target") then
      if lastFallbackSawTappedPlate then
        Print("Visible tracked mobs are tapped and the closest match is tapped.")
      else
        Print("Target is already tapped (enable enemy nameplates to auto-skip).")
      end
      return
    end

    flashUntil = GetTime() + 0.6
    PlayAlertSound()

    local guid = Plain(UnitGUID("target"))
    if guid then
      lastTargetedGUID = guid
      spottedGUIDs[guid] = true
    end
    RefreshAllNameplates()
  end)

  RestorePosition(holder)
  holder:SetShown(db.buttonShown ~= false)
  ApplyMacro()
end

local function UpdateMinimapPosition()
  if not minimapBtn or not Minimap then return end
  local rad = math.rad(db.minimapAngle or 225)
  local x, y = math.cos(rad), math.sin(rad)
  if GetMinimapShape and GetMinimapShape() == "SQUARE" then
    local m = math.max(math.abs(x), math.abs(y))
    x, y = x / m, y / m
  end
  minimapBtn:ClearAllPoints()
  minimapBtn:SetPoint("CENTER", Minimap, "CENTER", x * (Minimap:GetWidth() / 2 + 5), y * (Minimap:GetHeight() / 2 + 5))
end

local function CreateMinimapButton()
  if not Minimap or minimapBtn then return end
  minimapBtn = CreateFrame("Button", "MobSpotterMinimapButton", Minimap)
  minimapBtn:SetSize(31, 31)
  minimapBtn:SetFrameStrata("MEDIUM")
  minimapBtn:SetFrameLevel(8)
  minimapBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  minimapBtn:RegisterForDrag("LeftButton")
  minimapBtn:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

  local bg = minimapBtn:CreateTexture(nil, "BACKGROUND")
  bg:SetSize(20, 20)
  bg:SetPoint("TOPLEFT", 7, -5)
  bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")

  local icon = minimapBtn:CreateTexture(nil, "ARTWORK")
  icon:SetSize(20, 20)
  icon:SetPoint("TOPLEFT", 6, -5)
  icon:SetTexture("Interface\\AddOns\\MobSpotter\\MinimapIcon")
  minimapBtn.icon = icon

  local border = minimapBtn:CreateTexture(nil, "OVERLAY")
  border:SetSize(53, 53)
  border:SetPoint("TOPLEFT")
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

  minimapBtn:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
      local mx, my = Minimap:GetCenter()
      local scale = Minimap:GetEffectiveScale()
      local cx, cy = GetCursorPosition()
      db.minimapAngle = math.floor(math.deg(math.atan2(cy / scale - my, cx / scale - mx)) + 0.5) % 360
      UpdateMinimapPosition()
    end)
  end)
  minimapBtn:SetScript("OnDragStop", function(self)
    self:SetScript("OnUpdate", nil)
  end)
  minimapBtn:SetScript("OnClick", function(_, mouseButton)
    if mouseButton == "RightButton" then
      ToggleListFrame()
    else
      SetButtonShown(db.buttonShown == false)
    end
  end)
  minimapBtn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("MobSpotter", 0.31, 0.82, 0.77)
    GameTooltip:AddLine(db.buttonShown == false and "Left-Click: Show button" or "Left-Click: Hide button", 1, 1, 1)
    GameTooltip:AddLine("Right-Click: Tracked Mobs", 1, 1, 1)
    GameTooltip:AddLine("Drag: Move minimap icon", 0.8, 0.8, 0.8)
    GameTooltip:Show()
  end)
  minimapBtn:SetScript("OnLeave", function()
    GameTooltip:Hide()
  end)

  UpdateMinimapPosition()
  UpdateButtonVisual()
end

local function RunSelfTest()
  assert(NormalizeMobName("  Broken Tooth  ") == "Broken Tooth", "trim failed")
  assert(NormalizeMobName("   ") == nil, "blank should return nil")

  local list = {}
  local ok1 = AddMobToList(list, "Broken Tooth")
  local ok2, reason2 = AddMobToList(list, "broken tooth")
  assert(ok1 and not ok2 and reason2 == "exists", "duplicate check failed")
  assert(IsTrackedName(list, "BROKEN TOOTH"), "case-insensitive match failed")
  assert(
    BuildMacroText(list, 8) == "/cleartarget\n/targetexact Broken Tooth\n/tm [@target,exists,nodead] 0\n/tm [@target,exists,nodead] 8",
    "macro build failed"
  )

  local ok3 = RemoveMobFromList(list, "broken tooth")
  assert(ok3 and #list == 0 and BuildMacroText(list, 8) == "", "remove/empty macro failed")
  assert(GetButtonLabelText({}) == "Find Mob (0)", "empty label failed")
  assert(GetButtonLabelText({ "Broken Tooth" }) == "Broken Tooth", "single mob label failed")
  assert(GetButtonLabelText({ "A", "B" }) == "Find Mob (2)", "multi mob label failed")

  local multi = { "Alpha", "Beta" }
  assert(
    BuildMacroText(multi, 8, 1) == "/cleartarget\n/targetexact Beta\n/targetexact Alpha\n/tm [@target,exists,nodead] 0\n/tm [@target,exists,nodead] 8",
    "rotated macro preferred=1 failed"
  )
  assert(
    BuildMacroText(multi, 8, 2) == "/cleartarget\n/targetexact Alpha\n/targetexact Beta\n/tm [@target,exists,nodead] 0\n/tm [@target,exists,nodead] 8",
    "rotated macro preferred=2 failed"
  )
  assert(
    BuildPlateMacroText(5) == "/click MobSpotterPlateTargetButton LeftButton 0\n/tm [@target,exists,nodead] 0\n/tm [@target,exists,nodead] 5",
    "plate macro build failed"
  )

  local plates = {
    { unit = "nameplate2", guid = "g2", name = "Alpha", dead = false, tapDenied = false },
    { unit = "nameplate1", guid = "g1", name = "Alpha", dead = false, tapDenied = true },
    { unit = "nameplate3", guid = "g3", name = "Beta", dead = false, tapDenied = false },
    { unit = "nameplate4", guid = "g4", name = "Alpha", dead = true, tapDenied = false },
  }
  local c1, saw1 = SelectNextMatch(multi, plates, nil, true)
  assert(saw1 and c1 and c1.guid == "g2", "should skip tapped and pick first untagged")
  local c2 = SelectNextMatch(multi, plates, c1.guid, true)
  assert(c2 and c2.guid == "g3", "should cycle to next match")
  local c3 = SelectNextMatch(multi, plates, c2.guid, true)
  assert(c3 and c3.guid == "g2", "should wrap around to first untagged")
  local cAll = SelectNextMatch(multi, plates, nil, false)
  assert(cAll and cAll.guid == "g1", "should include tapped when skipTapped is false")
  local tappedOnly = { { unit = "nameplate1", guid = "g1", name = "Alpha", dead = false, tapDenied = true } }
  local cNone, sawTapped = SelectNextMatch(multi, tappedOnly, nil, true)
  assert(cNone == nil and sawTapped == true, "should report sawTrackedPlate when all matches are tapped")
  local fbUnseen = GetFallbackMobs(multi, tappedOnly)
  assert(#fbUnseen == 1 and fbUnseen[1] == "Beta", "fallback should prefer unseen tracked mobs over tapped-plate names")
  local fbAll = GetFallbackMobs({ "Alpha" }, tappedOnly)
  assert(#fbAll == 1 and fbAll[1] == "Alpha", "fallback should still search single tracked mob off-nameplate")
  local fbPart = GetFallbackMobs({ "Alpha", "Beta" }, { { unit = "nameplate2", guid = "g2", name = "Elder Alpha", dead = false, tapDenied = true } }, { alpha = true })
  assert(#fbPart == 1 and fbPart[1] == "Beta", "fallback should exclude partial-matched tapped-plate names")

  local partial = { beta = true }
  assert(not IsTrackedName(multi, "Elder Alpha Wolf", partial), "exact mob should not partial-match")
  assert(IsTrackedName(multi, "Elder Beta Wolf", partial), "partial mob should match substring")
  assert(
    BuildMacroText(multi, 8, nil, partial) == "/cleartarget\n/targetexact Alpha\n/target Beta\n/tm [@target,exists,nodead] 0\n/tm [@target,exists,nodead] 8",
    "partial macro should emit /target"
  )
  local cPart = SelectNextMatch(multi, { { unit = "nameplate5", guid = "g5", name = "Young Beta", dead = false, tapDenied = false } }, nil, true, partial)
  assert(cPart and cPart.guid == "g5", "partial should match nameplate substring")
  assert(RemoveMobFromList(multi, "beta", partial) and not IsPartialMatch(partial, "Beta"), "remove should clear partial flag")
end

local function HandleSlash(msg)
  local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
  cmd = cmd:lower()

  if cmd == "add" then
    local name = NormalizeMobName(rest) or (UnitExists("target") and Plain(UnitName("target")))
    local ok, reason, resolved = AddMobToList(db.mobs, name)
    if ok then
      ApplyMacro()
      Print("Added: " .. resolved .. (InCombatLockdown() and " (queued until combat ends)" or ""))
    elseif reason == "exists" then
      Print("Already tracking: " .. resolved)
    else
      Print("Usage: /ms add <Mob Name> (or target a mob and type /ms add)")
    end
  elseif cmd == "remove" or cmd == "del" then
    local name = NormalizeMobName(rest) or (UnitExists("target") and Plain(UnitName("target")))
    local ok, reason, resolved = RemoveMobFromList(db.mobs, name, db.partialMatches)
    if ok then
      ApplyMacro()
      Print("Removed: " .. resolved .. (InCombatLockdown() and " (queued until combat ends)" or ""))
    elseif reason == "missing" then
      Print("Not in list: " .. resolved)
    else
      Print("Usage: /ms remove <Mob Name> (or target a mob and type /ms remove)")
    end
  elseif cmd == "list" then
    if #db.mobs == 0 then
      Print("Tracked mobs: (none)")
    else
      local display = {}
      for i, mob in ipairs(db.mobs) do
        display[i] = IsPartialMatch(db.partialMatches, mob) and (mob .. " (partial)") or mob
      end
      Print("Tracked mobs: " .. table.concat(display, ", "))
    end
    Print(string.format("Mark: %d | Sound: %s", db.markIndex, db.soundEnabled and "on" or "off"))
  elseif cmd == "clear" then
    wipe(db.mobs)
    wipe(db.partialMatches)
    ApplyMacro()
    Print("Cleared tracked mobs.")
  elseif cmd == "mark" then
    local idx = tonumber(rest)
    if idx and idx >= 1 and idx <= 8 and idx == math.floor(idx) then
      db.markIndex = idx
      ApplyMacro()
      RefreshAllNameplates()
      Print("Raid mark set to " .. idx .. (InCombatLockdown() and " (queued until combat ends)" or ""))
    else
      Print("Usage: /ms mark <1-8> (1=Star, 2=Circle, 3=Diamond, 4=Triangle, 5=Moon, 6=Square, 7=Cross, 8=Skull)")
    end
  elseif cmd == "tapped" or cmd == "skiptapped" then
    local arg = rest:lower()
    if arg == "on" then
      db.skipTapped = true
    elseif arg == "off" then
      db.skipTapped = false
    else
      db.skipTapped = db.skipTapped == false
    end
    UpdateButtonVisual()
    Print("Skip tapped mobs " .. (db.skipTapped and "enabled" or "disabled"))
  elseif cmd == "sound" then
    local arg = rest:lower()
    if arg == "on" then
      db.soundEnabled = true
    elseif arg == "off" then
      db.soundEnabled = false
    else
      db.soundEnabled = not db.soundEnabled
    end
    UpdateButtonVisual()
    Print("Sound " .. (db.soundEnabled and "enabled" or "disabled"))
  elseif cmd == "reset" then
    db.point = nil
    if holder then RestorePosition(holder) end
    if not InCombatLockdown() then SetButtonShown(true) end
    Print("Button position reset.")
  elseif cmd == "test" then
    RunSelfTest()
    PlayAlertSound()
    Print("Self-test passed.")
  else
    Print("Commands: /ms add [name] | /ms remove [name] | /ms list | /ms clear | /ms mark <1-8> | /ms tapped [on|off] | /ms sound [on|off] | /ms reset | /ms test")
  end
end

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:RegisterEvent("NAME_PLATE_UNIT_ADDED")
events:RegisterEvent("NAME_PLATE_UNIT_REMOVED")
events:RegisterEvent("RAID_TARGET_UPDATE")

events:SetScript("OnEvent", function(_, event, arg1)
  if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
    MobSpotterDB = MobSpotterDB or {}
    db = MobSpotterDB
    if type(db.mobs) ~= "table" then db.mobs = {} end
    if type(db.partialMatches) ~= "table" then db.partialMatches = {} end
    if type(db.markIndex) ~= "number" or db.markIndex < 1 or db.markIndex > 8 then db.markIndex = DEFAULT_MARK end
    if db.soundEnabled == nil then db.soundEnabled = true end
    if db.skipTapped == nil then db.skipTapped = true end
    if db.locked == nil then db.locked = false end
    if db.buttonShown == nil then db.buttonShown = true end
    if type(db.minimapAngle) ~= "number" then db.minimapAngle = 225 end

    CreateSpotterButton()
    CreateMinimapButton()
    SLASH_MOBSPOTTER1 = "/ms"
    SLASH_MOBSPOTTER2 = "/mobspotter"
    SlashCmdList.MOBSPOTTER = HandleSlash
    events:UnregisterEvent("ADDON_LOADED")
  elseif event == "PLAYER_REGEN_ENABLED" then
    if pendingMacroUpdate then ApplyMacro() end
  elseif event == "NAME_PLATE_UNIT_ADDED" then
    if C_NamePlate and C_NamePlate.GetNamePlateForUnit then
      RefreshPlate(C_NamePlate.GetNamePlateForUnit(arg1), arg1)
    end
  elseif event == "NAME_PLATE_UNIT_REMOVED" then
    if C_NamePlate and C_NamePlate.GetNamePlateForUnit then
      local plate = C_NamePlate.GetNamePlateForUnit(arg1)
      if plate and plate.mobSpotterIcon then plate.mobSpotterIcon:Hide() end
    end
  elseif event == "RAID_TARGET_UPDATE" then
    RefreshAllNameplates()
  end
end)
