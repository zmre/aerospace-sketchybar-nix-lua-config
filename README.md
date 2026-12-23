# README

## Goal

My goal with this repo is to use Aerospace and Sketchybar together where their configs and versions are interdependent and I want reproducible working setups.  I want the sketchybar setup to be reasonably fast so I want it to use the lua interface instead of the bash madness.  And I want the whole mess to be largely outside of my system files so as not to overly pollute my already complicated setup [there](https://github.com/zmre/nix-config).

## Starting Point

To start with, I'm using the [creator of Sketchybar's dotfiles](https://github.com/FelixKratz/dotfiles/tree/e27673f07ff41eb6a4816daabb79b0a5e837a105/.config/sketchybar), `FelixKratz`, as my config, but he uses yabai and isn't in nix-land, so I'm switching yabai for Aerospace and packaging it all.  The major change to his configs are just the addition of `aerospace.lua` as an alternative to `spaces.lua`.

## Disclaimer

Full disclosure: I have no idea what I'm doing.

I'm learning sketchybar stuff, how to package lua in nix, how to combine these things, and I think I'm doing it all with near zero elegance at this point.  I hope that will evolve as I understand better what's happening.

The current nix packaging is poor.  I just compiled some of the C sub-utilities (like for getting CPU usage) and committed them back to the repo and copy them in, which is the ultimate lazy and awful and single-platform approach.  That needs to change, but also I need to figure out if there's a way to get updates upstream for those in case he fixes bugs in them.

## Using the Setup

Sadly, though I wanted this to be a nice stand-alone flake, it has dependencies that can't be installed via flakes: namely fonts.  You're going to need to install SF Pro and SF Mono and maybe alternately some nerdfonts. I installed the SF fonts via homebrew:

```
      "font-sf-pro"
      "font-sf-mono-for-powerline"
      "font-sf"
      "sf-symbols"
```

That last `sf-symbols` cask is actually a GUI for browsing symbols.  You also need `pkgs.sketchybar-app-font` for the app icons, but I think the dependencies in the flake are good enough.  If you get bogus stuff there, you might need to install that in the system config. If so, let me know so I can update this readme.

At present I tweak and test by cloning this repo and then just locally doing:

`nix run`

That will kill off any running processes and start them back up fresh with new configs. It holds the apps in the foreground and print statements go to the console.  I'll add directions for how to include this from your system config later.

Note: if you want to click on the wifi fan to see the current wifi network, you'll get "<redacted>" by default. Running `sudo ipconfig setverbose 1` fixes this.  I've added it to a system activation script so it gets setup automatically. I don't know if it needs to run on startup or not, but it may.

## Home manager

In my system config, I install this flake and then have it launch on startup by adding the below to my home-manager.

```nix
  launchd = {
    # enable by default is true only on darwin
    agents = {
      "com.zmre.aerospace-sketchy" = {
        enable = true;
        config = {
          Label = "com.zmre.aerospace-sketchy";
          ProgramArguments = ["${pkgs.aerospace-sketchy}/bin/pwaerospace"];
          RunAtLoad = true;
          KeepAlive = true;
        };
      };
    };
  };
```

## Rift (trial)

[Rift](https://github.com/acsandmann/rift) ([docs](https://rift.software)) is a tiling window manager with virtual workspaces, built on the Accessibility API like AeroSpace. This flake carries a trial setup next to the AeroSpace one: `rift.toml` is a port of `aerospace.toml`, and the bar uses `sbar-config-libs/items/rifts.lua` instead of `aerospaces.lua`. Nothing about the AeroSpace setup changes: `nix run`, `packages.default`, and `apps.default` are still `pwaerospace`. Only one of the two can run at a time; each launcher stops the other's window manager first.

What's in the flake for it:

| Output / file                     | What it is                                                                                                  |
| --------------------------------- | ----------------------------------------------------------------------------------------------------------- |
| `packages.rift`                   | Upstream's signed universal `Rift.app` plus `rift-cli`, installed byte-for-byte (pin in `rift-version.nix`) |
| `packages.rift-lua`               | [rift.lua](https://github.com/acsandmann/rift.lua) built against Lua 5.5, patched (see `patches/`)          |
| `packages.rift-config`            | `rift.toml` with store paths filled in, validated at build time                                             |
| `packages.pwrift`, `apps.pwrift`  | Everything together, plus the `pwrift` launcher and helper scripts                                          |
| `homeManagerModules.pwrift`       | `hm-module.nix`: runs `pwrift` as a launchd agent (also `homeManagerModules.default`)                       |
| `rift-displays.nix`               | Display name to UUID map for per-display gaps (fill in with `pwrift-displays`)                              |
| `scripts/validate-rift-config.py` | Build-time check: rift-docs JSON schema plus the startup checks Rift runs that the schema can't express     |

### Prerequisites

`pwrift` runs Rift from `~/Applications/Rift.app`, a copy of the signed bundle from the store. Every `pwrift` run creates or refreshes that copy before it does anything else, and permissions go to that copy. `/nix` is a separate volume mounted `nobrowse`, which LaunchServices and Spotlight don't index, so System Settings doesn't reliably handle an app inside `/nix/store`. nix-darwin copies apps to `/Applications/Nix Apps` for the same reason.

The Spaces setting needs a logout, so go in this order:

1. **Create the app.** Run `nix run .#pwrift` once. While "Displays have separate Spaces" is still off, `pwrift` copies the app and then stops at its Spaces check. `pwrift --sync-only` does only the copy. With the home-manager module, switching does this step (see [As a launchd agent](#as-a-launchd-agent-home-manager)).
2. **Grant permissions to `~/Applications/Rift.app`.** In System Settings > Privacy & Security, add it under Accessibility and, on macOS 27.3, under "System & App Protection Override". In the `+` file dialog, press Cmd-Shift-G and paste `~/Applications/Rift.app`.
3. **Remove entries added while debugging.** In both lists, delete any `Rift.app` inside `/nix/store`, the bare `rift` binary, and your terminal (Rex / Rex Server, Ghostty, and so on). Don't leave a terminal granted. Every command you run in it would get the same access.
4. **Turn on "Displays have separate Spaces".** It's in System Settings > Desktop & Dock > Mission Control. Rift requires it, and macOS only applies it at login, so log out and back in. `pwrift` checks `defaults read com.apple.spaces spans-displays` and won't start Rift while it's off.
5. **Run `pwrift` again.** With the module, the agent starts it at login instead.
6. **Automation (first use).** The service-mode `f` (new Finder window) and volume keys go through `osascript`, so expect a one-time prompt to let it control Finder / System Events.

If a permission is missing, Rift shows an alert and waits.

`pwrift` manages `~/Applications/Rift.app`. Each run compares it with the pinned bundle (the main executable and the signature's `CodeResources`), replaces it with a `ditto` copy when they differ, and checks the result with `codesign --verify --deep --strict`. It never changes anything inside the bundle, and it refuses to replace a `Rift.app` whose bundle identifier isn't `git.acsandmann.rift`. macOS keys the grants to the app's designated requirement (`identifier "git.acsandmann.rift"` plus its certificate), not to its path, so a rebuild or version bump that replaces the copy shouldn't need re-granting. A release signed with a different certificate would. Set `PWRIFT_APP_DIR` to keep the copy somewhere other than `~/Applications`.

Don't also install `pkgs.rift` or another `Rift.app` (Homebrew, `home.packages`, `environment.systemPackages`). A second bundle with the same identifier confuses LaunchServices and TCC about which app the grants belong to. `packages.pwrift` has the CLIs and scripts but no `Rift.app`.

### Running it

```sh
nix run .#pwrift
```

Like `pwaerospace`, this stops AeroSpace, SketchyBar, JankyBorders, and any running Rift, then starts Rift with `share/rift.toml` and stays in the foreground until Rift exits. It launches `~/Applications/Rift.app` through LaunchServices (`open -n -W -a`) rather than running the binary, which makes Rift its own responsible process. If a terminal ran the binary directly, macOS would check the terminal's permissions instead of Rift's. Ctrl-C, closing the terminal, or a SIGTERM to `pwrift` stops Rift through `pwrift-stop`.

Rift starts JankyBorders and SketchyBar itself (`run_on_start`) and captures the output of everything it runs, so everything logs to `~/Library/Logs/pwrift/`:

- `rift.log` and `rift.err.log`: Rift itself
- `sketchybar.log` and `borders.log`: SketchyBar and JankyBorders

Each start keeps the previous run's logs as `.log.1`.

`pwrift --sync-only` creates or refreshes `~/Applications/Rift.app`, prints where it is, and exits without stopping or starting anything.

Use `pwrift`, not `rift service install` / `rift-cli service ...`. Rift's own launchd service wouldn't get this config or the `PATH` this setup needs.

`hot_reload` is on, but the config is an immutable store path, so a rebuild produces a new file and Rift has to be restarted. Run `nix run .#pwrift` again. With the module, switching reloads the agent (a rebuilt config changes its command line), and `launchctl kickstart -k gui/$(id -u)/com.zmre.rift-sketchy` restarts it.

#### As a launchd agent (home-manager)

The flake exports a home-manager module that runs `pwrift --launchd` as the launchd agent `com.zmre.rift-sketchy`. Add the flake as an input under any name, `rift-sketchy` here:

```nix
  inputs.rift-sketchy.url = "github:zmre/aerospace-sketchybar-nix-lua-config/rift";
```

Then in your home-manager config:

```nix
  imports = [inputs.rift-sketchy.homeManagerModules.pwrift];
  services.pwrift.enable = true;
```

When enabled, the module:

- adds `packages.pwrift` (the `pwrift*` scripts and the CLIs, no `Rift.app`) to `home.packages`. A `pwrift` you already have in `environment.systemPackages` or `home.packages` is then redundant, so remove it.
- runs `pwrift --sync-only` on every switch, before home-manager (re)loads the agent, so the agent always starts a current `~/Applications/Rift.app`.
- starts the agent at login and restarts it when Rift exits on its own (`KeepAlive = { SuccessfulExit = false; }`). `pwrift`'s own messages go to `~/Library/Logs/pwrift/pwrift.log` and `pwrift.err.log`, next to Rift's logs.

Order of operations: switch (which creates `~/Applications/Rift.app`), grant permissions to it (steps 2 and 3 above), turn on "Displays have separate Spaces", then log out and back in. The agent starts Rift at login. While Separate Spaces is off, the agent exits cleanly at its Spaces check instead of restart-looping, and RunAtLoad tries again at the next login. If Separate Spaces is already on when you switch, the agent starts Rift right away, and Rift shows its permissions alert until you grant them.

Remove or disable any AeroSpace agent first. Each launcher stops the other's window manager, so two kept-alive agents would keep killing each other. The module fails the build while home-manager's `launchd.agents."com.zmre.aerospace-sketchy"` is enabled or, with home-manager inside nix-darwin, while nix-darwin defines `launchd.agents."com.zmre.pwaerospace"` or `launchd.user.agents."com.zmre.pwaerospace"`. It also fails on anything but macOS, so a module shared with NixOS hosts can import it and set `services.pwrift.enable = pkgs.stdenv.hostPlatform.isDarwin;`.

To stop it, run `launchctl bootout gui/$(id -u)/com.zmre.rift-sketchy` (until the next login), or set `services.pwrift.enable = false` and switch. Because of KeepAlive, a bare `pwrift-stop` or quitting Rift gets Rift restarted. Running `nix run .#pwrift` while the agent is loaded stops the agent's Rift, and the restarted agent then stops yours, so boot the agent out first.

### Per-display gaps: rift-displays.nix

AeroSpace matched monitors by name pattern; Rift's per-display gap overrides are keyed by display UUID. While Rift is running:

```sh
nix shell .#pwrift -c pwrift-displays
```

That prints each display with its Rift index (the Alt+Z/X/C order), name, and UUID, plus a block to paste into `rift-displays.nix`. It also warns when a display name used in `rift.toml`'s `workspace_rules` doesn't match anything attached; Rift matches those names exactly and case-sensitively. Rebuild and restart after editing. The build rejects anything that isn't an uppercase UUID. Displays left as `null` (or unplugged) just use the global gaps. The gap values themselves (built-in display 6 all round, RODE_RCV 0 all round) live in `riftDisplayGaps` in `flake.nix`.

The same UUIDs decide where SketchyBar leaves out its bar. `riftNoBarDisplays` in `flake.nix` lists those displays by name (just RODE_RCV), and `pwrift-displays` prints a `bar:` line for each one saying whether it's pinned, attached, and pinned to the UUID it has now. A name with no UUID pinned keeps its bar.

### Switching back to AeroSpace

1. Stop Rift: Ctrl-C in its terminal, or `launchctl bootout gui/$(id -u)/com.zmre.rift-sketchy` (and set `services.pwrift.enable = false`). Both run `pwrift-stop`.
2. If anything is left, run `pwrift-stop` (from `nix shell .#pwrift`). Don't use `killall rift`: Rift's crash-recovery helper (`rift --recover-windows`) has the same process name and is what brings windows parked on hidden workspaces back on screen. `pwrift-stop` stops only the daemon, SketchyBar, and JankyBorders, and leaves the helper alone.
3. `nix run .#pwaerospace` (or re-enable its launchd agent).
4. Optional: AeroSpace recommends turning "Displays have separate Spaces" back off (log out again).

### Known differences from the AeroSpace setup

- **Workspaces have a home display.** Rift's global mode never pulls a workspace onto the focused monitor; switching to it moves focus to the display it lives on. B/Y/O are pinned to the LG Ultra HD and V to the RODE_RCV, as in `aerospace.toml`. Every other workspace is pinned to the LG UltraFine (not in `aerospace.toml`; without it Rift would deal them out across displays in blocks). All fall back to the built-in display. Alt+Ctrl+Z/C moves the current workspace to another display for the session.
- **No sticky emulation.** Music's MiniPlayer and Picture-in-Picture windows are unmanaged (`manage = false`): Rift doesn't tile, assign, or hide them, so they stay visible on every workspace of their display. `aerospaces.lua` chased them around instead; `rifts.lua` doesn't need to.
- **Focus across displays doesn't wrap.** Alt+H/L steps onto the neighbouring display but stops at the outermost one. Alt+Z/X/C always warps the mouse onto the target display, even though `mouse_follows_focus` is off.
- **Resize** steps by 5% of the container instead of 50 points, and doesn't resize floating windows.
- **Join** (Alt+Ctrl+HJKL) goes through a small script, `pwrift-join`. Rift's `join_window` groups the pair in the join direction's own orientation, where AeroSpace's `join-with` made the group perpendicular to its parent. So the script joins, and then flips the new group the way Alt+Slash would, which gives AeroSpace's result (two windows stacked vertically beside one big one, say). It flips only a group the join just created. When the join merges into an existing container or a stack, or finds nothing to join, the script stops after the join. Two windows alone on a workspace already are the pair, so the join changes nothing there and nothing gets flipped. Alt+Slash stacks them. A focused floating window isn't joined at all. Like Alt+Ctrl+N/P, it's a little slower than a built-in command.
- **Top gaps start below Rift's menu-bar reservation.** Before applying the outer gaps, Rift takes the menu bar's height + 1 off the top of every display when it thinks the menu bar is showing, and only the notch when it thinks it's auto-hidden. It reads this machine's auto-hidden menu bar as showing, so it reserves 31 pt on the external displays and 40 pt on the built-in one. The global `top = 15` (31 + 15) and the built-in display's `top = 6` (40 + 6) both put windows 46 pt down, where AeroSpace had them. The built-in override needs that display's UUID in `rift-displays.nix`. If a Rift or macOS update fixes the detection, windows will slide up under the bar, and the global `top` has to go back to 46.
- **No bar on the RODE_RCV.** SketchyBar's `display` setting takes arrangement ids, which renumber when displays come and go, so `bar.lua` works out the list from `sketchybar --query displays` at startup and again after display changes and wake. With no bar to clear, the RODE_RCV's outer gaps are 0, but Rift still keeps the 31 pt menu-bar strip at its top empty (gaps can't be negative). Workspaces on the RODE_RCV (V) show up on no bar. The AeroSpace bar is unchanged and draws everywhere.
- **No `auto` root orientation.** New workspaces always start horizontal, including on the portrait LG Ultra HD. Alt+Slash flips it.
- **Service mode:** backspace (`close-all-windows-but-current`) is gone; Rift has no equivalent. `r` uses `balance` where AeroSpace used `flatten-workspace-tree` (it evens out sizes but doesn't flatten nesting). Volume keys use AppleScript, 6% a step.
- **Alt+Ctrl+N/P** (next/prev occupied workspace on this display) goes through a small script (`pwrift-workspace-cycle`, using `rift-cli` + `jq`), so it's a little slower than a built-in command. Alt+Ctrl+Shift+N/P use Rift's built-in next/prev, which includes empty workspaces.
- **App rules** rank matches by specificity rather than file order, `app_name` is a two-way substring match, and duplicate rules are a startup error. `rift.toml` is written so the result matches AeroSpace's first-match order. Rules see a window's title when it appears (`reapply_app_rules_on_title_change = false`).
- **Not ported:** `automatically-unhide-macos-hidden-apps` and the normalization settings (no Rift equivalent). Native macOS tabs need no flag.
- **The bar** talks to Rift over Mach IPC (rift.lua): it subscribes to workspace/window events, clicking a workspace switches to it, and it shows "rift unreachable" and keeps retrying if Rift goes away.

### Trial checklist

- [ ] `~/Applications/Rift.app` exists (`pwrift` run once, or the module switched in); Accessibility (and on 27.3, System & App Protection Override) granted to that app, with no leftover entries for a `/nix/store` copy, the bare `rift` binary, or a terminal
- [ ] "Displays have separate Spaces" on, logged out and back in
- [ ] `nix run .#pwrift` (or the agent at login) starts Rift with no permissions alert; bar shows workspaces with app icons; borders are drawn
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
- [ ] Service mode: `r` resets, `f` opens Finder, Up/Down/Shift+Down change volume, Esc leaves
- [ ] `pwrift-displays` output pasted into `rift-displays.nix`; gaps on the built-in and RODE_RCV look right after a rebuild, windows on the LG displays sit just below the bar, and the RODE_RCV has no bar (also after unplugging and replugging another display)
- [ ] Unplug/replug a display and sleep/wake: windows and bar recover
- [ ] Stop Rift with Ctrl-C (or `launchctl bootout` for the agent): windows on hidden workspaces come back on screen; switching back to AeroSpace works

### Updates

`update.sh` bumps the Rift pin the same way it bumps AeroSpace: it reads the latest release tag from GitHub's redirect, prefetches `rift-app-universal-macos-<version>.tar.gz`, and rewrites `rift-version.nix`. It leaves the pin alone if the release has no asset by that name. It then builds `.#pwrift` as well, so a release that rejects `rift.toml`, or a rift-docs schema change, fails there. After a bump, the next `pwrift` run (or switch, with the module) replaces `~/Applications/Rift.app`. `nix flake update` also moves `rift-lua` and `rift-docs`. If the rift.lua patch stops applying, check whether upstream fixed those issues.

## TODO

### Flake

* [ ] Change build stuff so the sketchybar compiled C files are actually compiled instead of being checked in as binaries
  * 2025-02-13 checked and the helpers haven't been updated in a long time, but for future me:
  * https://github.com/FelixKratz/dotfiles/tree/master/.config/sketchybar/helpers
  * Above repo is what I want to fetch and build from. Problem is, his dotfiles change often but the helpers don't and that's going to create a lot of unnecessary rebuilds.  not a huge deal, but annoying.
  * Alternate idea: would it be idiotic to make my own helpers, but in rust?  Then I could make a weather one, too?

### Sketchybar

* [ ] Moving a workspace to a different screen doesn't trigger any sort of update right now. Maybe the events above?
* [ ] the sketchybar-app-fonts are great for many apps, but I keep finding ones that are missing (eg, Photos, Ghostty, etc) so is there a way for me to use icons from elsewhere if the repo doesn't support something?  
  * Or do I need a fork and to make my own icons?  I've seen PRs that are languishing and will need to see if that continues. Update: I submitted a PR that's languishing
* [ ] When I go to macos full screen, it uses Mac spaces. But I've disabled keys and swipes for getting into/out of those spaces which means I can't navigate to those windows. If the app has only one window that's full screen, cmd-tab works, but if this is Preview, for example, and one PDF is full screen and another isn't, I might have a hard time getting to the full screen one. Should I disable full screen app options outside of what aerospace does?  Or bring back a way to access them?
