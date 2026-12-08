-- The Lab tab's Quant views with stand-in frames: the strategy dropdown's Flips,
-- Arbitrage, Cheap and Rich take over the table, say they're working while the screen
-- is worked out, then list the rows in the right order, with the filters and the
-- no-half-life switch narrowing them; Arbitrage asks for a scan of the other auction
-- house when it has none; the Weekly flip view gets the table back. And the item
-- profile's z-score and half-life rows.
-- Run with TZ=UTC so local days start at UTC midnight.
local fi, env = dofile("tools/tests/addon.lua")
local fx = dofile("tools/tests/fixtures/quant_parity.lua")
local DAY = 86400

local function stub()
  local o = { shown = true, scripts = {}, calls = {} }
  return setmetatable(o, { __index = function(_, k)
    if k == "IsShown" or k == "IsVisible" then return function(self) return self.shown end end
    if k == "Show" then return function(self) self.shown = true end end
    if k == "Hide" then return function(self) self.shown = false end end
    if k == "SetShown" then return function(self, v) self.shown = not not v end end
    if k == "SetOn" then return function(self, v) self.on = not not v end end
    if k == "SetScript" or k == "HookScript" then return function(self, e, fn) self.scripts[e] = fn; self[e] = fn end end
    if k == "SetText" then return function(self, x) self.text = x end end
    if k == "SetMoney" then return function(self, c) self.money = c end end
    if k == "SetCount" then return function(self, n) self.count = n end end
    if k == "Select" then return function(self, v) self.value = v end end
    if k == "SetTexture" or k == "SetTextColor" then return function() end end
    if k == "GetWidth" or k == "GetHeight" or k == "GetStringWidth" then return function() return 100 end end
    if not k:match("^%u") then return nil end
    return function() return stub() end
  end })
end
local lastFrame
env.CreateFrame = function() lastFrame = stub(); return lastFrame end
env.UIParent = stub()
env.SlashCmdList = {}
env.GameTooltip = stub()
env.GameTooltip_Hide = function() end
env.IsModifiedClick = function() return false end
fi.colors = setmetatable({}, { __index = function() return { 1, 1, 1, 1 } end })
local lists = {}
fi.Widgets = setmetatable({
  SIZE = { cell = 12, label = 12 },
  MoneyColumn = function() return { Fit = function() end } end,
  MoneyCell = function() return stub() end,
  SortRows = function(rows, key, dir, get)
    local function val(r) if get then return get(r) end return r[key] end
    table.sort(rows, function(a, b)
      local x, y = val(a), val(b)
      if x == y then return a.id < b.id end
      if x == nil then return false end
      if y == nil then return true end
      if dir < 0 then return x > y end
      return x < y
    end)
  end,
  List = function(_, _, _, makeRow, update)
    local l = stub()
    l.makeRow, l.update = makeRow, update
    lists[#lists + 1] = l
    return l
  end,
  Dropdown = function(_, entries, onPick)
    local d = stub()
    d.entries, d.onPick = entries, onPick
    return d
  end,
  Toggle = function(_, _, onToggle)
    local t = stub()
    t.onToggle = onToggle
    return t
  end,
}, { __index = function(_, name)
  return function() local s = stub(); s.widget = name; return s end
end })

local home, neutral = { items = {}, watch = {}, lastScan = 0 }, { items = {}, lastScan = 0 }
local clock = fx.markets.horde.times[#fx.markets.horde.times] + 3600
env.time = function(t) if t then return os.time(t) end return clock end
fi.load("Core")
fi.market = "home"
function fi:WorkUntil() return env.debugprofilestop() + 5 end
function fi:Market(which) return which == "neutral" and neutral or home end
function fi:Realm() return fi.market == "neutral" and neutral or home end
function fi:Item(id) return home.items[id] end
function fi:ItemName(id) return "Item " .. id end
function fi:ItemIcon() return 1 end
function fi:ItemLink(id) return "link" .. id end
function fi:ItemQualityColor() return 1, 1, 1 end
function fi:Print() end
fi.Pack = { Walk = function(_, _, _, raw) return raw end, Items = function() return nil end }
fi.load("History")
fi.load("Lab")
fi.load("Quant")
local runner = lastFrame
fi.load("UI/Lab")
fi.load("UI/Quant")
local T, V, Q = fi.LabTab, fi.QuantView, fi.Quant
function fi.Lab:Coverage() return 0 end
function fi.Lab:Run() self.running = { total = 0, rows = {} } end

local failures, checks = 0, 0
local function check(cond, msg)
  checks = checks + 1
  if not cond then failures = failures + 1; print("FAIL: " .. msg) end
end

for slug, realm in pairs({ horde = home, neutral = neutral }) do
  local m = fx.markets[slug]
  for id, tr in pairs(m.items) do
    local h, prevT, prevQ, seen, mkt, qty, min, listed = {}, nil, 0, nil, nil, 0, nil, false
    for k, t in ipairs(m.times) do
      local q, p, mn = tr[3 * k - 2], tr[3 * k - 1], tr[3 * k]
      -- (no point before the item was first listed, as in the addon)
      if q > 0 then listed = true end
      if listed then
        local sold = (prevT and t - prevT <= 12 * 3600) and math.max(0, prevQ - q) or 0
        h[#h + 1], h[#h + 2], h[#h + 3], h[#h + 4] = t, p, q, sold
        prevT, prevQ = t, q
        if q > 0 then seen, mkt = t, p end
        qty, min = q, q > 0 and mn or nil
      end
    end
    realm.items[id] = { h = h, mkt = mkt, seen = seen, qty = qty, min = min }
  end
  realm.lastScan = m.times[#m.times]
end

T:Build(stub())
local function frames(n) for _ = 1, n or 3 do runner.OnUpdate(runner) end end
local function row(panel, i)
  local r = panel.list.makeRow(stub())
  panel.list.update(r, i)
  return r
end

-- Flips: working, then the rows, best gold a day first
T.strategy = "flips"
T:Refresh()
local P = V.panels.flips
check(P and P.box.shown and P.list.count == 0 and (P.empty.text or ""):find("Looking at", 1, true), "flips: working on it while the screen is worked out")
check(T.table.shown == false and T.dailyButton.shown == false and T.basketChoice.shown == false, "the Lab's own table and controls are hidden")
frames()
check(P.list.count == 2, "flips: the rows over 10g a day once it's done (" .. tostring(P.list.count) .. ")")
V.pick.gold = "Any"
T:Refresh()
check(P.list.count > 8, "flips: every flip with no minimum (" .. tostring(P.list.count) .. ")")
local r1, r2 = row(P, 1), row(P, 2)
check(r1.name.text == "Item " .. P.rows[1].id, "flips: the first row is the best flip")
check(r1.cells.goldDay.money and r1.cells.goldDay.money >= r2.cells.goldDay.money, "flips: gold a day, best first")
check(r1.cells.days.text == tostring(P.rows[1].days) and r1.cells.listed.text ~= nil, "flips: the other cells are filled")
-- a stricter filter: fewer rows
local all = P.list.count
V.pick.gold = "100g"
T:Refresh()
check(P.list.count < all and P.list.count > 0, "min gold a day narrows the flips (" .. all .. " to " .. P.list.count .. ")")
V.pick.gold = "Any"; V.pick.days = "8"; V.pick.listed = "100"
T:Refresh()
check(P.list.count < all and P.list.count > 0, "min days and min listed narrow them too")
for _, x in ipairs(P.rows) do check(x.days >= 8 and x.listed >= 100, "every row passes the filters") end
V.pick.gold, V.pick.days, V.pick.listed = "10g", "3", "Any"

-- Arbitrage: asks for a scan of the other auction house, then lists the routes
T.strategy = "arb"
neutral.lastScan = 0
T:Refresh()
local A = V.panels.arb
check(A.box.shown and not P.box.shown, "arbitrage replaces the flips table")
check((A.empty.text or ""):find("Scan the Neutral auction house", 1, true) and A.list.count == 0, "arbitrage: scan the other auction house")
neutral.lastScan = fx.markets.neutral.times[#fx.markets.neutral.times]
T:Refresh()
frames()
check(A.list.count and A.list.count > 8, "arbitrage: the routes once both have a recent scan (" .. tostring(A.list.count) .. ")")
local a1 = row(A, 1)
check(a1.cells.route.text:find(">", 1, true) and a1.cells.profit.money > 0, "arbitrage: a route and its profit")
-- an old scan of the Neutral AH counts as none
clock = clock + 5 * DAY
T:Refresh()
check((A.empty.text or ""):find("Scan the", 1, true) and A.list.count == 0, "arbitrage: scans over 3 days old are asked for again")
clock = clock - 5 * DAY

-- Cheap and Rich: z from the lowest, z from the highest; items with no half-life left out until asked
T.strategy = "cheap"
T:Refresh()
frames(30)
local Qp = V.panels.quant
check(Qp.box.shown and not A.box.shown, "cheap: the quant table")
local n = Qp.list.count
check(n and n > 3, "cheap: rows (" .. tostring(n) .. ")")
for i = 2, #Qp.rows do check(Qp.rows[i - 1].z <= Qp.rows[i].z, "cheap: lowest z first") end
for _, x in ipairs(Qp.rows) do check(x.halfLife ~= nil, "cheap: only items with a half-life") end
V.noHalfLife = true
T:Refresh()
check(Qp.list.count > n, "show items with no half-life: more rows")
V.noHalfLife = false
T.strategy = "rich"
T:Refresh()
for i = 2, #Qp.rows do check(Qp.rows[i - 1].z >= Qp.rows[i].z, "rich: highest z first") end
local q1 = row(Qp, 1)
check(q1.cells.z.text:find("^%+") and q1.cells.halfLife.text:find(" d$"), "rich: z and half-life cells")

-- back to the Lab's own strategies
T.strategy = "weekly"
T:Refresh()
check(not Qp.box.shown and not A.box.shown and not P.box.shown and T.table.shown and T.dailyButton.shown, "weekly flip: the Lab's table is back")

-- the item profile: z-score and half-life rows
local ChartTab = { frame = nil }
fi.ChartTab = ChartTab
fi.Widgets.Tex = function() return stub() end
local function panelStub()
  local p = { rows = {}, Clear = function() end, Set = function(self, i, l, v) self.rows[i] = { l, v } end }
  return p
end
do
  local trade = panelStub()
  local id = 101
  fi.load("UI/Profile")
  -- (the profile draws into panels built by T:BuildProfile; only the Trading panel's rows are read)
  function fi:Item(i) return home.items[i] end
  fi.GetItemCount = function() return 0 end
  fi.GetItemInfo = function() end
  fi.Alerts = { IsWatched = function() return false end }
  fi.Crafting = { Evaluate = function() return {} end }
  fi.Disenchant = { CanDisenchant = function() return false end }
  fi.FairValue = nil
  local H = fi.History
  H.LongTerm = function() return {} end
  H.FairValue = function() return nil end
  fi.Coins, fi.Percent, fi.ChangeColor = tostring, tostring, function() return { 1, 1, 1 } end
  fi.LowestNow = function() return 1 end
  function fi:ValuePrice() return 1 end
  local prof = { price = panelStub(), trade = trade, week = { Layout = function() end, note = stub(), flip = stub() }, make = panelStub(), used = { Clear = function() end, Set = function() end, title = stub() }, you = panelStub() }
  ChartTab.frame = { profile = prof }
  home.watch = {}
  local ok, err = pcall(ChartTab.DrawProfile, ChartTab, id)
  check(ok, "the profile draws: " .. tostring(err))
  local z, hl = trade.rows[8], trade.rows[9]
  check(z and z[1] == "z-score (30 days)" and z[2]:find("^[%+%-]%d"), "profile: the z-score row (" .. tostring(z and z[2]) .. ")")
  check(hl and hl[1] == "Half-life", "profile: the half-life row (" .. tostring(hl and hl[2]) .. ")")
end

if failures > 0 then
  print(("%d of %d checks failed"):format(failures, checks))
  os.exit(1)
end
print(("OK: %d checks"):format(checks))
