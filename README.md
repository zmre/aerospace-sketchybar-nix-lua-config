# Rift + StableBar (branch `rift`)

This branch runs [Rift](https://github.com/acsandmann/rift) ([docs](https://rift.software)), a tiling window manager with virtual workspaces, together with [StableBar](https://github.com/stablebox/StableBar) as the bar and JankyBorders for window borders. All three are pinned and reproducible, and they live outside my [system config](https://github.com/zmre/nix-config). Branch `main` keeps the AeroSpace + SketchyBar setup this one replaces. Nothing from it is left here: no AeroSpace, no SketchyBar, no Lua.

Apple silicon only: StableBar ships arm64 only, so the flake builds for `aarch64-darwin` alone. It still evaluates on other systems, where it just has no packages.

## What's in the flake

| Output / file                          | What it is                                                                                                        |
| -------------------------------------- | ----------------------------------------------------------------------------------------------------------------- |
| `packages.pwrift` (also `default`)     | The `pwrift` launcher, its helper scripts, `rift-cli`, JankyBorders, and both generated configs                   |
| `apps.pwrift` (also `default`)         | `nix run` starts `pwrift`                                                                                         |
| `packages.rift`                        | Upstream's signed universal `Rift.app` plus `rift-cli`, byte-for-byte (pin in `rift-version.nix`)                 |
| `packages.stablebar`                   | Upstream's signed, notarized `StableBar.app` from the release DMG, byte-for-byte (pin in `stablebar-version.nix`) |
| `packages.rift-config`                 | `rift.toml` with store paths filled in, validated at build time                                                   |
| `packages.stablebar-config`            | The StableBar `config.json` generated from `flake.nix`, validated at build time                                   |
| `homeManagerModules.pwrift`            | `hm-module.nix`: runs `pwrift` as a launchd agent and sets StableBar's preferences (also `default`)               |
| `rift-displays.nix`                    | Display name to UUID map for per-display gaps and the no-bar display (fill in with `pwrift-displays`)             |
| `scripts/validate-rift-config.py`      | Build-time check: rift-docs JSON schema plus the startup checks Rift runs that the schema can't express           |
| `scripts/validate-stablebar-config.py` | Build-time check: StableBar's JSON schema from the pinned tag plus this repo's rules (see below)                  |

`nix flake check` builds both configs, so it runs both validators, and shellchecks every script.

## The bar

The StableBar config is generated from `stablebarSettings` in `flake.nix`, which is the place to change it. Reading the bar left to right:

- **Left:** Rift's workspaces with their app icons (`workspaceSource = "rift"`), with the focused one in red, then the front app's name (on the focused display only).
- **Right:** the agent counter, weather, volume, CPU, Wi-Fi, battery, and the date and time at the far right (`Tue. 23 Dec.  14:05`, no seconds; click for Fantastical).

The colors come from `colors.lua` on `main`. The config sets no `theme`, so StableBar draws its fallback look (Classic's floating tiles) in that palette.

- **Agent counter** (`pwrift-bar-agents`): the coding agents running in Rex terminals. Rex keeps a status for each program in a terminal that reports one (working, waiting for you, done, failed), and gets it from Claude Code and other agents through its own hooks. The widget reads that status from Rex, so it needs no hooks or tracker of its own. Each Rex pane with an agent counts once, by its most urgent status. Agents are the programs listed in `rexAgentApps` in `flake.nix`, plus any program while it waits for you. The bar shows `🤖 W` for W agents working, followed by ` ⚠B` when B wait for you and ` ✗E` when E failed. Its color:

  | Color  | Means                                         |
  | ------ | --------------------------------------------- |
  | Orange | At least one agent is waiting for you         |
  | Red    | None waiting, but at least one failed         |
  | Green  | At least one working, none waiting or failed  |
  | Grey   | All done or idle                              |

  The background flashes red for one refresh when an agent starts waiting and none was before. The counter is hidden when no Rex pane runs an agent, when `rex` isn't on the login shell's `PATH`, or when the Rex server isn't running (the widget never starts one). Click it for up to 12 panes, those waiting or failed first, then the longest quiet first: session › tab, project (the git work tree of the agent's directory), what it's doing (or what it's waiting for), and how long since it last reported. Click a row to jump to that pane, or right-click the counter to jump to the first row. A jump focuses the pane in its tab and the tab in its session, asks the Rex app to show that session, switches Rift to the workspace that has Rex's window, and brings Rex to the front.

  Showing the session needs **Remote Control**, which is off by default in Rex's settings. With it off, a jump still focuses the pane and brings Rex to the front, but Rex keeps showing whichever session it had, and the popup says to turn Remote Control on until a jump gets through. StableBar's own `agents` widget is the alternative. It isn't used here because it works through agent hooks: its Connect button edits `~/.claude/settings.json` and other agents' configs, and the validator rejects it.
- **Weather** (`pwrift-bar-weather`): current conditions from [wttr.in](https://wttr.in) for `weatherLocation` in `flake.nix` (a city with its state or country, an airport code, or a postal code), so wttr.in doesn't guess the place from your IP address. It refreshes every 30 minutes and hides when offline or when wttr.in returns anything it can't read. Units follow System Settings > General > Language & Region > Temperature. Click it for feels-like, humidity, wind, and the day's high and low.
- **Volume**: only an icon, from StableBar's Sound widget data: a speaker with no to three waves for the level, crossed out while muted, and a speaker with an `x` when the output device's volume can't be set from the Mac (some HDMI and USB devices), or there's no output device. Click it for StableBar's details, with the volume slider and the output devices.
- **CPU, Wi-Fi, battery**: StableBar's own widgets. Battery always shows its percentage, and clicking Wi-Fi or battery opens StableBar's details. CPU turns yellow, orange, and red above 30, 60, and 80% (`cpu.lua`'s thresholds), and clicking it opens Activity Monitor.

The bar is 40 pt at the top edge, in place of the auto-hidden macOS menu bar, which StableBar leaves alone (`hideMenuBar` off). App menus are still at the top edge, where the macOS menu bar slides down. Rift's gaps keep windows clear of the bar, so StableBar's own window clearance (`keepWindowsClear`) is off. The two would fight.

### No bar on the RODE_RCV

StableBar has no per-display "no bar" switch. Its closest feature is auto-hide, `bar.revealOnHover`, keyed by the display's macOS UUID. On those displays the bar is invisible and lets clicks through until the pointer pauses at the top edge. Move away and it hides again. `riftNoBarDisplays` in `flake.nix` names those displays (just RODE_RCV), and their UUIDs come from `rift-displays.nix`, the same pins Rift's per-display gaps use. Rift and StableBar both get the UUID from `CGDisplayCreateUUIDFromDisplayID`, so one pin serves both and survives rearranging, unplugging, and replugging. A name with no UUID pinned keeps its bar, and `pwrift-displays` says so (`bar:` lines). With no bar to clear, RODE_RCV's outer gaps are 0.

On the RODE_RCV, pushing the pointer up through a revealed bar is meant to bring down the macOS menu bar. StableBar needs Accessibility for that, which this setup doesn't grant, so a revealed bar there sits one menu-bar row down instead. It's hidden the rest of the time, so this only shows while you're hovering at the top. Each display's bar shows only that display's Rift workspaces, so V, which lives on the RODE_RCV, shows only when you hover there. That matches SketchyBar, where it showed on no bar.

### What the validator enforces

StableBar rejects a whole config over one unknown property and then shows no bar at all, so the build checks the generated file first: strict JSON (duplicate keys are an error), the JSON schema from the pinned StableBar tag, unique widget IDs, uppercase display UUIDs, and that every store path a widget runs exists and is executable. It also checks that `$schema` names the pinned release. StableBar leaves a file pinned that way alone at startup, while an unpinned one gets rewritten by its migrations, which a read-only store file can't take. It also rules out a few things that would let a later edit change the Mac outside the bar: window and notification clearance, hiding the native menu bar, Store packages (downloaded at runtime), and the `agents` widget.

## Prerequisites and permissions

`pwrift` runs both apps from copies of their signed bundles in `~/Applications` (`Rift.app` and `StableBar.app`), and permissions go to those copies. `/nix` is a separate volume mounted `nobrowse`, which LaunchServices and Spotlight don't index, so System Settings doesn't reliably handle an app inside `/nix/store`. nix-darwin copies apps to `/Applications/Nix Apps` for the same reason.

The Spaces setting needs a logout, so go in this order:

1. **Create the apps.** Run `nix run .#pwrift` once. While "Displays have separate Spaces" is still off, `pwrift` copies both apps and then stops at its Spaces check. `pwrift --sync-only` does only the copy. With the home-manager module, switching does this step (see [As a launchd agent](#as-a-launchd-agent-home-manager)).
2. **Grant Rift's permissions to `~/Applications/Rift.app`.** In System Settings > Privacy & Security, add it under Accessibility and, on macOS 27.3, under "System & App Protection Override". In the `+` file dialog, press Cmd-Shift-G and paste `~/Applications/Rift.app`.
3. **Remove entries added while debugging.** In both lists, delete any `Rift.app` inside `/nix/store`, the bare `rift` binary, and your terminal (Rex / Rex Server, Ghostty, and so on). Don't leave a terminal granted. Every command you run in it would get the same access.
4. **Turn on "Displays have separate Spaces".** It's in System Settings > Desktop & Dock > Mission Control. Rift requires it, and macOS only applies it at login, so log out and back in. `pwrift` checks `defaults read com.apple.spaces spans-displays` and won't start Rift while it's off.
5. **Run `pwrift` again.** With the module, the agent starts it at login instead.
6. **Location for StableBar (first start).** The Wi-Fi widget needs Location Services to read the network's name, so macOS asks once whether StableBar may use your location. Allow it to see the name. If you deny it, the widget still shows the signal. StableBar needs no other permission for this config: Rift's workspaces come over `rift-cli`, and nothing here uses StableBar's Accessibility features (app menus, menu bar items, window clearance).
7. **Automation (first use).** The service-mode `f` (new Finder window) and volume keys go through `osascript`, so expect a one-time prompt to let it control Finder / System Events.

If a permission is missing, Rift shows an alert and waits.

`pwrift` manages both copies with `pwrift-sync-app`. Each run compares each copy with the pinned bundle (the main executable and the signature's `CodeResources`), replaces it with a `ditto` copy when they differ or when it fails `codesign --verify --deep --strict`, and checks the new copy before swapping it in. It never changes anything inside a bundle, and it refuses to replace an app whose bundle identifier isn't the expected one (`git.acsandmann.rift`, `org.stablebar.app`). macOS keys the grants to each app's designated requirement (its identifier plus its Developer ID certificate), not to its path, so a rebuild or version bump that replaces a copy shouldn't need re-granting. A release signed with a different certificate would. Set `PWRIFT_APP_DIR` to keep the copies somewhere other than `~/Applications`.

Don't also install `pkgs.rift`, `pkgs.stablebar`, or another `Rift.app` / `StableBar.app` (Homebrew, `home.packages`, `environment.systemPackages`). A second bundle with the same identifier confuses LaunchServices and TCC about which app the grants belong to. `packages.pwrift` has the CLIs and scripts but no app bundles.

No fonts to install: StableBar uses the system font, SF Symbols, and the apps' own icons.

### StableBar's setup and updates

The home-manager module sets these StableBar preferences (domain `org.stablebar.app`, written with `defaults import`, which leaves StableBar's other keys alone):

- `setupCompleted = true`. Otherwise StableBar's full-screen setup opens at every launch until it's finished or skipped. Its choices are already in the generated config, and its Done can't save into the read-only store file anyway.
- `SUEnableAutomaticChecks = false` and `SUAutomaticallyUpdate = false`. The copy in `~/Applications` is a pinned store build that `pwrift` puts back whenever it differs, so it must not update itself. With checks off, neither Sparkle nor StableBar's own four-minute check asks GitHub, so no update tile appears on the bar. `updateTrack = "stable"` keeps betas out if checks get turned back on in Settings.
- `notifyPackageUpdates = false`: no hourly Store index fetch. This config uses no Store packages.

Without the module, `pwrift` prints the `defaults write` commands for the first two and leaves the preferences alone. Pin bumps go through `update.sh` (see [Updates](#updates)).

StableBar's own login item stays off: setup's Done and Settings are the only places that turn it on, and `pwrift` starts the bar.

## Running it

```sh
nix run .#pwrift
```

This stops AeroSpace and SketchyBar (in case `main` ran last), StableBar, JankyBorders, and any running Rift, then starts Rift with `share/rift.toml` and stays in the foreground until Rift exits. It launches `~/Applications/Rift.app` through LaunchServices (`open -n -W -a`) rather than running the binary, which makes Rift its own responsible process. If a terminal ran the binary directly, macOS would check the terminal's permissions instead of Rift's. Ctrl-C, closing the terminal, or a SIGTERM to `pwrift` stops everything through `pwrift-stop`.

Rift starts JankyBorders and the bar itself (`run_on_start`, once its IPC is up). The bar goes through `pwrift-bar`, which launches `~/Applications/StableBar.app` through LaunchServices with `--config <store path>`, so StableBar is its own responsible process too (the Location grant is StableBar's). `pwrift-bar` does nothing while a StableBar is running. After that, StableBar handles displays coming and going itself, and if it crashes after its first minute, its own helper reopens it with the same config. Service-mode `r` also runs `pwrift-bar`, which brings back a bar you quit from its menu.

`pwrift-stop` stops Rift's daemon, then asks StableBar to quit the way its menu does (`StableBar --config <this build's config> --quit`), then sends SIGTERM to anything left: a bar from an earlier build, StableBar's crash helper, and JankyBorders. StableBar treats SIGTERM as quitting on purpose, so its helper doesn't reopen it. `pwrift-stop` waits up to 5 s for all of it.

Everything logs to `~/Library/Logs/pwrift/`:

- `rift.log` and `rift.err.log`: Rift itself
- `stablebar.log` and `stablebar.err.log`: StableBar
- `borders.log`: JankyBorders

Each start keeps the previous run's logs as `.log.1`.

`pwrift --sync-only` creates or refreshes both apps in `~/Applications`, prints where they are, and exits without stopping or starting anything.

Use `pwrift`, not `rift service install` / `rift-cli service ...`. Rift's own launchd service wouldn't get this config or the `PATH` this setup needs.

### Restarting

- **With the agent:** `launchctl kickstart -k gui/$(id -u)/com.zmre.rift-sketchy` restarts Rift, StableBar, and JankyBorders together. Switching home-manager after a rebuild reloads the agent by itself, because a rebuilt config changes its command line.
- **Without the agent:** Ctrl-C and `nix run .#pwrift` again.
- **Just the bar:** quit StableBar from its right-click menu, then service mode (Alt+Shift+Semicolon) and `r`.

`hot_reload` is on, but both configs are immutable store paths. A rebuild produces new files, so restart.

### As a launchd agent (home-manager)

The flake exports a home-manager module that runs `pwrift --launchd` as the launchd agent `com.zmre.rift-sketchy`. The label is left over from the SketchyBar days. It's kept because renaming it would leave the old agent's launchd state behind. Add the flake as an input under any name, `rift-sketchy` here:

```nix
  inputs.rift-sketchy.url = "github:zmre/aerospace-sketchybar-nix-lua-config/rift";
```

Then in your home-manager config:

```nix
  imports = [inputs.rift-sketchy.homeManagerModules.pwrift];
  services.pwrift.enable = true;
```

When enabled, the module:

- adds `packages.pwrift` (the `pwrift*` scripts, `rift-cli`, and `borders`, no app bundles) to `home.packages`. That also puts `rift-cli` on the login shell's `PATH`, which is where StableBar's Rift workspace source looks for it. A `pwrift` you already have in `environment.systemPackages` or `home.packages` is then redundant, so remove it.
- runs `pwrift --sync-only` on every switch, before home-manager (re)loads the agent, so the agent always starts current copies of both apps.
- sets StableBar's setup and update preferences (see [StableBar's setup and updates](#stablebars-setup-and-updates)).
- starts the agent at login and restarts it when Rift exits on its own (`KeepAlive = { SuccessfulExit = false; }`). `pwrift`'s own messages go to `~/Library/Logs/pwrift/pwrift.log` and `pwrift.err.log`, next to the other logs.

Order of operations: switch (which creates both apps in `~/Applications`), grant Rift's permissions (steps 2 and 3 above), turn on "Displays have separate Spaces", then log out and back in. The agent starts Rift at login. While Separate Spaces is off, the agent exits cleanly at its Spaces check instead of restart-looping, and RunAtLoad tries again at the next login. If Separate Spaces is already on when you switch, the agent starts Rift right away, and Rift shows its permissions alert until you grant them.

Remove or disable any AeroSpace agent first. Each launcher stops the other's window manager, so two kept-alive agents would keep killing each other. The module fails the build while home-manager's `launchd.agents."com.zmre.aerospace-sketchy"` is enabled or, with home-manager inside nix-darwin, while nix-darwin defines `launchd.agents."com.zmre.pwaerospace"` or `launchd.user.agents."com.zmre.pwaerospace"`. It also fails when enabled on anything but Apple silicon macOS, so a module shared with other hosts can import it and set `services.pwrift.enable = pkgs.stdenv.hostPlatform.isDarwin && pkgs.stdenv.hostPlatform.isAarch64;`.

To stop it, run `launchctl bootout gui/$(id -u)/com.zmre.rift-sketchy` (until the next login), or set `services.pwrift.enable = false` and switch. Because of KeepAlive, a bare `pwrift-stop` or quitting Rift gets Rift restarted. Running `nix run .#pwrift` while the agent is loaded stops the agent's Rift, and the restarted agent then stops yours, so boot the agent out first.

## Per-display gaps and the no-bar display: rift-displays.nix

Rift's per-display gap overrides and StableBar's auto-hide are both keyed by display UUID. While Rift is running:

```sh
nix shell .#pwrift -c pwrift-displays
```

That prints each display with its Rift index (the Alt+Z/X/C order), name, and UUID, plus a block to paste into `rift-displays.nix`. It warns when a display name used in `rift.toml`'s `workspace_rules` doesn't match anything attached (Rift matches those names exactly and case-sensitively), and prints a `bar:` line for each `riftNoBarDisplays` entry saying whether it's pinned, attached, and pinned to the UUID it has now. Rebuild and restart after editing. The build rejects anything that isn't an uppercase UUID. Displays left as `null` (or unplugged) use the global gaps and keep their bar. The gap values themselves (built-in display 6 all round, RODE_RCV 0 all round) live in `riftDisplayGaps` in `flake.nix`.

## Going back to AeroSpace

AeroSpace and SketchyBar are only on `main` now.

1. Stop Rift: Ctrl-C in its terminal, or `launchctl bootout gui/$(id -u)/com.zmre.rift-sketchy` and set `services.pwrift.enable = false`. Both run `pwrift-stop`, which stops StableBar and JankyBorders too.
2. If anything is left, run `pwrift-stop` (from `nix shell .#pwrift`). Don't use `killall rift`: Rift's crash-recovery helper (`rift --recover-windows`) has the same process name and is what brings windows parked on hidden workspaces back on screen. `pwrift-stop` leaves the helper alone.
3. Point the input back at `main` (`github:zmre/aerospace-sketchybar-nix-lua-config`) and set up its AeroSpace agent as `main`'s README describes, or run `nix run github:zmre/aerospace-sketchybar-nix-lua-config` for a one-off.
4. Optional: AeroSpace recommends turning "Displays have separate Spaces" back off (log out again).

`~/Applications/StableBar.app` and `~/Applications/Rift.app` stay where they are, so remove them by hand if you're done with them. StableBar's preferences are in the `org.stablebar.app` domain. With `--config` pointing at the store file it has no config of its own to create, but if `~/.config/stablebar` exists, that's StableBar's too.

## Known differences from the AeroSpace setup

- **Workspaces have a home display.** Rift's global mode never pulls a workspace onto the focused monitor; switching to it moves focus to the display it lives on. B/Y/O are pinned to the LG Ultra HD and V to the RODE_RCV, as in `main`'s `aerospace.toml`. Every other workspace is pinned to the LG UltraFine (not in `aerospace.toml`; without it Rift would deal them out across displays in blocks). All fall back to the built-in display. Alt+Ctrl+Z/C moves the current workspace to another display for the session.
- **No sticky emulation.** Music's MiniPlayer and Picture-in-Picture windows are unmanaged (`manage = false`): Rift doesn't tile, assign, or hide them, so they stay visible on every workspace of their display. `main`'s bar code chased them around instead; nothing here needs to.
- **Focus across displays doesn't wrap.** Alt+H/L steps onto the neighbouring display but stops at the outermost one. Alt+Z/X/C always warps the mouse onto the target display, even though `mouse_follows_focus` is off.
- **Resize** steps by 5% of the container instead of 50 points, and doesn't resize floating windows.
- **Join** (Alt+Ctrl+HJKL) goes through a small script, `pwrift-join`. Rift's `join_window` groups the pair in the join direction's own orientation, where AeroSpace's `join-with` made the group perpendicular to its parent. So the script joins, and then flips the new group the way Alt+Slash would, which gives AeroSpace's result (two windows stacked vertically beside one big one, say). It flips only a group the join just created. When the join merges into an existing container or a stack, or finds nothing to join, the script stops after the join. Two windows alone on a workspace already are the pair, so the join changes nothing there and nothing gets flipped. Alt+Slash stacks them. A focused floating window isn't joined at all. After a flip, the script also sizes the new pair the way `join-with` did. If the pair has one neighbor, the two split the space in the ratio the join target and that neighbor had before, so a terminal and two Finder windows in equal thirds end up 50/50. With two or more neighbors it runs Rift's `balance`, which evens out every window on the workspace and undoes manual resizes there. In a vertical column (the portrait LG Ultra HD, say) Rift only resizes in 5% steps, so the pair lands within 2.5% of the screen height. Sizes stay as Rift left them after Rift's "down" join in a row (it joins the next window over) and wherever Rift's resize would move a different pair. When it skips for that second reason, or a resize or `balance` fails, the join and flip stay and the script adds one line to `~/Library/Logs/pwrift/pwrift-join.log`. Like Alt+Ctrl+N/P, it's a little slower than a built-in command.
- **Top gaps start below Rift's menu-bar reservation.** Before applying the outer gaps, Rift takes the menu bar's height + 1 off the top of every display when it thinks the menu bar is showing, and only the notch when it thinks it's auto-hidden. The gaps here assume it sees the auto-hide (System Settings > Menu Bar > "Automatically hide and show the menu bar" = Always): the global `top = 46` (the 40 pt bar + 6, as in AeroSpace) and the built-in display's `top = 6` below the notch. The built-in override needs that display's UUID in `rift-displays.nix`. On macOS 27, Rift's check (`SLSGetMenuBarAutohideEnabled`) can read an auto-hidden menu bar as showing even when `_HIHideMenuBar` is 1. Rift then reserves 31 pt on each external display, which leaves a dead strip under the bar and an empty strip at the top of the RODE_RCV. To fix it, switch that System Settings option to something else and back, then restart Rift (`launchctl kickstart -k gui/$(id -u)/com.zmre.rift-sketchy`).
- **No `auto` root orientation.** New workspaces always start horizontal, including on the portrait LG Ultra HD. Alt+Slash flips it.
- **Service mode:** backspace (`close-all-windows-but-current`) is gone; Rift has no equivalent. `r` uses `balance` where AeroSpace used `flatten-workspace-tree` (it evens out sizes but doesn't flatten nesting). Volume keys use AppleScript, 6% a step.
- **Alt+Ctrl+N/P** (next/prev occupied workspace on this display) goes through a small script (`pwrift-workspace-cycle`, using `rift-cli` + `jq`), so it's a little slower than a built-in command. Alt+Ctrl+Shift+N/P use Rift's built-in next/prev, which includes empty workspaces.
- **App rules** rank matches by specificity rather than file order, `app_name` is a two-way substring match, and duplicate rules are a startup error. `rift.toml` is written so the result matches AeroSpace's first-match order. Rules see a window's title when it appears (`reapply_app_rules_on_title_change = false`).
- **Not ported:** `automatically-unhide-macos-hidden-apps` and the normalization settings (no Rift equivalent). Native macOS tabs need no flag.
- **The bar** follows Rift by running `rift-cli subscribe` from the login shell's `PATH`: workspaces and their windows update on Rift's events, clicking a workspace switches to it, and if Rift goes away StableBar keeps reconnecting (backing off up to 5 minutes). The per-app menus SketchyBar drew are gone, since the macOS menu bar at the top edge has them.

## Trial checklist

- [ ] `~/Applications/Rift.app` and `~/Applications/StableBar.app` exist (`pwrift` run once, or the module switched in); Accessibility (and on 27.3, System & App Protection Override) granted to that `Rift.app`, with no leftover entries for a `/nix/store` copy, the bare `rift` binary, or a terminal
- [ ] "Displays have separate Spaces" on, logged out and back in
- [ ] `nix run .#pwrift` (or the agent at login) starts Rift with no permissions alert; borders are drawn; StableBar comes up without its setup screen and without an update tile
- [ ] Location prompt for StableBar answered; Wi-Fi shows the network name (or just the signal, if denied)
- [ ] Bar: workspaces with app icons and the front app's name on the left; agents, weather, volume, CPU, Wi-Fi, battery, date and time on the right
- [ ] Agent counter appears with a Claude session running in Rex, turns orange and flashes when one waits on a prompt, and its popup lists the panes; clicking a row lands in that pane (with Remote Control on), and right-click jumps to the first
- [ ] Volume shows only a speaker icon: waves follow the level, crossed out when muted, an `x` on a device without software volume
- [ ] Weather shows the temperature for `weatherLocation` in the right unit and hides with the network off
- [ ] With the agent: `~/Library/Logs/pwrift/pwrift.log` shows one start per login, not a restart loop, and quitting Rift gets it restarted
- [ ] Alt+letter / Alt+digit switches; Alt+Shift+letter moves the window and follows; Alt+Tab goes back and forth
- [ ] Clicking a workspace in the bar switches to it
- [ ] New windows land per the app rules (Slack/Messages/Signal on M, Safari on B, mail on E, and so on)
- [ ] B/Y/O open on the LG Ultra HD, V on the RODE_RCV, everything else on the LG UltraFine
- [ ] Service-mode `y`/`n` Ghostty popups float (if not, try `reapply_app_rules_on_title_change = true`)
- [ ] MiniPlayer and Picture-in-Picture stay put and visible across workspace switches
- [ ] Alt+Ctrl+N/P cycles occupied workspaces on the current display; Alt+Ctrl+Z/C and Alt+Shift+Tab move workspaces between displays and the bar follows
- [ ] Alt+Z/X/C and Alt+Shift+Z/X/C hit the expected displays
- [ ] Resize mode (Alt+R), stacks (Alt+Comma), orientation (Alt+Slash), join (Alt+Ctrl+HJKL: three windows side by side, Alt+Ctrl+L on the middle one stacks it with the right one; at the right edge nothing moves), float toggle (Alt+T), fullscreen (Alt+F)
- [ ] Service mode: `r` resets (and brings back a quit bar), `f` opens Finder, Up/Down/Shift+Down change volume, Esc leaves
- [ ] `pwrift-displays` output pasted into `rift-displays.nix`; gaps on the built-in and RODE_RCV look right after a rebuild, windows on the LG displays sit just below the bar, and the RODE_RCV shows no bar until the pointer pauses at its top edge (also after unplugging and replugging another display)
- [ ] Unplug/replug a display and sleep/wake: windows and bar recover
- [ ] Stop Rift with Ctrl-C (or `launchctl bootout` for the agent): windows on hidden workspaces come back on screen, and StableBar and JankyBorders are gone

## Updates

`update.sh` runs `nix flake update` (nixpkgs, flake-utils, rift-docs) and bumps both app pins. Each pin follows the latest stable GitHub release, read from the `releases/latest` redirect. For Rift it prefetches `rift-app-universal-macos-<version>.tar.gz` and rewrites `rift-version.nix`. For StableBar it prefetches `StableBar.dmg` and that tag's `stablebar.schema.json` and rewrites `stablebar-version.nix`. It leaves a pin alone if the release lacks the asset. Then it builds `.#pwrift`, so a release that rejects `rift.toml` or the generated StableBar config fails there. Betas are never picked up. After a bump, the next `pwrift` run (or switch, with the module) replaces the copies in `~/Applications`, and the StableBar config's `$schema` pin follows the new version on its own.

## TODO

* [ ] When an app goes macOS full screen it gets its own macOS Space, and with the Spaces keys and swipes disabled it's hard to get back to. Cmd-Tab works for single-window apps. Check how Rift and StableBar (`showOnFullScreen`) behave there and whether a key is needed.
