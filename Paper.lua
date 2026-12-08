-- Goonberg Terminal: paper trading. A watchlist snapshotted at a time, bought on paper
-- then (X of each item, or a gold budget split evenly), then sold on the days after,
-- at most a share of each day's estimated sales, until an exit rule. What's left at
-- the exit is still held: marked to market, not counted as sold.
-- Saved: the trades themselves only (realm.paper, on your faction's market like the
-- watchlists). Results are worked out when asked, from the price history, like the Lab.
-- The same replay serves a backtest (opened in the past) and a forward trade (opened
-- now, looked at as days go by).
---@type string, GoonbergTerminal
local _, FI = ...
---@class GT.Paper
local P = {}
FI.Paper = P
local LB = FI.Lab

local DAY = 86400
P.SELL_SHARE = LB.SHARE -- of a day's estimated sales one player can sell (the Lab's tenth)

local function home() return FI:Market("home") end

local function trades()
  local realm = home()
  realm.paper = realm.paper or {}
  return realm.paper
end

-- ---------------------------------------------------------------------------
-- Days: local days, as the Lab counts them
-- ---------------------------------------------------------------------------
local function exitDay(exit, openDay)
  if not exit then return nil end
  if exit.kind == "after" then return openDay + exit.days end
  if exit.kind == "day" then
    local ahead = (exit.dow - LB.Weekday(openDay)) % 7
    return openDay + (ahead == 0 and 7 or ahead) -- the next such day, not the opening day
  end
  return nil -- target: when the return gets there
end

-- ---------------------------------------------------------------------------
-- Buying at the snapshot
-- ---------------------------------------------------------------------------
-- The scan's depth when the snapshot is that scan or later: only the latest scan's depth
-- is kept (and only trusted from the scan that made it), so a snapshot before it has none.
local function depthAt(it, opened)
  if not it or not it.d or not it.d[1] or not it.dt or it.dt ~= it.seen then return nil end
  if opened < it.dt then return nil end
  return it.d
end

-- Units in a depth list (flat price, quantity pairs)
local function stored(depth)
  local n = 0
  for i = 2, #depth, 2 do n = n + depth[i] end
  return n
end

-- Cost of `qty` units bought up the depth (cheapest first).
-- Past the last level kept (10 at most) the rest is bought at that level's price.
local function walk(depth, qty)
  local cost, got, last = 0, 0, nil
  for i = 1, #depth, 2 do
    local p, q = depth[i], depth[i + 1]
    local take = math.min(q, qty - got)
    cost, got, last = cost + take * p, got + take, p
    if got >= qty then break end
  end
  if got < qty and last then cost, got = cost + (qty - got) * last, qty end
  return cost, got
end

-- How many units `budget` buys up the depth
local function walkBudget(depth, budget)
  local spent, got, last = 0, 0, nil
  for i = 1, #depth, 2 do
    local p, q = depth[i], depth[i + 1]
    local can = p > 0 and math.floor((budget - spent) / p) or q
    local take = math.min(q, can)
    spent, got, last = spent + take * p, got + take, p
    if take < q then return got, spent end
  end
  if last and last > 0 then
    local more = math.floor((budget - spent) / last)
    spent, got = spent + more * last, got + more
  end
  return got, spent
end

-- The market price at a time, from the item's history (the newest scan up to it), when
-- the Lab's daily series leaves that day out as an odd one
local function priceAt(itemID, t)
  local realm = FI:Realm()
  local it = FI.Pack:Walk(realm, itemID, realm.items[itemID], t - 14 * DAY)
  local h = it and it.h
  if not h then return nil end
  for i = #h - FI.History.STRIDE + 1, 1, -FI.History.STRIDE do
    if h[i] <= t and h[i + 1] > 0 then return h[i + 1] end
  end
  return nil
end

-- The flat price to buy an item at a snapshot: the Lab's daily price for that local day
-- (as of the snapshot, so nothing later counts), else the newest scan up to it
local function flatPrice(itemID, opened, now)
  local t = math.min(opened, now)
  local s = LB:Series(itemID, t)
  local price = s and s.price[LB.DayNumber(opened, now)]
  if not price then price = priceAt(itemID, t) end
  if price and price > 0 then return price end
  return nil
end

-- What a leg was bought from: "ladder" (the snapshot scan's depth), "short" (the depth
-- ran out before qty: the rest at the dearest level kept), or "flat" (no depth: price * qty)
local function openLegs(ids, size, opened, now)
  local realm = FI:Realm()
  local priced = {}
  for _, id in ipairs(ids) do
    local flat = flatPrice(id, opened, now)
    if flat then priced[#priced + 1] = { id = id, flat = flat, depth = depthAt(realm.items[id], opened) } end
  end
  local legs, skipped = {}, {}
  local have = {}
  for _, p in ipairs(priced) do have[p.id] = true end
  for _, id in ipairs(ids) do if not have[id] then skipped[#skipped + 1] = id end end
  -- (a gold budget is split evenly over the items that have a price)
  local share = size.gold and #priced > 0 and size.gold / #priced
  for _, p in ipairs(priced) do
    local qty, cost, buy
    if size.qty then
      qty = size.qty
      if p.depth then
        cost = walk(p.depth, qty)
        buy = stored(p.depth) < qty and "short" or "ladder"
      else
        cost, buy = p.flat * qty, "flat"
      end
    elseif p.depth then
      qty, cost = walkBudget(p.depth, share)
      buy = stored(p.depth) < qty and "short" or "ladder"
    else
      qty = math.floor(share / p.flat)
      cost, buy = qty * p.flat, "flat"
    end
    if qty >= 1 then
      legs[#legs + 1] = { itemID = p.id, qty = qty, cost = cost, costEach = cost / qty, buy = buy }
    else
      skipped[#skipped + 1] = p.id
    end
  end
  return legs, skipped
end

-- ---------------------------------------------------------------------------
-- Opening, finding, deleting
-- ---------------------------------------------------------------------------
local function find(name)
  local key = tostring(name or ""):lower()
  for i, t in ipairs(trades()) do
    if t.name:lower() == key then return i end
  end
end

---Opens a paper trade on a watchlist (nil: the active one).
---@param size table { qty = units of each item } or { gold = copper, split evenly }
---@param exit table? { kind = "day", dow = 1..7 } | { kind = "after", days = n } | { kind = "target", pct = n }
---@param opened integer? the snapshot time (nil: now; earlier: a backtest)
---@return table? trade
---@return string? why  "noname", "exists", "nolist", "empty", "size"
---@return table? skipped  item IDs with no price at the snapshot
function P:Open(name, list, size, exit, opened, sellShare)
  name = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if name == "" then return nil, "noname" end
  if find(name) then return nil, "exists" end
  if not size or not ((size.qty and size.qty >= 1) or (size.gold and size.gold > 0)) then return nil, "size" end
  local names = FI.Alerts:WatchlistNames()
  local listName
  for _, n in ipairs(names) do if list and n:lower() == list:lower() then listName = n end end
  if not list then listName = FI.Alerts:ActiveWatchlist() end
  if not listName then return nil, "nolist" end
  local ids = FI.Alerts:WatchlistItems(listName)
  if #ids == 0 then return nil, "empty" end
  local now = time()
  opened = math.min(opened or now, now)
  local legs, skipped = openLegs(ids, size, opened, now)
  if #legs == 0 then return nil, "noprice", skipped end
  local t = { name = name, list = listName, opened = opened, exit = exit,
    sellShare = sellShare or self.SELL_SHARE, legs = legs }
  local all = trades()
  all[#all + 1] = t
  return t, nil, skipped
end

function P:Get(name)
  local i = find(name)
  return i and trades()[i] or nil
end

function P:List()
  local out = {}
  for i, t in ipairs(trades()) do out[i] = t end
  return out
end

function P:Delete(name)
  local i = find(name)
  if not i then return false end
  table.remove(trades(), i)
  return true
end

-- ---------------------------------------------------------------------------
-- The replay
-- ---------------------------------------------------------------------------
-- Every leg's prices and sales, one local day at a time, from the day after opening to
-- `now`. Selling stops for the whole trade when the exit rule is met; what's left is
-- still held and marked to market at the last daily price up to then.
local KEYS = { "invested", "proceeds", "realized", "unrealized", "sold", "left", "qty" }

---A paper trade's results at `now` (nil: now): per leg and in total.
function P:Results(trade, now)
  now = now or time()
  local openDay, today = LB.DayNumber(trade.opened, now), LB.DayNumber(now, now)
  local planned = exitDay(trade.exit, openDay)
  local target = trade.exit and trade.exit.kind == "target" and trade.exit.pct
  local legs = {}
  for i, leg in ipairs(trade.legs) do
    legs[i] = { leg = leg, s = LB:Series(leg.itemID, now) or { price = {}, sold = {}, dep = 0 },
      left = leg.qty, sold = 0, proceeds = 0, mark = leg.costEach }
  end
  local endDay, exited, soldOut = today, false, false
  for d = openDay + 1, today do
    local allSold, invested, value = true, 0, 0
    for _, L in ipairs(legs) do
      local price = L.s.price[d]
      if price and L.left > 0 then
        local n = math.min(L.left, math.floor((L.s.sold[d] or 0) * trade.sellShare))
        if n > 0 then
          L.proceeds = L.proceeds + n * LB.SaleNet(price, L.s.dep)
          L.sold, L.left = L.sold + n, L.left - n
        end
      end
      if price then L.mark = price end
      if L.left > 0 then allSold = false end
      invested = invested + L.leg.cost
      value = value + L.proceeds + L.left * L.mark
    end
    if allSold then endDay, soldOut = d, true; break end
    if planned and d >= planned then endDay, exited = d, true; break end
    if target and invested > 0 and (value - invested) / invested * 100 >= target then
      endDay, exited = d, true
      break
    end
  end
  local out, tot = {}, {}
  for _, k in ipairs(KEYS) do tot[k] = 0 end
  local days = endDay - openDay
  for i, L in ipairs(legs) do
    local leg = L.leg
    local r = {
      itemID = leg.itemID, qty = leg.qty, buy = leg.buy,
      invested = leg.cost, proceeds = L.proceeds,
      realized = L.proceeds - leg.costEach * L.sold,
      unrealized = L.left * (L.mark - leg.costEach),
      sold = L.sold, left = L.left, mark = L.mark, days = days,
    }
    r.pnl = r.realized + r.unrealized
    r.pct = leg.cost > 0 and r.pnl / leg.cost * 100 or nil
    r.perDay = days > 0 and r.pnl / days or nil
    out[i] = r
    for _, k in ipairs(KEYS) do tot[k] = tot[k] + r[k] end
  end
  tot.days = days
  tot.pnl = tot.realized + tot.unrealized
  tot.pct = tot.invested > 0 and tot.pnl / tot.invested * 100 or nil
  tot.perDay = days > 0 and tot.pnl / days or nil
  tot.exited, tot.soldOut = exited, soldOut
  tot.exitDay = planned
  return { trade = trade, legs = out, total = tot, openDay = openDay, endDay = endDay }
end

-- ---------------------------------------------------------------------------
-- /goon paper
-- ---------------------------------------------------------------------------
local DOW = {}
for i, n in ipairs(LB.DAY_NAMES) do DOW[n:lower()] = i end
for i, n in ipairs(LB.DAY_FULL) do DOW[n:lower()] = i end

local USAGE = "Usage: /goon paper open <name> [qty|gold] [exit day <weekday>|exit after <days>|exit target <pct>%] [list <watchlist>]  |  /goon paper list  |  /goon paper show <name>  |  /goon paper delete <name>"

-- "exit day wed", "exit after 3", "exit target 10%" from the end of the open arguments
local function takeExit(text)
  local head, dow = text:match("^(.-)%s+exit%s+day%s+(%a+)%s*$")
  if head then
    local d = DOW[dow:lower()]
    if not d then return nil, "badday" end
    return head, nil, { kind = "day", dow = d }
  end
  local n
  head, n = text:match("^(.-)%s+exit%s+after%s+(%d+)%s*$")
  if head then
    if tonumber(n) < 1 then return nil, "badexit" end
    return head, nil, { kind = "after", days = tonumber(n) }
  end
  head, n = text:match("^(.-)%s+exit%s+target%s+([%d%.]+)%%?%s*$")
  if head then return head, nil, { kind = "target", pct = tonumber(n) } end
  if text:lower():find("%sexit%f[%A]") then return nil, "badexit" end
  return text
end

local function money(c) return FI.Money(c, true) end

local function exitText(exit)
  if not exit then return FI.Tr("no exit") end
  if exit.kind == "day" then return FI.Tr("exit %s"):format(FI.Tr(LB.DAY_FULL[exit.dow])) end
  if exit.kind == "after" then return FI.Tr("exit after %d days"):format(exit.days) end
  return FI.Tr("exit at %g%%"):format(exit.pct)
end

local BUY_TEXT = {
  ladder = "bought up the scan's depth",
  short = "bought up the scan's depth, past its last level",
  flat = "flat-priced",
}

function P:Show(name)
  local t = self:Get(name)
  if not t then return FI:Print("There's no paper trade called %s.", name) end
  local r = self:Results(t)
  local tot = r.total
  FI:Print("Paper trade %s (%s, opened %s, %s): %s", t.name, t.list, date("%b %d %H:%M", t.opened), exitText(t.exit),
    FI.Tr(tot.soldOut and "all sold" or (tot.exited and "exited" or "open")))
  for _, l in ipairs(r.legs) do
    FI:Print("  %s: %d bought for %s (%s), %d sold, %d left marked at %s. Realized %s, unrealized %s, %s%%",
      FI:ItemLink(l.itemID) or FI:ItemName(l.itemID), l.qty, money(l.invested), FI.Tr(BUY_TEXT[l.buy] or ""), l.sold, l.left,
      money(l.mark), money(l.realized), money(l.unrealized), l.pct and ("%.1f"):format(l.pct) or "-")
  end
  FI:Print("  Total: invested %s, realized %s, unrealized %s (left held, marked to market), %s%% over %d days, %s a day",
    money(tot.invested), money(tot.realized), money(tot.unrealized), tot.pct and ("%.1f"):format(tot.pct) or "-",
    tot.days, tot.perDay and money(tot.perDay) or "-")
end

function P:Command(rest)
  rest = (rest or ""):gsub("^%s+", ""):gsub("%s+$", "")
  local sub, arg = rest:match("^(%S+)%s*(.*)$")
  sub = (sub or ""):lower()
  if sub == "list" then
    local all = self:List()
    if #all == 0 then return FI:Print("No paper trades yet. %s", FI.Tr(USAGE)) end
    for _, t in ipairs(all) do
      local tot = self:Results(t).total
      FI:Print("%s (%s, opened %s, %s): invested %s, profit %s, %s%%", t.name, t.list, date("%b %d", t.opened),
        exitText(t.exit), money(tot.invested), money(tot.pnl), tot.pct and ("%.1f"):format(tot.pct) or "-")
    end
  elseif sub == "show" then
    self:Show(arg)
  elseif sub == "delete" then
    if self:Delete(arg) then FI:Print("Paper trade %s deleted.", arg)
    else FI:Print("There's no paper trade called %s.", arg) end
  elseif sub == "open" then
    -- [list <watchlist>] at the end, then the exit rule before it
    local text, list = arg:match("^(.-)%s+list%s+(.+)$")
    text = text or arg
    local head, why, exit = takeExit(text)
    if not head then
      if why == "badday" then return FI:Print("Which day? Use a weekday, like: exit day Wednesday") end
      return FI:Print(USAGE)
    end
    local name, sizeText = head:match("^(%S+)%s*(.-)%s*$")
    if not name then return FI:Print(USAGE) end
    local size = { qty = 1 }
    if sizeText ~= "" then
      local n = tonumber(sizeText)
      if n and n >= 1 and n == math.floor(n) then size = { qty = n }
      elseif sizeText:lower():match("[gsc]") and FI.ParseMoney(sizeText) then size = { gold = FI.ParseMoney(sizeText) }
      else return FI:Print("'%s' isn't a number of each item or an amount of gold (like 50g).", sizeText) end
    end
    local t, openWhy = self:Open(name, list, size, exit)
    if not t then
      if openWhy == "exists" then return FI:Print("There's already a paper trade called %s.", name) end
      if openWhy == "nolist" then return FI:Print("There's no watchlist called %s.", list or "") end
      if openWhy == "empty" then return FI:Print("That watchlist is empty.") end
      return FI:Print("None of that watchlist's items has a price at that time.")
    end
    self:Show(t.name)
  else
    FI:Print(USAGE)
  end
end
