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
      l = pkgs.lua5_5.withPackages (ps: with ps; [luafilesystem sbar sbar-config-libs promise-lua]);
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
          killall -q AeroSpace aerospace sketchybar borders || echo "No processes running"
          echo "launching..."
          ${pkgs.aerospace}/Applications/AeroSpace.app/Contents/MacOS/AeroSpace --config-path ${aerospace-config}/share/aerospace.toml
        '';
      };
    in rec {
      packages.pwaerospace = pwaerospacepkg;
      packages.default = packages.pwaerospace;
      apps.pwaerospace = flake-utils.lib.mkApp {
        drv = packages.pwaerospace;
        name = "pwaerospace";
        exePath = "/bin/pwaerospace";
      };
      apps.default = apps.pwaerospace;
      devShell = pkgs.mkShell {
        buildInputs = [l packages.pwaerospace pkgs.aerospace pkgs.jankyborders pkgs.sketchybar pkgs.nowplaying-cli];
      };
    });
}
