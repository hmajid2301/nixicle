{ inputs, ... }:
{
  flake-file.inputs.umbriel.url = "github:noctalia-dev/umbriel/v1.1.0";

  den.aspects.umbriel = {
    nixos = {
      imports = [ inputs.umbriel.nixosModules.default ];

      programs.umbriel.enable = true;
    };

    homeManager =
      {
        config,
        lib,
        pkgs,
        hostIsLaptop,
        ...
      }:
      let
        shell = config.nixicle.desktop.shell;
        toml = pkgs.formats.toml { };
        outputsPath = "${config.xdg.configHome}/umbriel/outputs.toml";
        initialOutputs = toml.generate "umbriel-initial-outputs.toml" {
          output = config.nixicle.desktop.umbriel.initialOutputs;
        };
        umbrielBin = "${config.programs.umbriel.package}/bin/umbriel";
        umbrielWs = pkgs.writeShellApplication {
          name = "umbriel-ws";
          runtimeInputs = [ pkgs.jq ];
          text = builtins.readFile ./_umbriel-ws.sh;
        };
        lidGuard = import ./_lid-guard.nix {
          inherit pkgs lib;
          outputsJsonCmd = "${umbrielBin} outputs --json";
          externalFilter = ''[.[] | select(.name != "eDP-1" and .enabled)] | length'';
          lockSuspendArgs = shell.lockSuspend.args;
        };
        lidClose = pkgs.writeShellScript "umbriel-lid-close" ''
          ${umbrielBin} msg output-disable eDP-1
          exec ${lidGuard}
        '';
      in
      {
        imports = [ inputs.umbriel.homeModules.default ];

        options.nixicle.desktop.umbriel.initialOutputs = lib.mkOption {
          type = toml.type;
          description = "Display settings used to seed Umbriel's writable outputs.toml.";
        };

        config.home.activation.seedUmbrielOutputs =
          lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ]
            ''
              if [[ ! -e ${lib.escapeShellArg outputsPath} && ! -L ${lib.escapeShellArg outputsPath} ]]; then
                run install -D -m 0600 ${initialOutputs} ${lib.escapeShellArg outputsPath}
              fi
            '';

        config.nixicle.desktop.umbriel.initialOutputs =
          lib.genAttrs
            [
              "eDP-1"
              "DP-1"
              "DP-2"
              "DP-3"
              "HDMI-A-1"
              "HDMI-A-2"
            ]
            (_: {
              workspaces = "global";
            })
          // {
            eDP-1 = {
              workspaces = "global";
              scale = config.nixicle.desktop.niri.internalDisplayScale or 1.0;
              position = [
                0
                0
              ];
            };
            DP-1 = {
              workspaces = "global";
              position = [
                1920
                0
              ];
            };
            DP-2 = {
              workspaces = "global";
              position = lib.mkDefault [
                5760
                0
              ];
            };
          };

        config.programs.umbriel = {
          enable = true;
          settings = {
            include.files = [ outputsPath ];
            general.autostart = lib.optional config.nixicle.desktop.shell.enable (
              lib.escapeShellArgs config.nixicle.desktop.shell.startup.args
            );
            events = lib.optionalAttrs (hostIsLaptop && shell.lockSuspend.args != null) {
              lid_close = "${lidClose}";
              lid_open = "${umbrielBin} msg output-enable eDP-1";
            };
            input = {
              keyboard = {
                layout = "gb";
                repeat_rate = 25;
                repeat_delay = 600;
                track_layout = "global";
              };
              touchpad = {
                tap = true;
                natural_scroll = true;
              };
              cursor.size = 24;
              focus = {
                follows_mouse = "sloppy";
                follows_mouse_max_scroll = 0.0;
              };
            };
            workspaces.back_and_forth = true;
            appearance = {
              prefer_no_csd = true;
              border_width = 3;
            };
            colors.border = with config.lib.stylix.colors.withHashtag; {
              focused = base07;
              unfocused = base03;
            };
            window_rule = [
              {
                match = {
                  app_id = "firefox$";
                  title = "Extension.*Bitwarden";
                };
                default_floating = true;
                default_floating_size_px = {
                  width = 450;
                  height = 650;
                };
              }
              {
                match = {
                  app_id = "^google-chrome$";
                  title = "[Pp]icture.in.[Pp]icture";
                };
                default_floating = true;
                default_floating_size_px = {
                  width = 480;
                  height = 270;
                };
                default_position = {
                  x = 32;
                  y = 32;
                  anchor = "bottom_right";
                };
              }
              {
                match.app_id = "^dev[.]noctalia[.]luciole-chooser$";
                default_floating = true;
                default_floating_size = {
                  width = 0.6;
                  height = 0.7;
                };
              }
            ];
            layout = {
              mode = "scrolling";
              gap = 8;
              extent_presets = [
                0.333
                0.5
                0.667
                1.0
              ];
              scrolling = {
                default_extent_fraction = 0.5;
                center_focused = "never";
              };
            };
            keybinds =
              let
                spawn = args: "spawn ${lib.escapeShellArgs args}";
                wsCmd =
                  cmd: n:
                  spawn [
                    (lib.getExe umbrielWs)
                    cmd
                    n
                  ];
                noctalia =
                  args:
                  spawn (
                    [
                      "noctalia"
                      "msg"
                    ]
                    ++ args
                  );
                locked = action: {
                  inherit action;
                  allow_when_locked = true;
                };
                once = action: {
                  inherit action;
                  repeat = false;
                };
                cooldown = action: {
                  inherit action;
                  cooldown_ms = 150;
                };
                workspaceBinds = lib.listToAttrs (
                  lib.concatMap (
                    n:
                    let
                      key = toString (lib.mod n 10);
                      ws = toString n;
                    in
                    [
                      (lib.nameValuePair "Mod+${key}" (wsCmd "goto" ws))
                      (lib.nameValuePair "Mod+Shift+${key}" (wsCmd "move" ws))
                      (lib.nameValuePair "Mod+Ctrl+Shift+${key}" (wsCmd "column" ws))
                    ]
                  ) (lib.range 1 10)
                );
              in
              workspaceBinds
              // {
                "Mod+Return" = once (spawn [
                  "ghostty"
                  "+new-window"
                ]);
                "Mod+B" = once (spawn [
                  "rofi"
                  "-show"
                  "drun"
                ]);
                "Mod+E" = once (spawn [ "luciole" ]);
                "Mod+Space" = once (noctalia [
                  "panel-toggle"
                  "launcher"
                ]);
                "Mod+S" = once (noctalia [
                  "panel-toggle"
                  "control-center"
                ]);
                "Mod+V" = once (noctalia [
                  "panel-toggle"
                  "clipboard"
                ]);
                "Mod+Comma" = once (noctalia [ "settings-toggle" ]);
                "Mod+Escape" = once (noctalia [
                  "session"
                  "lock"
                ]);
                "Mod+Shift+Escape" = once (noctalia [
                  "panel-toggle"
                  "session"
                ]);
                "Mod+Shift+E" = "session-quit";

                "Print" = once (noctalia [ "screenshot-region" ]);
                "Shift+Print" = once (noctalia [ "screenshot-fullscreen" ]);
                "Mod+Print" = once (noctalia [ "screenshot-window" ]);

                "XF86AudioRaiseVolume" = locked (noctalia [ "volume-up" ]);
                "XF86AudioLowerVolume" = locked (noctalia [ "volume-down" ]);
                "XF86AudioMute" = locked (noctalia [ "volume-mute" ]) // {
                  repeat = false;
                };
                "XF86MonBrightnessUp" = locked (noctalia [ "brightness-up" ]);
                "XF86MonBrightnessDown" = locked (noctalia [ "brightness-down" ]);

                "Mod+Q" = once "window-close";
                "Mod+F" = once "window-toggle-fullscreen";
                "Mod+M" = once "window-toggle-maximize";
                "Mod+T" = once "window-toggle-floating";
                "Mod+W" = once "column-toggle-tabbed";
                "Mod+C" = "column-center";
                "Mod+O" = once "overview-toggle";
                "Mod+MouseMiddle" = "overview-toggle";

                "Mod+R" = "window-cycle-primary-extent";
                "Mod+Shift+R" = "window-cycle-primary-extent-back";
                "Mod+Minus" = "window-modify-primary-extent -0.1";
                "Mod+Equal" = "window-modify-primary-extent +0.1";
                "Mod+Shift+Minus" = "window-modify-secondary-extent -0.1";
                "Mod+Shift+Equal" = "window-modify-secondary-extent +0.1";

                "Mod+H" = "window-focus-or-output-left";
                "Mod+J" = wsCmd "down" "";
                "Mod+K" = wsCmd "up" "";
                "Mod+L" = "window-focus-or-output-right";

                "Mod+Alt+H" = "column-move-left";
                "Mod+Alt+J" = "window-move-down";
                "Mod+Alt+K" = "window-move-up";
                "Mod+Alt+L" = "column-move-right";

                "Mod+Ctrl+H" = "window-consume-or-expel-left";
                "Mod+Ctrl+J" = "workspace-next";
                "Mod+Ctrl+K" = "workspace-previous";
                "Mod+Ctrl+L" = "window-consume-or-expel-right";

                "Mod+Shift+H" = "column-move-to-output-left";
                "Mod+Shift+J" = "window-move-to-output-down";
                "Mod+Shift+K" = "window-move-to-output-up";
                "Mod+Shift+L" = "column-move-to-output-right";

                "Mod+Ctrl+Shift+H" = "output-focus-left";
                "Mod+Ctrl+Shift+J" = "output-focus-down";
                "Mod+Ctrl+Shift+K" = "output-focus-up";
                "Mod+Ctrl+Shift+L" = "output-focus-right";

                "Mod+Alt+Shift+H" = "window-move-to-output-left";
                "Mod+Alt+Shift+J" = "window-move-to-output-down";
                "Mod+Alt+Shift+K" = "window-move-to-output-up";
                "Mod+Alt+Shift+L" = "window-move-to-output-right";

                "Mod+WheelUp" = cooldown "window-focus-left";
                "Mod+WheelDown" = cooldown "window-focus-right";
                "Mod+Shift+WheelUp" = cooldown "column-move-left";
                "Mod+Shift+WheelDown" = cooldown "column-move-right";
                "Mod+Ctrl+WheelUp" = cooldown "workspace-previous";
                "Mod+Ctrl+WheelDown" = cooldown "workspace-next";
                "Mod+Ctrl+Shift+WheelUp" = cooldown "column-move-to-workspace-previous";
                "Mod+Ctrl+Shift+WheelDown" = cooldown "column-move-to-workspace-next";
              };
          };
        };
      };
  };
}
