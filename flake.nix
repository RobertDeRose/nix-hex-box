{
  description = "HexBox: a nix-darwin Linux builder module";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    darwin = {
      url = "github:nix-darwin/nix-darwin";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs:
    inputs.flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "aarch64-darwin"
        "x86_64-darwin"
      ];

      flake = {
        darwinModules.default = import ./modules/container-builder.nix;
        darwinModules.container-builder = import ./modules/container-builder.nix;
      };

      perSystem =
        { pkgs, system, ... }:
        {
          formatter = pkgs.nixfmt;
          checks = pkgs.lib.optionalAttrs (system == "aarch64-darwin") {
            builder-image =
              assert import ./tests/builder-image.nix;
              pkgs.writeText "hexbox-image-contract" "ok";
            example =
              let
                host = inputs.darwin.lib.darwinSystem {
                  inherit system;
                  modules = [
                    inputs.self.darwinModules.default
                    ./examples/darwin-module.nix
                    {
                      system.primaryUser = "alex";
                      system.stateVersion = 6;
                    }
                  ];
                };
                cfg = host.config;
              in
              assert cfg.services.container-builder.user == "alex";
              assert (builtins.head cfg.nix.buildMachines).hostName == "container-builder";
              pkgs.writeText "hexbox-example" cfg.system.activationScripts.extraActivation.text;
          };
        };
    };
}
