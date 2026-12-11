# Gold WQ Planner

World of Warcraft Retail addon (Midnight, patch 12.1.x). If you play many alts and want every gold-reward world quest on every character, it does three things:

- scans gold world quests on each character you log in and stores them account-wide,
- remembers which alt has already completed which quest,
- plans which alts should do which quests: urgent (expiring) quests first, max-level alts first, low-level alts optional.

It has no libraries and no hard dependencies. ElvUI is supported (skin and a DataText).

## Install

Copy the `GoldWQPlanner` folder into `World of Warcraft\_retail_\Interface\AddOns\` and restart the game (or `/reload`).

## Slash commands

| Command | Action |
| --- | --- |
| `/goldwq` or `/gwqp` | Toggle the window (`/gwqp` works in place of `/goldwq` in every command below) |
| `/goldwq scan` | Scan world quests on this character now |
| `/goldwq reset` | Delete all stored data (asks first) |
| `/goldwq debug` | Log every quest on the Midnight maps and why it's kept or skipped, then show the log |
| `/goldwq log` | Show the debug log in a copyable window (`/goldwq log clear` empties it) |
| `/goldwq warn <minutes>` | Warn (chat, on-screen, sound) when one of this character's planned quests expires within that many minutes (default 30; `0` = off) |
| `/goldwq timer` | Turn the quest timer window on/off |
| `/goldwq switch` | Turn the switch-alt alert on/off (on by default) |
| `/goldwq pause` | Pause / resume all reminders, alerts and the timer window (same as the **Pause** button) |
| `/goldwq time` | How much time you have today; the plan counts down from it (same as the **Time** button) |
| `/goldwq route` | Waypoints for this character's quests until the next switch; again to clear (same as the **Route** button) |
| `/goldwq export` | Show your data as a string to copy, to use the addon on another machine |
| `/goldwq import` | Paste a string exported on another machine; it's merged with this machine's data |
| `/goldwq alert` | Turn the login reminder on/off: about 20 seconds after you log in, chat lists this character's urgent (Step 0) quests (on by default) |
| `/goldwq help` | List commands |

## Sending a debug log

1. Go to a Midnight zone (ideally one where you see the problem on the world map) and type `/goldwq debug`.
2. In the window that opens, click the text, press **Ctrl+A**, then **Ctrl+C**, and paste it into the chat.

The log also records scans, skipped or empty scans, quest timings and addon errors as you play (last 500 lines). It's saved with the addon's data, so after a `/reload` or logout it's also in `World of Warcraft\_retail_\WTF\Account\<account>\SavedVariables\GoldWQPlanner.lua`.

You can also open it from the addon compartment (the addon button next to the minimap): click **Gold WQ Planner**; hovering shows the gold quests left on the current character.

At the top, **Step 0 — Urgent** collects every quest expiring within the urgent window (default 12h), one row per quest: "0.1 Undercover Hunt · Slayer's Rise", how many alts still need it, the gold per alt (×N), time left and total time. Click a quest row to list those alts (and set a waypoint for the one you're on). Those quests aren't repeated below; each alt's other quests follow in the regular steps.

Step 0 times include each alt's flight into the zone and login, so the quest rows add up to the Step 0 total.

The totals line also shows **Today: …g from N quests**: gold from gold world quests turned in on any alt since the daily reset.

An alt whose data is more than a day old shows **scanned 2d ago** (orange) in its row's Quests column: its plan may still list quests it already did or can't do until it logs in again.

On your current character, click a **zone row** for waypoints: with the TomTom addon, one per quest in route order; without it, a waypoint on the first quest of the run. A Tips line says when some quests' rewards are still loading (they join the plan once loaded).

**Route** (Plan tab and Mini window, or `/goldwq route`): waypoints for this character's quests up to the next switch, in walking order. Urgent quests come first; if another alt has urgent quests too, the route stops after yours (or after the soonest ones, when the switch alert would send you over early); otherwise it carries on through the rest of this character's plan. A Special Assignment that's still locked gets the extra world quests it needs (nearest first, gold or not, never elites) put in front of it. The first zone starts at the quest nearest to you. With TomTom you get one numbered waypoint per quest and the arrow on the first; without it, the game's map pin on the next quest. It follows your turn-ins, clears itself when it's time to switch, and only removes waypoints it added. Click again to clear.

**Another machine**: `/goldwq export` shows a string with your alts, quests, timings, your own quest times, hidden quests and settings; copy it (Select all, Ctrl+C). On the other machine, `/goldwq import`, paste (Ctrl+V) and click Import. It's merged, not overwritten: for each alt the newer scan wins (finished quests are combined, and your include / priority choices stay), for each quest the newer sighting wins, timing averages keep the side with more samples, and settings come from the import. Window positions and the debug log stay local. (Copying `WTF\Account\<account>\SavedVariables\GoldWQPlanner.lua` while the game is closed also works, but replaces everything.)

Special Assignments show as "SA <name>" with "+N to unlock" when that alt still needs quests in the zone; hover for the full title. Rows you can click for a waypoint (your current character) have a map pin. Long times show as hours ("16h 43m"). The **Tips** section folds away with a click.

The rest of the **Plan** tab is your route, in order: "Step 1 — <alt>", then numbered zones ("1.1 Zul'Aman") and their quests, under column headers (Reward, Time left, Est.). Click an alt's row to collapse or expand it (remembered between sessions), or use **Expand all / Collapse all**. The totals line shows gold and time for the whole route; the **Tips** section above it summarises urgent quests, Special Assignments, the best single character and alts that need a fresh login.

An alt shows "No WQs seen (tick to add)" on the Alts tab until a scan on it sees a Midnight world quest or it has completed one. Ticking it forces it into the plan anyway. Scans are skipped inside instances; in places where the quest data doesn't load (some PvP areas) the alt shows "No data here - rescanning" and the addon retries and rescans on the next zone change.

At the top right of the window, **Scan now** rescans (same as `/goldwq scan`), and the **padlock** locks the window: while locked, Esc and other panels don't close it, it can't be dragged, and it reopens after `/reload` or login if it was open. Click the padlock again to unlock.

**Display modes**: the **Full / Mini / Micro** buttons next to Scan now switch between the full window, a compact 320x320 window (this character's remaining quests in route order, click for a waypoint, Shift-click to set a time) and a one-line bar (`WQ 5 left · 4,045g · Next: Pandoh`, red `!` when this character has Step 0 work; hover for the next quests; left-click switches to Mini, right-click to Full — click "Micro" there to bring the bar back; Shift-click instead for a quick look that keeps the bar and stays in Micro mode; close it with the same Shift-click, Esc, the ✕, `/goldwq`, or "Micro" in its toggle). `/goldwq` opens or closes the current mode. Each mode remembers its own position; the padlock applies to all (the Micro bar is never closed by Esc and reopens after `/reload` even when unlocked).

**Pause** (not in the mood for gold WQs): the **Pause** button next to the tabs, or `/goldwq pause`, turns off the login reminder, expiry warnings, switch alerts and the timer window until you click it again. The window titles say "(paused)" and the Plan's Tips line reminds you. Scanning and quest timing keep running, so the plan is up to date when you resume.

**Switch alert**: when the character you're on has no urgent (Step 0) quests left but other alts do, the addon tells you to switch, in chat and as an on-screen raid-warning message with a sound: who to log in, how many urgent quests on how many alts, when the first expires and how much urgent work is left ("Running out of time!" when it barely fits). It also tells you to switch while you still have urgent quests here, if they expire at least 1 hour after the other alts' urgent quests, those alts' work fits before yours run out, and finishing here first would risk the sooner quests (your urgent work here plus their sooner quests would take more than three quarters of the time left). With time to spare it stays quiet, so you do each alt in one visit. The message then adds what to come back for (e.g. 1h left on the other alts, 5h left here: do the 1h quest everywhere first). It repeats every 10 minutes while you stay on that character. When a character has nothing left at all, it says once who to log in next. `/goldwq switch` turns it off.

**Next login**: the Plan tab, tooltips and a login chat message say which alt to log in next (the first other alt in plan order); when the current character has nothing left, the login message names it.

The window has four tabs: **Plan**, **Quests**, **Alts** and **Options**. Clicking a quest row on the Plan tab sets a map waypoint, if the row belongs to the character you are logged in on. The addon is also listed in the Blizzard AddOns settings and registers a LibDataBroker launcher when LibDataBroker is present. With ElvUI loaded, a "Gold WQ" DataText shows the gold still available to the current character.

## How the plan is computed

The active world quest set is the same for every character, and gold is paid per character, so doing a gold quest on N alts earns N times the gold. The only cost is playtime.

1. **Eligible alts**: explicitly included alts, or max-level alts, or any alt when "Include low-level alts" is on. An alt must have seen world quests at least once ("WQs unlocked"). Order: max level first, then level, then name.
   - **Low-level alts get different rewards** (other quests pay gold, other amounts). Each low-level alt's scan keeps its own rewards, and the plan uses those for it: only quests that pay that alt gold, at its own amount. A quest it hasn't scanned yet isn't planned for it, so log in on it once. Its scans never change the gold shown for max-level alts, and a quest only low-level alts get gold from shows `low-level` on the Quests tab and isn't planned for max alts.
2. **Candidate quests**: not expired, gold reward at or above the minimum, and not hidden by the type filters (PvP, pet battle, profession, elite, dungeon/raid).
3. **Bundles**: for each eligible alt and zone, the quests that alt has not completed (or is locked out of). Cost is the sum of each quest's estimated minutes for that alt (measured, see below, or minutes-per-quest) plus travel-per-zone. Each alt also pays a login cost once.
4. **Urgent**: a quest is urgent when it expires within the configured number of hours (default 12).
5. **Zones and sub-areas**: quests are grouped by their zone, with sub-areas counted as part of it (Slayer's Rise, Val and Naigtal belong to Voidstorm), so one zone run means one flight. Quest rows show the sub-area in grey ("Undercover Hunt · Slayer's Rise").
5. **Rest of an urgent quest's zone**: when an alt does an urgent (Step 0) quest in a zone, its other quests in that zone come right after Step 0, before its other zones, with no second flight counted ("already here after Step 0").
5. **Route within a zone**: a zone's quests are listed as a short walking path, starting at the one that expires first and always going to the nearest next (when all their map positions are on the same map). Special Assignments stay last.
6. **Ordering**: urgent bundles first, then everything else. Urgent bundles go in waves by expiry (each wave spans less than 1 hour): soonest first, above alt priority, the same rule the switch alert uses. Within each wave or group, max-level alts come before low-level alts, then bundles are ranked by gold per minute (urgent gold per minute for urgent bundles). Ties favour an alt that is already logged in. On the character you're playing, the zone you're standing in comes first, marked "(you're here)" (sub-areas count as their zone). Not while resting in a city or inn: Silvermoon is part of Eversong Woods on the map, so a trip to the hub would otherwise put Eversong first.
6. **Time today / daily budget** (optional, see More options): bundles that do not fit are marked "later". Urgent bundles that do not fit are flagged "will expire - over budget".
7. **Advice** lines at the top of the Plan tab summarise urgent gold, the all-in estimate, the best single character, budget status, and alts with stale data.

## Special Assignments

Special Assignments (Capstone world quests, title "Special Assignment: ...") are included even when they pay little or no direct gold, because their main reward is a weekly cache (gold, crests, gear). They're detected by their quest tag, with the title as a fallback.

- They're planned ahead of ordinary gold quests, after the urgent ones (Step 0). Their reward shows as `cache` or `34g + cache`.
- Each one unlocks **per character** after 3 other world quests in its zone. It's planned for every eligible alt, placed last in that alt's zone run. The other gold quests in the run, plus gold quests that alt already completed in the zone, count toward the 3. If that's short, the row shows `(+N other WQ here to unlock)` and the extra quests' time is added to the estimate. (Non-gold quests the alt did earlier aren't tracked, so the count can be pessimistic.) An alt that hasn't unlocked one yet is never marked "locked out" of it.
- The minimum-gold and elite filters don't hide them. Turn them off with **Include Special Assignments** on the Options tab.

## Measured quest times

The addon times every Midnight world quest you do (gold or not; pet battles and profession quests excluded), on every alt: from entering the quest area to turning it in, pausing while you are outside the area. It also measures the gap between finishing one quest and starting the next (travel).

- Each quest keeps its own moving average (account-wide), weighted towards your last ~10 runs.
- Each alt gets a speed factor (shown on the Alts tab, e.g. `0.8x` faster, `1.4x` slower) after 3 timed quests, so undergeared alts are planned with longer times.
- Each quest's estimate comes from, best first: its own measured average; **your own time for it** (Shift-click a quest row on the Plan or Quests tab and type minutes; empty clears); **Minutes per long quest** for untimed elite / world boss / Special Assignment quests (default 10); your overall measured average (after 3 samples); then **Minutes per quest** (default 4). Rows estimated from Options are marked `*`; the tooltip says which source a quest uses.
- **Quest timer window**: pops up while a world quest is being timed (after 5 seconds in its area, so flying over doesn't trigger it), one line per quest with a live timer (`1:23 / avg 2:10` once the quest has a measured average, scaled to this alt's speed; orange when slower), `paused` when you leave the area, `not timed` if it was already active at a loading screen, and the result (`recorded 1:17`, `too short`, `outlier`) for a few seconds after turn-in. Drag to move (when unlocked; click-through when locked). Turn it off in Options or with `/goldwq timer`.
- **Hide a quest**: the **Hide** button on a Quests tab row takes that quest out of the plan on every alt. It also doesn't count toward a Special Assignment's unlock in the plan (the game's own count still drops if you do it anyway). Hidden quests stay on the Quests tab, greyed out with "(hidden)", at the bottom; **Show** brings them back. Hiding sticks when the quest comes back another week, and the Plan's Tips line counts them ("hidden by you"). Hiding a Special Assignment hides its locked map-icon copy too.
- **Quests tab, Avg time**: timed quests show their average and number of timed runs, e.g. `2m 21s (3)`. Untimed quests show the estimate in grey: `4m*` from Options, `~2m 30s` from your overall average, `5m (you)` for your own. Hover a row for its timing data (runs, average, fastest / slowest, last run and who did it, and what the plan uses for this character); click it to print the same to chat.
- Samples under 15 seconds or over 45 minutes are ignored, as is a run more than 3x a quest's established average (AFK in the area). A quest that was already active at a login or `/reload` (or within 10 seconds of the loading screen), or running during a loading screen, is not timed. Neither is a quest whose objectives are already partly done when timing starts (you came back to it after a disconnect, `/reload` or logout away from its area), since only the rest would be timed.
- Doing overlapping world quests at the same time splits the shared time between them, so stacking quests doesn't make an alt look slow.
- An alt's speed is only judged against quests that already have timed runs, and quest averages are stored relative to an average-speed alt, so a slow alt's runs don't inflate the estimate for your other alts.
- Travel gaps (up to 5 min) are only recorded when the next quest is completed; flying through a quest area doesn't count.
- **Zone travel** is measured too: from your last turn-in in one zone to starting a quest in another (portals and loading screens included, up to 15 min). After 3 samples it replaces **Minutes of travel per zone**.
- **Login time** is measured from entering the world after a real login (not `/reload`) to starting your first quest, minus your average zone travel. After 3 samples it replaces **Minutes per alt login**.
- The Options tab shows "(measured: …, used instead)" next to those two settings once their measurements are in use.
- Next to **Reset measured times**, the Options tab counts the timed quests so far and how many more samples each average (quest average, walk between quests, zone travel, login) needs before it replaces the Options value. The Plan's `*` legend says how many more timed quests the quest average needs.
- Non-gold quests count because rewards rotate (a quest timed today for resources already has a time when it gives gold) and because time spent on them is no longer counted as travel between gold quests.
- Turn it off or reset it on the Options tab.

## Faction / renown locked quests

Some world quests only show for some characters (for example faction-gated quests in the Voidstorm). The addon detects this per alt automatically: if another alt has seen a quest for at least 5 minutes and this alt's scan of the same, loaded map does not list it (and it hasn't completed it), the quest is marked locked for this alt and left out of its plan. If the alt later sees the quest (new faction, renown unlocked), the lock clears on the next scan. An alt that hasn't logged in since a quest appeared is assumed able to do it until its next scan.

## More options

- **Time today** (the **Time** button on the Plan tab, or `/goldwq time`): at your first login after the daily reset, a small window asks how much time you have for gold WQs: **30m / 1h / 2h / 3h**, **Until** a clock time (`22:30`, `2230`, `10:30pm`), **No limit**, or **Same as yesterday**. Every choice becomes an end time, so the plan counts down as you play: with 20 minutes left it plans 20 minutes. The zone you're standing in isn't cut off partway: if you started it in time it may run over. A time without am/pm means the next one within 12 hours (`10:30` typed in the evening is 22:30). A choice made shortly before the daily reset carries on past it: you aren't asked again until 4 hours after picking it (or after the time you picked, if that's past the reset). The plan fills it in order (urgent first, then best gold per minute); what doesn't fit is marked **later** and left out of the totals, the next-login line, the route and the switch alerts. Urgent quests that don't fit are flagged "will expire - over budget". When the time runs out, chat says so once and the Tips line shows "Time's up for today" with what's still open; the Time button turns red. The button and the Mini window show the time left. **Later** closes the window until your next login; untick **Ask me each day** (in the window or on Options, next to the daily budget) to stop the prompt. It doesn't ask while paused.
- **Daily budget** (Options, "Daily budget, minutes"; 0 = none): a fixed amount used on days you haven't picked a time. Unlike the Time button it doesn't count down: it's the size of the plan from now.
- **Alt priority** (Alts tab, High / Normal / Low; left-click raises, right-click lowers): high alts are planned before others, low after. Urgent (Step 0) work still comes first.
- **Exclude world bosses (group content)** (Options): hides world bosses separately from elite quests.
- **World bosses** don't count toward a Special Assignment unlock: confirmed for "Lair:" bosses, and forum reports say outdoor bosses don't either (not yet confirmed in-game).
- **Scanning**: a full scan of all Midnight maps runs at login, on Scan now, on zone changes and every 10 minutes; in between, quick scans only check maps that had quests. Opening the world map also rescans (it loads reward data).

See `GoldWQPlanner/CHANGELOG.md` for what changed in each version.

## Known limitations

- Each alt must log in once (and again later) to record its world quest completions. The addon cannot read another character's quest flags.
- Gold reward data loads asynchronously. Quests whose reward has not loaded yet are not planned until it does (the scanner retries a few times; `/goldwq scan` retries on demand).
- Completion and expiry times are estimates derived from the quest time left at scan time.
- Nothing is scanned and the window cannot be opened during combat.
- Map IDs for the Midnight zones are hard-coded in `Scanner.lua`, plus all child maps of Quel'Thalas. If Blizzard changes them, update `ZONE_MAPS`.

## Development

`Planner.lua` is pure Lua 5.1 with no WoW API calls. Run the tests from the addon folder with a plain Lua 5.1 interpreter:

```
lua tests/planner_spec.lua
```
