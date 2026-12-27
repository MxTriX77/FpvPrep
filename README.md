# FPV PREP

A small Windows console for preparing Betaflight quads over USB before a flight: find the drone, check its health, write a quad type's saved stick settings into it, and adjust them in plain steps.

It talks to the flight controller through Betaflight's own text command line (the same one as the CLI tab in Betaflight Configurator). Nothing is installed on the quad, and it works offline.

## Run

Double-click `FPV.cmd`. Keep Betaflight Configurator closed or disconnected: only one program can hold the USB port.

| Command | What it does |
|---|---|
| `bind "NAME"` | Finds the drone on USB and shows what it is: id, name, firmware, whether it was bound before. It saves a copy of the drone as it arrived and writes nothing to it. NAME is whatever you call that kind of quad; no name = same as last time. |
| `bind -n NAME` | Creates a new profile called NAME, a copy of the standard set, then binds. Refuses if that name already has a profile. |
| `bind -ls` | Choose the quad name from the saved profiles, right on the command line: up/down, typing narrows the list, Enter binds, Esc leaves. |
| `info`, `bind NAME -info` | What the chip of the bound drone says about itself: id, names, board, processor, firmware and its build, gyro, accelerometer, barometer, sensor bus errors, battery, frame, motor signal, ESCs answering, OSD, video transmitter setting, blackbox and settings memory. A row the drone has nothing for is left out. With `bind` it is read in the same session. Writes nothing. Switches, channels, receiver, failsafe, pins and ports are not shown; flight settings are in `status` and `status -diff`. |
| `status` | The drone's current rates, a health check, and a green / yellow / red verdict. Writes nothing. |
| `motors`, `motors -N` | All motors together at idle speed (4 on a quad, 8 on an over/under octo, whose two layers are compared each on its own), for about 1 second or N seconds (up to 10). It runs the same with props on or off. With props on, keep hands and the USB cable clear: if the cable comes out mid-run the stop command cannot reach the drone, and only the battery plug stops the motors. |
| `motors -q`, `motors N -q` | One motor at a time, slower than the normal run (CLI motor value 1025 against 1050), 2 seconds each or N seconds, to see which way each turns. On a quad X each motor is shown with its place and the way it should turn seen from above, read from the drone itself (props in or props out). Other frames, such as an over/under octo, get motor numbers only. A motor that does not start this slow is a remark, not a fault: big motors may need more. |
| `set rates` (or `rates`; the older `set controls` means the same) | Writes the type's saved stick settings (`presets\NAME.txt`), its stiffness level and its OSD choices into the drone, always in full, then reads back to confirm. The throttle curve is not touched: that is `set throttle`. A type with no file of its own gets the standard set for heavy quads (`presets\_default.txt`). |
| `set throttle` | Writes only the type's throttle curve (`thr_mid`, `thr_expo`) and reads back. A type with no curve of its own gets the standard start curve (see Throttle). `set throttle -m` opens the throttle editor, like `throttle -m`. |
| `set rates -m` | Opens a full-screen editor on the rates the drone holds now (roll, pitch, yaw: near centre, full stick, expo). Up/down move, digits type, left/right step a value or choose where to write: this drone only, or this drone and the type's profile. Enter writes and closes, Esc cancels. |
| `set horizon on`, `set horizon off` | Shows or hides the horizon line on the OSD, where the drone already has it. Remembered for the quad type. |
| `yaw more -p NAME`, `throttle softer -p NAME`, `pid stiffer -p NAME` (or `set -p NAME yaw more`) | The tuning words applied to a saved profile, with no drone connected. Every drone of that name gets the result on its next `set rates` (or `set throttle`, for the curve). A profile with no throttle curve steps from the standard start curve. |
| `yaw more -drone`, `throttle softer -drone`, `pid stiffer -drone`, `set sticks on -drone`, `set horizon off -drone`, `bfset SETTING=VALUE -drone` | This drone only: written to the bound drone, the profile stays as it is. A step starts from what this drone holds, so saying it again goes one further. With `-m` the editor opens with "this drone only" chosen. It lasts until the next `set rates` (or `set throttle`) on that drone, which writes the profile again. A later `yaw more` without `-drone` saves the numbers this drone then holds. |
| `set name NAME` | Changes the name the drone shows on its OSD. Latin letters, digits, space and `_ . -`, up to 16 characters. |
| `bfset WORD` | Lists the drone's Betaflight settings with that word in their name, with their values. Writes nothing and needs no bind. |
| `bfset SETTING=VALUE` | Writes one Betaflight setting, under its own name, to the bound drone and reads it back, for example `bfset tpa_rate=50`. It is kept in the profile, so `set rates` gives it to every drone of the type; `craft_name` and `pilot_name` stay on the one drone. If the drone refuses a value, the allowed range is shown. |
| `bfset SETTING=VALUE -p NAME` | The same in the saved profile only, no drone needed. `bfset WORD -p NAME` lists from the profile. |
| `set liftoff N` (or `set liftoff N -p NAME`) | After a flight: N is the throttle number the OSD showed at lift-off. It is turned into motor power on the curve of the drone that was flown, not of the one on the cable, and saved in the profile. The screen shows which curve that was, and asks only when it cannot tell. The same number typed again for the next drones changes nothing. A type still on the standard start curve, or whose curve puts that lift-off outside 30-50, gets a curve fitted to it (see Throttle). `throttle softer` / `stiffer` then work around that power. Writes nothing to the drone. |
| `set sticks on`, `set sticks off` | Shows or hides the two stick pictures on the OSD, side by side at the bottom centre (Mode 2). Their size is fixed by the firmware. Written to the connected drone and remembered for the quad type, so `set rates` gives it to every drone of that type. |
| `yaw more`, `pitch roll less`, `yaw more more` | Adjusts rates in fixed steps. Shows old and new values and writes them. The change is remembered for the quad type; the opposite word undoes it. Say the word again for that many steps at once. |
| `throttle softer`, `throttle stiffer` | Makes regular flight smoother (less power for the same small stick movement) or punchier, with lift-off kept between 30 and 45 on the stick (up to 50 if it is there already). Both numbers of the curve may change. Shows old and new curve and writes it. Remembered for the quad type; the opposite word goes back the other way, and saying it again takes more steps at once. |
| `pid stiffer`, `pid softer` | Scales roll and pitch P, I and D together, 10 % of the drone's original values per step, from -2 to +3. Shows old and new values and a risk warning, and asks before applying. The level is remembered for the quad type. |
| `yaw -m`, `pitch roll -m` | The rates editor for just the axes named. |
| `throttle -m` | The same editor on the two numbers of the throttle curve. |
| `status -diff` | Every value the tool can change, one row each, compared with how the drone was when first bound. A changed row is marked, shown old -> new, with whole steps said in words (2 x softer). Writes nothing. |
| `status -p NAME`, `status -p NAME -diff` | What a saved profile holds, read from its file: no drone and no USB needed. With `-diff` it is set against the standard set and what differs is marked. |
| `rm NAME` | Removes a saved profile, after asking. A copy is kept in `quads\`. The standard set cannot be removed. |
| `undo` | Takes back the last change made in this window: the drone and the profile get the exact values from before it. One step only. See below. |
| `restore` | Puts the drone back as it was when first bound: shows what it will change, asks, then writes. The profile is not touched. |
| `pid -m` | The same editor on the PID values the drone holds now (roll and pitch P, I, D, D min, or D max on Betaflight 2025.12 and newer; yaw P and I), written as typed. Saved to the profile they become what every drone of the type gets, and what `pid stiffer` and `pid softer` scale from. |
| `clear` (or `cls`) | Clears the screen. The bound drone stays bound. |
| `A && B`, `A \| B` | Several commands on one line, see below. |
| `help`, `exit` | |

## Bind is a session

The name in the firmware says nothing about which profile a drone belongs to, so the tool never guesses. `bind NAME` starts a session for the drone on the cable, and every command that writes to a drone or uses a profile works only on that drone, recognised by its id. With nothing bound it stops at once; with another drone on the cable it says so and writes nothing. `info` only reads, but follows the same rule. The same drone unplugged and plugged back in carries on. `status`, `status -p`, `help`, `radio` and `bind -ls` work without a session. The motor run checks the drone's id itself before anything spins.

## Several commands on one line

Every visit to a drone ends with its restart, even one that only reads, and one setting takes three visits: read, write, read back. That is about 20 seconds each, most of it waiting. Two signs join commands, for two different needs.

**`A && B` changes several settings in one save.** The drone is read once, every change is worked out on that reading, then all of it is written, saved and read back once:

    bind NAME && set rates && set throttle && yaw more

- Each command sees what the ones before it left, so the result is the same as typing them one by one.
- It is all or nothing. If a command is refused, a question is answered No, another drone is on the cable or the drone itself refuses a value, nothing is saved: neither on the drone nor in a profile. Profiles change only after the drone has confirmed.
- A command that is already at its limit is passed over and the rest is written.
- Only commands that change settings can be joined: `set ...`, `yaw` / `pitch` / `roll`, `throttle`, `pid`, `bfset SETTING=VALUE`, and anything with `-p NAME`. `bind NAME` may stand first; it stays bound even if the rest is refused.

**`A | B` runs commands one after the other**, each with its own visit, and takes any command but `exit`:

    set rates | status | motors

- It stops at the first command that fails, at a red verdict, at a No, and when no name is chosen in `bind -ls`, and says what was not run. A yellow verdict does not stop it.
- An editor (`-m`) opens when its turn comes. Enter writes and the line goes on; Esc changes nothing and the line goes on.
- The only wait between two commands is the one for the drone's restart, about 5 seconds.
- Nothing asks before `motors`: in a line they start as soon as their turn comes, which can be half a minute after Enter. Keep clear of the props, or run `motors` on its own.

Both can stand in one line, and `&&` binds tighter: `bind NAME | set rates && yaw more | status`. The whole line is checked first, and one that cannot run as a whole does not start. Neither sign counts inside quotes, and a single `&` is ordinary text. In a language file the signs are `rx_and` and `rx_then`.

## Undo

`undo` puts back exactly what the last change replaced, without working anything out. That matters for the throttle: `throttle stiffer` looks for a curve of its own and does not always lead back to where `throttle softer` started.

- One step. It names the command it takes back and shows what goes back to what. A second `undo` has nothing left.
- It takes back only what was changed: the drone and the profile, the drone alone after `-drone`, the profile alone after `-p NAME`, which needs no drone. After `A && B` it is everything that line changed, after `A | B` only the last command that changed something. A profile removed with `rm` comes back too.
- The last change means the last one that changed anything. Looking (`status`, `info`), a refused value or a question answered No do not take its place.
- Only on the drone the change was made on. With another drone bound or on the cable it stops and writes nothing.
- A write that could not be confirmed can be taken back as well. If the `undo` itself is not confirmed, the profile stays and `undo` can be typed again.
- A profile that something else has changed since is left alone, and then the drone is too.
- The beeps stay as they are, as with `restore`. A new window starts with nothing to undo.

## Versions

The banner shows the version. The last number goes up with each step (a fix, a new or changed command), the middle one with a bigger round of work, the first when the way of working changes.

| Version | What came in |
|---|---|
| 1.0 | The console: bind, status with health check, motors, controls, sound, axis words, pid levels, radio check |
| 1.1 - 1.3 | Axis changes without asking; no quad type built in; leaner screens; names in any letters |
| 1.4 | set controls always writes; set name; throttle left to the builder |
| 1.5 - 1.7 | Throttle softer / stiffer; repeated words; sticks, sound, horizon on the OSD; motors -N; help with options |
| 1.8 - 1.12 | Editors: set controls -m, pid -m, throttle -m, yaw / pitch / roll -m; status -diff; restore |
| 1.13 | status -p NAME; two ports in Windows handled; every motor read on 8-motor drones |
| 2.0 | Bind is a session: writing commands only on the bound drone; bind -ls |
| 2.1 | set -p NAME: tune a saved profile with no drone |
| 2.2 | Battery sag compensation in the standard set; rm -p NAME; no warning for a radio that is off |
| 2.2.1 | The banner says what its link line means |
| 2.3 | rm NAME instead of rm -p NAME |
| 2.4 | Fixed columns and cosmetics: help fits the window; -p NAME can follow the tuning words (yaw more -p NAME) |
| 2.4.1 | Battery sag compensation switched OFF in the standard set (`set controls` writes 0): it proved highly unstable in combat conditions. The firmware does not account for an added battery or extra weight: on a fresh pack it holds back top power, up to about half of it when the low-battery warning voltage is set low, and a loaded drone may not lift off even at 95 % throttle |
| 2.5 | bind -n NAME creates a new profile from the standard set |
| 2.6 | set liftoff N: throttle softer / stiffer work around the type's real lift-off |
| 2.7 | set controls split in two: set rates (rates, PID level, OSD, sound) and set throttle (the throttle curve only) |
| 2.8 | throttle softer / stiffer: smoother or punchier regular flight, lift-off kept at 30-45 on the stick, both curve numbers may move |
| 2.8.1 | throttle softer / stiffer: no step moves lift-off more than 5 on the stick |
| 2.8.2 | linking: ports Windows remembers from unplugged drones are skipped (they caused a false "port busy, close Betaflight"), open failures say the real cause, a drone left in command mode by a cut cable is taken back |
| 2.9 | motors -q: one motor at a time, slow, with where it sits and which way it should turn |
| 2.10 | Throttle fitted per type: set throttle writes a standard start curve to a type with no curve; set liftoff converts on the curve the drone actually held and fits the type's curve to its lift-off |
| 2.11 | bfset: look up and write any Betaflight setting for flight feel, the OSD or names, on the drone or in a saved profile |
| 2.11.1 | No throttle curve is written to a drone with Betaflight 2025.12 or newer: that firmware works the curve out differently, and the same two numbers could leave half power at full stick |
| 2.12 | Throttle works on Betaflight 2025.12 and 2026.6 too: set throttle, softer / stiffer, throttle -m, set liftoff, bfset, status -diff and restore follow the curve of the firmware on the drone |
| 2.13 | info and bind NAME -info: what is in the drone. status reads Betaflight 2025.12 and 2026.6, which print it another way: before, a healthy drone on them came out as no gyro, no battery and a red verdict |
| 2.14 | clear (or cls) empties the screen |
| 2.14.1 | PID on Betaflight 2025.12 and 2026.6: pid stiffer / softer, pid -m, set rates, bfset, status -diff and restore handle the upper D number, d_max. Before, softer / stiffer left it where it was, and status -diff and restore skipped roll and pitch PID. PID saved from a 4.5 drone is written to a newer one under its own names, and the other way round |
| 2.14.2 | Drones told apart by the whole chip id. The first 8 characters can be shared by two drones; the second one then had no first copy of its own, and restore, status -diff and pid stiffer / softer used the first one's values. Every write now checks the id just before writing and again when reading back, so a cable moved to another drone in the middle changes nothing on it |
| 2.15 | Several commands on one line. `&&` joins settings into one visit to the drone: read once, saved once, all or nothing. `\|` runs commands one after the other and stops at the first that fails |
| 2.15.1 | set liftoff reads the number on the curve of the drone that was flown, not of the one on the cable, and the same number typed again changes nothing. A fitted curve may lift off up to 50 on the stick, which heavy types need to be smooth |
| 2.16 | set sound and radio removed. A profile that already has the beeps saved as off or on keeps it, and set rates still writes it |
| 2.17 | -drone: a change for this drone only, the profile stays |
| 2.17.1 | A drone that answers only in part is read again, up to three times in all; if it never answers whole, the command stops and writes nothing. Before, half an answer was taken as a whole one: set rates could leave out the PID level, sticks and horizon without a word, and restore could find nothing to put back |
| 2.17.2 | undo: takes back the last change, on the drone and in the profile |
| 2.18 | The full code clean-up and refactor. Same commands, same screens, same files, and the drone gets exactly the same; the code behind them is simpler |

## What the health check reads

Sensors present, accelerometer calibrated, processor load, sensor bus errors, battery cells and volts per cell, radio link, each ESC answering (motors at rest), and the reasons Betaflight would refuse to arm. Everything healthy is packed into two lines; each problem gets one line.

## Why PID is only scaled

A PID worked out from assumed inertia and thrust lands a factor of 2-3 away from a real tune, so the builder's values are never replaced. What a payload changes is bounded: 40-100 % more roll and pitch inertia against about 35 % more motor gain at the higher hover throttle leaves the loop 4-32 % weaker than when the drone was tuned empty. `pid stiffer` covers that range in 10 % steps. Each drone's original values are recorded the first time it is touched, so steps never compound. It can still make a drone that was tuned loaded slightly worse, which is what the warning says.

## Safety limit

`bf.ps1` refuses, before the port is opened, any command that could change switches, aux channels, adjustments, the channel map, receiver or failsafe settings, pin or resource mapping, servos, serial ports or features. It changes flight feel only: rates, PID, feedforward, the throttle curve, stick smoothing and deadband, the OSD name, and beeps.

`bfset` goes the other way round: it writes only settings on a fixed list of names (rates, PID, filters, feedforward, throttle, stick smoothing, level modes, the OSD, names, what blackbox records) and refuses every other name before the drone is touched. Settings that only a custom firmware has are not on the list.

## Throttle

No single throttle curve suits every quad: the types flown so far lift off at anywhere from about a quarter to almost two thirds of motor power, and one curve that put all of them at 30-50 on the stick would be as jumpy as a builder's. So the curve is fitted to each type, from one number measured in flight:

1. `set throttle` on a type with no curve of its own writes the standard START curve (`thr_mid 100`, `thr_expo 25`, in `presets\_default.txt`). It is only meant to be safe for a first flight on any heavy quad: across lift-off powers of 20-68 % it lifts off between 14 and 60 on the stick, with no dead or jumpy part.
2. After that flight, `set liftoff N` with the OSD throttle at lift-off. The number is a stick position, so it only means something on the curve it was flown with, and that drone is usually gone by then. The tool reads it on the curve the type's drones held when they were last in the tool: the one set up last before this preparation. When drones with different curves were set up in the same few days and the saved power does not tell which one it was, it lists them and asks. The number and its curve are kept beside the power (`# liftoff at: 60 on 58/25`), so the same number typed for the next drones is the same flight and is not read again.
3. If the type is still on the start curve, or its curve puts that lift-off outside 30-50 on the stick, the type gets a fitted curve: the least punch from lift-off to cruise, and still a lift-off at 25-55 when the cargo changes the needed power by 10 % either way (2.5 to 3.7 kg all-up). Of the curves about as smooth it takes the one that lifts off nearest to 47, unless that makes hover jumpier: heavy types land at 42-47 on the stick, light ones at 35-42. That last rule keeps it from being too smooth. `set throttle` then puts the fitted curve on each drone of the type. A curve of the type's own that already puts lift-off in 30-50 is the pilot's tuning and is kept.
4. From there, `throttle softer` / `stiffer` if the feel is not right.

Full stick is always full power, so the smoother the curve is from lift-off to cruise, the steeper the last part of the stick.

Betaflight has two throttle curves. Up to 4.5 it is `thr_mid` and `thr_expo`. From 2025.12 on it is bent through a hover point and has a third number, `thr_hover`; the older two then mean something else (`thr_mid 100` with `thr_hover 50` gives 50 % power at full stick). The tool reads the firmware from the drone and acts accordingly. A type's curve is kept in the 4.5 numbers and every step is worked out on them; for a drone with the newer curve the closest match is found just before writing: the power at each stick position (double weight from lift-off to cruise), lift-off at the same place on the stick, also with 10 % less and more cargo, no nearly dead part, and always full power at full stick. So one profile serves both kinds, and the screen shows the drone's own numbers: `thr_mid / thr_expo`, or `thr_mid / thr_hover / thr_expo`. `throttle -m` and `bfset` on a newer drone take and keep its three numbers as typed, and refuse a curve that would not give full power at full stick. The newer curve was checked in the source of 2025.12.1, 2025.12.2, 2025.12.5 and 2026.6.0-rc2; on any other version the throttle is left alone until it has been checked.

`throttle softer` and `throttle stiffer` are for a type whose throttle is too jumpy, or too dull. Betaflight has no throttle sensitivity setting of its own: how much power a small stick movement adds is the steepness of the curve at that point. So the command works on the same 11-point table the firmware builds and measures the punch of a curve: the most power any 10 % of stick adds between lift-off power and cruise power of a loaded quad (50 % and 85 %), the part of the stick used in regular flight. Among every curve the firmware takes (`thr_mid` and `thr_expo` both 0 to 100), `throttle softer` picks one with about 1 % less punch, and `throttle stiffer` one with about 1 % more. It only picks curves that put lift-off between 30 and 45 on the stick (up to 50 if it is there already) and have no nearly dead part, and no part far punchier than the rest, in regular flight. Among equally smooth curves it prefers lift-off a little higher (softer) or lower (stiffer); stiffer never moves lift-off up and may go below 30 to get back to a builder's curve. No step moves lift-off more than 5 on the stick, and one stiffer step adds at most about 2 % punch. When smoother flight and a higher lift-off disagree, smoother flight wins: on a quad that lifts off on little power, a smoother curve can bring lift-off down the stick. Full stick is always full power, so the last part of the stick gets punchier as regular flight gets smoother. It stops at the smoothest curve it can reach and says so. The starting point is the curve already saved for the type, or the standard start curve if none is saved. The result is saved for the type (`set thr_mid`, `set thr_expo`), and `set throttle` then gives it to every drone of that type. The first softer or stiffer of a session takes a few seconds longer while the curves are worked out.

The 50 % and 85 % are typical of a heavy loaded quad. A type that lifts off at a very different power (a light load, or strong motors) can be given its own number after a flight: `set liftoff N`, where N is the throttle number the OSD showed at lift-off. That number is stick position; the tool turns it into motor power on the curve that drone flew with and keeps the power in the profile, so it stays true when the curve changes later. From then on regular flight is measured from that power to 1.7 times it, but never more than 70 % of the way to full power (at 50 % lift-off that is the same 50 to 85 %). A type without the number keeps the 50 to 85 %.

Every session ends with the flight controller restarting. That is how Betaflight leaves command-line mode.

Axis tuning works only on drones whose rates are in the ACTUAL format; on any other format it refuses instead of guessing.

## Files

| File | Purpose |
|---|---|
| `FPV.cmd` | Launcher. |
| `fpv.ps1` | The console: commands, checks, screens. No text of its own. |
| `lang\en.ps1` | All text and command words. Add a language by copying it; start with `fpv.ps1 -Lang xx`. |
| `bf.ps1` | One serial session with the flight controller, with the safety limit. |
| `presets\NAME.txt` | Created by the console the first time you adjust a quad type: its stick settings and stiffness level. None are shipped. |
| `presets\_default.txt` | The standard set for heavy 10-13 inch quads (2.5-3.7 kg). Its header explains how each number was calculated. |
| `tests\sim.ps1`, `tests\simfc.ps1` | Offline test and the pretend flight controller it runs against. |
| `tests\mock.ps1` | The console against the pretend flight controller, to try it with nothing plugged in. |
| `tests\console.ps1` | Opens a launcher in a real console window, types into it and reads its screen back. Catches what the simulator test cannot: the `.cmd` itself, typed input, cursor animation. |
| `build.ps1` | Runs the simulator test, then makes one release folder per language (named by the `release` entry of its language file) and one mock folder (`MOCK\MOCK.cmd`), and checks each launcher in a real window. |

Run `.\build.ps1` to make the releases and the mock, on the Desktop unless `-OutRoot` says otherwise. For English that is `CONFIGURATOR\CONFIG.cmd`. Config copies, hardware ids and the log are written to `quads\`, which is not part of this repository.

## Test

```
powershell -ExecutionPolicy Bypass -File tests\sim.ps1
```

No USB and no drone needed. It replaces the serial side with a simulated Betaflight 4.5 board and checks every command, including that nothing the console sends is on `bf.ps1`'s refusal list.

## Requirements

Windows 10 or 11 with Windows PowerShell 5.1 (built in). Tested against Betaflight 4.5.0; the throttle curve of 2025.12 and 2026.6 is supported, worked out from their source. Bluetooth and built-in serial ports are ignored, and so are ports Windows still lists for drones that are no longer plugged in. When a port will not open, the console says why: held by another program (named when it is a known drone tool), USB not working (cable or contact), or no drone at all; it also names a drone in firmware-flashing (DFU) mode and a USB device Windows could not start. A drone left in command mode by a session the cable cut off (it stays so while its battery is in) is taken back without a power cycle, and a motor run cut off that way is stopped.
