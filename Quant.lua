-- Goonberg Terminal: the Quant views. Three screens over the prices Goonberg holds, each
-- the same math as the Goonberg web app's (Flips, Arbitrage, Quant), so a number means
-- the same thing in both places:
--   Flips     gold a day = profit per unit x est. sold a day x LB.SHARE. Buy at the lowest
--             price now, sell at the week's median price.
--   Arbitrage buy at one market's lowest, sell at the other's market price, after the
--             sell side's cut. Horde and Neutral, once the save holds recent scans of both.
--   Quant     the 30-day z-score, the mean-reversion half-life (AR(1) on daily log prices)
--             and the net gain if the price returns to its 30-day mean.
-- The maths is the Q.* functions below, on plain price lists: the screens, the Lab tab's
-- views, the item profile and the slash commands all call them. The web app's own
-- functions (analytics.py) are the reference: tools/tests/parity_web.py checks both on
-- the same synthetic histories (test_quant_parity.lua).
-- The web app reads a collector's hourly snapshots for months; this reads what Goonberg
-- itself holds (your scans, guildmates', Goonberg Data's daily prices), so a z-score or a
-- half-life is over fewer points and shorter history, and the same item can differ.
--
-- A screen covers thousands of items: it's worked out over a few frames when first asked
-- for (Q:Request), then kept until the market has a newer scan.
---@type string, GoonbergTerminal
local _, FI = ...
---@class GT.Quant
local Q = {}
FI.Quant = Q

local H, LB = FI.History, FI.Lab
local DAY = 86400
local STRIDE = H.STRIDE

Q.FLIP_DAYS = 7          -- flips: the window of prices and sales
Q.Z_DAYS = 30            -- the z-score's window
Q.MIN_PAIRS = 10         -- the half-life needs this many pairs of consecutive days
Q.ARB_FRESH = 3 * DAY    -- arbitrage: both markets' last scans must be this recent
Q.FLIP_FILTER = { minGold = 100000, minDays = 3, minListed = 1 } -- a flips screen's defaults (copper, days, units)

-- ---------------------------------------------------------------------------
-- The maths. Price lists are two arrays, ts (times, oldest first) and ps (prices).
-- ---------------------------------------------------------------------------

---@param v number[]
function Q.Mean(v)
  local n = #v
  if n == 0 then return nil end
  local sum = 0
  for i = 1, n do sum = sum + v[i] end
  return sum / n
end

---Sample standard deviation (n - 1); nil for fewer than 2 values.
function Q.Stdev(v)
  local n = #v
  if n < 2 then return nil end
  local mean, ss = Q.Mean(v), 0
  for i = 1, n do ss = ss + (v[i] - mean) ^ 2 end
  return math.sqrt(ss / (n - 1))
end

function Q.Median(v)
  local n = #v
  if n == 0 then return nil end
  local s = {}
  for i = 1, n do s[i] = v[i] end
  table.sort(s)
  if n % 2 == 1 then return s[(n + 1) / 2] end
  return (s[n / 2] + s[n / 2 + 1]) / 2
end

---What buying at `buy` and selling at `sell` makes per unit: the Lab's sale costs (the
---undercut, the sell market's cut, a deposit when known) off the sale.
function Q.FlipProfit(buy, sell, cut, dep)
  return LB.SaleNet(sell, dep, cut) - buy
end

---Gold a day: what one player's share of a day's sales makes. nil without a sales estimate.
function Q.GoldPerDay(profit, soldPerDay)
  return soldPerDay and profit * soldPerDay * LB.SHARE or nil
end

---Buy one unit at `current`, sell it when the price returns to its mean.
function Q.ReversionGain(mean, current, cut, dep)
  if not mean or not current then return nil end
  return LB.SaleNet(mean, dep, cut) - current
end

---The window `days` long ending at endT (default: the latest time): how many prices,
---their mean and sample sd, the latest of them, and z = (latest - mean) / sd.
---z needs 3 prices and some spread. nil: no price in the window.
---@return table? w  { n, mean, sd, current, z }
function Q.Window(ts, ps, days, endT)
  local n = #ts
  if n == 0 then return nil end
  endT = endT or ts[n]
  local from = endT - days * DAY
  local v = {}
  for i = 1, n do
    if ts[i] >= from and ts[i] <= endT then v[#v + 1] = ps[i] end
  end
  if #v == 0 then return nil end
  local w = { n = #v, mean = Q.Mean(v), current = v[#v] }
  w.sd = Q.Stdev(v)
  if #v >= 3 and w.sd and w.sd > 0 then w.z = (w.current - w.mean) / w.sd end
  return w
end

function Q.ZScore(ts, ps, days, endT)
  local w = Q.Window(ts, ps, days, endT)
  return w and w.z
end

---Mean-reversion half-life, in days: an AR(1) fit, x[d] = a + phi * x[d-1], on the log of
---each day's last price, over pairs of consecutive days (a gap breaks a pair). The half-life
---is -ln 2 / ln phi. nil: fewer than minPairs pairs, no spread, or phi outside (0, 1)
---(the price isn't reverting, or it zig-zags).
---@return number? halfLife, number? phi, number? pairs
function Q.HalfLife(ts, ps, minPairs)
  local logs, order = {}, {}
  for i = 1, #ts do
    if ps[i] > 0 then
      local d = math.floor(ts[i] / DAY)
      if logs[d] == nil then order[#order + 1] = d end
      logs[d] = math.log(ps[i])
    end
  end
  table.sort(order)
  local xs, ys = {}, {}
  for _, d in ipairs(order) do
    if logs[d - 1] then xs[#xs + 1], ys[#ys + 1] = logs[d - 1], logs[d] end
  end
  local n = #xs
  if n < (minPairs or Q.MIN_PAIRS) then return nil end
  local mx, my = Q.Mean(xs), Q.Mean(ys)
  local sxx, sxy = 0, 0
  for i = 1, n do
    sxx = sxx + (xs[i] - mx) ^ 2
    sxy = sxy + (xs[i] - mx) * (ys[i] - my)
  end
  if sxx == 0 then return nil end
  local phi = sxy / sxx
  if not (phi > 0 and phi < 1) then return nil end
  return -math.log(2) / math.log(phi), phi, n
end

-- ---------------------------------------------------------------------------
-- One item's row on each screen
-- ---------------------------------------------------------------------------

---The time a market's screens are read at: its latest scan (not now: with no scan for days
---the week and the month are the last ones it saw), and that scan's day as the window's end.
function Q.AsOf(realm, now)
  return (realm.lastScan or 0) > 0 and realm.lastScan or now or time()
end
function Q.EndTime(asOf) return LB.DayNumber(asOf, asOf) * DAY end

local function deposit(id)
  return FI.Auctions and FI.Auctions.DepositEach and FI.Auctions:DepositEach(id) or 0
end

-- listed in the market's latest scan: what there is to buy (an item last seen long ago
-- keeps its old lowest price in the save)
local function listedNow(it, asOf)
  return it and (it.qty or 0) > 0 and it.min and it.min > 0 and it.seen and it.seen >= asOf - Q.FLIP_DAYS * DAY
end

-- Flips. Sell = the median of the item's market prices over the last FLIP_DAYS (a price a
-- scan saw 3 or fewer listed at, 4x off its neighbours, is left out, as everywhere).
-- Sold a day is History's (H.Stats: the 7 days' drops in listed units, a dip that comes
-- back within 3 hours not counted). Gold a day is not floored at one unit a time: the Lab
-- rounds what one player sells at once up to 1 (a slow item still has a unit to trade);
-- here it's the plain product, as in the web app's Flips.
local function flipRow(id, it, asOf, cut, tz)
  if not listedNow(it, asOf) then return nil end
  local h = it.h
  if not h then return nil end
  local from, ps, days, nDays = asOf - Q.FLIP_DAYS * DAY, {}, {}, 0
  for i = #h - STRIDE + 1, 1, -STRIDE do
    local t = h[i]
    if t < from then break end
    local m = h[i + 1]
    if m > 0 then
      local d = math.floor((t + tz) / DAY)
      if not days[d] then days[d] = true; nDays = nDays + 1 end
      if not H.Spike(h, i) then ps[#ps + 1] = m end
    end
  end
  if #ps == 0 then return nil end
  local buy, sell = it.min, Q.Median(ps)
  local profit = Q.FlipProfit(buy, sell, cut, deposit(id))
  local soldPerDay = H.Stats(it, asOf).soldPerDay
  return {
    id = id, buy = buy, sell = sell, profit = profit, margin = profit / buy,
    soldPerDay = soldPerDay, goldDay = Q.GoldPerDay(profit, soldPerDay),
    listed = it.qty, days = nDays,
  }
end

-- Quant: from the Lab's daily series (a day's closing price; local days; odd days left out
-- as the Lab leaves them), so one point a day where the web app has one a snapshot.
-- endT: the window's end (the market's latest day, as a time).
---@return table? row  { z (nil without 3 prices or a spread), mean, sd, current, days, halfLife, gain }
function Q.FromSeries(s, endT, cut)
  if not s or #s.days < 3 then return nil end
  local ts, ps = {}, {}
  for i, d in ipairs(s.days) do ts[i], ps[i] = d * DAY, s.price[d] end
  local w = Q.Window(ts, ps, Q.Z_DAYS, endT)
  if not w then return nil end
  return {
    z = w.z, mean = w.mean, sd = w.sd, current = w.current, days = w.n,
    halfLife = Q.HalfLife(ts, ps),
    gain = Q.ReversionGain(w.mean, w.current, cut, s.dep),
  }
end

local function quantRow(id, asOf, endT, cut)
  local r = Q.FromSeries(LB:Series(id, asOf), endT, cut)
  if not r or not r.z then return nil end
  r.id = id
  return r
end

-- Arbitrage: one direction of one item. nil unless it pays.
local function arbRow(id, b, s, buyAt, sellAt, sellAsOf, buyAsOf)
  if not (listedNow(b, buyAsOf) and s and (s.qty or 0) > 0 and s.mkt and s.mkt > 0 and s.seen and s.seen >= sellAsOf - Q.FLIP_DAYS * DAY) then
    return nil
  end
  local profit = Q.FlipProfit(b.min, s.mkt, FI:CutRate(sellAt), deposit(id))
  if profit <= 0 then return nil end
  local soldPerDay = H.Stats(s, sellAsOf).soldPerDay
  return {
    id = id, buyAt = buyAt, sellAt = sellAt, buy = b.min, sell = s.mkt, profit = profit, margin = profit / b.min,
    qty = b.qty, soldPerDay = soldPerDay,
    score = soldPerDay and profit * math.min(b.qty or 0, soldPerDay) or nil,
  }
end

-- ---------------------------------------------------------------------------
-- Screens: worked out a few items at a time, kept until the market has a newer scan
-- ---------------------------------------------------------------------------

local KINDS = {}

local function packed(realm)
  return FI.Pack and FI.Pack.Items and FI.Pack:Items(realm) or nil
end

local function itemIds(realm, withPack)
  local ids, seen = {}, {}
  for id in pairs(realm.items or {}) do ids[#ids + 1] = id; seen[id] = true end
  local pack = withPack and packed(realm)
  if pack then
    for id in pairs(pack) do
      if not seen[id] then ids[#ids + 1] = id end
    end
  end
  table.sort(ids)
  return ids
end

-- what a screen's rows depend on: if any of these differ, they're worked out again
KINDS.flips = {
  key = function() local r = FI:Realm(); return { r, r.lastScan, FI.market } end,
  begin = function(job)
    local realm = FI:Realm()
    job.realm, job.cut = realm, FI:CutRate()
    job.asOf = Q.AsOf(realm, job.now)
    job.tz = LB.TzOffset(job.asOf) -- (once: it takes a few calls)
    job.ids = itemIds(realm, false)
  end,
  item = function(job, id) return flipRow(id, job.realm.items[id], job.asOf, job.cut, job.tz) end,
}

KINDS.quant = {
  key = function() local r = FI:Realm(); return { r, r.lastScan, FI.market, packed(r) } end,
  begin = function(job)
    local realm = FI:Realm()
    job.cut = FI:CutRate()
    job.asOf = Q.AsOf(realm, job.now)
    job.endT = Q.EndTime(job.asOf)
    job.ids = itemIds(realm, true)
  end,
  item = function(job, id) return quantRow(id, job.asOf, job.endT, job.cut) end,
}

KINDS.arb = {
  key = function()
    local a, b = FI:Market("home"), FI:Market("neutral")
    return { a, a.lastScan, b, b.lastScan }
  end,
  begin = function(job)
    job.markets = { home = FI:Market("home"), neutral = FI:Market("neutral") }
    job.asOf = { home = job.markets.home.lastScan or 0, neutral = job.markets.neutral.lastScan or 0 }
    local ids, seen = {}, {}
    for _, realm in pairs(job.markets) do
      for id in pairs(realm.items or {}) do
        if not seen[id] then seen[id] = true; ids[#ids + 1] = id end
      end
    end
    table.sort(ids)
    job.ids = ids
  end,
  item = function(job, id)
    local m, asOf = job.markets, job.asOf
    local a, b = m.home.items[id], m.neutral.items[id]
    if not (a and b) then return nil end
    -- (prices of items with random suffixes mix every suffix: not comparable)
    if FI.Suffix and (FI.Suffix:Variants(m.home, id) or FI.Suffix:Variants(m.neutral, id)) then return nil end
    -- both ways: a row each
    local r1 = arbRow(id, a, b, "home", "neutral", asOf.neutral, asOf.home)
    local r2 = arbRow(id, b, a, "neutral", "home", asOf.home, asOf.neutral)
    return r1, r2
  end,
}

local function sameKey(a, b)
  if not a or not b or #a ~= #b then return false end
  for i = 1, #a do if a[i] ~= b[i] then return false end end
  return true
end

---A job: the items to look at (job.ids), the next one (job.i) and the rows so far.
function Q:Begin(kind, now)
  local k = KINDS[kind]
  local job = { kind = kind, i = 0, rows = {}, now = now or time(), key = k.key() }
  k.begin(job)
  return job
end

-- Looks at the job's next items until `stopAt` (debugprofilestop ms; nil: all of them).
-- Returns true when every item has been looked at.
function Q:Step(job, stopAt)
  local item, rows = KINDS[job.kind].item, job.rows
  local did = false
  while job.i < #job.ids do
    -- the clock before each item, at least one a frame
    if stopAt and did and debugprofilestop() > stopAt then return false end
    did = true
    job.i = job.i + 1
    local r1, r2 = item(job, job.ids[job.i])
    if r1 then rows[#rows + 1] = r1 end
    if r2 then rows[#rows + 1] = r2 end
  end
  return true
end

---Every row of a screen in one go (tests, small saves).
---@return table[] rows
function Q:Find(kind, now)
  local job = self:Begin(kind, now)
  self:Step(job)
  return job.rows
end

Q.cache, Q.jobs = {}, {}

local runner = CreateFrame("Frame")
runner:Hide()
runner:SetScript("OnUpdate", function(self)
  -- one screen a frame
  local kind, job = next(Q.jobs)
  if not job then self:Hide(); return end
  if Q:Step(job, FI:WorkUntil(5)) then
    Q.jobs[kind] = nil
    Q.cache[kind] = { key = job.key, rows = job.rows, asOf = job.asOf }
    for _, fn in ipairs(job.waiting) do fn(job.rows) end
    FI:Fire("FI_QUANT_DONE", kind)
  end
end)

function Q:Fresh(kind)
  local c = self.cache[kind]
  return c ~= nil and sameKey(c.key, KINDS[kind].key())
end

---A screen's rows if they're current, else nil (and they're worked out over the next
---frames: FI_QUANT_DONE says when).
function Q:Get(kind)
  local c = self.cache[kind]
  if self:Fresh(kind) then return c.rows, c end
  self:Request(kind)
  return nil
end

---onDone(rows) when the screen's rows are current (at once if they already are).
function Q:Request(kind, onDone)
  local c = self.cache[kind]
  if self:Fresh(kind) then
    if onDone then onDone(c.rows) end
    return
  end
  local job = self.jobs[kind]
  if not (job and sameKey(job.key, KINDS[kind].key())) then
    job = self:Begin(kind)
    job.waiting = {}
    self.jobs[kind] = job
  end
  if onDone then job.waiting[#job.waiting + 1] = onDone end
  runner:Show()
end

function Q:Running(kind) return self.jobs[kind] ~= nil end

---Arbitrage needs recent scans of both markets. nil when it has them, else the market
---that's missing one: "home" or "neutral".
function Q:ArbMissing(now)
  now = now or time()
  for _, which in ipairs({ "home", "neutral" }) do
    local last = FI:Market(which).lastScan or 0
    if last == 0 or now - last > Q.ARB_FRESH then return which end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Lists from the rows
-- ---------------------------------------------------------------------------

-- a nil value sorts last either way
local function byKey(key, desc)
  return function(a, b)
    local x, y = a[key], b[key]
    if x == y then return a.id < b.id end
    if x == nil then return false end
    if y == nil then return true end
    if desc then return x > y end
    return x < y
  end
end

---Flips passing the filters, best gold a day first. f: { minGold (copper), minDays, minListed }.
---A row with no sales estimate (under 3 hours watched) fails a minimum gold a day.
function Q.FlipList(rows, f)
  f = f or Q.FLIP_FILTER
  local out = {}
  for _, r in ipairs(rows) do
    if not (f.minGold and (not r.goldDay or r.goldDay < f.minGold))
      and not (f.minDays and r.days < f.minDays)
      and not (f.minListed and r.listed < f.minListed) then
      out[#out + 1] = r
    end
  end
  table.sort(out, byKey("goldDay", true))
  return out
end

---Arbitrage routes, best score (profit x what can be bought and sold in a day) first.
function Q.ArbList(rows)
  local out = {}
  for i, r in ipairs(rows) do out[i] = r end
  table.sort(out, byKey("score", true))
  return out
end

---view "cheap" (lowest z first) or "rich" (highest first). Items with no half-life (their
---price isn't reverting) are left out unless showNoHalfLife. Also: how many were left out.
function Q.QuantList(rows, view, showNoHalfLife)
  local out, hidden = {}, 0
  for _, r in ipairs(rows) do
    if r.halfLife or showNoHalfLife then out[#out + 1] = r else hidden = hidden + 1 end
  end
  table.sort(out, byKey("z", view == "rich"))
  return out, hidden
end

-- ---------------------------------------------------------------------------
-- Slash commands: /goon flips, /goon arb, /goon quant cheap|rich. Each prints the top N.
-- ---------------------------------------------------------------------------

Q.TOP = 10

local function label(id) return FI:ItemLink(id) or FI:ItemName(id) or ("Item " .. id) end
local function perDay(n) return n and (n < 10 and ("%.1f"):format(n) or FI.Number(n)) or "-" end

local function numbers(rest)
  local out = {}
  for w in (rest or ""):gmatch("%S+") do out[#out + 1] = tonumber(w) end
  return out
end

local show = {}

function show.flips(rows, arg)
  local f = { minGold = (arg[2] or Q.FLIP_FILTER.minGold / 10000) * 10000, minDays = arg[3] or Q.FLIP_FILTER.minDays,
    minListed = arg[4] or Q.FLIP_FILTER.minListed }
  local list = Q.FlipList(rows, f)
  FI:Print("Flips: %d of %d items listed now, at least %s a day, %d days of prices and %d listed. Buy at the lowest, sell at the week's median, after the %s AH cut:",
    #list, #rows, FI.Coins(f.minGold), f.minDays, f.minListed, FI:CutText())
  for i = 1, math.min(arg[1] or Q.TOP, #list) do
    local r = list[i]
    FI:Print("  %d. %s  %s a day  (buy %s, sell %s, %+.0f%%, %s sold a day, %d listed)", i, label(r.id), FI.Coins(r.goldDay),
      FI.Coins(r.buy), FI.Coins(r.sell), r.margin * 100, perDay(r.soldPerDay), r.listed)
  end
  if #list == 0 then FI:Print("  Nothing passes. Loosen it: /goon flips <count> <min gold a day> <min days> <min listed>") end
end

function show.arb(rows, arg)
  local list = Q.ArbList(rows)
  FI:Print("Arbitrage: %d routes between Horde and Neutral that pay after the sell side's cut:", #list)
  for i = 1, math.min(arg[1] or Q.TOP, #list) do
    local r = list[i]
    FI:Print("  %d. %s  buy %s at %s, sell %s at %s: %s each (%+.0f%%), %d at the buy side, %s sold a day", i, label(r.id),
      FI.Coins(r.buy), r.buyAt == "home" and "Horde" or "Neutral", FI.Coins(r.sell), r.sellAt == "home" and "Horde" or "Neutral",
      FI.Coins(r.profit), r.margin * 100, r.qty or 0, perDay(r.soldPerDay))
  end
end

function show.quant(rows, arg, view, all)
  local list, hidden = Q.QuantList(rows, view, all)
  FI:Print("Quant, %s: %d items by the 30-day z-score (%s first); %d with no half-life %s:", view == "rich" and "rich" or "cheap", #list,
    view == "rich" and "highest" or "lowest", hidden, all and "shown" or "left out (add 'all')")
  for i = 1, math.min(arg[1] or Q.TOP, #list) do
    local r = list[i]
    FI:Print("  %d. %s  z %+.2f, now %s vs 30-day mean %s, half-life %s, net gain %s each", i, label(r.id), r.z,
      FI.Coins(r.current), FI.Coins(r.mean), r.halfLife and (("%.1f days"):format(r.halfLife)) or "-", r.gain and FI.Coins(r.gain) or "-")
  end
end

---rest: the words after the command. kind: "flips", "arb" or "quant" (quant's first word: cheap or rich).
function Q:Command(kind, rest)
  rest = (rest or ""):lower()
  local view, all
  if kind == "quant" then
    view = rest:match("^%s*(%a+)")
    rest = rest:gsub("^%s*%a+", "", 1)
    all = rest:match("%f[%a]all%f[%A]") ~= nil
  elseif kind == "arb" then
    local missing = self:ArbMissing()
    if missing then
      FI:Print("Arbitrage compares the Horde and Neutral auction houses, and needs a recent scan of both. Scan the %s auction house (the Neutral ones are Booty Bay, Gadgetzan and Everlook).",
        missing == "neutral" and "Neutral" or "Horde")
      return
    end
  end
  local arg = numbers(rest)
  if not self:Fresh(kind) then FI:Print("Working it out over a few frames...") end
  self:Request(kind, function(rows) show[kind](rows, arg, view, all) end)
end
