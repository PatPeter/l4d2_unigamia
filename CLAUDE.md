# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

A SourceMod plugin (SourcePawn) for Left 4 Dead 2 only. When a human player becomes a special
infected (ghost spawn) or a Tank, it prints that class's lines from
`addons/sourcemod/configs/l4d2_unigamia.cfg` to that player only (PrintToChat). Each class's
message is shown at most `max_shows` times per player; counts are clientprefs cookies
(`l4d2_unigamia_seen_<class>`), so they persist across maps and reconnects. Requires left4dhooks.

## Build

`./build.sh` compiles with the server's own `spcomp`/`spcomp64`, writes the `.smx` to
`addons/sourcemod/plugins/`, and copies it to the server. The config is copied only if the
server has none, so server-side edits are kept. Then it sends
`sm plugins reload l4d2_unigamia` to the `left4dead2` screen session (`--no-reload` skips that).
Reload only works once the server has loaded the plugin; the first time, run
`sm plugins load l4d2_unigamia` or change map.
`./build.sh --no-push` compiles only. There are no tests -- verify in-game.

`.gitignore` is a whitelist (`*` then `!` entries). New tracked files must be added to it.

## Plugin Architecture

- **Triggers** -- `L4D_OnEnterGhostState` (SI ghost spawn), `tank_spawn` event, and
  `L4D_OnReplaceTank` (tank passed to another player). Each queues a `delay`-second timer that
  reads `m_zombieClass` and prints. `g_fLastShown` ignores repeat triggers for the same class
  within 10 s (tank_spawn and OnReplaceTank can both fire).
- **Counting** -- until a player's cookies are cached, the message is shown but not counted.
  `max_shows 0` means always show.
- **Config** -- KeyValues root `Unigamia` with `settings` (max_shows, delay, tag) and
  `messages/<class>`; every key in a class section is one line, in file order. Placeholders:
  `{cvar:name}` (live cvar value), `{pct:name}` (signed % change from the cvar's
  game default, via `ConVar.GetDefault`), `{count}`, and color tags `{default}` `{orange}` `{olive}`
  `{green}` `{lightgreen}`.
- **Commands** -- `sm_unigamia_reload`, `sm_unigamia_reset [target]` (ADMFLAG_CONFIG).

## Conventions (shared with sibling plugins in `~/Projects`)

- **Bump `PLUGIN_VERSION` with every change.** SourceMod won't reload a plugin binary whose
  version string is unchanged.
- ConVars and cookies use the `l4d2_unigamia_` prefix.
- **Use only ASCII in `.sp` files.** The config file may be UTF-8 (no BOM).
- `#pragma semicolon 1` and `#pragma newdecls required` are on.
