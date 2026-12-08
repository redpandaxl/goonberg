#!/usr/bin/env python3
"""Parity between the addon's Quant views (Quant.lua) and the Goonberg web app.

The web app (goonberg-web: goonweb/analytics.py, feature_flips.py, feature_arbitrage.py,
feature_quant.py) is the reference for the math. This script builds synthetic collector
histories (seeded, so the same every run), runs the web code on them, and writes what the
web computed next to the histories as tools/tests/fixtures/quant_parity.lua.
test_quant_parity.lua feeds the same histories to Quant.lua and compares every number.

    parity_web.py write    regenerate the fixture from the web code (needs the web checkout)
    parity_web.py check    recompute from the web code and fail if it differs from the fixture
                           (exit 0 and a note when the web checkout isn't there)

The web code is read, never changed: `git archive` of one ref of the web repo into a
temp directory. Where the checkout is: $GOONBERG_WEB, else ../goonberg-web next to this
repo. Which ref: $GOONBERG_WEB_REF, else main.
"""
import math
import os
import random
import sqlite3
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
FIXTURE = os.path.join(HERE, "fixtures", "quant_parity.lua")
DAY, HOUR = 86400, 3600
BASE = 1760000000                 # the first snapshot's time (a Thursday)
LONG_DAYS, HOURLY_DAYS = 37, 8    # six-hourly for 37 days, then hourly for 8: the last 7 days are what Flips reads
MARKETS = {"horde": 113, "neutral": 116}


def web_checkout():
    path = os.environ.get("GOONBERG_WEB") or os.path.join(os.path.dirname(REPO), "goonberg-web")
    return path if os.path.isdir(os.path.join(path, ".git")) else None


def export_web(path, ref, dest):
    """goonweb/ at `ref` of the web repo, into dest. Returns the commit it came from."""
    archive = subprocess.run(["git", "-C", path, "archive", ref, "goonweb"], check=True, stdout=subprocess.PIPE).stdout
    subprocess.run(["tar", "-x", "-C", dest], input=archive, check=True)
    return subprocess.run(["git", "-C", path, "rev-parse", "--short", ref], check=True, stdout=subprocess.PIPE, text=True).stdout.strip()


# ---------------------------------------------------------------- synthetic markets

def snapshot_times(rng, offset):
    """Six-hourly, then hourly; a few snapshots missing and one 14-hour gap in the hourly part."""
    ts, t = [], BASE + offset
    for _ in range(LONG_DAYS * 4):
        ts.append(t + rng.randint(0, 240))
        t += 6 * HOUR
    hourly = []
    for _ in range(HOURLY_DAYS * 24):
        hourly.append(t + rng.randint(0, 240))
        t += HOUR
    gap = rng.randint(40, 100)
    hourly = [x for i, x in enumerate(hourly) if not (gap <= i < gap + 14)]          # the 14-hour gap
    hourly = [x for i, x in enumerate(hourly) if i == len(hourly) - 1 or rng.random() > 0.03]  # a few missed scans
    return ts + hourly


def daily_walk(rng, kind, days, mu):
    """x[d]: the log price's offset from its level, one per day."""
    x, out = 0.0, []
    for d in range(days):
        if kind == "reverting":
            x = 0.8 * x + rng.gauss(0, 0.08)
        elif kind == "trending":
            x += 0.02 + rng.gauss(0, 0.03)
        elif kind == "zigzag":
            x = (0.1 if d % 2 else -0.1) + rng.gauss(0, 0.01)
        else:
            x = 0.0
        out.append(math.exp(mu + x))
    return out


def make_item(rng, kind, times, mu):
    """-> [(qty, p, min) | None per snapshot]. None: no row (nothing listed)."""
    days = (times[-1] - times[0]) // DAY + 2
    walk = daily_walk(rng, kind if kind in ("reverting", "trending", "zigzag") else "flat", days, mu)
    rows, q = [], rng.randint(30, 80)
    n_hourly_from = LONG_DAYS * 4
    dips = {rng.randint(n_hourly_from, len(times) - 3) for _ in range(6)} if kind == "dippy" else set()
    for k, t in enumerate(times):
        q = max(0, q - rng.randint(0, 6 if kind != "slow" else 1))
        if rng.random() < 0.04 or q < 10:
            q += rng.randint(15, 50)
        p = max(1, round(walk[(t - times[0]) // DAY] * math.exp(rng.gauss(0, 0.01))))
        qty = max(1, int(q * 0.4)) if k in dips else q
        row = (qty, p, max(1, round(p * rng.uniform(0.75, 0.98))))
        if kind == "new" and k < len(times) - 40:
            row = None
        elif kind == "sparse" and rng.random() < 0.45:
            row = None
        elif kind == "gone" and k >= len(times) - 2:
            row = None
        elif kind == "short" and k < len(times) - 2:
            row = None      # listed for the last two snapshots only: under 3 hours watched
        rows.append(row)
    return rows


ITEMS = [  # (item id, kind, price level in copper)
    (101, "reverting", 50000), (102, "reverting", 3000000), (103, "trending", 20000), (104, "flat", 8000),
    (105, "zigzag", 15000), (106, "dippy", 40000), (107, "slow", 90000), (108, "new", 12000),
    (109, "gone", 30000), (110, "sparse", 25000), (111, "short", 60000), (112, "reverting", 700),
    (113, "dippy", 250000), (114, "reverting", 120000),
]


def build_markets():
    rng = random.Random(20260207)
    out = {}
    for slug, offset in (("horde", 0), ("neutral", 5 * HOUR)):
        times = snapshot_times(rng, offset)
        items = {}
        for iid, kind, mu in ITEMS:
            # the neutral AH prices the same items 0.6x to 1.7x of the Horde one
            level = mu * (1.0 if slug == "horde" else 0.6 + (iid % 7) * 0.18)
            items[iid] = make_item(rng, kind, times, math.log(level))
        out[slug] = {"times": times, "items": items}
    return out


def build_db(path, markets):
    db = sqlite3.connect(path)
    db.executescript("""
CREATE TABLE markets (id INTEGER PRIMARY KEY, house INTEGER NOT NULL UNIQUE, key TEXT NOT NULL UNIQUE);
CREATE TABLE snapshots (id INTEGER PRIMARY KEY, market INTEGER NOT NULL, t INTEGER NOT NULL, UNIQUE (market, t));
CREATE TABLE prices (snapshot INTEGER NOT NULL, item INTEGER NOT NULL, min INTEGER NOT NULL, p INTEGER NOT NULL,
  qty INTEGER NOT NULL, PRIMARY KEY (snapshot, item)) WITHOUT ROWID;
CREATE INDEX snapshots_market_t ON snapshots (market, t);
""")
    sid = 0
    for mid, (slug, house) in enumerate(MARKETS.items(), 1):
        db.execute("INSERT INTO markets VALUES (?, ?, ?)", (mid, house, slug))
        m = markets[slug]
        for k, t in enumerate(m["times"]):
            sid += 1
            db.execute("INSERT INTO snapshots VALUES (?, ?, ?)", (sid, mid, t))
            for iid, rows in m["items"].items():
                if rows[k] is not None:
                    q, p, mn = rows[k]
                    db.execute("INSERT INTO prices VALUES (?, ?, ?, ?, ?)", (sid, iid, mn, p, q))
    db.commit()
    db.close()


# ---------------------------------------------------------------- the web's numbers

def web_numbers(web, cdb, markets):
    from goonweb import analytics, feature_arbitrage as fa, feature_flips as ff, feature_quant as fq
    out = {"flips": {}, "quant": {}, "arb": [], "arb_web": []}
    for slug in MARKETS:
        rows, _ = ff.compute(cdb, slug)
        out["flips"][slug] = {r["item"]: r for r in rows}
        scr = fq.screen(cdb, slug)
        q = {}
        for iid, st in scr.rows.items():
            # the two ways the web computes z (hourly snapshots through the daily SQL sums, and analytics.zscore) agree
            prices = [analytics.Price(t, r[1]) for t, r in zip(markets[slug]["times"], markets[slug]["items"][iid]) if r]
            zs = analytics.zscore(prices, fq.Z_DAYS, scr.end)
            assert (zs is None) == (st.z is None) and (zs is None or abs(zs - st.z) <= 1e-9 * max(1, abs(zs))), (slug, iid, zs, st.z)
            q[iid] = {"z": st.z, "mean": st.mean, "sd": st.sd, "current": st.current, "half_life": st.half_life,
                      "gain": fq.reversion_gain(st.mean, st.current, slug)}
        out["quant"][slug] = {"end": scr.end, "rows": q}
    houses = {slug: fa.load_house(cdb, slug) for slug in MARKETS}
    out["arb_web"] = fa.opportunities(houses)         # the web as it is: sold/day without the snapshot before the window
    # The same with the snapshot just before the 7-day window read too, as Flips reads it
    # (the interval crossing into the window is watched time and its sales count).
    keep = fa.SOLD_DAYS
    try:
        lead = {}
        for slug in MARKETS:
            ts = markets[slug]["times"]
            first = min(t for t in ts if t >= ts[-1] - keep * DAY)
            before = [t for t in ts if t < first and first - t <= analytics.WATCH_GAP]
            lead[slug] = (ts[-1] - max(before)) / DAY if before else keep
        # one window per house: a house's own lead, not the other's
        houses = {}
        for slug in MARKETS:
            fa.SOLD_DAYS = lead[slug]
            houses[slug] = fa.load_house(cdb, slug)
    finally:
        fa.SOLD_DAYS = keep
    out["arb"] = fa.opportunities(houses)
    out["cuts"] = {slug: analytics.cut_rate(slug) for slug in MARKETS}
    out["constants"] = {"undercut": analytics.UNDERCUT, "share": analytics.SELL_SHARE}
    # daily series, through analytics only: what the Lab's daily series feeds
    daily = {}
    rng = random.Random(77)
    for name, kind, gap in (("rev", "reverting", None), ("revgap", "reverting", 20), ("trend", "trending", None),
                            ("flat", "flat", None), ("zig", "zigzag", None), ("short", "reverting", "short")):
        n = 10 if gap == "short" else 50
        walk = daily_walk(rng, kind, n, math.log(40000))
        days = [(0, i, max(1, round(p))) for i, p in enumerate(walk) if gap != i]
        end = (days[-1][1]) * DAY
        prices = [analytics.Price(d * DAY, p) for _, d, p in days]
        w = analytics.window(prices, fq.Z_DAYS, end)
        mean = analytics.mean([p.price for p in w])
        hl = analytics.half_life(prices)
        daily[name] = {"days": [(d, p) for _, d, p in days], "endT": end,
                       "z": analytics.zscore(prices, fq.Z_DAYS, end), "mean": mean,
                       "sd": analytics.stdev([p.price for p in w]), "current": w[-1].price,
                       "half_life": hl.half_life_days if hl else None,
                       "gain": analytics.sale_net(mean, "horde") - w[-1].price}
    out["daily"] = daily
    return out


# ---------------------------------------------------------------- the fixture

def lua(v, indent=0):
    pad = "  " * indent
    if v is None:
        return "nil"
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, float):
        return "%.17g" % v
    if isinstance(v, str):
        return '"%s"' % v
    if isinstance(v, (list, tuple)):
        if all(not isinstance(x, (list, tuple, dict)) and x is not None for x in v):
            return "{ " + ", ".join(lua(x) for x in v) + " }"
        return "{\n" + "".join("%s  %s,\n" % (pad, lua(x, indent + 1)) for x in v) + pad + "}"
    if isinstance(v, dict):
        keys = sorted(v, key=lambda k: (isinstance(k, str), k))
        parts = []
        for k in keys:
            if v[k] is None:
                continue
            key = "[%d]" % k if isinstance(k, int) else k if k.isidentifier() else '["%s"]' % k
            parts.append("%s  %s = %s,\n" % (pad, key, lua(v[k], indent + 1)))
        return "{\n" + "".join(parts) + pad + "}"
    raise TypeError(type(v))


def fixture_text(web_ref, commit, markets, nums):
    data = {"markets": {}, "expect": {}}
    for slug, m in markets.items():
        data["markets"][slug] = {
            "times": m["times"],
            # per item, per snapshot: qty, market price, lowest price; 0 = not listed
            "items": {iid: [x for r in rows for x in (r or (0, 0, 0))] for iid, rows in m["items"].items()},
        }

    def flip(r):
        return {k: r[k] for k in ("buy", "sell", "profit", "margin", "sold_day", "gold_day", "listed", "data_days")}

    def arb(rows):
        return [{"item": r["item"], "buyAt": "home" if r["sell_slug"] == "neutral" else "neutral", "sellAt": "home" if r["sell_slug"] == "horde" else "neutral",
                 "buy": r["buy"], "sell": r["sell"], "profit": r["profit"], "margin": r["margin"], "qty": r["qty"],
                 "sold_day": r["sold_day"], "score": r["score"]} for r in sorted(rows, key=lambda r: (r["item"], r["sell_slug"]))]

    e = data["expect"]
    e["flips"] = {slug: {iid: flip(r) for iid, r in nums["flips"][slug].items()} for slug in MARKETS}
    e["quant"] = {slug: {"endT": nums["quant"][slug]["end"], "rows": nums["quant"][slug]["rows"]} for slug in MARKETS}
    e["arb"] = arb(nums["arb"])
    e["arb_sold_day_web"] = {"%d:%s" % (r["item"], r["sell_slug"]): r["sold_day"] for r in nums["arb_web"]}
    e["cuts"] = nums["cuts"]
    e["constants"] = nums["constants"]
    e["daily"] = nums["daily"]
    head = ("-- GENERATED by tools/tests/parity_web.py from goonberg-web %s (%s): synthetic collector histories and the\n"
            "-- numbers the web app's code computes on them. test_quant_parity.lua feeds the histories to Quant.lua.\n"
            "-- Regenerate: python3 tools/tests/parity_web.py write\n" % (commit, web_ref))
    return head + "return " + lua(data) + "\n"


def run(mode):
    path = web_checkout()
    if not path:
        print("parity_web: no goonberg-web checkout (set GOONBERG_WEB); skipped")
        return 0
    ref = os.environ.get("GOONBERG_WEB_REF", "main")
    with tempfile.TemporaryDirectory() as tmp:
        commit = export_web(path, ref, tmp)
        sys.path.insert(0, tmp)
        markets = build_markets()
        cdb = os.path.join(tmp, "collector.db")
        build_db(cdb, markets)
        nums = web_numbers(None, cdb, markets)
        text = fixture_text(ref, commit, markets, nums)
    if mode == "write":
        with open(FIXTURE, "w") as f:
            f.write(text)
        print("wrote %s from goonberg-web %s (%s)" % (os.path.relpath(FIXTURE, REPO), commit, ref))
        return 0
    old = open(FIXTURE).read() if os.path.exists(FIXTURE) else ""
    # the header names the commit: the numbers are what has to match
    strip = lambda s: s.split("return ", 1)[-1]
    if strip(old) != strip(text):
        print("parity_web: the web code at %s computes different numbers than the fixture holds; "
              "run `parity_web.py write`, then test_quant_parity.lua, and see which side moved" % commit)
        return 1
    web = {"%d:%s" % (r["item"], r["sell_slug"]): r["sold_day"] for r in nums["arb_web"]}
    diff = [r for r in nums["arb"] if web.get("%d:%s" % (r["item"], r["sell_slug"])) != r["sold_day"]]
    n = len(nums["arb"])
    print("parity_web: fixture matches the web code at %s; %d of %d arbitrage rows differ in sold/day without the snapshot before the window" % (commit, len(diff), n))
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2 or sys.argv[1] not in ("write", "check"):
        sys.exit(__doc__)
    sys.exit(run(sys.argv[1]))
