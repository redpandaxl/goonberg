-- Goonberg Terminal: the Lab tab's Quant views: Flips, Arbitrage, and Cheap / Rich by
-- z-score. They sit in the Lab's strategy dropdown and take over its table; the numbers
-- are Quant.lua's (the same maths as the web app's), worked out a few items a frame and
-- kept until the market has a newer scan.
---@type string, GoonbergTerminal
local _, FI = ...
---@class GT.QuantView
local V = {}
FI.QuantView = V
local W = FI.Widgets
local C = FI.colors
local Q = FI.Quant

local ROWS, ROW_H = 40, 30
-- the Lab tab's strategies that are one of these
local KIND = { flips = "flips", arb = "arb", cheap = "quant", rich = "quant" }
V.KIND = KIND

local GOLD = { Any = 0, ["1g"] = 1, ["10g"] = 10, ["50g"] = 50, ["100g"] = 100, ["500g"] = 500, ["1000g"] = 1000 }
local GOLD_PICK = { "Any", "1g", "10g", "50g", "100g", "500g", "1000g" }
local DAYS_PICK = { "Any", "3", "5", "7", "8" }
local LISTED_PICK = { "Any", "5", "20", "100", "500" }
V.pick = { gold = "10g", days = "3", listed = "Any" }
V.noHalfLife = false

local function setColor(fs, c) fs:SetTextColor(c[1], c[2], c[3]) end
local function pctText(v) return v and ("%+.0f%%"):format(v * 100) or "-" end
local function perDay(n)
  if not n then return "-" end
  if n < 10 then return (("%.1f"):format(n):gsub("%.0$", "")) end
  return FI.Number(n)
end
local function where(which) return which == "home" and "Horde" or "Neutral" end

-- columns: key, label, w (width), money (copper, aligned) or text(x), color(x), and what a sort uses
local FLIPS = {
  { key = "goldDay", label = "Gold/day", w = 100, money = true },
  { key = "margin", label = "Margin", w = 70, text = function(x) return pctText(x.margin) end,
    color = function(x) return FI.ChangeColor(x.margin * 100) end },
  { key = "buy", label = "Buy", w = 92, money = true },
  { key = "sell", label = "Sell", w = 92, money = true },
  { key = "soldPerDay", label = "Sold/day", w = 76, text = function(x) return perDay(x.soldPerDay) end },
  { key = "listed", label = "Listed", w = 66, text = function(x) return FI.Number(x.listed) end },
  { key = "days", label = "Days", w = 50, text = function(x) return tostring(x.days) end,
    color = function(x) return x.days < 3 and C.down or C.soft end },
}
local ARB = {
  { key = "route", label = "Route", w = 128, text = function(x) return where(x.buyAt) .. " > " .. where(x.sellAt) end,
    color = function() return C.soft end, sort = function(x) return x.buyAt == "home" and 1 or 2 end },
  { key = "buy", label = "Buy", w = 92, money = true },
  { key = "sell", label = "Sell", w = 92, money = true },
  { key = "profit", label = "Profit", w = 92, money = true, sign = true },
  { key = "margin", label = "Margin", w = 70, text = function(x) return pctText(x.margin) end,
    color = function(x) return FI.ChangeColor(x.margin * 100) end },
  { key = "qty", label = "Qty", w = 60, text = function(x) return FI.Number(x.qty or 0) end },
  { key = "soldPerDay", label = "Sold/day", w = 76, text = function(x) return perDay(x.soldPerDay) end },
}
local QUANT = {
  { key = "current", label = "Now", w = 92, money = true },
  { key = "mean", label = "30d mean", w = 92, money = true },
  { key = "z", label = "z", w = 64, text = function(x) return ("%+.2f"):format(x.z) end,
    color = function(x) return x.z < 0 and C.up or C.down end },
  { key = "halfLife", label = "Half-life", w = 84, text = function(x)
      return x.halfLife and (x.halfLife < 100 and ("%.1f d"):format(x.halfLife) or (FI.Number(x.halfLife) .. " d")) or "-"
    end },
  { key = "gain", label = "Net gain", w = 96, money = true, sign = true },
  { key = "days", label = "Days", w = 50, text = function(x) return tostring(x.days) end },
}
local COLS = { flips = FLIPS, arb = ARB, quant = QUANT }

-- right edges from the right: the name takes what's left of the row
local NAME_RIGHT = {}
for kind, cols in pairs(COLS) do
  local r = -16
  for i = #cols, 1, -1 do cols[i].r = r; r = r - cols[i].w end
  NAME_RIGHT[kind] = r - 6
end

local function makeRow(kind)
  local cols, nameRight = COLS[kind], NAME_RIGHT[kind]
  return function(parent)
    local r = CreateFrame("Button", nil, parent)
    r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    local line = W.Tex(r, C.border, 0.6, "BORDER")
    line:SetPoint("BOTTOMLEFT"); line:SetPoint("BOTTOMRIGHT"); line:SetHeight(1)
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(20, 20)
    r.icon:SetPoint("LEFT", 12, 0)
    r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    r.name = W.Text(r, 12, C.text)
    r.name:SetPoint("LEFT", r.icon, "RIGHT", 8, 0)
    r.name:SetPoint("RIGHT", r, "RIGHT", nameRight, 0)
    r.cells = {}
    for _, col in ipairs(cols) do
      if col.money then
        r.cells[col.key] = W.MoneyCell(r, col.r, col.column)
      else
        local fs = W.Text(r, W.SIZE.cell, C.text, true)
        fs:SetPoint("RIGHT", r, "RIGHT", col.r, 0)
        fs:SetJustifyH("RIGHT")
        r.cells[col.key] = fs
      end
    end
    r:SetScript("OnEnter", function(self)
      local x = self.row
      if not x then return end
      GameTooltip:SetOwner(self, "ANCHOR_CURSOR_RIGHT")
      GameTooltip:SetItemByID(x.id)
      GameTooltip:AddLine(" ")
      V:Tip(kind, x)
      GameTooltip:AddLine(FI.Tr("|cff9e998fClick: profile. Right-click: chart. Shift-click: link.|r"))
      GameTooltip:Show()
    end)
    r:SetScript("OnLeave", GameTooltip_Hide)
    r:SetScript("OnClick", function(self, button)
      local x = self.row
      if not x then return end
      if IsModifiedClick("CHATLINK") then
        local link = FI:ItemLink(x.id)
        if link then ChatEdit_InsertLink(link) end
      else
        FI.ChartTab.view = button == "RightButton" and "Chart" or "Profile"
        FI.UI:ShowItem(x.id)
      end
    end)
    return r
  end
end

local function updateRow(kind)
  local cols = COLS[kind]
  return function(r, i)
    local x = V.panels[kind].rows[i]
    r.row = x
    r.icon:SetTexture(FI:ItemIcon(x.id))
    r.name:SetText(FI.Tr(x.name))
    r.name:SetTextColor(FI:ItemQualityColor(x.id))
    for _, col in ipairs(cols) do
      local cell = r.cells[col.key]
      if col.money then
        cell:SetMoney(x[col.key], col.sign)
        local v = x[col.key]
        setColor(cell, col.sign and v and (v > 0 and C.up or C.down) or C.text)
      else
        cell:SetText(FI.Tr(col.text(x)))
        setColor(cell, col.color and col.color(x) or C.text)
      end
    end
  end
end

-- one line of what a row means, under the item's tooltip
function V:Tip(kind, x)
  local m = C.soft
  local cut = kind == "arb" and FI:CutText(x.sellAt) or FI:CutText()
  local function line(label, value) GameTooltip:AddDoubleLine(FI.Tr(label), FI.Tr(value), m[1], m[2], m[3], 1, 1, 1) end
  if kind == "flips" then
    line("Buy at the lowest now", FI.Coins(x.buy))
    line("Sell at the week's median", FI.Coins(x.sell))
    line(("Profit each, after the %s AH cut"):format(cut), FI.Coins(x.profit))
    line("Sold a day (est.)", perDay(x.soldPerDay))
    GameTooltip:AddLine(FI.Tr(("|cff9e998fGold a day = profit each x sold a day x %d%%: one player's share of a day's sales. An upper bound: cancelled and expired listings count as sold.|r")
      :format(FI.Lab.SHARE * 100)), 1, 1, 1, true)
  elseif kind == "arb" then
    line(("Buy at the lowest in %s"):format(where(x.buyAt)), FI.Coins(x.buy))
    line(("Sell at the market price in %s"):format(where(x.sellAt)), FI.Coins(x.sell))
    line(("Profit each, after the %s AH cut"):format(cut), FI.Coins(x.profit))
    line("Listed at the buy side", FI.Number(x.qty or 0))
    GameTooltip:AddLine(FI.Tr("|cff9e998fThe two auction houses are separate markets: carry it over yourself. Ranked by profit x the units that could be bought and sold in a day.|r"), 1, 1, 1, true)
  else
    line("z-score (30 days)", ("%+.2f"):format(x.z))
    line("Half-life", x.halfLife and ("%.1f days"):format(x.halfLife) or "not reverting")
    line(("If it returns to its 30-day mean, after the %s cut"):format(cut), x.gain and FI.Coins(x.gain) or "-")
    GameTooltip:AddLine(FI.Tr("|cff9e998fz: how many standard deviations the price is from its 30-day average (under 0: cheaper than usual). Half-life: how many days it has typically taken to close half the gap to its usual level.|r"), 1, 1, 1, true)
  end
end

V.panels = {}
-- the table for one kind of view, built when first shown
local function panel(tab, kind)
  local p = V.panels[kind]
  if p then return p end
  p = { kind = kind, rows = {}, sortState = kind == "flips" and { sort = "goldDay", dir = -1 }
    or kind == "arb" and { sort = "score", dir = -1 } or { sort = "z", dir = 1 } }
  V.panels[kind] = p
  local box = W.Box(tab, C.panel, C.border)
  box:SetPoint("TOPLEFT", 16, -54)
  box:SetPoint("BOTTOMRIGHT", -16, 16)
  p.box = box
  local cols = { { key = "name", label = "Item", x = 12, dir = 1 } }
  for _, col in ipairs(COLS[kind]) do
    cols[#cols + 1] = { key = col.key, label = col.label, r = col.r, dir = -1 }
    if col.money then col.column = col.column or W.MoneyColumn() end
  end
  local head = W.TableHeader(box, 30)
  p.headers = W.SortHeaders(head, cols, p.sortState, function() V:Refresh() end)
  local holder = CreateFrame("Frame", nil, box)
  holder:SetPoint("TOPLEFT", head, "BOTTOMLEFT")
  holder:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -1, 26)
  p.list = W.List(holder, ROWS, ROW_H, makeRow(kind), updateRow(kind))
  p.list:SetAllPoints(holder)
  p.empty = W.Text(box, 13, C.muted)
  p.empty:SetPoint("CENTER", holder, "CENTER")
  p.empty:SetJustifyH("CENTER")
  p.empty:SetWidth(600)
  p.empty:SetWordWrap(true)
  p.footer = W.Text(box, 10, C.muted)
  p.footer:SetPoint("BOTTOMLEFT", 12, 8)
  p.footer:SetPoint("RIGHT", -12, 0)
  p.box:Hide()
  return p
end

---The controls (after the Lab's strategy dropdown), made once.
function V:Build(T)
  if self.ctl then return end
  local tab, anchor = T.frame, T.stratChoice
  local function pick(key)
    return function(v) V.pick[key] = v; V:Refresh() end
  end
  local gold = W.Dropdown(tab, GOLD_PICK, pick("gold"), 90, "Min gold/day")
  gold:SetPoint("LEFT", anchor, "RIGHT", 16, 0)
  local days = W.Dropdown(tab, DAYS_PICK, pick("days"), 70, "Min days")
  days:SetPoint("LEFT", gold, "RIGHT", 12, 0)
  local listed = W.Dropdown(tab, LISTED_PICK, pick("listed"), 70, "Min listed")
  listed:SetPoint("LEFT", days, "RIGHT", 12, 0)
  local nohl = W.Toggle(tab, "Show items with no half-life", function(on) V.noHalfLife = on; V:Refresh() end)
  nohl:SetPoint("LEFT", anchor, "RIGHT", 16, 0)
  self.ctl = { flips = { gold, days, listed }, quant = { nohl } }
  self.gold, self.days, self.listed, self.nohl = gold, days, listed, nohl
end

function V:Hide()
  for _, p in pairs(self.panels) do p.box:Hide() end
  for _, list in pairs(self.ctl or {}) do for _, c in ipairs(list) do c:Hide() end end
end

local function filter()
  local p = V.pick
  return { minGold = GOLD[p.gold] ~= 0 and GOLD[p.gold] * 10000 or nil, minDays = tonumber(p.days), minListed = tonumber(p.listed) }
end

-- the view's rows, in the order the header says; text for an empty table
local function rowsFor(view, kind, raw)
  local list, empty
  if kind == "flips" then
    list = Q.FlipList(raw, filter())
    empty = #raw == 0 and "No item has a lowest price and a week of scans to rank yet. Scan the Auction House."
      or "No flip passes these filters. Loosen 'Min gold/day', 'Min days' or 'Min listed'."
  elseif kind == "arb" then
    list = Q.ArbList(raw)
    empty = "No item pays after the sell side's cut right now."
  else
    local hidden
    list, hidden = Q.QuantList(raw, view, V.noHalfLife)
    empty = (hidden > 0 and ("%d items have no half-life (their price isn't reverting): 'Show items with no half-life' lists them."):format(hidden)
      or "A z-score needs at least 3 days of prices in the last 30 on this market, and some movement in them.")
  end
  return list, empty
end

function V:Refresh()
  local T = FI.LabTab
  local view = T.strategy
  local kind = KIND[view]
  self:Build(T)
  self:Hide()
  local p = panel(T.frame, kind)
  p.box:Show()
  for _, c in ipairs(self.ctl[kind] or {}) do c:Show() end
  if kind == "flips" then
    self.gold:Select(self.pick.gold); self.days:Select(self.pick.days); self.listed:Select(self.pick.listed)
  elseif kind == "quant" then
    self.nohl:SetOn(self.noHalfLife)
    -- (the two lists run opposite ways: a view's own order until a header is clicked)
    if p.view ~= view then
      p.view = view
      p.sortState.sort, p.sortState.dir = "z", view == "rich" and -1 or 1
      p.headers:Update()
    end
  end
  local function show(list, empty, footer)
    p.rows = list
    for _, x in ipairs(list) do x.name = x.name or FI:ItemName(x.id) end
    local st = p.sortState
    local col
    for _, c in ipairs(COLS[kind]) do if c.key == st.sort then col = c end end
    if st.sort == "name" then
      W.SortRows(list, "name", st.dir, function(x) return x.name end)
    elseif st.sort == "score" then
      W.SortRows(list, "score", st.dir)
    else
      W.SortRows(list, st.sort, st.dir, col and col.sort)
    end
    for _, c in ipairs(COLS[kind]) do
      if c.money then c.column:Fit(list, c.key) end
    end
    local fkey = view .. tostring(st.sort) .. tostring(st.dir) .. #list
    if fkey ~= p.lastFilter then p.list.offset = 0; p.lastFilter = fkey end
    p.list:SetCount(#list)
    p.empty:SetText(FI.Tr(empty or ""))
    if #list == 0 and empty then p.empty:Show() else p.empty:Hide() end
    p.footer:SetText(FI.Tr(footer or ""))
  end
  if kind == "arb" then
    local missing = Q:ArbMissing()
    if missing then
      show({}, ("Arbitrage compares the Horde and Neutral auction houses, and needs a recent scan of both. Scan the %s auction house (the Neutral ones are Booty Bay, Gadgetzan and Everlook).")
        :format(missing == "neutral" and "Neutral" or "Horde"), "")
      return
    end
  end
  local raw = Q:Get(kind)
  if not raw then
    local job = Q.jobs[kind]
    show({}, ("Looking at %s items..."):format(FI.Number(job and #job.ids or 0)), "")
    return
  end
  local list, empty = rowsFor(view, kind, raw)
  local footer
  if kind == "flips" then
    footer = ("%s of %s items listed now. Buy at the lowest, sell at the week's median, after the %s AH cut and a %d%% undercut. Gold a day = profit x est. sold a day x %d%%.")
      :format(FI.Number(#list), FI.Number(#raw), FI:CutText(), FI.Lab.UNDERCUT * 100, FI.Lab.SHARE * 100)
  elseif kind == "arb" then
    footer = ("%s routes pay: buy at one auction house's lowest, sell at the other's market price, after the selling side's cut (%s Horde, %s Neutral) and a %d%% undercut.")
      :format(FI.Number(#list), FI:CutText("home"), FI:CutText("neutral"), FI.Lab.UNDERCUT * 100)
  else
    footer = ("%s items by their 30-day z-score, %s first. Net gain: buy now, sell at the 30-day mean, after the %s AH cut. From your own scans and Goonberg Data: fewer days than the web app has.")
      :format(FI.Number(#list), view == "rich" and "highest" or "lowest", FI:CutText())
  end
  show(list, empty, footer)
end

FI:On("FI_QUANT_DONE", function()
  local T = FI.LabTab
  if T and T.frame and T.frame:IsVisible() and KIND[T.strategy] then T:Refresh() end
end)
