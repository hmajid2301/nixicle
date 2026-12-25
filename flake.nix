# DO-NOT-EDIT. This file was auto-generated using github:denful/flake-file.
# Use `nix run .#write-flake` to regenerate it.
{
  outputs = inputs: inputs.flake-parts.lib.mkFlake { inherit inputs; } (inputs.import-tree ./modules);

  inputs = {
    agent-skills.url = "github:Kyure-A/agent-skills-nix";
    banterbus = {
      url = "git+https://forgejo.haseebmajid.dev/hmajid2301/banterbus";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    casper = {
      url = "git+https://forgejo.haseebmajid.dev/hmajid2301/casper?ref=real-desktop-poc";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    catppuccin.url = "github:catppuccin/nix";
    caveman = {
      url = "github:JuliusBrussee/caveman";
      flake = false;
    };
    claude-swap = {
      url = "github:realiti4/claude-swap/v1.8.0";
      flake = false;
    };
    den.url = "github:denful/den";
    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    flake-file.url = "github:vic/flake-file";
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };
    git-hooks-nix = {
      url = "github:cachix/git-hooks.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    gitlab-ci-skill = {
      url = "git+https://gitlab.com/gitlab-org/ci-cd/gitlab-ci-skill.git";
      flake = false;
    };
    goroutinely = {
      url = "git+https://forgejo.haseebmajid.dev/hmajid2301/goroutinely?ref=fix-broken";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    gothreads = {
      url = "git+https://forgejo.haseebmajid.dev/hmajid2301/gothreads";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    gsesh = {
      url = "git+https://forgejo.haseebmajid.dev/hmajid2301/gsesh";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    herdr-nix = {
      url = "github:herdrdev/herdr-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    herdr-skills = {
      url = "github:herdrdev/herdr/v0.9.3";
      flake = false;
    };
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    impermanence.url = "github:nix-community/impermanence";
    import-tree.url = "github:vic/import-tree";
    jellyfin-replaygain = {
      url = "https://github.com/SKProCH/JellyfinReplayGain/releases/download/v12.0.1.1/replay-gain_12.0.1.1.zip";
      flake = false;
    };
    jellyfin-sso = {
      url = "github:K0lin/jellyfin-plugin-sso/manifest-release";
      flake = false;
    };
    lanzaboote.url = "github:nix-community/lanzaboote";
    lettucego = {
      url = "git+https://forgejo.haseebmajid.dev/hmajid2301/lettucego";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    luciole.url = "github:noctalia-dev/luciole/v1.3.0";
    matt-skills = {
      url = "github:mattpocock/skills";
      flake = false;
    };
    mochi-nvim = {
      url = "github:kawre/mochi.nvim/v0.14.0";
      flake = false;
    };
    nfsm = {
      url = "github:gvolpe/nfsm";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    niri = {
      url = "github:sodiboo/niri-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-index-database.url = "github:nix-community/nix-index-database";
    nix-topology = {
      url = "github:oddlama/nix-topology";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-wrapper-modules.url = "github:BirdeeHub/nix-wrapper-modules";
    nixery = {
      url = "github:tazjin/nixery";
      flake = false;
    };
    nixflix = {
      url = "github:kiriwalawren/nixflix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixgl = {
      url = "github:nix-community/nixGL";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixicle-assets = {
      url = "git+ssh://git@git.haseebmajid.dev:2222/hmajid2301/nixicle-assets";
      flake = false;
    };
    nixos-anywhere = {
      url = "github:numtide/nixos-anywhere";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-facter-modules.url = "github:numtide/nixos-facter-modules";
    nixos-hardware.url = "github:nixos/nixos-hardware";
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    nixpkgs-pocket-id.url = "github:Eschguy/nixpkgs/bf80acdde8f61bdb04bbb7de1784d3690f5a0ef8";
    noctalia.url = "github:noctalia-dev/noctalia/v5.8.0";
    noctalia-community-plugins = {
      url = "github:noctalia-dev/community-plugins";
      flake = false;
    };
    noctalia-greeter.url = "github:noctalia-dev/noctalia-greeter/v1.7.3";
    noctalia-official-plugins = {
      url = "github:noctalia-dev/official-plugins";
      flake = false;
    };
    nur.url = "github:nix-community/NUR";
    oxy2dev-nvim-scripts = {
      url = "github:OXY2DEV/nvim";
      flake = false;
    };
    pam-shim = {
      url = "github:SJ-Fang23/pam_shim/b01fbf816165c41186bc9758b72d874e5d1aa502";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    pauldambra-dotfiles = {
      url = "github:pauldambra/dotfiles";
      flake = false;
    };
    pi-claude-code = {
      url = "github:earendil-works/pi-claude-code/53f46bb5f05ac97c01f077b5bc7b6bb765ce415f";
      flake = false;
    };
    pi-vim = {
      url = "github:lajarre/pi-vim/v0.16.0";
      flake = false;
    };
    pig.url = "github:Pi-in-Go/PiG/v0.9.5";
    playwright-cli-skill = {
      url = "github:microsoft/playwright-cli";
      flake = false;
    };
    plugins-cmp-dbee = {
      url = "github:MattiasMTS/cmp-dbee";
      flake = false;
    };
    plugins-cmp-go-deep = {
      url = "github:samiulsami/cmp-go-deep";
      flake = false;
    };
    plugins-diffbandit-nvim = {
      url = "github:CoreyKaylor/diffbandit.nvim";
      flake = false;
    };
    plugins-gx-nvim = {
      url = "github:chrishrb/gx.nvim";
      flake = false;
    };
    plugins-herdr-float = {
      url = "github:meerzulee/herdr-float";
      flake = false;
    };
    plugins-herdr-resurrect = {
      url = "github:cantona/herdr-resurrect";
      flake = false;
    };
    plugins-herdr-splits = {
      url = "github:lmilojevicc/herdr-splits.nvim";
      flake = false;
    };
    plugins-herdr-worktrunk = {
      url = "github:devashish2203/herdr-worktrunk";
      flake = false;
    };
    plugins-inline-edit = {
      url = "github:AndrewRadev/inline_edit.vim";
      flake = false;
    };
    plugins-maximize-nvim = {
      url = "github:declancm/maximize.nvim";
      flake = false;
    };
    plugins-neotest = {
      url = "github:nvim-neotest/neotest";
      flake = false;
    };
    plugins-neotest-golang = {
      url = "github:fredrikaverpil/neotest-golang";
      flake = false;
    };
    plugins-nvim-dap-view = {
      url = "github:igorlfs/nvim-dap-view";
      flake = false;
    };
    plugins-pi-nvim = {
      url = "github:carderne/pi-nvim";
      flake = false;
    };
    plugins-smart-splits-backend-zellij-lua = {
      url = "github:smart-splits-nvim/backend-zellij-lua";
      flake = false;
    };
    plugins-templ-goto-definition = {
      url = "github:catgoose/templ-goto-definition";
      flake = false;
    };
    plugins-tiny-code-actions = {
      url = "github:rachartier/tiny-code-action.nvim";
      flake = false;
    };
    plugins-tuicr-nvim = {
      url = "github:xendarboh/tuicr.nvim";
      flake = false;
    };
    plugins-tuios-nvim-navigator = {
      url = "github:Tim4c/tuios-nvim-navigator";
      flake = false;
    };
    plugins-warp-nvim = {
      url = "github:y3owk1n/warp.nvim";
      flake = false;
    };
    plugins-webify-nvim = {
      url = "github:pabloariasal/webify.nvim";
      flake = false;
    };
    plugins-wt-nvim = {
      url = "github:emeren/wt.nvim";
      flake = false;
    };
    ponytail = {
      url = "github:DietrichGebert/ponytail";
      flake = false;
    };
    slidev-skills = {
      url = "github:yoanbernabeu/slidev-skills";
      flake = false;
    };
    sops-nix = {
      url = "github:mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    ssh-site = {
      url = "git+https://forgejo.haseebmajid.dev/hmajid2301/ssh.haseebmajid.dev";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    stylix.url = "github:danth/stylix";
    superpowers = {
      url = "github:obra/superpowers";
      flake = false;
    };
    sure-nix = {
      url = "github:nSimonFR/sure-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    tuios.url = "github:Gaurav-Gosain/tuios/v0.13.3";
    tuios-agent-floor = {
      url = "github:markis/tuios-agent-floor/41bdc275eb34911454a20a1b52ed31a06686d48b";
      flake = false;
    };
    umbriel.url = "github:noctalia-dev/umbriel/v1.1.0";
    visual-explainer = {
      url = "github:nicobailon/visual-explainer";
      flake = false;
    };
    zjstatus.url = "github:dj95/zjstatus";
  };
}
