# Changelog

## Unreleased

### Fixed
- **Prey quests** ("Prey: ...", your own hunt) were planned for every alt. They're now only planned for the character that saw them. They also no longer count toward a Special Assignment's unlock, and aren't picked as the extra quests for one.
- **Mini window**: a long Special Assignment title no longer cuts off its "+N to unlock". It now shows a lock and "+N" in front of the title. The Full window shows the lock in front too.
- **Route to a locked Special Assignment** went straight to its icon. It now stops at the world quests needed to unlock it first, including ones without gold (also when clicking a zone row).
- **Unreachable quests**: another alt's quest that would expire before you could log in, fly there and finish it no longer triggers a switch or appears in the plan. The "does the trip fit" check for an early switch counts only the quests at risk.
- The character you're playing is no longer charged a login out of **Time today**. A time picked shortly before the daily reset now holds across it. "12:30" typed late in the evening means just after midnight.
- **Import** no longer loses data: finished quests, low-level rewards and timing are combined, your include / priority choices stay, a low-level alt's sighting doesn't zero a quest's gold, and a damaged string leaves your data untouched.
- **Switch alert**: quest counts changing no longer repeats it; "Done here" is said once.
- **Scans**: a turn-in or zone change isn't held up by a queued slower scan; rewards already read this session aren't waited for again; turn-ins of quests not recorded yet count as done.
- **Route** takes soon-expiring quests first and Special Assignments last. Without TomTom, clicking a quest row stops the route instead of stalling it.
- Tips: the most important ones come first and up to 6 show. The totals line counts only work within your time (later work is listed separately), urgent counts leave out Special Assignments (not in Step 0), locked windows reopen after a `/reload` in combat, recycled rows no longer keep the grey "Done" colour.
- ElvUI DataText: swapping Gold WQ for another DataText no longer gets that slot overwritten.
- **Switching went in circles**: the early switch goes by which quests expire first, but the plan still ordered Step 0 by gold per minute, so a finished alt could be sent to one that immediately sent you on to another. Step 0 now lists the alts with the soonest-expiring quests first (within about an hour of each other, alt priority and gold per minute decide), so the plan, "Next login" and the alert agree.
- README: the export / import paragraph had landed inside the commands table.
- **Low-level alts**: their scans overwrote the shared (max-level) gold with their own rewards, and they were planned with max-level gold quests they don't get. Each low-level alt now keeps its own rewards and is planned from those; max alts plan from max-level gold only (a max alt's scan also corrects quests that pay it nothing).
- Going to Silvermoon put Eversong Woods first ("you're here"), since the city is part of Eversong on the map. The zone you're in no longer counts while resting (city or inn).
- A quest picked up again after a disconnect, `/reload` or logout away from its area was timed from the return only, recording a too-short run. Quests whose objectives are already partly done when timing starts are no longer timed.
- **Quest timing used the wrong "in the area" check**: `C_TaskQuest.IsActive` is true for any available world quest, so every gold quest counted as running from login (never timed, and it stole time from quests that were). It now uses the quest log: world quests are only in it while you're in their area.
- Normal world quests were never timed: they don't reliably send a "quest accepted" event when you enter the area, so every one was treated as "already active at a loading screen". Now only quests active when the loading screen ends are skipped.

### Changed
- **Slash command is now `/goldwq`** (short: `/gwqp`): `/gwq` clashed with another addon, so it's no longer registered.
- **Every Midnight world quest is timed**, not just gold ones (pet battles and profession quests excluded), so measured estimates replace the Options values much sooner, and time spent on non-gold quests no longer counts as travel.

### Added
- **Time today** (Plan tab **Time** button, `/goldwq time`; asked at the first login each day): 30m / 1h / 2h / 3h, until a clock time, no limit or same as yesterday. Stored as an end time, so the plan counts down as you play; "Time's up for today" when it runs out. The fixed daily budget still applies on days you don't pick one. New file: restart the game once.
- **Route** (Plan tab, Mini window, `/goldwq route`): waypoints for this character's quests up to the next switch, in walking order, starting at the quest nearest to you. TomTom: one per quest with the arrow on the first; without it, the game's map pin on the next quest. Follows turn-ins and clears itself at the switch. New file: restart the game once.
- **Export / import** (`/goldwq export`, `/goldwq import`): move your data to another machine as a copy-paste string; imports merge (newer alt scans and quest sightings win, timing keeps more samples, settings from the import). New file: restart the game once.
- **Pause** button (and `/goldwq pause`) for when you're not in the mood: no reminders, alerts or timer window until you resume; scanning and timing continue.
- **Switch alert**: when this character is done with its urgent quests but other alts still have some, a chat + on-screen raid warning + sound says who to switch to, how much urgent work is left and when the first quest expires (repeats every 10 min; `/goldwq switch`). It also fires while this character still has urgent quests, if those expire at least 1 hour after the other alts' quests, the trip fits, and finishing here first would risk missing them: do the soonest quests on every alt first, then come back (the alert names what to come back for). When a character has nothing left, it says who's next.
- **Hide / Show a quest** on the Quests tab: hidden quests leave the plan on every alt and don't count toward Special Assignment unlocks in the plan; they stay listed, greyed out, to unhide.
- **Quest timer window**: live timer while a world quest is being timed, its usual time, paused / not-timed states and the result at turn-in (`/goldwq timer`, Options). New file: restart the game once.
- **Quests tab timing**: Avg time shows the number of timed runs, or the estimate in grey for untimed quests; hover a row for its timing data (fastest, slowest, last run, planned time for this character), click to print it to chat.
- **Timing progress** on the Options tab: timed quests so far and how many more each average needs; the Plan's `*` legend says how many more the quest average needs.

## 0.2.0 — 2026-12-05

### Added
- **Display modes**: Full / Mini / Micro, toggled in the window. Mini shows this character's remaining quests; Micro is a one-line bar (click switches mode, Shift-click for a quick look that keeps the bar).
- **Next login** line ("Finish here first, then log in …") in every mode, the tooltips and the login chat reminder.
- **Expiry warning** while playing: chat, on-screen message and sound when one of this character's quests expires within 30 min (`/goldwq warn <minutes>`, `0` = off).
- **Alt priority** on the Alts tab (High / Normal / Low; left-click raises, right-click lowers): high alts are planned first, low last; urgent quests still come first.
- **World-boss filter** ("Exclude world bosses (group content)"), separate from the elite filter. Note: "Exclude elite quests" no longer hides world bosses — tick the new box if you hid them that way.
- **Rescan on opening the world map** (it loads reward data), at most every 15 s.
- **Lighter scans**: a full scan of all Midnight maps at login, on manual scans, on zone changes and every 10 min; quick scans in between check only maps that had quests.
- Mini mode: map pins and sub-area names on quest rows.
- Quests tab: **Discovered** column (when the addon first recorded a quest).
- Daily / weekly **reset countdown** in the title bar and tooltips.
- **Today's progress** ("Today: …g from N quests"), stale-alt markers ("scanned 2d ago"), zone-row waypoints (TomTom-aware), "rewards still loading" tip.
- **Per-quest times**: Shift-click a quest to set its minutes; a longer default for elite, world boss and Special Assignment quests.
- **Measured travel**: zone-to-zone travel and login time learn from play.
- **Routing**: each zone's quests ordered as a short walking path; the rest of an urgent quest's zone comes right after Step 0; sub-areas (Slayer's Rise, Val, Naigtal) count as part of their zone.
- Login reminder for this character's urgent quests (`/goldwq alert`).

### Fixed
- Special Assignment unlock counts: read per character from the map tooltip, found under either stored copy of the assignment; world bosses don't count toward the unlock (confirmed for "Lair:" bosses; outdoor bosses per forum reports).
- One zone split into two runs before records were refreshed.
- Micro bar click and quick-look behaviour (underline, closing, `/goldwq`).

## 0.1.0

- First version: gold world quest scanning across alts, account-wide storage, the plan with Step 0 (urgent), Special Assignments (incl. locked ones from map icons), faction/renown lock detection, measured quest times, ElvUI skin and DataText, debug log (`/goldwq debug`, `/goldwq log`).
