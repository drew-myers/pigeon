{
  description = "pigeon (pgn) - lightweight inter-agent messaging for pi + rex";

  inputs = {
    basic-cli.url = "github:roc-lang/basic-cli";
  };

  outputs =
    { self, basic-cli, ... }:
    let
      supportedSystems = [
        "aarch64-darwin"
        "x86_64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
      forAllSystems = basic-cli.inputs.nixpkgs.lib.genAttrs supportedSystems;
      pkgsFor =
        system:
        if system == "x86_64-darwin" then
          basic-cli.inputs.nixpkgs-x86-darwin.legacyPackages.${system}
        else
          basic-cli.inputs.nixpkgs.legacyPackages.${system};
    in
    {
      packages = forAllSystems (
        system:
        let
          pkgs = pkgsFor system;
          platform = basic-cli.packages.${system}.platform;
          pgn = pkgs.runCommand "pgn" {
            nativeBuildInputs = [ platform.compiler ];
          } ''
            export HOME="$TMPDIR/home"
            mkdir -p "$HOME" "$out/bin"
            cp -r ${./src} src
            chmod -R u+w src
            roc build src/main.roc --output=pgn \
              --replace-dep '${platform.release.url}' ${platform}/main.roc \
              ${platform.dependencyReplacements} || test "$?" -eq 2
            test -x ./pgn
            cp pgn "$out/bin/pgn"
          '';
        in
        {
          default = pgn;
          inherit pgn;
        }
      );

      checks = forAllSystems (
        system:
        let
          pkgs = pkgsFor system;
          platform = basic-cli.packages.${system}.platform;
          pgn = self.packages.${system}.pgn;
        in
        {
          unit = pkgs.runCommand "pgn-unit-tests" {
            nativeBuildInputs = [ platform.compiler ];
          } ''
            export HOME="$TMPDIR/home"
            mkdir -p "$HOME"
            cp -r ${./src} src
            chmod -R u+w src
            roc test src/main.roc \
              --replace-dep '${platform.release.url}' ${platform}/main.roc \
              ${platform.dependencyReplacements}
            touch "$out"
          '';

          integration = pkgs.runCommand "pgn-integration-tests" {
            nativeBuildInputs = [
              pkgs.bash
              pkgs.jq
            ];
          } ''
            bash ${./tests/integration.sh} ${pgn}/bin/pgn
            touch "$out"
          '';
        }
      );

      devShells = forAllSystems (
        system:
        let
          pkgs = pkgsFor system;
          platform = basic-cli.packages.${system}.platform;
        in
        {
          default = pkgs.mkShell {
            packages = [
              platform.compiler
              pkgs.sqlite
              pkgs.jq
              pkgs.just
            ];
            shellHook = ''
              export ROC_BASIC_CLI_REPLACE="--replace-dep '${platform.release.url}' ${platform}/main.roc ${platform.dependencyReplacements}"
            '';
          };
        }
      );
    };
}
