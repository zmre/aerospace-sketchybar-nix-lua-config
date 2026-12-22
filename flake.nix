{
  description = "A config for aerospace and sketchybar that's reproducible and performant.";
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    sbarlua.url = "github:FelixKratz/SbarLua";
    sbarlua.flake = false;
    promise-lua.url = "github:pyericz/promise-lua";
    promise-lua.flake = false;
    sketchybar.url = "github:FelixKratz/SketchyBar";
    sketchybar.flake = false;
    # Rift trial (see README): Lua bindings for Rift's Mach IPC, loaded into
    # the SbarLua process, plus the docs repo for its config JSON schema.
    rift-lua.url = "github:acsandmann/rift.lua";
    rift-lua.flake = false;
    rift-docs.url = "github:acsandmann/rift-docs";
    rift-docs.flake = false;
  };
  outputs = inputs @ {
    self,
    nixpkgs,
    flake-utils,
    ...
  }:
    flake-utils.lib.eachDefaultSystem (system: let
      pkgs = import nixpkgs {
        inherit system;
        config = {allowUnfree = true;};
        overlays = [
          (final: prev: {
            # nixpkgs lags AeroSpace releases; its recipe just unpacks the
            # upstream prebuilt zip, so swap in a newer release. Pin lives in
            # aerospace-version.nix and is bumped by update.sh.
            aerospace = let
              pin = import ./aerospace-version.nix;
            in
              prev.aerospace.overrideAttrs (_: {
                inherit (pin) version;
                src = prev.fetchzip {
                  url = "https://github.com/nikitabobko/AeroSpace/releases/download/v${pin.version}/AeroSpace-v${pin.version}.zip";
                  inherit (pin) hash;
                };
              });
            # Rift isn't in nixpkgs. Upstream ships a signed universal app;
            # macOS keys Accessibility and other TCC grants to that signature,
            # so install the bundle byte-for-byte: no strip, patchelf,
            # install_name_tool, or wrapProgram, and no fixup phase at all.
            # Pin lives in rift-version.nix and is bumped by update.sh.
            rift = let
              pin = import ./rift-version.nix;
            in
              prev.stdenvNoCC.mkDerivation {
                pname = "rift";
                inherit (pin) version;
                src = prev.fetchzip {
                  url = "https://github.com/acsandmann/rift/releases/download/v${pin.version}/rift-app-universal-macos-${pin.version}.tar.gz";
                  # Tarball holds Rift.app, rift-cli, and rift.default.toml
                  # side by side, so there's no single root to strip.
                  stripRoot = false;
                  inherit (pin) hash;
                };
                dontConfigure = true;
                dontBuild = true;
                dontFixup = true;
                installPhase = ''
                  runHook preInstall
                  mkdir -p $out/Applications $out/bin $out/share/rift
                  cp -R Rift.app $out/Applications/
                  cp rift-cli $out/bin/rift-cli
                  cp rift.default.toml $out/share/rift/
                  ln -s $out/Applications/Rift.app/Contents/MacOS/rift $out/bin/rift
                  runHook postInstall
                '';
                meta = {
                  description = "Tiling window manager for macOS";
                  homepage = "https://github.com/acsandmann/rift";
                  license = prev.lib.licenses.asl20;
                  sourceProvenance = [prev.lib.sourceTypes.binaryNativeCode];
                  platforms = prev.lib.platforms.darwin;
                  mainProgram = "rift";
                };
              };
            sketchybar = prev.sketchybar.overrideAttrs (oldAttrs: {
              src = inputs.sketchybar;
              # Workaround for cctools ld crashing on Darwin (nixpkgs#540408):
              # link with LLVM's ld64.lld instead. TODO: Drop once nixpkgs ships a fix.
              nativeBuildInputs =
                (oldAttrs.nativeBuildInputs or [])
                ++ prev.lib.optionals prev.stdenv.hostPlatform.isDarwin [prev.llvmPackages.lld];
              env =
                (oldAttrs.env or {})
                // prev.lib.optionalAttrs prev.stdenv.hostPlatform.isDarwin {
                  NIX_CFLAGS_LINK = "-fuse-ld=lld";
                };
            });
          })
        ];
      };
      # This is the interface to sketchybar for lua
      sbar = pkgs.lua55Packages.buildLuaPackage {
        name = "sbar";
        pname = "sbar";
        version = "1";
        src = inputs.sbarlua;
        # SbarLua never calls luaL_unref, so every sbar.exec(cmd, fn) and
        # sbar.delay(t, fn) pins a lua registry slot plus that closure and its
        # upvalues for the life of the process.  With a 3s polling widget that
        # is ~28k leaked closures a day, and GC cost grows with uptime.
        # Upstream is effectively dormant (one commit in ~24 months, several
        # bugfix PRs sitting unreviewed), so patch it here.
        patches = [./patches/sbarlua-release-oneshot-callback-refs.patch];
        installPhase = ''
          mkdir -p $out/lib/lua/5.5
          cp bin/sketchybar.so $out/lib/lua/5.5/
        '';
        nativeBuildInputs = with pkgs;
          [gcc readline clang stdenv]
          ++ lib.optionals stdenv.isDarwin [pkgs.apple-sdk];
      };

      # Lua client for Rift's Mach IPC (requests plus event subscriptions),
      # loaded into the same SbarLua process as `sbar`, so it must be compiled
      # against the Lua 5.5 headers that interpreter runs.  Upstream's
      # makefile probes pkg-config and /opt/homebrew and silently falls back to
      # its vendored 5.4.7 headers, so compile directly instead, delete the
      # vendored copy, and refuse anything but LUA_VERSION_NUM 505.
      #
      # The patch fixes IPC issues that bite a long-lived bar process: requests
      # blocked forever if Rift hung or died (now 1s send / 3s reply
      # timeouts); every request leaked a Mach receive right; 64 KiB receive
      # buffers dropped Rift's larger (up to 256 KiB) replies and events; and
      # a failed (re)subscribe returned truthy values instead of nil, err.
      rift-lua = let
        lua = pkgs.lua5_5;
      in
        pkgs.lua55Packages.buildLuaPackage {
          pname = "rift-lua";
          version = "0-unstable-${inputs.rift-lua.lastModifiedDate}";
          src = inputs.rift-lua;
          patches = [./patches/rift-lua-ipc-hardening.patch];
          postPatch = ''
            rm -rf lua-5.4.7
          '';
          buildInputs = pkgs.lib.optionals pkgs.stdenv.hostPlatform.isDarwin [pkgs.apple-sdk];
          dontConfigure = true;
          buildPhase = ''
            runHook preBuild
            printf '%s\n' '#include <lua.h>' \
              '#if LUA_VERSION_NUM != 505' \
              '#error "rift.so must be compiled against Lua 5.5 headers"' \
              '#endif' > lua-version-check.c
            $CC -fsyntax-only -Wno-unused-command-line-argument -I${lua}/include lua-version-check.c
            mkdir -p bin
            # Same flags as upstream's makefile (CFLAGS, MODULE_LDFLAGS, LIBS).
            $CC -std=c99 -O3 -g -fPIC -bundle -undefined dynamic_lookup \
              -I${lua}/include src/rift.c src/parsing.c src/cJSON.c \
              -framework CoreFoundation -o bin/rift.so
            runHook postBuild
          '';
          installPhase = ''
            runHook preInstall
            mkdir -p $out/lib/lua/5.5
            cp bin/rift.so $out/lib/lua/5.5/
            runHook postInstall
          '';
          # Loading the module runs luaL_newlib -> luaL_checkversion, which
          # aborts on a Lua version/ABI mismatch.  luaopen_rift only builds
          # tables; nothing here talks to Rift.
          doInstallCheck = true;
          installCheckPhase = ''
            runHook preInstallCheck
            ${lua}/bin/lua -e '
              package.cpath = "'"$out"'/lib/lua/5.5/?.so"
              local rift = require("rift")
              assert(type(rift.connect) == "function", "rift.connect missing")
              print("rift.so loads under " .. _VERSION)
            '
            runHook postInstallCheck
          '';
        };

      # These sketchybar lua configs are littered with nested callbacks; I'd rather
      # be able to sequence things or to collect values from several shell calls
      # and then move forward using promises, but none seem to exist in stock lua
      # or in nixpkgs. :-(
      promise-lua = pkgs.lua55Packages.buildLuarocksPackage {
        pname = "promise-lua";
        src = inputs.promise-lua;
        version = "0.4.1-1";
        knownRockspec =
          (pkgs.fetchurl {
            url = "https://luarocks.org/manifests/pyericz/promise-lua-0.4.1-1.rockspec";
            sha256 = "sha256-P/HP015RE/GUfarez/ezMuOflhXYPRTwbPdmz5J6qGE=";
          })
          .outPath;
      };

      # TODO: Need to build dependent C programs here
      sbar-config-libs = pkgs.stdenv.mkDerivation {
        pname = "sbar-config-libs";
        version = "1.0.0";

        src = ./.;

        buildInputs = [];

        # Install Lua files to the correct directory
        installPhase = ''
          mkdir -p $out/share/lua/5.5/sbar-config-libs
          cp -r sbar-config-libs $out/share/lua/5.5/
        '';
      };

      # I thought using the lua withPackages stuff would add those things to the path and cpath, but I must be doing something wrong :(
      l = pkgs.lua5_5.withPackages (ps: with ps; [luafilesystem sbar sbar-config-libs promise-lua rift-lua]);
      sketchybar-config = pkgs.writeScriptBin "sketchybarrc" ''
        #!${l}/bin/lua

        package.path = package.path .. ";${sbar-config-libs}/share/lua/5.5/?.lua;${sbar-config-libs}/share/lua/5.5/?/init.lua"

        base_dir = "${sbar-config-libs}/share/lua/5.5/sbar-config-libs"

        require("sbar-config-libs/init")
      '';

      aerospace-config = pkgs.writeTextFile {
        name = "aerospace-config";
        destination = "/share/aerospace.toml";
        text = builtins.replaceStrings ["NIXPATHTOSKETCHYCONFIG" "NIXPATHTOBINARIES" "SKETCHYBARBIN" "AEROSPACEBIN" "BORDERSBIN"] ["${sketchybar-config}/bin/sketchybarrc" "${l}/bin:${pkgs.sketchybar}/bin:${pkgs.jankyborders}/bin:${pkgs.aerospace}/bin" "${pkgs.sketchybar}/bin/sketchybar" "${pkgs.aerospace}/bin/aerospace" "${pkgs.jankyborders}/bin/borders"] (pkgs.lib.readFile ./aerospace.toml);
      };

      pwaerospacepkg = pkgs.symlinkJoin (let
        dependencies = [
          pkgs.aerospace
          pkgs.sketchybar
          pkgs.sketchybar-app-font
          pkgs.jankyborders
          pkgs.nowplaying-cli
        ];
      in {
        name = "pwaerospace-full";
        paths =
          dependencies
          ++ [
            sbar-config-libs
            aerospace-launcher
            sketchybar-config
            aerospace-config
          ];
        # buildInputs = [ ];
        nativeBuildInputs = [pkgs.makeBinaryWrapper];
        postBuild = ''
          wrapProgramBinary $out/Applications/AeroSpace.app/Contents/MacOS/AeroSpace \
            --prefix PATH : ${pkgs.lib.makeBinPath dependencies} \
            --add-flags "--config-path ${aerospace-config}/share/aerospace.toml"
        '';
      });

      aerospace-launcher = pkgs.writeShellApplication {
        name = "pwaerospace";
        text = ''
          echo "killing..."
          # Also stop a running Rift trial (daemon only; see pwrift-stop) so two
          # window managers never fight over the same windows.
          ${pwrift-stop}/bin/pwrift-stop --quiet
          killall -q AeroSpace aerospace sketchybar borders || echo "No processes running"
          echo "launching..."
          ${pkgs.aerospace}/Applications/AeroSpace.app/Contents/MacOS/AeroSpace --config-path ${aerospace-config}/share/aerospace.toml
        '';
      };

      # ---------------------------------------------------------------------
      # Rift trial (see README "Rift (trial)").  All additive: packages.default
      # and apps.default are still pwaerospace.

      inherit (pkgs) lib;

      # The template parsed as-is (placeholders sit inside strings and a
      # comment, so it's valid TOML): one source of truth for the workspace
      # names the bar pre-creates and the display names pwrift-displays checks.
      riftTemplate = builtins.fromTOML (lib.readFile ./rift.toml);
      riftWorkspaceNames = riftTemplate.virtual_workspaces.workspace_names;
      riftRuleDisplayNames =
        lib.subtractLists ["builtin" "left" "right" "top" "bottom"]
        (lib.unique (lib.concatMap (rule: lib.toList (rule.display or []))
            (riftTemplate.virtual_workspaces.workspace_rules or [])));

      # Display name -> UUID pins, null until filled in with pwrift-displays.
      riftDisplays = import ./rift-displays.nix;

      # aerospace.toml's per-monitor gaps, keyed by display name like
      # rift-displays.nix.  Rift replaces a display's whole outer/inner table
      # (omitted sides become 0), so every side is spelled out; leaving inner
      # out keeps the global inner gaps.
      riftDisplayGaps = {
        "Built-in Retina Display" = {
          outer = {
            top = 6;
            left = 6;
            bottom = 6;
            right = 6;
          };
          inner = {
            horizontal = 6;
            vertical = 6;
          };
        };
        "RODE_RCV" = {
          outer = {
            top = 10;
            left = 10;
            bottom = 10;
            right = 10;
          };
        };
      };

      riftPerDisplayGaps = let
        pinned = lib.filterAttrs (name: uuid: uuid != null && riftDisplayGaps ? ${name}) riftDisplays;
        checkUuid = name: uuid:
          lib.throwIfNot (builtins.match "[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}" uuid != null)
          "rift-displays.nix: \"${name}\" = \"${uuid}\" is not an uppercase display UUID; copy it from pwrift-displays"
          uuid;
        inlineTable = attrs: "{ ${lib.concatStringsSep ", " (lib.mapAttrsToList (k: v: "${k} = ${toString v}") attrs)} }";
        table = name: uuid: let
          gaps = riftDisplayGaps.${name};
        in
          lib.concatStringsSep "\n" ([
              "# ${name} (generated from rift-displays.nix)"
              ''[settings.layout.gaps.per_display."${checkUuid name uuid}"]''
            ]
            ++ lib.optional (gaps ? outer) "outer = ${inlineTable gaps.outer}"
            ++ lib.optional (gaps ? inner) "inner = ${inlineTable gaps.inner}");
      in
        if pinned == {}
        then "# No display UUIDs pinned in rift-displays.nix yet, so every display uses the gaps above."
        else lib.concatStringsSep "\n\n" (lib.mapAttrsToList table pinned);

      riftBinPath = "${l}/bin:${pkgs.sketchybar}/bin:${pkgs.jankyborders}/bin:${rift-bins}/bin";

      # Just the two CLIs.  Rift.app itself stays only in pkgs.rift: a
      # symlinkJoin would rebuild the bundle as a tree of symlinks, which is not
      # the signed bundle macOS granted permissions to.
      rift-bins = pkgs.runCommand "rift-bins" {} ''
        mkdir -p $out/bin
        ln -s ${pkgs.rift}/bin/rift $out/bin/rift
        ln -s ${pkgs.rift}/bin/rift-cli $out/bin/rift-cli
      '';

      sketchybar-config-rift = pkgs.writeScriptBin "sketchybarrc-rift" ''
        #!${l}/bin/lua

        package.path = package.path .. ";${sbar-config-libs}/share/lua/5.5/?.lua;${sbar-config-libs}/share/lua/5.5/?/init.lua"

        base_dir = "${sbar-config-libs}/share/lua/5.5/sbar-config-libs"

        -- Rift trial: items/init.lua loads items/rifts.lua instead of items/aerospaces.lua.
        wm = "rift"
        -- rift.toml's workspace_names, so the bar's item order is stable even
        -- before Rift answers.
        rift_workspace_names = { ${lib.concatMapStringsSep ", " builtins.toJSON riftWorkspaceNames} }

        require("sbar-config-libs/init")
      '';

      # This config's exec-and-forget.  Rift waits on, and buffers the output of,
      # everything it runs (run_on_start and exec both use Command::output), so a
      # long-lived program has to be cut loose from Rift's pipes.  No
      # runtimeInputs on purpose: the program inherits PATH untouched.
      pwrift-detach = pkgs.writeShellApplication {
        name = "pwrift-detach";
        text = ''
          if [ "$#" -eq 0 ]; then
            echo "usage: pwrift-detach PROGRAM [ARGS...]" >&2
            exit 2
          fi
          log_dir="''${PWRIFT_LOG_DIR:-$HOME/Library/Logs/pwrift}"
          /bin/mkdir -p "$log_dir"
          log="$log_dir/''${1##*/}.log"
          printf '%(%Y-%m-%dT%H:%M:%S%z)T pwrift-detach: %s\n' -1 "$*" >>"$log"
          "$@" </dev/null >>"$log" 2>&1 &
        '';
      };

      # AeroSpace's `list-workspaces --monitor focused --empty no | workspace
      # --wrap-around next|prev`: step through the focused display's occupied
      # workspaces (plus the one showing there) in rift.toml order, wrapping.
      pwrift-workspace-cycle = pkgs.writeShellApplication {
        name = "pwrift-workspace-cycle";
        runtimeInputs = [pkgs.jq];
        text = ''
          case "''${1:-}" in
            next | prev) direction=$1 ;;
            *)
              echo "usage: pwrift-workspace-cycle next|prev" >&2
              exit 2
              ;;
          esac

          target=$(${pkgs.rift}/bin/rift-cli query workspaces | jq -r --arg dir "$direction" '
            (map(select(.is_focused)) | first) as $cur
            | if $cur == null then empty else
                [.[] | select(.display_uuid == $cur.display_uuid
                              and (.window_count > 0 or .index == $cur.index))]
                | sort_by(.index) as $ring
                | ($ring | length) as $n
                | ($ring | map(.index) | index($cur.index)) as $pos
                | if $n < 2 or $pos == null then empty
                  elif $dir == "next" then $ring[($pos + 1) % $n].index
                  else $ring[($pos + $n - 1) % $n].index
                  end
              end')

          if [ -n "$target" ]; then
            exec ${pkgs.rift}/bin/rift-cli execute workspace switch "$target"
          fi
        '';
      };

      # Prints what rift-displays.nix needs, and flags rift.toml display names
      # that don't match anything attached (Rift matches names exactly).
      pwrift-displays = pkgs.writeShellApplication {
        name = "pwrift-displays";
        runtimeInputs = [pkgs.jq];
        text = ''
          gap_displays=(${lib.escapeShellArgs (builtins.attrNames riftDisplayGaps)})
          rule_displays=(${lib.escapeShellArgs riftRuleDisplayNames})

          displays=$(${pkgs.rift}/bin/rift-cli query displays)
          # Rift's display index order (focus_display / move_window_to_display).
          sorted=$(jq -c 'sort_by(.frame.origin.x, .frame.origin.y, .uuid)' <<<"$displays")
          mapfile -t names < <(jq -r '.[].name // ""' <<<"$sorted")

          attached() {
            local name
            for name in "''${names[@]}"; do
              [ "$name" = "$1" ] && return 0
            done
            return 1
          }

          echo "Displays as Rift sees them (idx = Alt+Z/X/C order, left to right then top to bottom):"
          printf '  %-3s  %-28s  %-36s  %s\n' idx name uuid frame
          while IFS=$'\t' read -r idx name uuid frame; do
            printf '  %-3s  %-28s  %-36s  %s\n' "$idx" "$name" "$uuid" "$frame"
          done < <(jq -r 'to_entries[] | [
              (.key | tostring),
              (.value.name // "?"),
              .value.uuid,
              "\(.value.frame.size.width | floor)x\(.value.frame.size.height | floor) at \(.value.frame.origin.x | floor),\(.value.frame.origin.y | floor)"
                + (if .value.is_active_context then " (focused)" else "" end)
            ] | @tsv' <<<"$sorted")

          echo
          echo "Paste into rift-displays.nix, then rebuild and restart pwrift:"
          echo "{"
          jq -r '.[] | "  \(.name // "unknown" | @json) = \(.uuid | @json);"' <<<"$sorted"
          echo "}"

          echo
          for name in "''${gap_displays[@]}"; do
            if attached "$name"; then
              echo "gaps: \"$name\" is attached and has per-display gaps in flake.nix (riftDisplayGaps)."
            else
              echo "gaps: riftDisplayGaps has \"$name\", but nothing attached has that name (fine if it's unplugged)."
            fi
          done
          for name in "''${rule_displays[@]}"; do
            if ! attached "$name"; then
              echo "rules: rift.toml workspace_rules mention \"$name\", which matches no attached display (exact, case-sensitive)."
            fi
          done
        '';
      };

      # Stops Rift's daemon, SketchyBar, and JankyBorders, and waits for them.
      # Deliberately not `killall rift`: the daemon's crash-recovery helper
      # (`rift --recover-windows PID`, same process name) has to outlive it,
      # because it's what moves windows parked on hidden workspaces back on
      # screen once the daemon is gone.
      pwrift-stop = pkgs.writeShellApplication {
        name = "pwrift-stop";
        text = ''
          quiet=0
          if [ "''${1:-}" = "--quiet" ]; then
            quiet=1
          fi
          say() {
            if [ "$quiet" = 0 ]; then
              echo "$@"
            fi
          }

          rift_daemon_pids() {
            local pid args
            for pid in $(/usr/bin/pgrep -x rift || true); do
              args=$(/bin/ps -o args= -p "$pid" 2>/dev/null || true)
              case "$args" in
                *--recover-windows*) ;;
                *) echo "$pid" ;;
              esac
            done
          }

          mapfile -t pids < <(rift_daemon_pids)
          if [ "''${#pids[@]}" -gt 0 ]; then
            say "pwrift-stop: stopping rift (pid ''${pids[*]})"
            kill "''${pids[@]}" 2>/dev/null || true
          fi
          /usr/bin/killall -q sketchybar borders || true

          # Let go of Rift's Mach service name and SketchyBar's lock file before
          # anything new starts.
          for ((i = 0; i < 50; i++)); do
            if [ -z "$(rift_daemon_pids)" ] && ! /usr/bin/pgrep -qx sketchybar && ! /usr/bin/pgrep -qx borders; then
              exit 0
            fi
            /bin/sleep 0.1
          done
          echo "pwrift-stop: still running after 5s:" "$(rift_daemon_pids)" >&2
        '';
      };

      # Validated at build time: a config Rift rejects means Rift won't start
      # (and under launchd's KeepAlive, a crash loop with nothing managing
      # windows), so the generated file has to pass the rift-docs JSON schema
      # plus the startup checks the schema can't express.  See
      # scripts/validate-rift-config.py.
      rift-config = pkgs.writeTextFile {
        name = "rift-config";
        destination = "/share/rift.toml";
        text =
          builtins.replaceStrings
          ["# @RIFT_PER_DISPLAY_GAPS@" "PWRIFTDETACHBIN" "PWRIFTCYCLEBIN" "NIXPATHTOSKETCHYCONFIG" "SKETCHYBARBIN" "BORDERSBIN"]
          [riftPerDisplayGaps "${pwrift-detach}/bin/pwrift-detach" "${pwrift-workspace-cycle}/bin/pwrift-workspace-cycle" "${sketchybar-config-rift}/bin/sketchybarrc-rift" "${pkgs.sketchybar}/bin/sketchybar" "${pkgs.jankyborders}/bin/borders"]
          (lib.readFile ./rift.toml);
        derivationArgs.nativeBuildInputs = [(pkgs.python3.withPackages (ps: [ps.jsonschema]))];
        checkPhase = ''
          python3 -I ${./scripts/validate-rift-config.py} \
            --schema ${inputs.rift-docs}/public/schema/rift-config.schema.json \
            "$target"
        '';
      };

      rift-launcher = pkgs.writeShellApplication {
        name = "pwrift";
        text = ''
          # Rift needs each display to have its own Spaces.  spans-displays = 1
          # means "Displays have separate Spaces" is off.
          if [ "$(/usr/bin/defaults read com.apple.spaces spans-displays 2>/dev/null || echo 0)" = "1" ]; then
            echo "pwrift: Rift needs \"Displays have separate Spaces\" turned on:" >&2
            echo "  System Settings > Desktop & Dock > Mission Control > Displays have separate Spaces" >&2
            echo "macOS only applies that at login, so log out and back in, then run pwrift again." >&2
            exit 1
          fi

          user="''${USER:-$(/usr/bin/id -un)}"
          log_dir="$HOME/Library/Logs/pwrift"
          /bin/mkdir -p "$log_dir"
          # Keep the previous session's pwrift-detach logs; drop the one before
          # that.  Only these two: a launchd job's StandardOutPath in the same
          # directory is held open by launchd and must not be renamed.
          for log in "$log_dir/borders.log" "$log_dir/sketchybar.log"; do
            if [ -e "$log" ]; then
              /bin/mv -f "$log" "$log.1"
            fi
          done
          export PWRIFT_LOG_DIR="$log_dir"

          echo "pwrift: stopping AeroSpace, SketchyBar, JankyBorders, and any running Rift..."
          /usr/bin/killall -q AeroSpace aerospace || true
          ${pwrift-stop}/bin/pwrift-stop --quiet

          # aerospace.toml's [exec.env-vars] PATH.  Rift passes its environment
          # to everything it runs, so set it here before exec.
          export PATH="${riftBinPath}:/run/current-system/sw/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/Users/$user/.nix-profile/bin:/etc/profiles/per-user/$user/bin:/nix/var/nix/profiles/default/bin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:''${PATH:-}"

          echo "pwrift: launching Rift ${pkgs.rift.version} from ${pkgs.rift}/Applications/Rift.app"
          echo "pwrift: config ${rift-config}/share/rift.toml"
          echo "pwrift: SketchyBar and JankyBorders log to $log_dir"
          exec ${pkgs.rift}/Applications/Rift.app/Contents/MacOS/rift --config ${rift-config}/share/rift.toml
        '';
      };

      pwriftpkg = pkgs.symlinkJoin {
        name = "pwrift-full";
        paths = [
          rift-bins
          pkgs.sketchybar
          pkgs.sketchybar-app-font
          pkgs.jankyborders
          pkgs.nowplaying-cli
          sbar-config-libs
          rift-launcher
          pwrift-stop
          pwrift-detach
          pwrift-workspace-cycle
          pwrift-displays
          sketchybar-config-rift
          rift-config
        ];
        # No wrapProgram here (unlike pwaerospace-full): rewriting anything
        # inside Rift.app breaks its signature and the permissions tied to it.
        # pwrift sets PATH and --config instead.
      };
    in rec {
      packages.pwaerospace = pwaerospacepkg;
      packages.default = packages.pwaerospace;
      packages.pwrift = pwriftpkg;
      packages.rift = pkgs.rift;
      packages.rift-lua = rift-lua;
      packages.rift-config = rift-config;
      apps.pwaerospace = flake-utils.lib.mkApp {
        drv = packages.pwaerospace;
        name = "pwaerospace";
        exePath = "/bin/pwaerospace";
      };
      apps.pwrift = flake-utils.lib.mkApp {
        drv = packages.pwrift;
        name = "pwrift";
        exePath = "/bin/pwrift";
      };
      apps.default = apps.pwaerospace;
      devShell = pkgs.mkShell {
        buildInputs = [
          l
          packages.pwaerospace
          pkgs.aerospace
          pkgs.jankyborders
          pkgs.sketchybar
          pkgs.nowplaying-cli
          # Rift trial
          pkgs.rift
          rift-launcher
          pwrift-stop
          pwrift-detach
          pwrift-workspace-cycle
          pwrift-displays
        ];
      };
    });
}
