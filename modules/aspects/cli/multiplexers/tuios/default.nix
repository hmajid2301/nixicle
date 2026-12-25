{ inputs, ... }:
{
  flake-file.inputs = {
    tuios.url = "github:Gaurav-Gosain/tuios/v0.13.3";
    tuios-agent-floor = {
      url = "github:markis/tuios-agent-floor/41bdc275eb34911454a20a1b52ed31a06686d48b";
      flake = false;
    };
  };
  flake.homeModules.tuios = ./_home-manager.nix;

  den.aspects.tuios.homeManager =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      colors = config.lib.stylix.colors.withHashtag;
      resurrect = import ./_resurrect.nix {
        inherit lib pkgs;
        src = inputs.plugins-herdr-resurrect;
      };
      tabIcons = import ./_tab-icons.nix { inherit pkgs; };
      agentFloor = import ./_agent-floor.nix {
        inherit pkgs lib;
        src = inputs.tuios-agent-floor;
      };
      midpoint =
        a: b:
        let
          channel = c: i: lib.fromHexString (builtins.substring i 2 c);
          hex = n: lib.fixedWidthString 2 "0" (lib.toLower (lib.toHexString n));
        in
        "#"
        + lib.concatMapStrings (i: hex ((channel a i + channel b i) / 2)) [
          1
          3
          5
        ];
    in
    {
      imports = [ ./_home-manager.nix ];

      xdg.configFile = {
        "tuios/themes/nixicle-stylix.json".text = builtins.toJSON (
          import ./_theme.nix { inherit lib colors; }
        );

        "tuios/plugin-config/ntindle.herdr-resurrect/settings.json".text = builtins.toJSON {
          autoRestore = true;
          agentResume = false;
        };
        "tuios/plugin-config/ntindle.herdr-resurrect/allowlist.txt".text = "*\n";

        "tuios-agent-floor/config.toml".source =
          (pkgs.formats.toml { }).generate "tuios-agent-floor-config.toml"
            {
              theme = "study-room/catppuccin";
            };
      };

      programs.tuios = {
        enable = true;
        package = inputs.tuios.packages.${pkgs.stdenv.hostPlatform.system}.tuios.overrideAttrs (old: {
          patches = (old.patches or [ ]) ++ [
            ./_segmented-tabs.patch
            ./_focus-jump.patch
            ./_resurrect-completion.patch
          ];
          postCheck = (old.postCheck or "") + ''
            go test ./internal/app ./internal/config -run 'TestSegmentedDock|TestDockMode|TestDockIcon|TestPalette|TestLook|TestDesktopAction|TestOptionRegistry'
          '';
          nativeBuildInputs =
            (old.nativeBuildInputs or [ ])
            ++ [ pkgs.installShellFiles ]
            ++ lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.makeWrapper;
          postFixup =
            (old.postFixup or "")
            + lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
              wrapProgram "$out/bin/tuios" --suffix PATH : ${lib.makeBinPath [ pkgs.libnotify ]}
            '';
          postInstall =
            (old.postInstall or "")
            + lib.optionalString (pkgs.stdenv.buildPlatform.canExecute pkgs.stdenv.hostPlatform) ''
              installShellCompletion --cmd tuios \
                --bash <(HOME=$TMPDIR $out/bin/tuios completion bash) \
                --fish <(HOME=$TMPDIR $out/bin/tuios completion fish) \
                --zsh <(HOME=$TMPDIR $out/bin/tuios completion zsh)
            '';
        });
        enableFishIntegration = true;
        enablePiIntegration = true;
        enableClaudeCodeIntegration = config.programs.claude-code.enable;
        settings = {
          daemon = {
            ssh_agent = "follow";
            resume_agents = "auto";
          };
          plugins = {
            dirs = [
              "${resurrect}"
              "${tabIcons}"
              "${agentFloor}"
            ];
            enabled = [
              "ntindle.herdr-resurrect"
              "haseeb.tab-icons"
              "haseeb.agent-floor"
            ];
          };
          startup = {
            daemon = true;
            tiled = true;
            open_default_window = true;
            start_in_terminal_mode = true;
          };
          workspaces.new_window_when_empty = true;
          keybindings = {
            leader_key = "ctrl+a";
            command =
              map
                (action: {
                  key = "prefix+ctrl+${action.key}";
                  type = "plugin_action";
                  command = "ntindle.herdr-resurrect.${action.name}";
                  description = "Resurrect: ${action.name}";
                })
                [
                  {
                    key = "s";
                    name = "save";
                  }
                  {
                    key = "r";
                    name = "restore";
                  }
                  {
                    key = "p";
                    name = "restore-preview";
                  }
                ]
              ++ [
                {
                  key = "prefix+alt+o";
                  type = "plugin_action";
                  command = "haseeb.agent-floor.open";
                  description = "Office";
                }
              ];
            prefix_mode =
              let
                digits = map toString (lib.range 0 9);
              in
              lib.genAttrs' digits (n: lib.nameValuePair "prefix_select_${n}" [ ])
              // lib.genAttrs' (lib.tail digits) (n: lib.nameValuePair "switch_workspace_${n}" [ n ]);
            terminal_mode = {
              terminal_focus_left = [ "alt+h" ];
              terminal_focus_down = [ "alt+j" ];
              terminal_focus_up = [ "alt+k" ];
              terminal_focus_right = [ "alt+l" ];
            };
          };
          agents.permissions = {
            mode = "strict";
            grants = [
              "read"
              "write"
              "fan"
              "admin"
            ];
          };
          appearance = {
            preferred_shell = lib.getExe pkgs.fish;
            theme = "nixicle-stylix";
            background = "theme";
            desktop_background = colors.base00;
            dock_background = midpoint colors.base00 colors.base01;
            sidebar = {
              enabled = true;
              position = "left";
              sections = "sessions:25,terminals,agents:34";
              background = colors.base01;
              header_style = "plain";
              row_style = "pill";
            };
            border_style = "rounded";
            border_focused_color = colors.base07;
            border_focused_color_terminal = colors.base07;
            border_focused_color_window = colors.base0E;
            border_unfocused_color = colors.base03;
            shared_borders = true;
            gap = 0;
            dim_unfocused = 8;
            dim_foreground = false;
            hide_window_buttons = true;
            hide_scrollbar = true;
            window_title_format = "{title}";
            window_title_style = "pill";
            window_title_align = "left";
            dockbar_position = "top";
            dock_compact = true;
            dock_pill_caps = true;
            dock_workspace_tabs = true;
            dock_workspace_tab_format = "{icon}  {name}";
            dock_workspace_label_max = 32;
            show_clock = false;
            panel_padding = 1;
            modal_dim = 45;
            nvim_navigation = true;
          };
          dock = {
            left = [
              "mode"
              "workspaces"
            ];
            center = [ ];
            right = [
              "custom/pipelines"
              "plugin/haseeb.agent-floor/office"
              "session"
            ];
            custom.pipelines = {
              command = "${lib.getExe pkgs.bun} ${../../../ai/pi-coding-agent/extensions/pipelines/dock-status.ts}";
              refresh = "2s";
            };
            session = {
              format = "{session}";
              fg = colors.base00;
              bg = colors.base0E;
              bold = true;
              cap_left = "";
              cap_right = "";
            };
            mode = {
              terminal = colors.base07;
              window = colors.base0E;
              locked = colors.base08;
            };
            tabs = {
              style = "segmented";
              active_underline = false;
              attention_fg = colors.base08;
              number_glyphs = lib.genList (_: "") 9;
              cap_colors = with colors; [
                base07
                base0E
                base0C
                base09
                base0D
                base0B
                base0A
                base0F
                base08
              ];
              inactive_cap_dim = 45;
              icon_colors = {
                "󰚩" = colors.base0B;
                "" = colors.base0D;
                "" = colors.base0C;
                "" = colors.base09;
                "" = colors.base0E;
                "" = colors.base0A;
              };
            };
          };
        };
      };
    };
}
