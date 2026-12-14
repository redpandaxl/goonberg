# Handoff (Dec 14, 2026)

Development moves to omapanda. This file is the state of the fork at handoff.

## Branches (fork: github.com/redpandaxl/goonberg)

| Branch | Head | What it has |
|---|---|---|
| `main` | d519781 | Upstream v0.70.0 exactly. Not pushed from here; origin/main is still 0.69.1. |
| `feat/multi-watchlists` | fffadbf on origin (local 48e30c3) | Multiple named watchlists, GTWL1 share codes (Alerts.lua). Origin already had these 3 commits rebased onto 0.70.0 (pushed Dec 8 from elsewhere); same tree as local 48e30c3, so it was left as is. |
| `feat/paper-trading` | cff7f3b | Multi-watchlists plus paper trading (Paper.lua) and paper results. Merged with 0.70.0. |
| `feat/quant-views` | 63a3dd9 | Paper-trading plus Flips, Arbitrage and Quant (Quant.lua, UI/Quant.lua, Lab views, `/goon flips`, `/goon arb`, `/goon quant cheap|rich`, z and half-life on the item profile). Merged with 0.70.0. |
| `wip/pc-0.70.0` | this commit | `feat/quant-views` plus this file. The 0.70.0 integration branch. |
| `wip/multi-select` | ecd734a | Unfinished multi-select watch (see To-do). Branched from 63a3dd9. |

Every branch is based on upstream v0.70.0 (d519781, "0.70.0: GoonbergLooter, classic disenchant tables, a faster Goon Jackpot"). The merges had no conflicts. The .toc files read `## Version: 0.70.0`; don't bump it in a PR.

The site lives in its own repo: github.com/redpandaxl/goonberg-web (private).

## Installed in WoW right now

- `E:\Blizzard\World of Warcraft\_forever_\Interface\AddOns\GoonbergTerminal` holds `feat/quant-views` at 63a3dd9 (100 files, SHA-256 checked against `git archive`, built without tools/ and .github/ like the release workflow).
- The companion addons (GoonbergShare, _Seed, _deDE, _esES, _zhCN) already matched and were not changed.
- Backups next to AddOns, in `Interface\`: `GoonbergTerminal.bak-20261207-201051` and `.old-20261207-201051` are the original 0.70.0; `.prev-20261207-201242` and `.swapped-20261207-201242` are our earlier 0.69.1 build.
- A CurseForge update will overwrite this install.
- SavedVariables were not touched.

## Tests at handoff (feat/quant-views)

- Lua: `TZ=UTC` suite, 142 of 144 pass. The 2 failures, `test_mail_days_left_frozen` and `test_sell_parse`, fail on upstream too.
- Parity against goonberg-web 0dcf787: `test_quant_parity.lua`, 598 of 598 checks pass.
- Python tools tests: 9 pass. luacheck: 112 warnings, 0 errors.

## Not yet tested

- No in-game click-through of the 0.70.0 build: watchlists, paper, Flips, Arbitrage, Quant views, and Looter together.
- `wip/multi-select` has not been run or tested at all. Its commit is half-built code.
- Real-data parity between addon and site is expected to differ: the addon uses its own scans and daily closes (up to 60 days), the site uses collector plus archived saves. Near the 30-day edge, a day can count on one side and not the other (site windows from snapshot time, addon from day start).

## To-do

1. **Multi-select watch** (Shep's ask). Market table: Ctrl-click toggles a row, Shift-click selects a range, plain click unchanged. A "Watch (N)" button with a watchlist picker plus "New list…", dedupe, and a chat line like "Added 5 items to <list> (2 already there)". With nothing selected it reads "Watch all shown (N)" and applies to every filtered row. Selection clears on filter change or after adding. Same on the site's Items page: checkboxes, select-all, watchlist select, POST then 303. Reuse the existing watchlist storage. WIP so far: Alerts.lua and UI/Overview.lua on `wip/multi-select`.
2. **Open TSM questions** (from the TSM local work, unanswered):
   - The flip operation setup.
   - The Pyrite item mapping.
   - The TSMLocalProbe probe.
   - The Pawn addon conflict.
3. Push `main` to 0.70.0 on the fork if wanted. Upstream PR not approved yet.
