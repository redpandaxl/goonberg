-- The Quant views' maths (Quant.lua) against the Goonberg web app's: the same synthetic
-- histories go through both, and every number must match. The fixture holds the
-- histories and what the web's code computed on them (tools/tests/parity_web.py writes
-- it, from goonberg-web): Flips (gold a day), Arbitrage (profit, score), Quant (z,
-- half-life, expected net gain), for both markets (Horde 5% cut, Neutral 15%).
-- Also: the screens run over several frames and are kept until the next scan.
-- Run with TZ=UTC so local days start at UTC midnight.
local fi, env = dofile("tools/tests/addon.lua")
local fx = dofile("tools/tests/fixtures/quant_parity.lua")
local DAY = 86400

local homeItems, neutralItems = {}, {}
local home = { items = homeItems, watch = {} }
local neutral = { items = neutralItems }
local shown = home
local lastFrame
env.CreateFrame = function()
  local f = { Hide = function() end, Show = function() end, SetScript = function(self, event, fn) self[event] = fn end }
  lastFrame = f
  return f
end
env.SlashCmdList = {}
local clock = fx.markets.horde.times[#fx.markets.horde.times] + 3600
-- (time(table) is the real one: Lab.lua works out the time zone with it)
env.time = function(t) if t then return os.time(t) end return clock end
fi.load("Core")
fi.market = "home"
-- (a frame's time is what's left of the clock's budget: debugprofilestop moves by the test)
function fi:WorkUntil() return env.debugprofilestop() + 5 end
function fi:Market(which) return which == "neutral" and neutral or home end
function fi:Realm() return shown end
function fi:ItemName(id) return "Item " .. id end
function fi:ItemLink() return nil end
local printed = {}
function fi:Print(fmt, ...) printed[#printed + 1] = select("#", ...) > 0 and fmt:format(...) or fmt end
fi.Money = function(c) return ("%.0f"):format(c) end
fi.Pack = { Walk = function(_, _, _, raw) return raw end }
fi.load("History")
fi.load("Lab")
fi.load("Quant")
local Q = fi.Quant
local runner = lastFrame

local failures, checks = 0, 0
local function check(cond, msg)
  checks = checks + 1
  if not cond then failures = failures + 1; print("FAIL: " .. msg) end
end
-- equal to 1e-9 relative (the two sides sum in different orders); nil only equals nil
local function same(got, want, msg)
  checks = checks + 1
  local ok
  if want == nil or got == nil then
    ok = want == got
  else
    ok = math.abs(got - want) <= 1e-9 * math.max(1, math.abs(want))
  end
  if not ok then failures = failures + 1; print(("FAIL: %s: got %s, want %s"):format(msg, tostring(got), tostring(want))) end
end

-- ---------------------------------------------------------------- the maths itself
same(Q.Mean({ 1, 2, 6 }), 3, "mean")
same(Q.Stdev({ 2, 4, 4, 4, 5, 5, 7, 9 }), math.sqrt(32 / 7), "sample sd")
same(Q.Median({ 5, 1, 3 }), 3, "median odd")
same(Q.Median({ 4, 1, 3, 2 }), 2.5, "median even")
same(Q.Stdev({ 5 }), nil, "sd of one value")
-- z: the latest of 5 prices against their mean and sample sd
do
  local ts, ps = { 0, DAY, 2 * DAY, 3 * DAY, 4 * DAY }, { 10, 12, 11, 13, 19 }
  local w = Q.Window(ts, ps, 30, nil)
  same(w.mean, 13, "window mean")
  same(w.z, (19 - 13) / Q.Stdev(ps), "z")
  same(Q.ZScore(ts, ps, 2, nil), (19 - 14.333333333333334) / Q.Stdev({ 11, 13, 19 }), "z over a shorter window")
  same(Q.ZScore({ 0, DAY }, { 10, 20 }, 30), nil, "z needs 3 prices")
  same(Q.ZScore({ 0, DAY, 2 * DAY }, { 7, 7, 7 }, 30), nil, "z needs a spread")
  -- the window ends where asked: a later price isn't in it
  same(Q.Window(ts, ps, 30, 3 * DAY).current, 13, "window end")
end
-- half-life: a gap to the mean that halves each day is a half-life of one day; a walk away isn't reverting
do
  local ts, ps = {}, {}
  for d = 0, 20 do ts[#ts + 1], ps[#ps + 1] = d * DAY, math.exp(5 + 0.5 ^ d) end
  same(Q.HalfLife(ts, ps), 1, "half-life of a gap that halves daily")
  ts, ps = {}, {}
  for d = 0, 20 do ts[#ts + 1], ps[#ps + 1] = d * DAY, math.exp(5 + 1.1 ^ d) end
  same(Q.HalfLife(ts, ps), nil, "no half-life on a gap that grows (phi over 1)")
  ts, ps = {}, {}
  for d = 0, 8 do ts[#ts + 1], ps[#ps + 1] = d * DAY, math.exp(5 + 0.5 ^ d) end
  same(Q.HalfLife(ts, ps), nil, "no half-life under 10 pairs")
  -- two prices in a day: the last one counts
  ts, ps = {}, {}
  for d = 0, 20 do
    ts[#ts + 1], ps[#ps + 1] = d * DAY, 1
    ts[#ts + 1], ps[#ps + 1] = d * DAY + 3600, math.exp(5 + 0.5 ^ d)
  end
  same(Q.HalfLife(ts, ps), 1, "the day's last price")
end

-- ---------------------------------------------------------------- histories from the fixture
local H = fi.History
-- An item's history as the addon holds it: a point per scan, with the units that left since
-- the scan before (when it was no more than 12 hours earlier). 0 listed = a point with no price.
-- The addon has no point before the item was first listed (nothing is recorded for an item it
-- has never seen), so the snapshots before its first listing are not points here either.
local function build(times, triples)
  local h, seen, qty, min, mkt, prevT, prevQ = {}, nil, 0, nil, nil, nil, 0
  local listed = false
  for k, t in ipairs(times) do
    local q, p, mn = triples[3 * k - 2], triples[3 * k - 1], triples[3 * k]
    if q > 0 then listed = true end
    if listed then
      local sold = (prevT and t - prevT <= 12 * 3600) and math.max(0, prevQ - q) or 0
      h[#h + 1], h[#h + 2], h[#h + 3], h[#h + 4] = t, p, q, sold
      prevT, prevQ = t, q
      if q > 0 then seen, mkt = t, p end
      qty, min = q, q > 0 and mn or nil
    end
  end
  return { h = h, mkt = mkt, seen = seen, qty = qty, min = min }
end
for slug, realm in pairs({ horde = home, neutral = neutral }) do
  local m = fx.markets[slug]
  for id, triples in pairs(m.items) do realm.items[id] = build(m.times, triples) end
  realm.lastScan = m.times[#m.times]
end

local function byId(rows) local t = {} for _, r in ipairs(rows) do t[r.id] = r end return t end
local function count(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end

-- ---------------------------------------------------------------- Flips
for slug, which in pairs({ horde = "home", neutral = "neutral" }) do
  fi.market = which
  shown = which == "home" and home or neutral
  local rows = byId(Q:Find("flips"))
  local want = fx.expect.flips[slug]
  check(count(rows) == count(want) and count(want) > 5, slug .. " flips: the same items are ranked (" .. count(rows) .. " vs " .. count(want) .. ")")
  for id, w in pairs(want) do
    local r = rows[id]
    check(r ~= nil, slug .. " flips: item " .. id .. " is ranked")
    if r then
      local tag = ("%s flips item %d "):format(slug, id)
      same(r.buy, w.buy, tag .. "buy")
      same(r.sell, w.sell, tag .. "sell")
      same(r.profit, w.profit, tag .. "profit")
      same(r.margin, w.margin, tag .. "margin")
      same(r.soldPerDay, w.sold_day, tag .. "sold a day")
      same(r.goldDay, w.gold_day, tag .. "gold a day")
      same(r.listed, w.listed, tag .. "listed")
      same(r.days, w.data_days, tag .. "data days")
    end
  end
end
fi.market, shown = "home", home

-- the web's filters: min gold a day, min data days, min listed; best gold a day first
do
  local rows = Q:Find("flips")
  local list = Q.FlipList(rows, {})
  check(#list == #rows, "no filter keeps every flip")
  for i = 2, #list do check((list[i - 1].goldDay or -math.huge) >= (list[i].goldDay or -math.huge), "flips are in gold a day order") end
  local gold = {}
  for _, r in ipairs(rows) do gold[#gold + 1] = r.goldDay or 0 end
  table.sort(gold)
  local mid = gold[math.floor(#gold / 2)]
  local f = Q.FlipList(rows, { minGold = mid, minDays = 5, minListed = 30 })
  check(#f > 0 and #f < #rows, "filters narrow the flips")
  for _, r in ipairs(f) do check(r.goldDay >= mid and r.days >= 5 and r.listed >= 30, "every flip passes its filters") end
  -- a flip with no sales estimate fails a minimum gold a day, and passes without one
  local none = { { id = 1, goldDay = nil, days = 8, listed = 5 }, { id = 2, goldDay = 5, days = 8, listed = 5 } }
  check(#Q.FlipList(none, { minGold = 1 }) == 1 and #Q.FlipList(none, {}) == 2, "no estimate fails min gold only")
end

-- ---------------------------------------------------------------- Arbitrage
do
  local rows = Q:Find("arb")
  local want = fx.expect.arb
  check(#rows == #want and #want > 8, "arbitrage: the same routes (" .. #rows .. " vs " .. #want .. ")")
  local got = {}
  for _, r in ipairs(rows) do got[r.id .. r.buyAt] = r end
  for _, w in ipairs(want) do
    local r = got[w.item .. w.buyAt]
    check(r ~= nil and r.sellAt == w.sellAt, ("arbitrage: route %d buy at %s"):format(w.item, w.buyAt))
    if r then
      local tag = ("arbitrage item %d %s: "):format(w.item, w.buyAt)
      same(r.buy, w.buy, tag .. "buy")
      same(r.sell, w.sell, tag .. "sell")
      same(r.profit, w.profit, tag .. "profit")
      same(r.margin, w.margin, tag .. "margin")
      same(r.qty, w.qty, tag .. "qty")
      same(r.soldPerDay, w.sold_day, tag .. "sold a day")
      same(r.score, w.score, tag .. "score")
    end
  end
  local list = Q.ArbList(rows)
  for i = 2, #list do check((list[i - 1].score or -math.huge) >= (list[i].score or -math.huge), "routes are in score order") end
end

-- ---------------------------------------------------------------- Quant: on daily inputs
-- Both sides use one price a UTC day (the web's merged daily series). The fixture holds each
-- item's daily series as the web built it; here it's fed to Quant.lua's maths.
for slug, which in pairs({ horde = "home", neutral = "neutral" }) do
  local exp = fx.expect.quant[slug]
  local cut = fi:CutRate(which)
  -- the window ends at the day's start, not at the snapshot's time of day: a daily price stands
  -- for its whole day, and the addon ends the window at the market's latest day (Q.EndTime)
  local endDay = Q.EndTime(exp.endT)
  local nz = 0
  for id, w in pairs(exp.rows) do
    local ts, ps = {}, {}
    for i, day in ipairs(w.series) do ts[i], ps[i] = day[1] * DAY, day[2] end
    local tag = ("%s quant item %d "):format(slug, id)
    local win = Q.Window(ts, ps, Q.Z_DAYS, endDay)
    same(win.z, w.z, tag .. "z")
    if w.mean then
      same(win.mean, w.mean, tag .. "mean")
      same(win.sd, w.sd, tag .. "sd")
      same(win.current, w.current, tag .. "current")
      same(Q.ReversionGain(win.mean, win.current, cut), w.gain, tag .. "net gain")
    end
    same((Q.HalfLife(ts, ps)), w.half_life, tag .. "half-life")
    if w.z then nz = nz + 1 end
  end
  check(nz > 8, slug .. " quant: z-scores were compared (" .. nz .. ")")
end

-- ---------------------------------------------------------------- Quant: the screen, from the Lab's daily series
do
  -- each case in a market of its own: the z window ends at the market's latest day
  local function daily(name, d)
    local h = {}
    for _, day in ipairs(d.days) do
      h[#h + 1], h[#h + 2], h[#h + 3], h[#h + 4] = day[1] * DAY + 12 * 3600, day[2], 100, 0
    end
    local last = d.days[#d.days]
    local seen = last[1] * DAY + 12 * 3600
    shown = { items = { [1000] = { h = h, mkt = last[2], seen = seen, qty = 100, min = last[2] } }, lastScan = seen, watch = {} }
    return byId(Q:Find("quant"))[1000]
  end
  local screened = {}
  for name, d in pairs(fx.expect.daily) do
    local r, tag = daily(name, d), "daily " .. name .. " "
    if d.z == nil then
      check(r == nil, tag .. "has no z, so isn't screened")
    else
      check(r ~= nil, tag .. "is screened")
      if r then
        screened[#screened + 1] = r
        same(r.z, d.z, tag .. "z")
        same(r.mean, d.mean, tag .. "mean")
        same(r.sd, d.sd, tag .. "sd")
        same(r.current, d.current, tag .. "current")
        same(r.halfLife, d.half_life, tag .. "half-life")
        same(r.gain, d.gain, tag .. "net gain")
      end
    end
  end
  -- cheap: lowest z first; rich: highest first; no half-life hides unless asked
  for i, r in ipairs(screened) do r.id = i end
  local list, hidden = Q.QuantList(screened, "cheap", false)
  local all = Q.QuantList(screened, "cheap", true)
  check(hidden > 0 and #list + hidden == #all and #all == #screened, "items with no half-life are counted and left out")
  for i = 2, #all do check(all[i - 1].z <= all[i].z, "cheap goes from the lowest z") end
  local rich = Q.QuantList(screened, "rich", true)
  for i = 2, #rich do check(rich[i - 1].z >= rich[i].z, "rich goes from the highest z") end
  shown = home
end

-- ---------------------------------------------------------------- the same constants and cuts
same(fi.Lab.UNDERCUT, fx.expect.constants.undercut, "undercut")
same(fi.Lab.SHARE, fx.expect.constants.share, "share of a day's sales")
same(fi:CutRate("home"), fx.expect.cuts.horde, "Horde cut")
same(fi:CutRate("neutral"), fx.expect.cuts.neutral, "Neutral cut")

-- ---------------------------------------------------------------- screens: over frames, kept per scan
do
  Q.cache, Q.jobs = {}, {}
  local got
  Q:Request("flips", function(rows) got = rows end)
  check(got == nil and Q:Running("flips") and not Q:Fresh("flips"), "a screen takes a frame to start")
  -- one item a frame while the clock says time's up
  local calls = 0
  env.debugprofilestop = function() calls = calls + 1; return calls * 10 end
  local frames = 0
  while not got and frames < 1000 do frames = frames + 1; runner.OnUpdate(runner) end
  check(got ~= nil and frames > 3, "a screen is worked out over several frames (" .. frames .. ")")
  env.debugprofilestop = function() return 0 end
  check(#got == #Q:Find("flips") and Q:Fresh("flips") and not Q:Running("flips"), "its rows are the same as all at once")
  local again
  Q:Request("flips", function(rows) again = rows end)
  check(again == got and Q:Get("flips") == got, "kept until the market has a newer scan")
  home.lastScan = home.lastScan + 3600
  check(not Q:Fresh("flips") and Q:Get("flips") == nil and Q:Running("flips"), "a newer scan works it out again")
  runner.OnUpdate(runner)
  check(Q:Fresh("flips"), "and it's current again")
  -- the market shown changes what's computed
  fi.market, shown = "neutral", neutral
  check(not Q:Fresh("flips"), "another market's screen is not the shown one's")
  fi.market, shown = "home", home
  home.lastScan = home.lastScan - 3600
end

-- ---------------------------------------------------------------- arbitrage needs recent scans of both
do
  local last = home.lastScan
  check(Q:ArbMissing(last + 3600) == nil, "recent scans of both: arbitrage runs")
  check(Q:ArbMissing(last + 4 * DAY) == "home" or Q:ArbMissing(last + 4 * DAY) == "neutral", "an old scan: asks for another")
  local saved = neutral.lastScan
  neutral.lastScan = 0
  check(Q:ArbMissing(last + 3600) == "neutral", "never scanned: asks for the Neutral AH")
  clock = last + 3600
  -- a command's lines (the "working" note aside), once the frames it needs have run
  local function say(kind, args)
    printed = {}
    Q:Command(kind, args)
    for _ = 1, 5 do runner.OnUpdate(runner) end
    local out = {}
    for _, l in ipairs(printed) do
      if not l:find("Working it out", 1, true) then out[#out + 1] = l end
    end
    return out
  end
  local out = say("arb", "")
  check(#out == 1 and out[1]:find("Scan the Neutral auction house", 1, true), "the plain message, and nothing else")
  neutral.lastScan = saved
  Q.cache, Q.jobs = {}, {}
  out = say("arb", "3")
  check(#out == 1 + 3 and out[1]:find("Arbitrage:", 1, true), "arbitrage prints the top 3 under its headline (" .. #out .. " lines)")
  out = say("flips", "5 0 0 0")
  check(#out == 1 + 5 and out[1]:find("Flips:", 1, true), "flips prints the top 5 (" .. #out .. " lines)")
  out = say("flips", "")
  check(#out >= 2 and #out <= 1 + Q.TOP, "flips prints the default count at most (" .. #out .. " lines)")
  out = say("quant", "rich 4")
  check(#out == 1 + 4 and out[1]:find("Quant, rich", 1, true), "quant rich prints the top 4 (" .. #out .. " lines)")
  out = say("quant", "cheap 2 all")
  check(#out == 1 + 2 and out[1]:find("Quant, cheap", 1, true), "quant cheap prints the top 2")
end

-- ---------------------------------------------------------------- the slash commands reach it; /goon quant <n> is still the quick-buy size
do
  local slash = env.SlashCmdList.GOONBERG
  check(slash ~= nil, "Core registers /goon")
  local routed = {}
  local real = Q.Command
  function Q:Command(kind, rest) routed[#routed + 1] = kind .. ":" .. rest end
  local minQty
  fi.QuickBuy = { SetMinQty = function(_, rest) minQty = rest end }
  slash("flips 5 20")
  slash("arb 3")
  slash("arbitrage")
  slash("quant rich 7")
  slash("quant cheap")
  slash("quant 20")
  slash("quantity 5")
  check(table.concat(routed, "|") == "flips:5 20|arb:3|arb:|quant:rich 7|quant:cheap", "routed: " .. table.concat(routed, "|"))
  check(minQty == "5", "/goon quant 20 and /goon quantity still set the quick-buy size (" .. tostring(minQty) .. ")")
  Q.Command = real
end

if failures > 0 then
  print(("%d of %d checks failed"):format(failures, checks))
  os.exit(1)
end
print(("OK: %d checks"):format(checks))
