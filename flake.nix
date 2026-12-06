{
  description = "Reproducible local PLaMo 3 Translate OpenAI-compatible server";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
  };

  outputs =
    inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } (
      { withSystem, ... }:
      {
        systems = [
          "x86_64-linux"
          "aarch64-linux"
          "x86_64-darwin"
          "aarch64-darwin"
        ];

        perSystem =
          { config, pkgs, ... }:
          let
            chatTemplate = pkgs.fetchurl {
              url = "https://huggingface.co/pfnet/plamo-3-translate-0.8b-GGUF/resolve/7de4409f84a9d70e3a5e87b81e84883d49f77b58/chat_template.jinja";
              sha256 = "ad7eb87b161c6792be070d777a9f9da50c9e57a77e1fa5cca3a24b91b6bdb9e9";
            };

            plamoTranslateServer = pkgs.writeShellApplication {
              name = "plamo-translate-server";
              runtimeInputs = [
                pkgs.coreutils
                pkgs.curl
                pkgs.gawk
                pkgs.jq
                pkgs.llama-cpp
              ];
              runtimeEnv = {
                PLAMO_MODELS_JSON = ./models.json;
                PLAMO_CHAT_TEMPLATE = chatTemplate;
              };
              text = builtins.readFile ./scripts/plamo-translate-server.sh;
            };

            installSystemdUserUnit = pkgs.writeShellApplication {
              name = "install-systemd-user-unit";
              runtimeInputs = [
                pkgs.coreutils
                pkgs.jq
              ];
              runtimeEnv = {
                PLAMO_SERVER_BIN = "${plamoTranslateServer}/bin/plamo-translate-server";
                PLAMO_MODELS_JSON = ./models.json;
              };
              text = builtins.readFile ./scripts/install-systemd-user-unit.sh;
            };
          in
          {
            packages = {
              plamo-translate-server = plamoTranslateServer;
              install-systemd-user-unit = installSystemdUserUnit;
              default = plamoTranslateServer;
            };

            apps = {
              default = {
                type = "app";
                program = "${config.packages.plamo-translate-server}/bin/plamo-translate-server";
                meta.description = "Start a local PLaMo 3 Translate OpenAI-compatible server";
              };
              install-systemd-user-unit = {
                type = "app";
                program = "${config.packages.install-systemd-user-unit}/bin/install-systemd-user-unit";
                meta.description = "Install and start the plamo-translate systemd user service";
              };
            };

            devShells.default = pkgs.mkShell {
              packages = [
                pkgs.curl
                pkgs.jq
                pkgs.llama-cpp
                pkgs.nixfmt
                pkgs.shellcheck
              ];
            };

            formatter = pkgs.nixfmt-tree;

            checks = {
              models-manifest =
                pkgs.runCommand "check-models-manifest"
                  {
                    nativeBuildInputs = [ pkgs.jq ];
                  }
                  ''
                    jq -e '
                      (.defaultModel | type == "string" and length > 0) and
                      (.models[.defaultModel] != null) and
                      (.models | to_entries | all(
                        (.value.filename | type == "string" and length > 0) and
                        (.value.repo | type == "string" and length > 0) and
                        (.value.rev | test("^[0-9a-f]{40}$")) and
                        (.value.sha256 | test("^[0-9a-f]{64}$")) and
                        (.value.sizeBytes | type == "number" and . > 0) and
                        (.value.defaultContextWindow | type == "number" and . > 0) and
                        (.value.source == "official" or .value.source == "community")
                      ))
                    ' ${./models.json} >/dev/null
                    touch "$out"
                  '';

              server-cli = pkgs.runCommand "check-plamo-server-cli" { } ''
                "${config.packages.plamo-translate-server}/bin/plamo-translate-server" --help >/dev/null
                "${config.packages.plamo-translate-server}/bin/plamo-translate-server" --list-models | grep -q "plamo-3-translate-0.8b-gsq-q4_0-mlp"
                if "${config.packages.plamo-translate-server}/bin/plamo-translate-server" --model nonexistent 2>/dev/null; then
                  exit 1
                fi
                touch "$out"
              '';

              installer-cli = pkgs.runCommand "check-plamo-installer-cli" { } ''
                "${config.packages.install-systemd-user-unit}/bin/install-systemd-user-unit" --help >/dev/null
                touch "$out"
              '';
            };
          };

        flake = {
          homeManagerModules.default = import ./nix/home-manager-module.nix { inherit withSystem; };
        };
      }
    );
}
