_: {
  den.aspects.firefoxCatppuccinRounded = {
    homeManager =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        # Catppuccin Mocha palette (soft, pastel dark)
        c = {
          rosewater = "#f5e0dc";
          flamingo = "#f2cdcd";
          pink = "#f5c2e7";
          mauve = "#cba6f7";
          red = "#f38ba8";
          maroon = "#eba0ac";
          peach = "#fab387";
          yellow = "#f9e2af";
          green = "#a6e3a1";
          teal = "#94e2d5";
          sky = "#89dceb";
          sapphire = "#74c7ec";
          blue = "#89b4fa";
          lavender = "#b4befe";
          text = "#cdd6f4";
          subtext1 = "#bac2de";
          subtext0 = "#a6adc8";
          overlay2 = "#9399b2";
          overlay1 = "#7f849c";
          overlay0 = "#6c7086";
          surface2 = "#585b70";
          surface1 = "#45475a";
          surface0 = "#313244";
          base = "#1e1e2e";
          mantle = "#181825";
          crust = "#11111b";
        };

        userChrome = pkgs.writeText "userChrome-catppuccin-rounded.css" ''
          :root {
            --ctp-rosewater: ${c.rosewater};
            --ctp-flamingo: ${c.flamingo};
            --ctp-pink: ${c.pink};
            --ctp-mauve: ${c.mauve};
            --ctp-red: ${c.red};
            --ctp-maroon: ${c.maroon};
            --ctp-peach: ${c.peach};
            --ctp-yellow: ${c.yellow};
            --ctp-green: ${c.green};
            --ctp-teal: ${c.teal};
            --ctp-sky: ${c.sky};
            --ctp-sapphire: ${c.sapphire};
            --ctp-blue: ${c.blue};
            --ctp-lavender: ${c.lavender};
            --ctp-text: ${c.text};
            --ctp-subtext1: ${c.subtext1};
            --ctp-subtext0: ${c.subtext0};
            --ctp-overlay2: ${c.overlay2};
            --ctp-overlay1: ${c.overlay1};
            --ctp-overlay0: ${c.overlay0};
            --ctp-surface2: ${c.surface2};
            --ctp-surface1: ${c.surface1};
            --ctp-surface0: ${c.surface0};
            --ctp-base: ${c.base};
            --ctp-mantle: ${c.mantle};
            --ctp-crust: ${c.crust};

            --toolbar-bgcolor: var(--ctp-mantle) !important;
            --tab-selected-bgcolor: var(--ctp-base) !important;
            --tab-selected-textcolor: var(--ctp-text) !important;
            --tab-loading-fill: var(--ctp-peach) !important;
            --lwt-toolbar-field-focus: var(--ctp-surface0) !important;
            --toolbar-field-focus-border-color: var(--ctp-peach) !important;
            --arrowpanel-background: var(--ctp-base) !important;
            --arrowpanel-color: var(--ctp-text) !important;
            --panel-separator-color: var(--ctp-surface0) !important;
          }

          /* Main browser chrome background */
          #navigator-toolbox {
            background: var(--ctp-crust) !important;
            border: none !important;
          }

          /* Nav bar: rounded, floating appearance */
          #nav-bar {
            background: var(--ctp-mantle) !important;
            border-radius: 14px 14px 0 0 !important;
            margin: 6px 6px 0 6px !important;
            padding: 4px 8px !important;
            box-shadow: 0 -2px 12px rgba(0, 0, 0, 0.15) !important;
            border: none !important;
          }

          /* Tabs toolbar */
          #TabsToolbar {
            background: var(--ctp-crust) !important;
            padding: 6px 6px 0 6px !important;
          }

          /* Tab container spacing */
          #tabbrowser-tabs {
            --tab-min-height: 34px !important;
            gap: 6px !important;
            padding: 0 6px !important;
          }

          /* Individual tabs: rounded pills */
          .tabbrowser-tab {
            border-radius: 12px 12px 0 0 !important;
            overflow: hidden !important;
            margin: 0 !important;
          }

          .tabbrowser-tab .tab-background {
            background: var(--ctp-surface0) !important;
            border-radius: 12px 12px 0 0 !important;
            border: none !important;
            transition: background 150ms ease, transform 150ms ease !important;
          }

          .tabbrowser-tab:not([selected]):hover .tab-background {
            background: var(--ctp-surface1) !important;
          }

          .tabbrowser-tab[selected] .tab-background {
            background: var(--ctp-base) !important;
            box-shadow: 0 -2px 8px rgba(0, 0, 0, 0.12) !important;
          }

          .tabbrowser-tab .tab-content {
            color: var(--ctp-subtext1) !important;
            padding: 0 12px !important;
          }

          .tabbrowser-tab[selected] .tab-content {
            color: var(--ctp-text) !important;
          }

          .tabbrowser-tab .tab-close-button {
            border-radius: 50% !important;
            margin-inline-end: 2px !important;
          }

          .tabbrowser-tab .tab-close-button:hover {
            background: var(--ctp-red) !important;
            color: var(--ctp-crust) !important;
          }

          /* New tab button */
          #tabs-newtab-button,
          #TabsToolbar #new-tab-button {
            border-radius: 10px !important;
            fill: var(--ctp-overlay1) !important;
          }

          #tabs-newtab-button:hover,
          #TabsToolbar #new-tab-button:hover {
            background: var(--ctp-surface0) !important;
            fill: var(--ctp-text) !important;
          }

          /* URL / search bar: rounded pill */
          #urlbar,
          #searchbar {
            background: var(--ctp-surface0) !important;
            border-radius: 16px !important;
            border: 2px solid transparent !important;
            color: var(--ctp-text) !important;
            transition: border-color 150ms ease, background 150ms ease !important;
          }

          #urlbar[focused],
          #searchbar:focus-within {
            background: var(--ctp-base) !important;
            border-color: var(--ctp-peach) !important;
            box-shadow: 0 0 0 3px color-mix(in srgb, var(--ctp-peach) 25%, transparent) !important;
          }

          #urlbar-input-container {
            border-radius: 16px !important;
          }

          #urlbar-background {
            background: transparent !important;
            border: none !important;
          }

          /* Toolbar buttons: rounded squares */
          .toolbarbutton-1,
          .toolbarbutton-icon,
          #nav-bar toolbarbutton {
            border-radius: 10px !important;
            color: var(--ctp-subtext1) !important;
          }

          .toolbarbutton-1:hover,
          #nav-bar toolbarbutton:hover {
            background: var(--ctp-surface0) !important;
            color: var(--ctp-text) !important;
          }

          /* Bookmarks toolbar */
          #PersonalToolbar {
            background: var(--ctp-crust) !important;
            padding: 4px 6px !important;
          }

          #PersonalToolbar toolbarbutton {
            border-radius: 10px !important;
            color: var(--ctp-subtext1) !important;
            padding: 4px 10px !important;
          }

          #PersonalToolbar toolbarbutton:hover {
            background: var(--ctp-surface0) !important;
            color: var(--ctp-text) !important;
          }

          /* Menus, panels, popups */
          menupopup,
          panel {
            --panel-background: var(--ctp-base) !important;
            --panel-color: var(--ctp-text) !important;
            --panel-border-color: var(--ctp-surface0) !important;
            border-radius: 12px !important;
          }

          menuitem,
          menupopup menu {
            border-radius: 8px !important;
            color: var(--ctp-text) !important;
          }

          menuitem:hover,
          menupopup menu:hover {
            background: var(--ctp-surface0) !important;
            color: var(--ctp-peach) !important;
          }

          /* Sidebar (vertical tabs / bookmarks) */
          #sidebar-box {
            background: var(--ctp-crust) !important;
            border-inline-end: 1px solid var(--ctp-surface0) !important;
          }

          #sidebar-header {
            background: var(--ctp-mantle) !important;
            border-bottom: 1px solid var(--ctp-surface0) !important;
          }

          #sidebar-search-container input {
            background: var(--ctp-surface0) !important;
            border-radius: 10px !important;
            border: none !important;
            color: var(--ctp-text) !important;
          }

          /* Downloads panel */
          #downloadsPanel-mainView {
            background: var(--ctp-base) !important;
            color: var(--ctp-text) !important;
          }

          /* Remove the top window drag strip / compact feel */
          .titlebar-spacer[type="pre-tabs"] {
            display: none !important;
          }

          /* Scrollbar theming for chrome */
          scrollbar {
            background: var(--ctp-crust) !important;
          }

          scrollbar thumb {
            background: var(--ctp-surface0) !important;
            border-radius: 6px !important;
          }
        '';

        userContent = pkgs.writeText "userContent-catppuccin-rounded.css" ''
          /* Style Firefox's internal about:home / about:newtab with the same soft palette */
          @-moz-document url("about:home"), url("about:newtab") {
            body {
              background-color: ${c.base} !important;
              color: ${c.text} !important;
              font-family: system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif !important;
            }

            .search-wrapper {
              padding-top: 20vh !important;
            }

            .search-handoff-button,
            .search-wrapper input {
              background-color: ${c.surface0} !important;
              border: 2px solid transparent !important;
              border-radius: 20px !important;
              color: ${c.text} !important;
              box-shadow: 0 4px 20px rgba(0, 0, 0, 0.2) !important;
              transition: border-color 150ms ease !important;
            }

            .search-handoff-button:hover,
            .search-wrapper input:focus {
              border-color: ${c.peach} !important;
            }

            .top-site-outer .tile {
              background-color: ${c.surface0} !important;
              border-radius: 16px !important;
              box-shadow: 0 4px 12px rgba(0, 0, 0, 0.15) !important;
              transition: transform 150ms ease, background 150ms ease !important;
            }

            .top-site-outer .tile:hover {
              background-color: ${c.surface1} !important;
              transform: translateY(-3px) !important;
            }

            .top-site-outer .title {
              color: ${c.text} !important;
            }
          }
        '';

        mkFirefoxAddon =
          {
            id,
            name,
            url,
            hash,
          }:
          let
            xpi = pkgs.fetchFirefoxAddon {
              inherit name url;
              sha256 = hash;
              fixedExtid = id;
            };
          in
          pkgs.runCommand "firefox-addon-${name}" { passthru.addonId = id; } ''
            install -Dm444 ${xpi}/${id}.xpi \
              $out/share/mozilla/extensions/{ec8030f7-c20a-464f-9b0e-13a3a9e97384}/${id}.xpi
          '';

        sidebery = mkFirefoxAddon {
          id = "{3c078156-979c-498b-8990-85f7987dd929}";
          name = "sidebery";
          url = "https://addons.mozilla.org/firefox/downloads/latest/%7B3c078156-979c-498b-8990-85f7987dd929%7D/latest.xpi";
          hash = "19agyh83zhbi8aivnv6lalb4za5fz22f12hl9dcdwzzbh16j6vx0";
        };

        bonjourr = mkFirefoxAddon {
          id = "{4f391a9e-8717-4ba6-a5b1-488a34931fcb}";
          name = "bonjourr";
          url = "https://addons.mozilla.org/firefox/downloads/latest/%7B4f391a9e-8717-4ba6-a5b1-488a34931fcb%7D/latest.xpi";
          hash = "1mbliyhxsq89zqik6n089mhnawgfrpwwwq01fa4b440ib8wc2394";
        };

        darkReader = mkFirefoxAddon {
          id = "addon@darkreader.org";
          name = "darkreader";
          url = "https://addons.mozilla.org/firefox/downloads/latest/addon%40darkreader.org/latest.xpi";
          hash = "1523qbl03y1s5gc67vibmp8v82211iybylwkm70vvqixdrjrrp50";
        };

        stylus = mkFirefoxAddon {
          id = "{7a7a4a92-a2a0-41d1-9fd7-1e92480d612d}";
          name = "stylus";
          url = "https://addons.mozilla.org/firefox/downloads/latest/%7B7a7a4a92-a2a0-41d1-9fd7-1e92480d612d%7D/latest.xpi";
          hash = "0bv3xw63vcs77z8ghqfpsj237c4239z05smvig6l1raw8zg8xn0w";
        };

        profileName = "catppuccin-rounded";
        profileDir = "${
          config.programs.firefox.configPath or "${config.xdg.configHome}/mozilla/firefox"
        }/${profileName}";
      in
      {
        programs.firefox.profiles.${profileName} = {
          name = "Catppuccin Rounded";
          id = 1;
          isDefault = false;
          settings = {
            "browser.startup.page" = 1;
            "browser.startup.homepage" = "about:home";
            "browser.toolbars.bookmarks.visibility" = "never";
            "browser.tabs.firefox-view" = false;
            "browser.uidensity" = 0;
            "browser.theme.content-theme" = 2;
            "browser.theme.toolbar-theme" = 2;
            "toolkit.legacyUserProfileCustomizations.stylesheets" = true;
            "browser.compactmode.show" = true;
            "widget.disable-native-themes" = false;
            "svg.context-properties.content.enabled" = true;
            "layers.acceleration.force-enabled" = true;
            "browser.urlbar.suggest.topsites" = false;
            "browser.urlbar.suggest.pocket" = false;
            "extensions.pocket.enabled" = false;
            "signon.rememberSignons" = false;
            "extensions.autoDisableScopes" = 0;
          };
          userChrome = lib.mkAfter (builtins.readFile userChrome);
          userContent = lib.mkAfter (builtins.readFile userContent);
          search = {
            force = true;
            default = "Kagi";
            order = [ "Kagi" ];
            engines = {
              "Kagi" = {
                urls = [
                  {
                    template = "https://kagi.com/search";
                    params = [
                      {
                        name = "q";
                        value = "{searchTerms}";
                      }
                    ];
                  }
                ];
                metaData.hideOneOffButton = true;
              };
            };
          };
          extensions.packages = [
            sidebery
            bonjourr
            darkReader
            stylus
          ];
        };

        home.packages = [
          (pkgs.writeShellScriptBin "firefox-catppuccin-rounded" ''
            exec ${config.programs.firefox.package}/bin/firefox --profile ${profileDir} "$@"
          '')
        ];
      };
  };
}
