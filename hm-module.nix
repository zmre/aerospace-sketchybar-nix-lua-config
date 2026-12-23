# home-manager module for the Rift trial (see README "Rift (trial)"): runs
# pwrift as a launchd agent.  Exported from flake.nix as
# homeManagerModules.pwrift, with `self` applied there.
#
# Deliberately doesn't put Rift.app in home.packages or anywhere else:
# pwrift's ~/Applications/Rift.app is the one copy that gets permissions, and
# a second bundle with the same identifier would confuse LaunchServices and
# TCC.  pwrift-full itself has no Applications/ directory.
#
# Safe to import on Linux (e.g. from a module shared with NixOS hosts) as long
# as it stays disabled there: nothing below is defined unless enabled, and the
# package default is only forced when it is.
self: {
  config,
  lib,
  pkgs,
  ...
} @ args: let
  cfg = config.services.pwrift;
  inherit (pkgs.stdenv.hostPlatform) isDarwin;
  logDir = "${config.home.homeDirectory}/Library/Logs/pwrift";

  # The AeroSpace agents this conflicts with.  Each launcher stops the other's
  # window manager, so two kept-alive agents would kill each other forever.
  # `osConfig` only exists when home-manager runs as a nix-darwin (or NixOS)
  # module, and is passed as a special arg, so read it from args rather than
  # naming it (a missing named arg throws instead of using its default).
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
    enable = lib.mkEnableOption "the Rift trial (Rift, SketchyBar, JankyBorders) as a launchd agent (macOS only)";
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
          assertion = isDarwin;
          message = "services.pwrift only works on macOS; enable it only where pkgs.stdenv.hostPlatform.isDarwin.";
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

    # Only on macOS, so enabling this on Linux fails on the assertion above
    # rather than on evaluating the darwin-only package.
    (lib.mkIf isDarwin {
      home.packages = [cfg.package];

      # Install or refresh ~/Applications/Rift.app before the agent is
      # (re)loaded, so it starts the current app, and create the log directory
      # because launchd opens StandardOutPath without creating directories.
      home.activation.pwriftSyncApp = lib.hm.dag.entryBetween ["setupLaunchAgents"] ["writeBoundary"] ''
        run /bin/mkdir -p ${lib.escapeShellArg logDir}
        run ${cfg.package}/bin/pwrift --sync-only
      '';

      launchd.agents.pwrift = {
        enable = true;
        config = {
          Label = "com.zmre.rift-sketchy";
          ProgramArguments = ["${cfg.package}/bin/pwrift" "--launchd"];
          RunAtLoad = true;
          # Restart after a crash, but not after pwrift's clean exit when
          # "Displays have separate Spaces" is still off (RunAtLoad brings it
          # back at the next login, when that setting takes effect).
          KeepAlive = {SuccessfulExit = false;};
          ProcessType = "Interactive";
          # pwrift's own messages.  Rift's output goes to rift.log and
          # rift.err.log in the same directory, which pwrift rotates.
          StandardOutPath = "${logDir}/pwrift.log";
          StandardErrorPath = "${logDir}/pwrift.err.log";
        };
      };
    })
  ]);
}
