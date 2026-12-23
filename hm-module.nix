# home-manager module: runs pwrift (Rift, StableBar, JankyBorders) as a launchd
# agent.  Exported from flake.nix as homeManagerModules.pwrift, with `self`
# applied there.
#
# Deliberately doesn't put Rift.app or StableBar.app in home.packages or
# anywhere else: pwrift's copies in ~/Applications are the ones that get
# permissions, and a second bundle with the same identifier would confuse
# LaunchServices and TCC.  pwrift-full itself has no Applications/ directory.
#
# Safe to import on Linux or Intel Macs (e.g. from a module shared with NixOS
# hosts) as long as it stays disabled there: nothing below is defined unless
# enabled, and the package default is only forced when it is.  StableBar ships
# for Apple silicon only, so the flake only builds pwrift for aarch64-darwin.
self: {
  config,
  lib,
  pkgs,
  ...
} @ args: let
  cfg = config.services.pwrift;
  inherit (pkgs.stdenv.hostPlatform) isDarwin isAarch64;
  supported = isDarwin && isAarch64;
  logDir = "${config.home.homeDirectory}/Library/Logs/pwrift";

  # The AeroSpace agents this conflicts with (branch main's pwaerospace).  Each
  # launcher stops the other's window manager, so two kept-alive agents would
  # kill each other forever.  `osConfig` only exists when home-manager runs as
  # a nix-darwin (or NixOS) module, and is passed as a special arg, so read it
  # from args rather than naming it (a missing named arg throws instead of
  # using its default).
  osConfig = args.osConfig or null;
  # nix-darwin agents have no enable option: defined means installed.
  osAeroSpaceAgent = path:
    osConfig != null && lib.hasAttr "com.zmre.pwaerospace" (lib.attrByPath path {} osConfig);
  conflicts =
    lib.optional (osAeroSpaceAgent ["launchd" "agents"])
    ''launchd.agents."com.zmre.pwaerospace" (nix-darwin)''
    ++ lib.optional (osAeroSpaceAgent ["launchd" "user" "agents"])
    ''launchd.user.agents."com.zmre.pwaerospace" (nix-darwin)''
    ++ lib.optional (config.launchd.agents."com.zmre.aerospace-sketchy".enable or false)
    ''launchd.agents."com.zmre.aerospace-sketchy" (home-manager)'';
in {
  options.services.pwrift = {
    enable = lib.mkEnableOption "Rift, StableBar, and JankyBorders as a launchd agent (Apple silicon macOS only)";
    package = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.pwrift;
      defaultText = lib.literalExpression "<this flake>.packages.\${pkgs.stdenv.hostPlatform.system}.pwrift";
      description = "The pwrift-full package: the pwrift launcher, its helpers, and the CLIs.";
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      assertions = [
        {
          assertion = supported;
          message = "services.pwrift only works on Apple silicon macOS (StableBar ships arm64 only); enable it only where pkgs.stdenv.hostPlatform.isDarwin && pkgs.stdenv.hostPlatform.isAarch64.";
        }
        {
          assertion = conflicts == [];
          message = ''
            services.pwrift: remove or disable the AeroSpace agent first:
              ${lib.concatStringsSep "\n  " conflicts}
            pwaerospace and pwrift each stop the other's window manager, so with
            both agents kept alive they would restart and kill each other forever.
          '';
        }
      ];
    }

    # Only on Apple silicon macOS, so enabling this elsewhere fails on the
    # assertion above rather than on evaluating the darwin-only package.
    (lib.mkIf supported {
      # Also puts rift-cli on the login shell's PATH, where StableBar's Rift
      # workspace source looks for it.
      home.packages = [cfg.package];

      # Install or refresh ~/Applications/Rift.app and StableBar.app before the
      # agent is (re)loaded, so it starts the current apps, and create the log
      # directory because launchd opens StandardOutPath without creating
      # directories.
      home.activation.pwriftSyncApp = lib.hm.dag.entryBetween ["setupLaunchAgents"] ["writeBoundary"] ''
        run /bin/mkdir -p ${lib.escapeShellArg logDir}
        run ${cfg.package}/bin/pwrift --sync-only
      '';

      # StableBar's own preferences (domain org.stablebar.app; home-manager
      # writes just these keys with `defaults import`, leaving the rest).
      # Sources/StableBar at v0.23.0 for each:
      # - setupCompleted: setup otherwise opens full-screen at every launch
      #   until finished or skipped (Setup/SetupWindow.swift).  Its choices
      #   live in the generated config, and its Done can't save into the
      #   read-only store file anyway.  Nothing in setup touches system
      #   settings unless clicked (its Allow card can turn on the menu bar's
      #   auto-hide through System Events, and Done registers a login item).
      # - The copy in ~/Applications is a pinned store build that pwrift puts
      #   back whenever it differs, so it must not update itself.
      #   SUEnableAutomaticChecks off stops Sparkle's hourly checks and
      #   StableBar's own check every four minutes, which is gated on the same
      #   setting (App/AppUpdate.swift); with no check there's no download,
      #   install, or update tile on the bar.  SUAutomaticallyUpdate off in
      #   case checks get turned back on in Settings: an update is then
      #   offered, never installed silently.  updateTrack: no betas.
      # - notifyPackageUpdates off: the hourly Store index fetch for package
      #   updates (Packages/PackageLibrary.swift); this config uses none.
      targets.darwin.defaults."org.stablebar.app" = {
        setupCompleted = true;
        SUEnableAutomaticChecks = false;
        SUAutomaticallyUpdate = false;
        updateTrack = "stable";
        notifyPackageUpdates = false;
      };

      launchd.agents.pwrift = {
        enable = true;
        config = {
          # Kept from the SketchyBar days: renaming the label would leave the
          # old agent's launchd state behind and break `launchctl kickstart`
          # muscle memory.
          Label = "com.zmre.rift-sketchy";
          ProgramArguments = ["${cfg.package}/bin/pwrift" "--launchd"];
          RunAtLoad = true;
          # Restart after a crash, but not after pwrift's clean exit when
          # "Displays have separate Spaces" is still off (RunAtLoad brings it
          # back at the next login, when that setting takes effect).
          KeepAlive = {SuccessfulExit = false;};
          ProcessType = "Interactive";
          # pwrift's own messages.  Rift's and StableBar's output goes to
          # their own logs in the same directory, which pwrift rotates.
          StandardOutPath = "${logDir}/pwrift.log";
          StandardErrorPath = "${logDir}/pwrift.err.log";
        };
      };
    })
  ]);
}
