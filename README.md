# Infractions

**Get pulled over for minor offences: pay the fine, or become wanted.**

A single-player mod for GTA VI on PC.

<!-- Screenshots go here -->

Between innocent and hunted, there is now a ticket. Break a minor law in front of an officer and they come to you, write it up, and let you choose in the game's own list.

| Offence | Fine |
|---|---|
| Speeding (more than 10 mph over the limit) | $150 |
| Driving a damaged vehicle | $120 |
| Public urination | $100 |
| Drug use in public | $250 |

## Features

- In a car, the patrol follows you until you stop, then parks behind you.
- **Pay the fine** and you are free to go. **Refuse** and you get one star.
- With [Lost Weapons](https://github.com/CluckinDev/lost-weapons-gta6), the officer may search your trunk first.

## New in 1.0.3

- Not enough cash on you? The fine can now be paid with BuckMe.

## Requirements

- GTA VI **1.0.3.1**. Other versions are not supported.
- [VISE](https://github.com/letilav0/VISE). Developed with a lightly modified 0.9.5, and not tested yet with the standard version.
- Linux with **PengVIn**. For Windows, see below.

## Install

### Linux (PengVIn)

1. Download `infractions-1.0.3-pengvin.zip` from the **Releases** page.
2. Extract the `infractions` folder into PengVIn's `mods` folder, usually `~/.local/share/PengVIn/mods`.
3. Turn on VISE and Infractions in PengVIn, then restart the game.

### Windows

**Experimental: not tested yet.** The mod is made of VISE scripts only, and VISE runs on Windows, so it should work.

1. Download `infractions-1.0.3-vise-scripts.zip` from the **Releases** page.
2. Extract it into the folder that already holds VISE's `scripts` folder, and let the folders merge.

If you try it, please open an issue to say how it went.

## Settings

Settings are at the top of the scripts. The names and comments in the code are in French.

- `infractions/scripts/police.luau`: `INFRACTIONS` holds the fines, `TOLERANCE_MPH` the speeding margin, `CHANCE_FOUILLE` the odds of a search.

## Build from source

`./build.sh` compiles the small native module with any C compiler and puts the archives in `dist/`.

## Make it yours

Fork it, take it apart, fix what bothers you, or use it as the starting point for your own mod. You do not need to ask. The licence only asks that you keep the credits and share your version's source under the same terms.

## Credits

- PengVIn (GPL-3.0): `pengvin_mod.h`, the mod interface
- [VISE](https://github.com/letilav0/VISE) by letilav0 (MIT): the script engine this mod runs on

Vibe-coded with Claude, tested in the game by hand.

## Licence

[GPL-3.0-or-later](LICENSE).

This is an unofficial fan project, not affiliated with Rockstar Games or Take-Two Interactive. It contains no game files.
