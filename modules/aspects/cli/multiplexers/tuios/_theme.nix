{ lib, colors }:
let
  s = colors;
  brightness =
    color:
    let
      channel = i: lib.fromHexString (builtins.substring i 2 color);
    in
    2126 * channel 1 + 7152 * channel 3 + 722 * channel 5;
in
{
  display_name = "Stylix";
  dark = brightness s.base00 < brightness s.base05;
  fg = s.base05;
  bg = s.base00;
  selection_bg = s.base02;
  cursor = s.base05;
  black = s.base00;
  red = s.base08;
  green = s.base0B;
  yellow = s.base0A;
  blue = s.base0D;
  purple = s.base0E;
  cyan = s.base0C;
  white = s.base05;
  bright_black = s.base03;
  bright_red = s.base08;
  bright_green = s.base0B;
  bright_yellow = s.base0A;
  bright_blue = s.base0D;
  bright_purple = s.base0E;
  bright_cyan = s.base0C;
  bright_white = s.base07;
  chrome = {
    accent = s.base07;
    accent_bright = s.base07;
    canvas = s.base00;
    surface = s.base01;
    panel = s.base02;
    card = s.base00;
  };
}
