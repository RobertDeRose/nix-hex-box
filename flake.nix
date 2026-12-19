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
        # The portable Bash parser also runs in Linux CI.
        "x86_64-linux"
        "aarch64-linux"
      ];

      flake.darwinModules = rec {
        # Use this flake's parser even when the host uses different nixpkgs.
        default =
          args@{ pkgs, ... }:
          import ./modules/container-builder.nix (
            args // { hexboxParser = inputs.self.packages.${pkgs.stdenv.hostPlatform.system}.hb-parser; }
          );
        container-builder = default;
      };

      perSystem =
        { pkgs, system, ... }:
        {
          packages.hb-parser = import ./modules/hb.nix pkgs;
          formatter = pkgs.nixfmt;
          checks = pkgs.lib.optionalAttrs (system == "aarch64-darwin") {
            builder-image =
              assert import ./tests/builder-image.nix pkgs.emptyDirectory;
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
