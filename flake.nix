{
  description = "Rift, StableBar, and JankyBorders as one pinned, reproducible macOS desktop (the AeroSpace + SketchyBar setup lives on branch main).";
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    # Rift's docs repo, for its config JSON schema (rift.toml is validated
    # against it at build time).
    rift-docs.url = "github:acsandmann/rift-docs";
    rift-docs.flake = false;
  };
  outputs = inputs @ {
    self,
    nixpkgs,
    flake-utils,
    ...
  }:
  # StableBar ships for Apple silicon only, so the whole setup is
  # aarch64-darwin.  Other systems get no per-system outputs at all, so the
  # flake (and homeManagerModules, below) still evaluates there.
    flake-utils.lib.eachSystem ["aarch64-darwin"] (system: let
      pkgs = import nixpkgs {
        inherit system;
        overlays = [
          (final: prev: {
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

            # StableBar isn't in nixpkgs either.  Same rules as Rift: the
            # release's Developer ID-signed, notarized app goes into the store
            # exactly as it comes off the DMG (an HFS+ image, which undmg
            # reads without mounting anything).  Its designated requirement is
            # `identifier "org.stablebar.app"` plus the Developer ID
            # certificate of team 278M87RK3R, nothing path-dependent, so
            # grants made to pwrift's copy survive that copy being replaced.
            # Pin (and the matching config schema) lives in
            # stablebar-version.nix and is bumped by update.sh.
            stablebar = let
              pin = import ./stablebar-version.nix;
            in
              prev.stdenvNoCC.mkDerivation {
                pname = "stablebar";
                inherit (pin) version;
                src = prev.fetchurl {
                  url = "https://github.com/stablebox/StableBar/releases/download/v${pin.version}/StableBar.dmg";
                  inherit (pin) hash;
                };
                nativeBuildInputs = [prev.undmg];
                # The image also holds an /Applications link, a background
                # picture, and Finder metadata; only the app is wanted.
                sourceRoot = "StableBar.app";
                dontConfigure = true;
                dontBuild = true;
                dontFixup = true;
                installPhase = ''
                  runHook preInstall
                  mkdir -p $out/Applications/StableBar.app
                  cp -R . $out/Applications/StableBar.app
                  runHook postInstall
                '';
                passthru.schema = prev.fetchurl {
                  url = "https://raw.githubusercontent.com/stablebox/StableBar/v${pin.version}/stablebar.schema.json";
                  hash = pin.schemaHash;
                };
                meta = {
                  description = "Menu bar replacement for macOS";
                  homepage = "https://github.com/stablebox/StableBar";
                  license = prev.lib.licenses.mit;
                  sourceProvenance = [prev.lib.sourceTypes.binaryNativeCode];
                  platforms = ["aarch64-darwin"];
                };
              };
          })
        ];
      };

      inherit (pkgs) lib;

      # The template parsed as-is (placeholders sit inside strings and a
      # comment, so it's valid TOML): one source of truth for the display
      # names pwrift-displays checks.
      riftTemplate = builtins.fromTOML (lib.readFile ./rift.toml);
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

      # Displays that get no StableBar bar, by name like rift-displays.nix.
      # StableBar has no per-display "no bar" switch, so these go into
      # bar.revealOnHover by UUID: the bar there is transparent and lets
      # clicks through until the pointer pauses at that display's top edge
      # (see stablebarSettings).  A name with no UUID pinned keeps its bar,
      # and pwrift-displays says so.  Give each one zero outer gaps in
      # riftDisplayGaps too: there's no bar to clear.  Rift and StableBar both
      # take the UUID from CGDisplayCreateUUIDFromDisplayID, so one pin serves
      # both, and it doesn't change when displays are rearranged or replugged.
      riftNoBarDisplays = ["RODE_RCV"];
      riftNoBarDisplayUuids = lib.concatMap (name: let
        uuid = riftDisplays.${name} or null;
      in
        lib.optional (uuid != null) (checkUuid name uuid))
      riftNoBarDisplays;

      # Per-display gaps (AeroSpace's per-monitor gaps on branch main), keyed
      # by display name like rift-displays.nix.  Rift replaces a display's
      # whole outer/inner table (omitted sides become 0), so every side is
      # spelled out; leaving inner out keeps the global inner gaps.  Rift
      # insets every display's top by its menu-bar reservation before applying
      # these (see rift.toml's gap notes), so outer.top is the gap below that
      # strip, not below the display edge.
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
        # edge to edge.  That only reaches the top edge while Rift sees the
        # menu bar as auto-hidden; otherwise it keeps a ~31 pt strip free.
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

      # Just the two CLIs.  Rift.app itself stays only in pkgs.rift: a
      # symlinkJoin would rebuild the bundle as a tree of symlinks, which is not
      # the signed bundle macOS granted permissions to.
      rift-bins = pkgs.runCommand "rift-bins" {} ''
        mkdir -p $out/bin
        ln -s ${pkgs.rift}/bin/rift $out/bin/rift
        ln -s ${pkgs.rift}/bin/rift-cli $out/bin/rift-cli
      '';

      riftBinPath = "${pkgs.jankyborders}/bin:${rift-bins}/bin";

      # The signed apps pwrift copies into ~/Applications and launches from
      # there; see pwrift-sync-app.  `executable` is the bundle's main
      # executable, which with the signature seal decides whether the copy is
      # current.
      pwriftApps = [
        {
          name = "Rift";
          store = "${pkgs.rift}/Applications/Rift.app";
          bundleId = "git.acsandmann.rift";
          executable = "rift";
          inherit (pkgs.rift) version;
        }
        {
          name = "StableBar";
          store = "${pkgs.stablebar}/Applications/StableBar.app";
          bundleId = "org.stablebar.app";
          executable = "StableBar";
          inherit (pkgs.stablebar) version;
        }
      ];

      # Permissions have to be granted to an app on the root volume: /nix is
      # a separate volume mounted nobrowse, which System Settings and
      # LaunchServices don't handle reliably (nix-darwin copies apps to
      # "/Applications/Nix Apps" for the same reason).  So each app runs from
      # a byte-for-byte copy of its signed bundle at a fixed path, which this
      # creates or refreshes.  Neither app's designated requirement involves
      # the path, so grants survive the copy being replaced.
      #
      # The main executable plus the seal covering the rest of the bundle
      # decide whether the copy is current; a current copy that fails
      # `codesign --verify` gets replaced too.  It never deletes an app with
      # another bundle identifier, and it swaps a verified copy in with mv,
      # so a failed or interrupted copy never leaves a broken app behind.
      pwrift-sync-app = pkgs.writeShellApplication {
        name = "pwrift-sync-app";
        text = ''
          if [ "$#" -ne 5 ]; then
            echo "usage: pwrift-sync-app NAME STORE_APP BUNDLE_ID EXECUTABLE VERSION" >&2
            exit 2
          fi
          name=$1 store_app=$2 bundle_id=$3 executable=$4 version=$5
          app_dir="''${PWRIFT_APP_DIR:-$HOME/Applications}"
          app="$app_dir/$name.app"
          staged="$app_dir/.$name.app.pwrift-new"

          remove_bundle() {
            if [ -L "$1" ]; then
              /bin/rm -f "$1"
            elif [ -e "$1" ]; then
              # Anything ditto'd from the store keeps its read-only modes.
              /bin/chmod -R u+w "$1"
              /bin/rm -rf "$1"
            fi
          }

          if [ ! -L "$app" ] &&
            /usr/bin/cmp -s "$store_app/Contents/MacOS/$executable" "$app/Contents/MacOS/$executable" &&
            /usr/bin/cmp -s "$store_app/Contents/_CodeSignature/CodeResources" "$app/Contents/_CodeSignature/CodeResources"; then
            if /usr/bin/codesign --verify --deep --strict "$app"; then
              exit 0
            fi
            echo "pwrift: $app fails codesign --verify (see above); replacing it" >&2
          fi

          # Never delete someone else's app.
          if [ -e "$app" ] || [ -L "$app" ]; then
            # On failure PlistBuddy prints its error to stdout, so drop that.
            id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Contents/Info.plist" 2>/dev/null) || id=""
            if [ "$id" != "$bundle_id" ]; then
              echo "pwrift: $app isn't $name (CFBundleIdentifier: ''${id:-none}), so not replacing it." >&2
              echo "pwrift: move it out of the way, or set PWRIFT_APP_DIR to keep $name.app somewhere else." >&2
              exit 1
            fi
          fi

          echo "pwrift: copying $name $version to $app"
          /bin/mkdir -p "$app_dir"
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
        '';
      };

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
      # Then it sizes the new pair the way AeroSpace did, as one window in the
      # target's old slot.  Rift instead gives the new container both
      # windows' combined share (size1 + size2, traditional.rs
      # find_or_create_common_parent_internal).  With P the new container and
      # R its parent:
      # - R holds P and one other node S.  P gets target / (target + S) of R
      #   along R's axis, measured in the snapshot from before the join, so
      #   P and S split the joining window's space in that same ratio.
      #   terminal | Finder | Finder in thirds, join the Finders, gives 50/50.
      # - R holds 3 or more: `layout balance`, which evens out every split in
      #   the workspace (tiles.rs rebalance sets every weight to 1).
      # - Skipped when P ends up parallel to R (a "down" join in a row picks
      #   the next window anyway, find_direct_sibling_target), since the pair
      #   is then two slots of R already.
      # The amount for `window resize-by`: Rift moves amount * total(R) /
      # rate weight from S to P, where rate is the product of each ancestor's
      # share along that axis (tiles.rs resize_internal), so P's fraction of
      # R changes by amount / rate, and amount = (want - have) * rate.
      # resize-by is horizontal only (engine.rs ResizeWindowBy), so a vertical
      # R gets round(amount / 0.05) resize-grow/shrink steps instead, which
      # land within 2.5% of the display height.  Rift resizes the first pair
      # it finds walking up from the window, trying right/down before
      # left/up (tiles.rs resize_selection, resize_pair), so the script works
      # that out first and leaves the size alone if it wouldn't be P and S.
      # After a horizontal resize it checks the drawn frames once and
      # corrects once at most.  A failed resize or balance keeps the join and
      # the toggle, leaves a note, and exits 0.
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

          if ! printf '%s\n%s\n' "$before" "$after" | jq -se --arg kind "$orientation" '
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
            exit 0
          fi
          "$rift_cli" execute layout toggle-orientation >/dev/null

          # Sizing.  Nothing from here on may undo or fail the join.
          note() {
            echo "pwrift-join: $*" >&2
            # Rift throws away an exec's stderr when it exits 0, so also log
            # next to Rift's own logs (pwrift exports PWRIFT_LOG_DIR).
            if [ -n "''${PWRIFT_LOG_DIR:-}" ] && [ -d "$PWRIFT_LOG_DIR" ]; then
              printf '%(%Y-%m-%dT%H:%M:%S%z)T pwrift-join: %s\n' -1 "$*" >>"$PWRIFT_LOG_DIR/pwrift-join.log" || true
            fi
          }
          run() {
            local err
            if ! err=$("$rift_cli" execute "$@" 2>&1 >/dev/null); then
              note "$* failed, so the joined pair keeps the size Rift gave it: ''${err//$'\n'/ }"
              return 1
            fi
          }

          # [snapshot before the join, current snapshot] -> "none", "balance",
          # "resize AMOUNT", "steps N" (vertical, signed), or "skip MESSAGE".
          # measure=weight plans the resize from Rift's own weights (exact);
          # measure=frame checks what got drawn, for the one correction.
          # The $ names are jq variables, not shell ones.
          # shellcheck disable=SC2016
          plan='
            def orient: if . == "horizontal" or . == "horizontal_stack" then "horizontal"
              elif . == "vertical" or . == "vertical_stack" then "vertical" else null end;
            def group: . == "horizontal_stack" or . == "vertical_stack";
            def share: (.weight // 0) | if . < 0 then 0 else . end;
            def extent($axis): if $axis == "horizontal" then .frame.size.width else .frame.size.height end;
            def mag: if . < 0 then -. else . end;
            # Nodes from the root down to the selected window.
            def chain: if .is_selected and .node_type == "window" then [.]
              else . as $n | .children[] | chain | [$n] + . end;
            # tiles.rs resize_pair: walking up from the window, the first node
            # with a neighbour on that side ($step 1 = right/down, -1 = left/up)
            # in a parent along $axis that is not a stack.
            def pair($c; $axis; $step):
              first(range($c | length - 1; 0; -1) as $i
                | $c[$i - 1] as $up
                | select(($up.layout_kind | group | not) and ($up.layout_kind | orient) == $axis)
                | ($up.children | map(.node_id) | index($c[$i].node_id) + $step) as $j
                | select($j >= 0 and $j < ($up.children | length))
                | [$c[$i].node_id, $up.children[$j].node_id]);
            .[0] as $before
            | ([$before.container_tree | recurse(.children[]?) | {key: (.node_id | tostring), value: .}]
               | from_entries) as $was
            | .[1]
            | ([.container_tree | chain] | first) as $c
            | if $c == null or ($c | length) < 3 then "none" else
              ($c | length) as $len
              | $c[$len - 1] as $w | $c[$len - 2] as $p | $c[$len - 3] as $r
              | ($r.layout_kind | orient) as $axis
              | ($r.children | length) as $n
              | if $was[$p.node_id | tostring] != null or ($r.layout_kind | group)
                  or ($p.layout_kind | orient) == $axis or ($p.children | length) != 2 or $n < 2
                then "none"
                elif $n > 2 then "balance"
                else
                  ($r.children | map(select(.node_id != $p.node_id)) | first) as $s
                  | ($p.children | map(select(.node_id != $w.node_id)) | first) as $t
                  | $was[$s.node_id | tostring] as $s0
                  | $was[$t.node_id | tostring] as $t0
                  | ($t0 | extent($axis)) as $et | ($s0 | extent($axis)) as $es
                  | ($p | extent($axis)) as $ep | ($s | extent($axis)) as $esn
                  | if $s0 == null or $t0 == null or $et + $es <= 0 or $ep + $esn <= 0 then
                      "skip no sizes from before the join, so the joined pair keeps the size Rift gave it"
                    else
                      ($et / ($et + $es)) as $want
                      | (if $measure == "frame" then $ep / ($ep + $esn)
                         else ($p | share) / (($p | share) + ($s | share)) end) as $have
                      | ([range($len - 3; 0; -1) as $i
                          | $c[$i - 1] as $up
                          | ([$up.children[] | share] | add) as $total
                          | if ($up.layout_kind | group | not) and ($up.layout_kind | orient) == $axis
                              and $total > 0
                            then ($c[$i] | share) / $total else 1 end]
                         | reduce .[] as $f (1; . * $f)) as $rate
                      | (($want - $have) * $rate) as $amount
                      | if (($want - $have) * ($ep + $esn) | mag) <= 2 then "none"
                        elif (first(pair($c; $axis; 1), pair($c; $axis; -1)) // null)
                          != [$p.node_id, $s.node_id]
                        then "skip Rift would resize a different pair here, so the joined pair keeps the size Rift gave it"
                        elif $axis == "horizontal" then "resize \($amount)"
                        else ($amount / 0.05 | round) as $k
                          | if $k == 0 then "none" else "steps \($k)" end
                        end
                    end
                end
              end
          '

          mid=$("$rift_cli" query layout 2>/dev/null) || exit 0
          step=$(printf '%s\n%s\n' "$before" "$mid" | jq -sr --arg measure weight "$plan") || step=none
          case "$step" in
            balance)
              run layout balance || true
              ;;
            "resize "*)
              run window resize-by --amount="''${step#resize }" || exit 0
              post=$("$rift_cli" query layout 2>/dev/null) || exit 0
              fix=$(printf '%s\n%s\n' "$before" "$post" | jq -sr --arg measure frame "$plan") || fix=none
              case "$fix" in
                "resize "*) run window resize-by --amount="''${fix#resize }" || true ;;
              esac
              ;;
            "steps "*)
              count=''${step#steps }
              verb=resize-grow
              if [ "$count" -lt 0 ]; then
                verb=resize-shrink
                count=$((-count))
              fi
              for ((i = 0; i < count; i++)); do
                run window "$verb" --orientation vertical || break
              done
              ;;
            "skip "*)
              note "''${step#skip }"
              ;;
          esac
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
              echo "bar: riftNoBarDisplays has \"$name\", but rift-displays.nix pins no UUID for it, so StableBar shows its bar there."
            elif [ -z "$current" ]; then
              echo "bar: riftNoBarDisplays has \"$name\", but nothing attached has that name (fine if it's unplugged)."
            elif [ "$current" != "$pinned" ]; then
              echo "bar: \"$name\" is attached as $current, but rift-displays.nix pins $pinned, so StableBar shows its bar there; paste the block above."
            else
              echo "bar: \"$name\" is attached; StableBar keeps its bar hidden there until the pointer pauses at its top edge (riftNoBarDisplays in flake.nix)."
            fi
          done
          for name in "''${rule_displays[@]}"; do
            if ! attached "$name"; then
              echo "rules: rift.toml workspace_rules mention \"$name\", which matches no attached display (exact, case-sensitive)."
            fi
          done
        '';
      };

      # Stops Rift's daemon, StableBar, and JankyBorders, and waits for them.
      # Deliberately not `killall rift`: the daemon's crash-recovery helper
      # (`rift --recover-windows PID`, same process name) has to outlive it,
      # because it's what moves windows parked on hidden workspaces back on
      # screen once the daemon is gone.
      #
      # StableBar first gets `--config <this build's config> --quit`, the
      # same quit its menu does.  That only reaches a bar running that exact
      # file (its control endpoint is named after the resolved config path),
      # so a bar started from an earlier build, plus each bar's
      # crash-relaunch helper (`StableBar --relaunch-after-crash`, same
      # process name), then gets SIGTERM.  StableBar treats SIGTERM as
      # quitting on purpose: its handler tells the helper not to reopen it.
      # Only a crash or SIGKILL gets a bar reopened.  See
      # Sources/StableBar/App/{RuntimeControl,CrashRelaunch}.swift at v0.23.0.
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

          if /usr/bin/pgrep -qx StableBar; then
            say "pwrift-stop: stopping StableBar"
            stablebar="''${PWRIFT_APP_DIR:-$HOME/Applications}/StableBar.app/Contents/MacOS/StableBar"
            # Exit 3 means no bar runs this config; it answers before it exits.
            if [ -x "$stablebar" ] && "$stablebar" --config ${stablebarConfigFile} --quit >/dev/null 2>&1; then
              for ((i = 0; i < 30; i++)); do
                /usr/bin/pgrep -qx StableBar || break
                /bin/sleep 0.1
              done
            fi
          fi
          /usr/bin/killall -q StableBar borders || true

          # Let go of Rift's Mach service name and StableBar's control
          # endpoint before anything new starts.
          for ((i = 0; i < 50; i++)); do
            if [ -z "$(rift_daemon_pids)" ] && ! /usr/bin/pgrep -qx StableBar && ! /usr/bin/pgrep -qx borders; then
              exit 0
            fi
            /bin/sleep 0.1
          done
          echo "pwrift-stop: still running after 5s: rift" "$(rift_daemon_pids)" "StableBar" "$(/usr/bin/pgrep -x StableBar || true)" >&2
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
          ["# @RIFT_PER_DISPLAY_GAPS@" "PWRIFTDETACHBIN" "PWRIFTCYCLEBIN" "PWRIFTJOINBIN" "PWRIFTBARBIN" "BORDERSBIN"]
          [riftPerDisplayGaps "${pwrift-detach}/bin/pwrift-detach" "${pwrift-workspace-cycle}/bin/pwrift-workspace-cycle" "${pwrift-join}/bin/pwrift-join" "${pwrift-bar}/bin/pwrift-bar" "${pkgs.jankyborders}/bin/borders"]
          (lib.readFile ./rift.toml);
        derivationArgs.nativeBuildInputs = [(pkgs.python3.withPackages (ps: [ps.jsonschema]))];
        checkPhase = ''
          python3 -I ${./scripts/validate-rift-config.py} \
            --schema ${inputs.rift-docs}/public/schema/rift-config.schema.json \
            "$target"
        '';
      };

      # ---------------------------------------------------------------------
      # StableBar

      # What `$schema` has to say for StableBar to count the file as written
      # for this release (Seb-GRAF is the repo's old owner, still the prefix
      # its code matches; Configuration/ConfigurationLoader.swift).  Pinned
      # that way, its startup migrations, which would rewrite the file and
      # install a theme package beside it, leave this read-only store file
      # alone.  The pin follows the packaged version, so they always match.
      stablebarSchemaUrl = "https://raw.githubusercontent.com/Seb-GRAF/StableBar/v${pkgs.stablebar.version}/stablebar.schema.json";

      # colors.lua from the SketchyBar setup on branch main.
      palette = {
        black = "#181819";
        white = "#e2e2e3";
        red = "#fc5d7c";
        green = "#9ed072";
        blue = "#76cce0";
        yellow = "#e7c664";
        orange = "#f39660";
        grey = "#7f8490";
        barBackground = "#2c2e3433";
        bg1 = "#363944";
        bg2 = "#414550";
        popupBackground = "#2c2e34c0";
      };

      # Where the weather widget reports for, as wttr.in takes a place: a city
      # with its state or country ("Portland,OR", "Paris,France"), an airport
      # code ("SFO"), or a ZIP code.  Pinned so wttr.in doesn't guess from the
      # Mac's IP address.
      weatherLocation = "Boulder,CO";
      # wttr.in reads `+` as a space in the place; commas stay as they are,
      # and other ASCII outside A-Z, a-z, 0-9 and -._~ is percent-encoded.
      # Non-ASCII letters pass through as UTF-8.
      wttrPlace = location:
        lib.concatMapStringsSep "+" (word: lib.replaceStrings ["%2C"] [","] (lib.strings.escapeURL word))
        (lib.splitString " " location);
      weatherUrl = "https://wttr.in/${wttrPlace weatherLocation}?format=j1";

      # Script widget: current weather at weatherLocation from wttr.in.
      # Prints the JSON StableBar reads from a script (`text` is required).
      # Offline, or on anything it can't read, it prints a hidden widget and
      # exits 0: StableBar shows an error badge for a failing script, even over
      # `hidden`.  Units follow System Settings > General > Language & Region >
      # Temperature.  PWRIFT_WEATHER_URL and PWRIFT_WEATHER_UNIT are for tests.
      pwrift-bar-weather = pkgs.writeShellApplication {
        name = "pwrift-bar-weather";
        runtimeInputs = [pkgs.curl pkgs.jq];
        text = ''
          hidden() {
            printf '{"text":"","hidden":true}\n'
            exit 0
          }

          unit=''${PWRIFT_WEATHER_UNIT:-}
          if [ -z "$unit" ]; then
            case "$(/usr/bin/defaults read -g AppleTemperatureUnit 2>/dev/null || true)" in
              Fahrenheit) unit=F ;;
              *) unit=C ;;
            esac
          fi
          case "$unit" in
            F) speed=Miles speed_unit=mph ;;
            *) unit=C speed=Kmph speed_unit=km/h ;;
          esac

          body=$(curl -fsS --max-time 10 "''${PWRIFT_WEATHER_URL:-${weatherUrl}}" 2>/dev/null) || hidden
          jq -ce --arg unit "$unit" --arg speed "$speed" --arg speed_unit "$speed_unit" '
            # wttr.in (WorldWeatherOnline) condition codes to SF Symbols.
            def symbol:
              (tonumber? // 0) as $code
              | if $code == 113 then "sun.max"
                elif $code == 116 then "cloud.sun"
                elif $code == 119 or $code == 122 then "cloud"
                elif [143, 248, 260] | index($code) then "cloud.fog"
                elif $code == 200 or ($code >= 386 and $code <= 395) then "cloud.bolt.rain"
                elif $code == 227 or $code == 230 then "wind.snow"
                elif [179, 182, 185, 281, 284, 311, 314, 317, 350, 362, 365, 374, 377] | index($code) then "cloud.sleet"
                elif [323, 326, 329, 332, 335, 338, 368, 371] | index($code) then "cloud.snow"
                elif [176, 263, 266, 293, 296, 353] | index($code) then "cloud.drizzle"
                elif [299, 302, 305, 308, 356, 359] | index($code) then "cloud.rain"
                else "thermometer.medium"
                end;
            def str: if . == null then "" else tostring end;
            .current_condition[0] as $now
            | .weather[0] as $today
            | ($now["temp_" + $unit] | str) as $temp
            | if ($temp | test("^-?[0-9]+$") | not) then error("no temperature") else . end
            | ($now.weatherDesc[0].value | str) as $condition
            | {
                text: "\($temp)°\($unit)",
                icon: ($now.weatherCode | symbol),
                tooltip: $condition,
                fields: {
                  place: (.nearest_area[0].areaName[0].value | str),
                  condition: $condition
                },
                lists: {
                  details: [
                    {label: "Feels like", value: "\($now["FeelsLike" + $unit] | str)°\($unit)"},
                    {label: "Humidity", value: "\($now.humidity | str)%"},
                    {label: "Wind", value: "\($now["windspeed" + $speed] | str) \($speed_unit) \($now.winddir16Point | str)"},
                    {label: "High", value: "\($today["maxtemp" + $unit] | str)°\($unit)"},
                    {label: "Low", value: "\($today["mintemp" + $unit] | str)°\($unit)"}
                  ]
                }
              }
          ' <<<"$body" 2>/dev/null || hidden
        '';
      };

      # Programs whose Rex status records count as coding agents, by the
      # name they report (a record's effective_app).  Rex itself ships
      # integrations for these (agentharness/known in the rex binary);
      # Claude Code reports itself as claude-code.  A record in any other
      # program counts too while it's blocked, i.e. waiting for you.
      rexAgentApps = [
        "claude-code"
        "codex"
        "opencode"
        "gemini"
        "gemini-cli"
        "copilot"
        "crush"
        "pi"
        "vibe"
        "antigravity"
        "amp"
        "cursor-agent"
        "aider"
        "goose"
      ];

      # Script widget: the coding agents running in Rex terminals, from the
      # status records Rex keeps for each terminal (block method
      # program_status), so no agent hooks or other trackers are needed.
      # One row per terminal, from its most urgent record (blocked, error,
      # working, done, idle; the newest of equals).  A record only counts
      # while its process is still the terminal's foreground program or one
      # of that program's parents: Rex drops a record itself when the program
      # leaves the foreground or about 2 s after it exits, and this covers
      # those 2 s.  On the bar:
      # - hidden with no agent panes, and when rex isn't on the login PATH or
      #   its server isn't running (never started: --autostart=false);
      # - "🤖 W" working, " ⚠B" when B wait for you, " ✗E" when E failed;
      #   orange while any wait, else red while any failed, else green while
      #   any work, else grey (all done or idle);
      # - a red background for one refresh when agents start waiting (the
      #   0 -> >0 edge); the previous count lives in a file under TMPDIR.
      # The popup lists up to 12 panes, those waiting or failed first, then
      # the oldest update first.  Clicking a row runs `--jump` for it;
      # right-clicking the bar item jumps to the first row.
      #
      # --jump SESSION WINDOW BLOCK: `rex focus` makes the pane the focused
      # one in its tab and the tab the active one in its session (server
      # side); the Rex app on this Mac is then asked to show that session and
      # tab (client action session.select, which needs Remote Control turned
      # on in Rex; if Rex refuses, the popup says so until a later jump
      # works); then, if all of Rex's windows sit on one Rift workspace that
      # isn't showing, Rift switches to it; and last, Rex comes to the front.
      #
      # Each scan starts no rex call after 3 s, and each of its calls gives
      # up after 1 s, so it ends inside the widget's 5 s timeout.  PWRIFT_REX,
      # PWRIFT_RIFT_CLI, PWRIFT_OPEN, PWRIFT_AGENTS_STATE, and PWRIFT_NOW are
      # for tests.
      pwrift-bar-agents = pkgs.writeShellApplication {
        name = "pwrift-bar-agents";
        runtimeInputs = [pkgs.jq];
        text = ''
          usage() {
            echo "usage: pwrift-bar-agents [--jump SESSION WINDOW BLOCK | --jump-first]" >&2
            exit 2
          }

          self=$0
          rex_bin=''${PWRIFT_REX:-$(command -v rex || true)}
          rift_cli=''${PWRIFT_RIFT_CLI:-${pkgs.rift}/bin/rift-cli}
          open_bin=''${PWRIFT_OPEN:-/usr/bin/open}
          state=''${PWRIFT_AGENTS_STATE:-''${TMPDIR:-/tmp}/pwrift-bar-agents.blocked}
          hint_file=$state.hint
          remote_control_hint="Turn on Remote Control in Rex's settings so a click also switches Rex to that session."

          # Never start a stopped server, and give up on a stuck one quickly.
          rexc() {
            "$rex_bin" --autostart=false --timeout 2s --color never "$@"
          }
          # The scan's calls, which normally take a few tens of milliseconds.
          rexq() {
            "$rex_bin" --autostart=false --timeout 1s --color never "$@"
          }

          hidden() {
            printf '{"text":"","hidden":true}\n'
            exit 0
          }

          now_ms() {
            local us=''${EPOCHREALTIME//[.,]/}
            echo $((us / 1000))
          }

          # The name of the git work tree holding directory $1, else of $1.
          project_of() {
            local dir=$1 d=$1
            if [ -z "$dir" ]; then
              return 0
            fi
            if [ "$dir" = "''${HOME:-}" ]; then
              printf '~'
              return 0
            fi
            while [ -n "$d" ] && [ "$d" != / ]; do
              if [ -e "$d/.git" ]; then
                printf '%s' "''${d##*/}"
                return 0
              fi
              d=''${d%/*}
            done
            printf '%s' "''${dir##*/}"
          }

          # One JSON object per terminal block with status records.  Starts
          # no call after 3 s, so with 1 s per call it ends within about 4 s.
          scan() {
            local deadline sessions s view b w status process title cwd
            local -a session_ids
            deadline=$(($(now_ms) + 3000))
            over() { [ "$(now_ms)" -gt "$deadline" ]; }
            sessions=$(rexq ls --json 2>/dev/null) || return 1
            mapfile -t session_ids < <(jq -r '.sessions[]?.session_id // empty' <<<"$sessions" 2>/dev/null)
            for s in "''${session_ids[@]}"; do
              over && return 0
              view=$(rexq api call -s "$s" session.view 2>/dev/null) || continue
              while IFS=$'\t' read -r b w; do
                over && return 0
                status=$(rexq block call -s "$s" -b "$b" program_status 2>/dev/null) || continue
                jq -e '(.records // []) | length > 0' <<<"$status" >/dev/null 2>&1 || continue
                over && return 0
                process=$(rexq block call -s "$s" -b "$b" process 2>/dev/null) || process=null
                over && return 0
                title=$(rexq block call -s "$s" -b "$b" title 2>/dev/null) || title=null
                cwd=$(jq -r '.foreground.cwd? // empty' <<<"$process" 2>/dev/null) || cwd=""
                jq -cn --arg session "$s" --arg window "$w" --arg block "$b" \
                  --arg project "$(project_of "$cwd")" \
                  --argjson view "$view" --argjson status "$status" \
                  --argjson process "$process" --argjson title "$title" '
                  {
                    session: $session, window: $window, block: $block, project: $project,
                    session_label: ($view.label // ""),
                    window_label: (first($view.windows[]? | select(.window_id == $window) | .label) // ""),
                    title: ($title.title? // ""),
                    records: ($status.records // []),
                    process: $process
                  }' 2>/dev/null || true
              done < <(jq -r '
                .windows[]? as $w
                | $w.layers[]?.blocks[]?
                | select(.creator_name == "com.superlogical.terminal")
                | [.block_id, $w.window_id] | @tsv' <<<"$view" 2>/dev/null)
            done
          }

          # The scan's blocks to agent rows, attention first, then oldest.
          agents() {
            jq -sc --argjson now "''${PWRIFT_NOW:-$(/bin/date +%s)}" \
              --argjson apps ${lib.escapeShellArg (builtins.toJSON rexAgentApps)} '
              # RFC 3339 with fractional seconds and an offset, to epoch seconds.
              def epoch:
                (capture("^(?<t>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(\\.[0-9]+)?(?<z>Z|[+-][0-9]{2}:[0-9]{2})$")? // null) as $m
                | if $m == null then null
                  else ($m.t + "Z" | fromdateiso8601)
                    - (if $m.z == "Z" then 0
                       else (if $m.z[0:1] == "-" then -1 else 1 end)
                         * (($m.z[1:3] | tonumber) * 3600 + ($m.z[4:6] | tonumber) * 60)
                       end)
                  end;
              def str: if . == null then "" else tostring end;
              def clean: str | gsub("[\t\n\r]"; " ");
              # Rex: treat a state you do not know as idle.
              def known: if IN("idle", "working", "done", "blocked", "error") then . else "idle" end;
              def rank: {blocked: 0, error: 1, working: 2, done: 3, idle: 4}[.];
              def id($kind): type == "string" and test("^" + $kind + ":[0-9A-Za-z-]+$");
              [
                .[]
                | . as $b
                | ($b.process.foreground? // null) as $fg
                | select($fg != null and ($fg.pid? | type) == "number")
                | ([$fg.pid] + [$b.process.ancestors[]?.pid]) as $chain
                | [
                    $b.records[]?
                    | .state = (.state | str | known)
                    | select(.owner.pid? as $p | any($chain[]; . == $p))
                    | select((.effective_app // .app // "") as $a | any($apps[]; . == $a) or .state == "blocked")
                    | .epoch = ((.updated_at | str | epoch) // $now)
                  ]
                | select(length > 0)
                | (sort_by([(.state | rank), -.epoch]) | first) as $r
                | select(($b.session | id("session")) and ($b.window | id("window")) and ($b.block | id("block")))
                | (($b.window_label | str | test("^Window [0-9a-f]{8}$")) and ($b.title | str) != "") as $untitled
                | {
                    session: $b.session,
                    window: $b.window,
                    block: $b.block,
                    state: $r.state,
                    epoch: $r.epoch,
                    where: (($b.session_label | clean) + " › " + (if $untitled then $b.title else $b.window_label end | clean)),
                    project: ($b.project | clean),
                    doing: (
                      if $r.state == "blocked" then
                        ({permission: "needs permission", question: "has a question", auth: "needs a password"}[$r.kind | str] // "waiting for you")
                      elif ($r.msg | str) != "" then $r.msg
                      elif ($r.title | str) != "" then $r.title
                      else $r.state
                      end | clean)
                  }
              ]
              | sort_by([(.state | IN("blocked", "error") | not), .epoch])'
          }

          jump() {
            local session=$1 window=$2 block=$3 client out ws
            if ! [[ $session =~ ^session:[0-9A-Za-z-]+$ && $window =~ ^window:[0-9A-Za-z-]+$ && $block =~ ^block:[0-9A-Za-z-]+$ ]]; then
              echo "pwrift-bar-agents: not Rex session, window, and block IDs: $*" >&2
              exit 2
            fi
            if [ -z "$rex_bin" ]; then
              echo "pwrift-bar-agents: rex isn't on PATH" >&2
              exit 0
            fi
            if ! rexc focus -s "$session" "$block" >/dev/null 2>&1; then
              echo "pwrift-bar-agents: rex couldn't focus $block" >&2
            fi
            # The Rex app on this Mac: the newest app connected over the local socket.
            client=$(rexc client ls --json 2>/dev/null | jq -r '
              [.clients[]? | select(.info.kind? == "app" and .info.platform? == "macos" and .principal.transport? == "unix")]
              | last | .client_id? // empty' 2>/dev/null) || client=""
            if [ -n "$client" ]; then
              if out=$("$rex_bin" --autostart=false --timeout 3s --color never -C "$client" \
                'do' session.select "session_id=$session" "window_id=$window" 2>&1); then
                /bin/rm -f "$hint_file"
              else
                case "$out" in
                  *refused* | *[Rr]emote\ [Cc]ontrol*)
                    printf '%s\n' "$remote_control_hint" >"$hint_file" 2>/dev/null || true
                    ;;
                esac
                echo "pwrift-bar-agents: Rex didn't switch to $session: $out" >&2
              fi
            fi
            # All of Rex's windows on one Rift workspace that isn't showing:
            # switch to it.  (Rift's auto_switch_workspace_on_activation would
            # too, but skips it in a few cases; with Rex windows on several
            # workspaces, that is what decides.)
            ws=$("$rift_cli" query workspaces 2>/dev/null | jq -r '
              [.[]? | select(any(.windows[]?; .bundle_id? == "com.superlogical.rex"))]
              | if length == 1 and (.[0].is_active | not) then .[0].index | tostring else empty end' 2>/dev/null) || ws=""
            if [ -n "$ws" ]; then
              "$rift_cli" execute workspace switch "$ws" >/dev/null 2>&1 || true
            fi
            "$open_bin" -b com.superlogical.rex >/dev/null 2>&1 || echo "pwrift-bar-agents: couldn't bring Rex to the front" >&2
            exit 0
          }

          case "$#:''${1:-}" in
            0:) ;;
            4:--jump) jump "$2" "$3" "$4" ;;
            1:--jump-first)
              if [ -z "$rex_bin" ]; then
                exit 0
              fi
              scanned=$(scan) || exit 0
              first=$(agents <<<"$scanned" | jq -r 'first // empty | [.session, .window, .block] | @tsv' 2>/dev/null) || first=""
              if [ -z "$first" ]; then
                exit 0
              fi
              IFS=$'\t' read -r session window block <<<"$first"
              jump "$session" "$window" "$block"
              ;;
            *) usage ;;
          esac

          if [ -z "$rex_bin" ]; then
            hidden
          fi
          scanned=$(scan) || hidden
          rows=$(agents <<<"$scanned" 2>/dev/null) || hidden

          blocked=$(jq '[.[] | select(.state == "blocked")] | length' <<<"$rows") || hidden
          previous=$(/bin/cat "$state" 2>/dev/null || true)
          printf '%s\n' "$blocked" >"$state" 2>/dev/null || true
          flash=false
          if [ "''${previous:-0}" = 0 ] && [ "$blocked" -gt 0 ]; then
            flash=true
          fi
          hint=$(/bin/cat "$hint_file" 2>/dev/null || true)

          jq -ce \
            --argjson now "''${PWRIFT_NOW:-$(/bin/date +%s)}" \
            --argjson flash "$flash" \
            --arg self "$self" --arg hint "$hint" \
            --arg green ${lib.escapeShellArg palette.green} --arg orange ${lib.escapeShellArg palette.orange} \
            --arg grey ${lib.escapeShellArg palette.grey} --arg red ${lib.escapeShellArg palette.red} '
            def count($s): map(select(.state == $s)) | length;
            def trunc($n): if length > $n then .[0:$n - 1] + "…" else . end;
            def age:
              ([$now - ., 0] | max) as $d
              | if $d < 60 then "\($d | floor)s"
                elif $d < 3600 then "\(($d / 60) | floor)m"
                else "\(($d / 3600) | floor)h\((($d % 3600) / 60) | floor)m"
                end;
            count("working") as $working
            | count("blocked") as $blocked
            | count("error") as $error
            | (count("done") + count("idle")) as $idle
            | if length == 0 then {text: "", hidden: true}
              else
                {
                  text: ("🤖 \($working)"
                    + (if $blocked > 0 then " ⚠\($blocked)" else "" end)
                    + (if $error > 0 then " ✗\($error)" else "" end)),
                  color: (if $blocked > 0 then $orange elif $error > 0 then $red elif $working > 0 then $green else $grey end),
                  tooltip: ([
                    "\($working) working",
                    (if $blocked > 0 then "\($blocked) waiting for you" else empty end),
                    (if $error > 0 then "\($error) failed" else empty end),
                    (if $idle > 0 then "\($idle) idle" else empty end)
                  ] | join(", ")),
                  fields: {hint: $hint},
                  lists: {
                    sessions: [
                      .[:12][]
                      | ({blocked: "attention", error: "error", working: "running"}[.state] // "idle") as $kind
                      | {
                          dot: ({attention: "🟠", error: "🔴", running: "🟢", idle: "⚪"}[$kind]),
                          kind: $kind,
                          where: (.where | trunc(30)),
                          project: (.project | trunc(16)),
                          doing: (.doing | trunc(44)),
                          age: (.epoch | age),
                          jump: ([$self, "--jump", .session, .window, .block] | map(@sh) | join(" "))
                        }
                    ]
                  },
                  styles: {
                    attention: {foreground: $orange},
                    error: {foreground: $red},
                    running: {foreground: $green},
                    idle: {foreground: $grey}
                  }
                }
                + (if $flash then {style: {background: $red}} else {} end)
              end
          ' <<<"$rows" 2>/dev/null || hidden
        '';
      };

      # The bar.  Read left to right: workspaces and the front app on the
      # left; on the right the agent counter, weather, volume, CPU, Wi-Fi,
      # battery, and the clock at the far right.  Without a `theme`, StableBar
      # draws its fallback (Classic's floating tiles) from the tokens below,
      # which carry colors.lua's palette, so it looks close to the SketchyBar
      # bar it replaces.
      stablebarSettings = {
        "$schema" = stablebarSchemaUrl;
        workspaceSource = "rift";
        bar = {
          # Rift's gaps assume a 40 pt bar (rift.toml: global outer top 46,
          # built-in display 6, RODE_RCV 0).
          height = 40;
          position = "top";
          offset = 0;
          # The macOS menu bar auto-hides and stays reachable at the top edge
          # (app menus live there); StableBar takes its place without hiding
          # or changing it.
          belowMenuBar = false;
          hideMenuBar = false;
          menuBarRevealDelay = 0;
          # Rift's gaps keep windows clear of the bar; StableBar moving
          # windows too would fight Rift.
          keepWindowsClear = false;
          keepNotificationsClear = false;
          # riftNoBarDisplays: invisible and click-through there until the
          # pointer pauses at that display's top edge.
          revealOnHover =
            if riftNoBarDisplayUuids == []
            then []
            else {displays = riftNoBarDisplayUuids;};
          background = palette.barBackground;
        };
        tokens = {
          surface = palette.bg1;
          surfaceRaised = palette.bg2;
          text = palette.white;
          textMuted = palette.grey;
          accent = palette.blue;
          warning = palette.orange;
          critical = palette.red;
        };
        defaults = {
          fontWeight = "semibold";
          fontSize = 13;
          cornerRadius = 9;
          borderColor = palette.bg2;
          borderWidth = 2;
          # Data states the CPU widget's rules set (cpu.lua's thresholds).
          states = {
            busy.foreground = palette.yellow;
            warning.foreground = palette.orange;
            critical.foreground = palette.red;
          };
        };
        popupDefaults = {
          background = palette.popupBackground;
          borderColor = palette.grey;
          borderWidth = 2;
          cornerRadius = 9;
        };
        widgets = [
          {
            id = "workspaces";
            type = "workspaces";
            position = "left";
            # rifts.lua drew the focused workspace in red.
            style = {
              accent = palette.red;
              accentText = palette.black;
            };
            overflow = "never";
          }
          {
            id = "front-app";
            type = "activeApp";
            position = "left";
            # front_app.lua showed it only on the focused display.
            display = "active";
            style = {
              fontWeight = "bold";
              fontSize = 12;
              maxWidth = 260;
            };
          }
          {
            # Coding agents in Rex terminals; see pwrift-bar-agents.
            id = "agents";
            type = "script";
            position = "right";
            command = "${pwrift-bar-agents}/bin/pwrift-bar-agents";
            interval = 3;
            timeout = 5;
            # Right-click: straight to the pane that most needs you.
            actions.rightClick = "${pwrift-bar-agents}/bin/pwrift-bar-agents --jump-first";
            popup = let
              columns = [
                {
                  field = "where";
                  title = "SESSION › TAB";
                  width = 200;
                }
                {
                  field = "project";
                  title = "PROJECT";
                  width = 120;
                }
                {
                  field = "doing";
                  title = "DOING";
                  width = 280;
                }
                {
                  field = "age";
                  title = "AGE";
                  width = 52;
                  alignment = "trailing";
                }
              ];
              aligned = column: lib.optionalAttrs (column ? alignment) {inherit (column) alignment;};
              dotWidth = 22;
              spacing = 4;
              paddingHorizontal = 12;
              borderWidth = 2;
            in {
              # Refresh the rows each time the popup opens: any popup action
              # reruns the widget's command.
              onOpen = "true";
              # Grow leftward from the robot so the wide table stays on screen.
              alignment = "trailing";
              style = {
                inherit paddingHorizontal spacing;
                paddingVertical = 10;
                # Popups are 360 pt wide unless told otherwise, and StableBar
                # clips a wider row on both sides, so size the popup to the
                # table: the dot, every column, the gaps between them (spacing
                # applies at every level), the padding, and the border.
                width =
                  dotWidth
                  + lib.foldl' (sum: column: sum + column.width) 0 columns
                  + spacing * builtins.length columns
                  + 2 * (paddingHorizontal + borderWidth);
              };
              layout = {
                type = "column";
                children = [
                  {
                    # Set after Rex refused to switch sessions (Remote Control
                    # off); gone once a jump gets through.
                    type = "field";
                    field = "hint";
                    hideWhenEmpty = "hint";
                    style = {
                      foreground = palette.orange;
                      fontSize = 11;
                    };
                  }
                  {
                    type = "row";
                    children =
                      [
                        {
                          type = "text";
                          text = " ";
                          style.width = dotWidth;
                        }
                      ]
                      ++ map (column:
                        {
                          type = "text";
                          text = column.title;
                          style = {
                            inherit (column) width;
                            foreground = palette.grey;
                            fontWeight = "bold";
                            fontSize = 11;
                          };
                        }
                        // aligned column)
                      columns;
                  }
                  {
                    type = "list";
                    source = "sessions";
                    row = {
                      type = "row";
                      # The row's own `pwrift-bar-agents --jump ...` command.
                      onClickField = "jump";
                      children =
                        [
                          {
                            type = "field";
                            field = "dot";
                            style.width = dotWidth;
                          }
                        ]
                        ++ map (column:
                          {
                            type = "field";
                            inherit (column) field;
                            styleField = "kind";
                            style.width = column.width;
                          }
                          // aligned column)
                        columns;
                    };
                  }
                ];
              };
            };
          }
          {
            id = "weather";
            type = "script";
            position = "right";
            command = "${pwrift-bar-weather}/bin/pwrift-bar-weather";
            interval = 1800;
            timeout = 15;
            popup = {
              style = {
                width = 260;
                paddingHorizontal = 18;
                paddingVertical = 16;
                spacing = 8;
              };
              layout = {
                type = "column";
                children = [
                  {
                    type = "field";
                    field = "place";
                    style = {
                      fontWeight = "bold";
                      fontSize = 15;
                    };
                  }
                  {
                    type = "field";
                    field = "condition";
                    style.foreground = palette.grey;
                  }
                  {type = "divider";}
                  {
                    type = "list";
                    source = "details";
                    row = {
                      type = "row";
                      children = [
                        {
                          type = "field";
                          field = "label";
                          style.foreground = palette.grey;
                        }
                        {
                          type = "field";
                          field = "value";
                          alignment = "trailing";
                        }
                      ];
                    };
                  }
                ];
              };
            };
          }
          (let
            # The output device can't have its volume set in software (an
            # HDMI or USB device without a volume control), or there's no
            # output device: the audio provider's fields.volumeAvailable is
            # then "false" (DataSources/AudioMonitor.swift at v0.23.0).
            fixedVolume = {
              field = "volumeAvailable";
              equals = "false";
            };
          in {
            # Only an icon, no percentage or device name.  The provider's own
            # icon already shows the level (speaker, then 1 to 3 waves, a wave
            # a third) and speaker.slash while muted; a speaker with an x
            # stands in for the two waves it shows when the volume can't be
            # set.  Fixed width, so the widgets beside it don't shift as the
            # waves change.  Click for the details: the slider and the output
            # devices.  A custom layout has no hover slider.
            id = "volume";
            type = "audio";
            position = "right";
            details = true;
            layout = {
              type = "row";
              style.width = 22;
              children = [
                {
                  type = "symbol";
                  source = "icon";
                  hideWhen = fixedVolume;
                }
                {
                  type = "row";
                  showWhen = fixedVolume;
                  style.spacing = 1;
                  children = [
                    {
                      type = "symbol";
                      name = "speaker";
                    }
                    {
                      type = "symbol";
                      name = "xmark";
                      style = {
                        fontSize = 8;
                        fontWeight = "bold";
                      };
                    }
                  ];
                }
              ];
            };
          })
          {
            # CPU only: icon and percentage, colored by cpu.lua's thresholds
            # (30/60/80%).  Rules match top-down, so the highest comes first.
            id = "cpu";
            type = "system";
            position = "right";
            open = "com.apple.ActivityMonitor";
            layout = {
              type = "row";
              children = [
                {
                  type = "symbol";
                  source = "icon";
                }
                {
                  type = "field";
                  field = "text";
                }
              ];
            };
            rules = [
              {
                when = {
                  value = "cpu";
                  above = 0.8;
                };
                state = "critical";
              }
              {
                when = {
                  value = "cpu";
                  above = 0.6;
                };
                state = "warning";
              }
              {
                when = {
                  value = "cpu";
                  above = 0.3;
                };
                state = "busy";
              }
            ];
          }
          {
            # The network's name needs Location access, which macOS asks
            # StableBar for once; without it the widget still shows the
            # signal.
            id = "wifi";
            type = "wifi";
            position = "right";
            details = true;
          }
          {
            # Battery with its percentage (battery.lua); details on click.
            id = "battery";
            type = "battery";
            position = "right";
            details = true;
            layout = {
              type = "row";
              children = [
                {type = "battery";}
                {
                  type = "field";
                  field = "text";
                }
              ];
            };
          }
          {
            # calendar.lua: "Tue. 23 Dec.  14:05", no seconds, opens
            # Fantastical.
            id = "clock";
            type = "clock";
            position = "right";
            format = "EEE. dd MMM.  HH:mm";
            open = "com.flexibits.fantastical2.mac";
          }
        ];
      };

      # The config StableBar runs with, passed by path with --config.  Built
      # pretty-printed (for reading the store file) and validated against the
      # pinned tag's JSON schema plus scripts/validate-stablebar-config.py:
      # StableBar refuses a whole configuration over one unknown property.
      stablebar-config =
        pkgs.runCommand "stablebar-config" {
          json = builtins.toJSON stablebarSettings;
          passAsFile = ["json"];
          nativeBuildInputs = [pkgs.jq (pkgs.python3.withPackages (ps: [ps.jsonschema]))];
        } ''
          mkdir -p $out/share/stablebar
          jq --sort-keys . "$jsonPath" >$out/share/stablebar/config.json
          python3 -I ${./scripts/validate-stablebar-config.py} \
            --schema ${pkgs.stablebar.schema} \
            --schema-url ${lib.escapeShellArg stablebarSchemaUrl} \
            $out/share/stablebar/config.json
        '';

      stablebarConfigFile = "${stablebar-config}/share/stablebar/config.json";

      # Starts StableBar from its copy in ~/Applications through
      # LaunchServices, so StableBar is its own responsible process for
      # permissions (Location for the Wi-Fi name, say), not Rift or a
      # terminal.  Does nothing while any StableBar runs: `open -a` on a
      # running StableBar opens its Settings window, and a second bar with
      # the same config quits at once.  Rift runs this from run_on_start and
      # service-mode R, with PWRIFT_APP_DIR and PWRIFT_LOG_DIR from pwrift.
      pwrift-bar = pkgs.writeShellApplication {
        name = "pwrift-bar";
        text = ''
          if /usr/bin/pgrep -qx StableBar; then
            exit 0
          fi
          app="''${PWRIFT_APP_DIR:-$HOME/Applications}/StableBar.app"
          log_dir="''${PWRIFT_LOG_DIR:-$HOME/Library/Logs/pwrift}"
          /bin/mkdir -p "$log_dir"
          exec /usr/bin/open -n -g -a "$app" \
            --stdout "$log_dir/stablebar.log" \
            --stderr "$log_dir/stablebar.err.log" \
            --args --config ${stablebarConfigFile}
        '';
      };

      rift-launcher = pkgs.writeShellApplication {
        name = "pwrift";
        text = ''
          # --sync-only: just install/refresh the apps below and exit.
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

          # Rift and StableBar run from byte-for-byte copies of their signed
          # bundles in ~/Applications (see pwrift-sync-app).  Done before the
          # Spaces check so the permissions can be granted before the logout
          # that check asks for.
          app_dir="''${PWRIFT_APP_DIR:-$HOME/Applications}"
          ${lib.concatMapStringsSep "\n" (app: "${pwrift-sync-app}/bin/pwrift-sync-app ${lib.escapeShellArgs [app.name app.store app.bundleId app.executable app.version]}") pwriftApps}
          app="$app_dir/Rift.app"
          echo "pwrift: Rift ${pkgs.rift.version} and StableBar ${pkgs.stablebar.version} run from $app_dir"
          echo "pwrift: grant Accessibility and System & App Protection Override to Rift.app there, not to a copy in /nix/store or to your terminal"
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

          # The home-manager module sets these StableBar preferences.  Without
          # it, say so rather than change them: setup would open full-screen
          # at launch (and can't save into the read-only config), and a pinned
          # copy that updates itself just gets put back by the next sync.
          stablebar_pref() {
            /usr/bin/defaults read org.stablebar.app "$1" 2>/dev/null || echo unset
          }
          if [ "$(stablebar_pref setupCompleted)" != 1 ] && [ "$(stablebar_pref setupSkipped)" != 1 ]; then
            echo "pwrift: StableBar will open its setup; skip it (the home-manager module marks it done), or run:" >&2
            echo "  defaults write org.stablebar.app setupCompleted -bool true" >&2
          fi
          if [ "$(stablebar_pref SUEnableAutomaticChecks)" != 0 ]; then
            echo "pwrift: StableBar's automatic update checks are on (the home-manager module turns them off), or run:" >&2
            echo "  defaults write org.stablebar.app SUEnableAutomaticChecks -bool false" >&2
          fi

          user="''${USER:-$(/usr/bin/id -un)}"
          log_dir="$HOME/Library/Logs/pwrift"
          /bin/mkdir -p "$log_dir"
          # Keep the previous session's logs (Rift's own, StableBar's, and
          # pwrift-detach's); drop the one before that.  Only these: a launchd
          # job's StandardOutPath in the same directory (pwrift.log,
          # hm-module.nix) is held open by launchd and must not be renamed.
          for log in "$log_dir/rift.log" "$log_dir/rift.err.log" "$log_dir/borders.log" "$log_dir/stablebar.log" "$log_dir/stablebar.err.log"; do
            if [ -e "$log" ]; then
              /bin/mv -f "$log" "$log.1"
            fi
          done

          # SketchyBar too, in case branch main's AeroSpace setup ran last.
          echo "pwrift: stopping AeroSpace, SketchyBar, StableBar, JankyBorders, and any running Rift..."
          /usr/bin/killall -q AeroSpace aerospace sketchybar || true
          ${pwrift-stop}/bin/pwrift-stop --quiet

          # AeroSpace's [exec.env-vars] PATH.  Rift passes its environment
          # to everything it runs, so hand this to it with open --env.
          rift_path="${riftBinPath}:/run/current-system/sw/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/Users/$user/.nix-profile/bin:/etc/profiles/per-user/$user/bin:/nix/var/nix/profiles/default/bin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:''${PATH:-}"

          echo "pwrift: launching Rift ${pkgs.rift.version} from $app"
          echo "pwrift: config ${rift-config}/share/rift.toml"
          echo "pwrift: StableBar config ${stablebarConfigFile}"
          echo "pwrift: Rift, StableBar, and JankyBorders log to $log_dir"

          # Through LaunchServices instead of exec, so Rift is its own
          # responsible process: macOS then checks Rift's permissions, not
          # those of the terminal (or whatever else) that started pwrift.
          # Rift isn't pwrift's child, so stop it explicitly on Ctrl-C,
          # terminal close, or launchd's SIGTERM.  --quiet because after a
          # hangup there's no terminal left to print to.  Rift starts
          # JankyBorders and StableBar itself (run_on_start) once its IPC is
          # up, and pwrift-stop stops them along with it.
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
            --env "PWRIFT_APP_DIR=$app_dir" \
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
          pkgs.jankyborders
          rift-launcher
          pwrift-sync-app
          pwrift-stop
          pwrift-detach
          pwrift-bar
          pwrift-bar-weather
          pwrift-bar-agents
          pwrift-workspace-cycle
          pwrift-join
          pwrift-displays
          rift-config
          stablebar-config
        ];
        # No wrapProgram and no Applications/: rewriting anything inside
        # Rift.app or StableBar.app breaks its signature and the permissions
        # tied to it.  pwrift sets PATH and --config instead.
      };
    in rec {
      packages.pwrift = pwriftpkg;
      packages.default = packages.pwrift;
      packages.rift = pkgs.rift;
      packages.stablebar = pkgs.stablebar;
      packages.rift-config = rift-config;
      packages.stablebar-config = stablebar-config;
      apps.pwrift = flake-utils.lib.mkApp {
        drv = packages.pwrift;
        name = "pwrift";
        exePath = "/bin/pwrift";
      };
      apps.default = apps.pwrift;
      # So `nix flake check` builds the generated configs (each validated in
      # its build) and every shellchecked script, not only evaluates them.
      checks = {
        inherit rift-config stablebar-config;
        pwrift = pwriftpkg;
        # How weatherLocation goes into the wttr.in URL.
        weather-place = let
          failures = lib.runTests {
            testCityState = {
              expr = wttrPlace "Portland,OR";
              expected = "Portland,OR";
            };
            testSpaces = {
              expr = wttrPlace "New York, NY";
              expected = "New+York,+NY";
            };
            testReserved = {
              expr = wttrPlace "A&B?c#d/e";
              expected = "A%26B%3Fc%23d%2Fe";
            };
            # escapeURL leaves non-ASCII letters as they are; curl sends
            # them as UTF-8.
            testUnicode = {
              expr = wttrPlace "Zürich";
              expected = "Zürich";
            };
          };
        in
          pkgs.runCommand "weather-place-tests" {}
          (lib.throwIf (failures != []) "wttrPlace: ${builtins.toJSON failures}" "touch $out");
      };
      devShells.default = pkgs.mkShell {
        buildInputs = [
          pkgs.jankyborders
          pkgs.jq
          rift-bins
          rift-launcher
          pwrift-sync-app
          pwrift-stop
          pwrift-detach
          pwrift-bar
          pwrift-bar-weather
          pwrift-bar-agents
          pwrift-workspace-cycle
          pwrift-join
          pwrift-displays
        ];
      };
    })
    // {
      # Runs pwrift as a launchd agent; see README "As a launchd agent".
      homeManagerModules = rec {
        pwrift = import ./hm-module.nix self;
        default = pwrift;
      };
    };
}
