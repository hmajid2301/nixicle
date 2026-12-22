{
  config,
  pkgs,
  lib,
  inputs,
  hostIsLaptop,
  ...
}:
let
  noctaliaPluginsDir = pkgs.runCommand "noctalia-plugins-nix" { } ''
    mkdir -p $out
    ln -s ${inputs.noctalia-community-plugins}/niri-displays $out/niri-displays
    ln -s ${inputs.noctalia-community-plugins}/phone-connect $out/phone-connect
    ln -s ${inputs.noctalia-community-plugins}/battery-power-management $out/battery-power-management
    ln -s ${inputs.noctalia-official-plugins}/bitwarden $out/bitwarden
  '';
in
{
  config = {
    home.packages = with pkgs; [ bitwarden-cli ];

    xdg.dataFile.wallpapers.source = "${pkgs.nixicle.wallpapers}/share/wallpapers";

    nixicle.desktop.shell = {
      enable = lib.mkDefault config.programs.noctalia.enable;
      startup.args = lib.mkDefault [ "${config.programs.noctalia.package}/bin/noctalia" ];
      lockSuspend.args = lib.mkDefault [
        "${config.programs.noctalia.package}/bin/noctalia"
        "msg"
        "session"
        "lock-and-suspend"
      ];
    };

    programs.noctalia = {
      enable = true;
      package = pkgs.noctalia;
      customPalettes.stylix.dark.mPrimary = lib.mkForce config.lib.stylix.colors.withHashtag.base07;
      settings = {
        theme.templates.user.luciole = {
          input_path = "${config.programs.luciole.package}/share/luciole/templates/colors.toml";
          output_path = "$XDG_CONFIG_HOME/luciole/colors.toml";
        };
        shell = {
          font_family = config.stylix.fonts.sansSerif.name;
          clipboard_enabled = true;
          avatar_path = "/home/${config.home.username}/.face";
          session.actions = [
            {
              action = "lock";
              shortcut = "1";
            }
            {
              action = "logout";
              shortcut = "2";
            }
            {
              action = "lock_and_suspend";
              shortcut = "3";
            }
            {
              action = "reboot";
              shortcut = "4";
            }
            {
              action = "shutdown";
              shortcut = "5";
              variant = "destructive";
            }
            {
              action = "command";
              label = "Hibernate";
              command = "systemctl hibernate";
            }
          ];
        };
        nightlight = {
          enabled = true;
          temperature_day = 6500;
          temperature_night = 4000;
        };
        location.address = "london";
        weather.enabled = true;
        control_center.calendar.show_events_card = true;
        dock.enabled = false;
        bar.main = {
          margin_edge = 8;
          margin_ends = 8;
          start = [ "taskbar" ];
          center = [
            "clock"
            "caffeine"
          ];
          end = [
            "tray"
            "notifications"
            "network"
          ]
          ++ lib.optionals hostIsLaptop [
            "bluetooth"
            "brightness"
            "battery"
          ]
          ++ [
            "volume"
            "control_center"
          ];
        };
        widget = {
          taskbar = {
            group_by_workspace = true;
            label_source = "id";
            group_single_icon_per_app = true;
            hide_empty_workspaces = true;
            workspace_label_placement = "inside";
            prefer_symbolic_icons = true;
          };
          clock.format = "{:%H:%M:%S %a, %b %d}";
          notifications.hide_when_no_unread = true;
          network.show_label = false;
          bluetooth = lib.mkIf hostIsLaptop {
            show_label = false;
          };
          brightness = lib.mkIf hostIsLaptop {
            show_label = false;
          };
          volume.show_label = false;
        };
        wallpaper.directory = "${config.xdg.dataHome}/wallpapers";
        lockscreen.lock_before_suspend = true;
        control_center.shortcuts = [
          { type = "wifi"; }
          { type = "bluetooth"; }
          { type = "screen_recorder"; }
          { type = "wallpaper"; }
          { type = "notification"; }
          { type = "nightlight"; }
        ];
        plugins = {
          enabled = [
            "raycursive/niri-displays"
            "noctalia/bitwarden"
            "icefish/phone-connect"
            "piero-93/battery-power-management"
          ];
          auto_update = "none";
          source = [
            {
              name = "nix-managed";
              kind = "path";
              location = "${noctaliaPluginsDir}";
              enabled = true;
            }
          ];
        };
        idle = lib.mkDefault {
          pre_action_fade_seconds = 5.0;
          behavior = {
            lock = {
              timeout = 300;
              action = "lock";
            };
            screen-off = {
              timeout = 330;
              action = "screen_off";
            };
            suspend = {
              timeout = 900;
              action = "lock_and_suspend";
            };
          };
        };
      };
    };
  };
}
