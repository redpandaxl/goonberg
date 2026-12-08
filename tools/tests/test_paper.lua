-- Paper trading engine: a watchlist snapshotted and bought on paper (up the scan's
-- depth when that scan has one, else flat at the day's price), sold on the days after
-- at most a share of each day's estimated sales, until the exit rule (a weekday, a
-- number of days, a target return). What's left is held and marked to market.
-- A backtest (opened in the past) and a forward trade (opened then, looked at later)
-- give the same results on the same history.
-- Run with TZ=UTC so local days start at UTC midnight.
local fi, env = dofile("tools/tests/addon.lua")
local day = 86400
local base = 20000 -- a Friday (2024-10-04)
local now = (base + 8) * day + 12 * 3600 -- Saturday noon, 8 days later
env.time = function() return now end
env.SlashCmdList = {}
local home = { items = {}, watch = {} }
function fi:CutRate() return 0.05 end
fi.load("Core")
function fi:Market() return home end
function fi:Realm() return home end
function fi:ItemName(id) return "Item " .. id end
function fi:ItemLink() return nil end
local printed = {}
function fi:Print(fmt, ...) printed[#printed + 1] = fmt:format(...) end
fi.Money = function(c) return ("%.0f"):format(c) end
fi.Pack = { Walk = function(_, _, _, raw) return raw end }
fi.load("History")
fi.load("Alerts")
fi.load("Lab")
fi.load("Paper")
local A, P = fi.Alerts, fi.Paper

-- an item's history: one scan a day at noon, price, qty listed, est. sold that day
local function scans(id, rows, depth)
  local h = {}
  local last
  for _, r in ipairs(rows) do
    local t = (base + r[1]) * day + 12 * 3600
    h[#h + 1], h[#h + 2], h[#h + 3], h[#h + 4] = t, r[2], r[3] or 100, r[4] or 0
    last = t
  end
  local it = { h = h, mkt = rows[#rows][2], seen = last, qty = 100 }
  if depth then it.d, it.dt = depth, last end
  home.items[id] = it
end

-- item 1: 100 on the opening day (Friday), then 110, 120, ... rising 10 a day, 50 sold a day
local rows = {}
for d = -3, 8 do rows[#rows + 1] = { d, 100 + math.max(0, d) * 10, 100, 50 } end
scans(1, rows)
-- item 2: flat 200, 20 sold a day
rows = {}
for d = -3, 8 do rows[#rows + 1] = { d, 200, 100, 20 } end
scans(2, rows)
-- item 3: latest scan has depth: 5 at 90, 10 at 100, 20 at 130
rows = {}
for d = -3, 8 do rows[#rows + 1] = { d, 100, 100, 50 } end
scans(3, rows, { 90, 5, 100, 10, 130, 20 })

A:Watch(1)
A:Watch(2)
local openT = (base) * day + 18 * 3600 -- Friday evening, after the noon scan

local function near(a, b, what) assert(math.abs(a - b) < 1e-6, ("%s: %s vs %s"):format(what or "", tostring(a), tostring(b))) end

-- ladder-walked buy vs flat
local t = assert(P:Open("ladder", nil, { qty = 20 }, nil, now))
assert(t.legs[1].itemID == 1 or t.legs[1].itemID == 2)
A:Watch(3)
local t3 = assert(P:Open("depth", nil, { qty = 20 }, nil, now))
local leg3
for _, l in ipairs(t3.legs) do if l.itemID == 3 then leg3 = l end end
-- 5 at 90 + 10 at 100 + 5 at 130 = 450 + 1000 + 650 = 2100
near(leg3.cost, 2100, "ladder cost")
assert(leg3.buy == "ladder", leg3.buy)
local t4 = assert(P:Open("short", nil, { qty = 40 }, nil, now))
for _, l in ipairs(t4.legs) do
  if l.itemID == 3 then
    -- 35 in the depth (5*90+10*100+20*130 = 4050) + 5 more at 130
    near(l.cost, 4050 + 650, "short cost")
    assert(l.buy == "short", l.buy)
  end
end
-- a snapshot before the depth's scan: flat
local past = assert(P:Open("past", nil, { qty = 20 }, nil, openT))
for _, l in ipairs(past.legs) do
  if l.itemID == 3 then assert(l.buy == "flat", l.buy); near(l.cost, 2000, "flat cost") end
  if l.itemID == 1 then assert(l.buy == "flat"); near(l.cost, 2000, "flat item 1") end
end

-- volume cap: 20 of item 1, sell share 10% of 50 sold = 5 a day, exit after 3 days
local v = assert(P:Open("vol", nil, { qty = 20 }, { kind = "after", days = 3 }, openT))
local r = P:Results(v, now)
local l1
for _, l in ipairs(r.legs) do if l.itemID == 1 then l1 = l end end
assert(l1.sold == 15 and l1.left == 5, l1.sold .. "/" .. l1.left)
assert(r.total.exited and r.total.days == 3, tostring(r.total.days))
-- sold 5 on days 1, 2, 3 at 110, 120, 130, each undercut 3%, cut 5%
local net = function(p) return p * 0.97 * 0.95 end
near(l1.proceeds, 5 * (net(110) + net(120) + net(130)), "proceeds")
near(l1.realized, l1.proceeds - 15 * 100, "realized")
-- left 5 marked at day 3's price 130, bought at 100
near(l1.unrealized, 5 * 30, "unrealized")

-- exit by weekday: Friday -> next Wednesday is 5 days on
local w = assert(P:Open("wed", nil, { qty = 1000 }, { kind = "day", dow = 3 }, openT))
r = P:Results(w, now)
assert(r.total.exited and r.total.days == 5, tostring(r.total.days))

A:CreateWatchlist("One")
A:AddToWatchlist("One", 1)
-- exit by target: nothing sold (sell share 0), item 1's mark rises 10 a day from 100:
-- day 1 10%, day 2 20%: exits on day 2
local g = assert(P:Open("goal", "One", { qty = 10 }, { kind = "target", pct = 15 }, openT, 0))
r = P:Results(g, now)
assert(r.total.exited and r.total.days == 2, r.total.days .. " " .. tostring(r.total.exited))
assert(r.total.sold == 0 and r.total.left == 10)
near(r.total.pct, 20, "target pct")

-- no exit rule: runs to now (Saturday, 8 days on), selling 5 a day: 20 sold in 4 days
local n = assert(P:Open("none", "One", { qty = 20 }, nil, openT))
r = P:Results(n, now)
assert(r.total.soldOut and not r.total.exited and r.total.days == 4, r.total.days)

-- backtest vs forward: a trade opened in the past, and the same trade defined as if it
-- had been opened then and looked at now, are the same saved shape and the same results
local bt = assert(P:Open("bt", "One", { qty = 20 }, { kind = "after", days = 6 }, openT))
local saved = now
now = openT
local fw = { name = "fw", list = bt.list, opened = openT, exit = { kind = "after", days = 6 },
  sellShare = bt.sellShare, legs = bt.legs }
now = saved
local a, b = P:Results(bt, now), P:Results(fw, now)
for _, k in ipairs({ "invested", "realized", "unrealized", "sold", "left", "days", "pnl" }) do
  near(a.total[k], b.total[k], "backtest/forward " .. k)
end
-- evaluated part-way (3 days on) both are still open and agree
local mid = (base + 3) * day + 23 * 3600
a, b = P:Results(bt, mid), P:Results(fw, mid)
assert(not a.total.exited and a.total.days == 3)
near(a.total.pnl, b.total.pnl, "mid pnl")

print("ok")

-- gold budget split evenly: 4000c over items 1 and 2 of "One"? use the default list
local gb = assert(P:Open("gold", "One", { gold = 4500 }, nil, openT))
assert(#gb.legs == 1 and gb.legs[1].qty == 45, gb.legs[1].qty) -- 4500 / 100

-- /goon paper open: name, qty, exit, list
printed = {}
P:Command("open cli 20 exit day Wednesday list One")
local cli = P:Get("cli")
assert(cli and cli.exit.kind == "day" and cli.exit.dow == 3 and cli.legs[1].qty == 20, printed[#printed])
P:Command("open cli2 5g exit after 2")
assert(P:Get("cli2").exit.days == 2)
P:Command("open cli 1")
assert(printed[#printed] == "There's already a paper trade called cli.", printed[#printed])
P:Command("list")
P:Command("show cli")
P:Command("delete cli")
assert(not P:Get("cli"))
print("ok")
