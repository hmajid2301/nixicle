{
  config,
  pkgs,
  lib,
  inputs,
  hostIsLaptop,
  ...
}:
let
  useUmbriel = config.programs.umbriel.enable or false;
  noctaliaPluginsDir = pkgs.runCommand "noctalia-plugins-nix" { } ''
    mkdir -p $out
    ln -s ${inputs.noctalia-community-plugins}/niri-displays $out/niri-displays
    ln -s ${inputs.noctalia-community-plugins}/umbriel-displays $out/umbriel-displays
    ln -s ${inputs.noctalia-community-plugins}/androidconnect $out/androidconnect
    ln -s ${inputs.noctalia-community-plugins}/battery-power-management $out/battery-power-management
    ln -s ${inputs.noctalia-official-plugins}/bitwarden $out/bitwarden
    ln -s ${./_plugins/glyph-workspaces} $out/glyph-workspaces
  '';
in
{
  config = {
    home.packages = with pkgs; [
      bitwarden-cli
      python3
      android-tools
      scrcpy
      ffmpeg
      psmisc
      qrencode
      avahi
      xdg-utils
      xdg-user-dirs
    ];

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
          start = [ "glyph_workspaces" ];
          center = [
            "clock"
            "caffeine"
          ];
          end =
            lib.optional useUmbriel "umbriel_displays"
            ++ [
              "androidconnect"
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
          glyph_workspaces.type = "nixicle/glyph-workspaces:workspaces";
          androidconnect.type = "demencia89/androidconnect:bar";
          umbriel_displays = lib.mkIf useUmbriel { type = "prponkshe/umbriel-displays:bar"; };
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
        plugin_settings."prponkshe/umbriel-displays" = lib.mkIf useUmbriel {
          outputs_path = "${config.xdg.configHome}/umbriel/outputs.toml";
        };
        plugins = {
          enabled = [
            "raycursive/niri-displays"
            "noctalia/bitwarden"
            "nixicle/glyph-workspaces"
            "demencia89/androidconnect"
            "piero-93/battery-power-management"
          ]
          ++ lib.optional useUmbriel "prponkshe/umbriel-displays";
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
