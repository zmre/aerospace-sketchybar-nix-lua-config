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
      checkUuid = name: uuid:
        lib.throwIfNot (builtins.match "[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}" uuid != null)
        "rift-displays.nix: \"${name}\" = \"${uuid}\" is not an uppercase display UUID; copy it from pwrift-displays"
        uuid;

      # Displays SketchyBar draws no bar on (Rift trial only), by name like
      # rift-displays.nix.  bar.lua gets their UUIDs; a name with no UUID
      # pinned there keeps its bar, and pwrift-displays says so.  Give each
      # one zero outer gaps in riftDisplayGaps too: there's no bar to clear.
      riftNoBarDisplays = ["RODE_RCV"];
      riftNoBarDisplayUuids = lib.concatMap (name: let
        uuid = riftDisplays.${name} or null;
      in
        lib.optional (uuid != null) (checkUuid name uuid))
      riftNoBarDisplays;

      # aerospace.toml's per-monitor gaps, keyed by display name like
      # rift-displays.nix.  Rift replaces a display's whole outer/inner table
      # (omitted sides become 0), so every side is spelled out; leaving inner
      # out keeps the global inner gaps.  Rift insets every display's top by
      # its menu-bar reservation before applying these (see rift.toml's gap
      # notes), so outer.top is the gap below that strip, not below the
      # display edge.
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
        # The teleprompter: no bar there (riftNoBarDisplays), so windows go
        # edge to edge.  Rift still keeps its ~31 pt menu-bar strip free at
        # the top, and gaps can't be negative, so that strip stays empty.
        "RODE_RCV" = {
          outer = {
            top = 0;
            left = 0;
            bottom = 0;
            right = 0;
          };
        };
      };

      riftPerDisplayGaps = let
        pinned = lib.filterAttrs (name: uuid: uuid != null && riftDisplayGaps ? ${name}) riftDisplays;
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
        -- flake.nix riftNoBarDisplays as UUIDs: bar.lua draws no bar there.
        no_bar_display_uuids = { ${lib.concatMapStringsSep ", " builtins.toJSON riftNoBarDisplayUuids} }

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

      # AeroSpace's join-with.  Rift's join_window puts the pair in a container
      # of the join direction's own orientation (h[1, 2, 3] + join right on 2
      # -> h[1, h[2, 3]]); AeroSpace's is perpendicular (-> h[1, v[2, 3]]).  So
      # join, then toggle_orientation, but only when the join just created the
      # container the toggle would flip.  A blind [join, toggle] key sequence
      # flips the wrong thing whenever the join doesn't make a fresh pair: at
      # an edge it's a no-op and the toggle rotates the surrounding container
      # (or the whole workspace); when it absorbs the target into an existing
      # container, the selection is left on that container and the toggle
      # rotates its parent; and stack joins have nothing to rotate.
      #
      # Toggles only if, after the join, the selected node is a window whose
      # parent is a non-root container with the direction's orientation and a
      # node_id that wasn't in the tree before the join.  Rift mints a new
      # node for every container a traditional join creates, and the
      # absorb/stack/no-op paths create none, so that pins it to exactly the
      # container the join made.  It also requires the same traditional-mode
      # workspace in both snapshots, since the toggle acts on whatever
      # workspace is current when it runs.
      #
      # Ordering: Rift answers each IPC request on its reactor thread after
      # applying it (ipc.rs handle_message -> handle_ipc_command ->
      # layout_engine.handle_command), so the join is in the tree before
      # rift-cli returns, and the next query sees it.  No retry needed.
      pwrift-join = pkgs.writeShellApplication {
        name = "pwrift-join";
        runtimeInputs = [pkgs.jq];
        text = ''
          case "''${1:-}" in
            left | right) orientation=horizontal ;;
            up | down) orientation=vertical ;;
            *)
              echo "usage: pwrift-join left|right|up|down" >&2
              exit 2
              ;;
          esac
          direction=$1
          rift_cli=${pkgs.rift}/bin/rift-cli

          # No snapshot (Rift busy, no managed space): still join, never toggle.
          before=$("$rift_cli" query layout 2>/dev/null) || before=""

          # A floating window has nothing to join (AeroSpace refuses too), but
          # Rift's join_window would act on the tiled selection behind it.
          if [ -n "$before" ] &&
            jq -e '.focused_window as $f | $f != null and any(.floating_windows[]; . == $f)' \
              <<<"$before" >/dev/null; then
            exit 0
          fi

          # A failure exits here with rift-cli's message, which Rift logs.
          "$rift_cli" execute layout join-window "$direction" >/dev/null

          if [ -z "$before" ]; then
            exit 0
          fi
          after=$("$rift_cli" query layout 2>/dev/null) || exit 0

          if printf '%s\n%s\n' "$before" "$after" | jq -se --arg kind "$orientation" '
            def nodes: .container_tree | recurse(.children[]?);
            .[0] as $before
            | [$before | nodes | .node_id] as $old
            | .[1]
            | .container_tree.node_id as $root
            | [nodes | select(any(.children[]?; .is_selected))] as $parents
            | .mode == "traditional"
              and .space_id == $before.space_id
              and .workspace_id == $before.workspace_id
              and ($parents | length) == 1
              and ($parents[0]
                | .node_id != $root
                  and .layout_kind == $kind
                  and (.node_id as $id | all($old[]; . != $id))
                  and any(.children[]; .is_selected and .node_type == "window"))
          ' >/dev/null; then
            "$rift_cli" execute layout toggle-orientation >/dev/null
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
          # riftNoBarDisplays and, index for index, the UUID rift-displays.nix
          # pins for each ("" if none).
          no_bar_names=(${lib.escapeShellArgs riftNoBarDisplays})
          no_bar_uuids=(${lib.escapeShellArgs (map (name: toString (riftDisplays.${name} or null)) riftNoBarDisplays)})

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
          for i in "''${!no_bar_names[@]}"; do
            name=''${no_bar_names[$i]}
            pinned=''${no_bar_uuids[$i]}
            current=$(jq -r --arg name "$name" 'first(.[] | select(.name == $name) | .uuid) // empty' <<<"$sorted")
            if [ -z "$pinned" ]; then
              echo "bar: riftNoBarDisplays has \"$name\", but rift-displays.nix pins no UUID for it, so SketchyBar still draws a bar there."
            elif [ -z "$current" ]; then
              echo "bar: riftNoBarDisplays has \"$name\", but nothing attached has that name (fine if it's unplugged)."
            elif [ "$current" != "$pinned" ]; then
              echo "bar: \"$name\" is attached as $current, but rift-displays.nix pins $pinned, so SketchyBar still draws a bar there; paste the block above."
            else
              echo "bar: \"$name\" is attached and gets no SketchyBar bar (riftNoBarDisplays in flake.nix)."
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
          ["# @RIFT_PER_DISPLAY_GAPS@" "PWRIFTDETACHBIN" "PWRIFTCYCLEBIN" "PWRIFTJOINBIN" "NIXPATHTOSKETCHYCONFIG" "SKETCHYBARBIN" "BORDERSBIN"]
          [riftPerDisplayGaps "${pwrift-detach}/bin/pwrift-detach" "${pwrift-workspace-cycle}/bin/pwrift-workspace-cycle" "${pwrift-join}/bin/pwrift-join" "${sketchybar-config-rift}/bin/sketchybarrc-rift" "${pkgs.sketchybar}/bin/sketchybar" "${pkgs.jankyborders}/bin/borders"]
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
          # --sync-only: just install/refresh the app below and exit.
          # --launchd: run under the home-manager agent (hm-module.nix), whose
          # KeepAlive only restarts on a non-zero exit.
          mode=interactive
          case "$#:''${1:-}" in
            0:) ;;
            1:--sync-only) mode=sync-only ;;
            1:--launchd) mode=launchd ;;
            *)
              echo "usage: pwrift [--sync-only | --launchd]" >&2
              exit 2
              ;;
          esac

          # Permissions have to be granted to an app on the root volume: /nix
          # is a separate volume mounted nobrowse, which System Settings and
          # LaunchServices don't handle reliably (nix-darwin copies apps to
          # "/Applications/Nix Apps" for the same reason).  So run Rift from a
          # byte-for-byte copy of the signed bundle at a fixed path.  Its
          # designated requirement doesn't involve the path, so grants survive
          # the copy being replaced.  Done before the Spaces check so the
          # permissions can be granted before the logout that check asks for.
          store_app="${pkgs.rift}/Applications/Rift.app"
          app_dir="''${PWRIFT_APP_DIR:-$HOME/Applications}"
          app="$app_dir/Rift.app"
          staged="$app_dir/.Rift.app.pwrift-new"

          remove_bundle() {
            if [ -L "$1" ]; then
              /bin/rm -f "$1"
            elif [ -e "$1" ]; then
              # Anything ditto'd from the store keeps its read-only modes.
              /bin/chmod -R u+w "$1"
              /bin/rm -rf "$1"
            fi
          }

          sync_app() {
            # The main executable plus the seal covering the rest of the bundle.
            if [ ! -L "$app" ] &&
              /usr/bin/cmp -s "$store_app/Contents/MacOS/rift" "$app/Contents/MacOS/rift" &&
              /usr/bin/cmp -s "$store_app/Contents/_CodeSignature/CodeResources" "$app/Contents/_CodeSignature/CodeResources"; then
              if /usr/bin/codesign --verify --deep --strict "$app"; then
                return 0
              fi
              echo "pwrift: $app fails codesign --verify (see above); replacing it" >&2
            fi

            # Never delete someone else's app.
            if [ -e "$app" ] || [ -L "$app" ]; then
              local id
              # On failure PlistBuddy prints its error to stdout, so drop that.
              id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Contents/Info.plist" 2>/dev/null) || id=""
              if [ "$id" != "git.acsandmann.rift" ]; then
                echo "pwrift: $app isn't Rift (CFBundleIdentifier: ''${id:-none}), so not replacing it." >&2
                echo "pwrift: move it out of the way, or set PWRIFT_APP_DIR to keep Rift.app somewhere else." >&2
                exit 1
              fi
            fi

            echo "pwrift: copying Rift ${pkgs.rift.version} to $app"
            /bin/mkdir -p "$app_dir"
            # Copy and check next to the destination, then swap it in, so a
            # failed or interrupted copy never leaves a broken Rift.app.
            remove_bundle "$staged"
            /usr/bin/ditto "$store_app" "$staged"
            # Modes aren't part of the signature seal; nothing inside changes.
            /bin/chmod -R u+w "$staged"
            if ! /usr/bin/codesign --verify --deep --strict "$staged"; then
              remove_bundle "$staged"
              echo "pwrift: the copy of $store_app fails codesign --verify; $app left as it was." >&2
              exit 1
            fi
            remove_bundle "$app"
            /bin/mv "$staged" "$app"
          }

          sync_app
          echo "pwrift: Rift ${pkgs.rift.version} runs from $app"
          echo "pwrift: grant Accessibility and System & App Protection Override to that app, not to a copy in /nix/store or to your terminal"
          if [ "$mode" = sync-only ]; then
            exit 0
          fi

          # Rift needs each display to have its own Spaces.  spans-displays = 1
          # means "Displays have separate Spaces" is off.
          if [ "$(/usr/bin/defaults read com.apple.spaces spans-displays 2>/dev/null || echo 0)" = "1" ]; then
            echo "pwrift: Rift needs \"Displays have separate Spaces\" turned on:" >&2
            echo "  System Settings > Desktop & Dock > Mission Control > Displays have separate Spaces" >&2
            if [ "$mode" = launchd ]; then
              # A clean exit, so KeepAlive doesn't respawn this every few
              # seconds until logout.  RunAtLoad starts it again at the next
              # login, which is also when the setting takes effect.
              echo "macOS only applies that at login; this agent starts Rift at the next login." >&2
              exit 0
            fi
            echo "macOS only applies that at login, so log out and back in, then run pwrift again." >&2
            exit 1
          fi

          user="''${USER:-$(/usr/bin/id -un)}"
          log_dir="$HOME/Library/Logs/pwrift"
          /bin/mkdir -p "$log_dir"
          # Keep the previous session's logs (Rift's own, and pwrift-detach's);
          # drop the one before that.  Only these: a launchd job's
          # StandardOutPath in the same directory (pwrift.log, hm-module.nix)
          # is held open by launchd and must not be renamed.
          for log in "$log_dir/rift.log" "$log_dir/rift.err.log" "$log_dir/borders.log" "$log_dir/sketchybar.log"; do
            if [ -e "$log" ]; then
              /bin/mv -f "$log" "$log.1"
            fi
          done

          echo "pwrift: stopping AeroSpace, SketchyBar, JankyBorders, and any running Rift..."
          /usr/bin/killall -q AeroSpace aerospace || true
          ${pwrift-stop}/bin/pwrift-stop --quiet

          # aerospace.toml's [exec.env-vars] PATH.  Rift passes its environment
          # to everything it runs, so hand this to it with open --env.
          rift_path="${riftBinPath}:/run/current-system/sw/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/Users/$user/.nix-profile/bin:/etc/profiles/per-user/$user/bin:/nix/var/nix/profiles/default/bin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:''${PATH:-}"

          echo "pwrift: launching Rift ${pkgs.rift.version} from $app"
          echo "pwrift: config ${rift-config}/share/rift.toml"
          echo "pwrift: Rift, SketchyBar, and JankyBorders log to $log_dir"

          # Through LaunchServices instead of exec, so Rift is its own
          # responsible process: macOS then checks Rift's permissions, not
          # those of the terminal (or whatever else) that started pwrift.
          # Rift isn't pwrift's child, so stop it explicitly on Ctrl-C,
          # terminal close, or launchd's SIGTERM.  --quiet because after a
          # hangup there's no terminal left to print to.
          open_pid=""
          # Called only from the traps below, which shellcheck misses here.
          # shellcheck disable=SC2329
          stop_rift() {
            trap "" INT TERM HUP
            echo "pwrift: stopping Rift..." || true
            ${pwrift-stop}/bin/pwrift-stop --quiet || true
            if [ -n "$open_pid" ]; then
              kill "$open_pid" 2>/dev/null || true
              wait "$open_pid" 2>/dev/null || true
            fi
            exit "$1"
          }
          trap "stop_rift 130" INT
          trap "stop_rift 143" TERM
          trap "stop_rift 129" HUP
          /usr/bin/open -n -W -a "$app" \
            --env "PATH=$rift_path" \
            --env "PWRIFT_LOG_DIR=$log_dir" \
            --stdout "$log_dir/rift.log" \
            --stderr "$log_dir/rift.err.log" \
            --args --config ${rift-config}/share/rift.toml &
          open_pid=$!
          status=0
          wait "$open_pid" || status=$?
          if [ "$mode" = launchd ]; then
            # Rift ended on its own (crash, quit, a bare pwrift-stop), not
            # through the traps above: exit non-zero so launchd restarts it.
            echo "pwrift: Rift exited (open status $status); exiting non-zero so launchd restarts it" >&2
            if [ "$status" = 0 ]; then
              status=1
            fi
          fi
          exit "$status"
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
          pwrift-join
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
          pwrift-join
          pwrift-displays
        ];
      };
    })
    // {
      # Runs pwrift as a launchd agent; see README "Rift (trial)".
      homeManagerModules = rec {
        pwrift = import ./hm-module.nix self;
        default = pwrift;
      };
    };
}
