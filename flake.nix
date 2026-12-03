{
  description = "Architecture monorepo: maintainer development environment";

  # Readers only need Docker to run an Example. This dev shell is for
  # maintainers working on Examples natively, and for CI.

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
  };

  outputs = { self, nixpkgs }:
    let
      systems = [ "aarch64-darwin" "x86_64-darwin" "x86_64-linux" "aarch64-linux" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f (import nixpkgs {
        inherit system;
        # Terraform is BSL-licensed and marked unfree in nixpkgs; allow only it.
        config.allowUnfreePredicate = pkg: builtins.elem (nixpkgs.lib.getName pkg) [ "terraform" ];
      }));
    in
    {
      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = with pkgs; [
            # Languages
            nodejs_26
            go
            gopls

            # Infrastructure
            terraform
            awscli2

            # Task runner (one Taskfile.yml per Example)
            go-task

            # Utilities
            jq
            git
          ];
        };
      });
    };
}
