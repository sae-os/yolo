{
  description = "YOLO — Your Orchestrator for Linked Operations";
  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

  outputs = { nixpkgs, self }:
    let
      eachSystem = f: nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-linux" ] (
        system: f nixpkgs.legacyPackages.${system}
      );
      tools = pkgs: with pkgs; [ (ghc.withPackages (p: [ p.QuickCheck p.aeson p.cryptohash-sha256 ])) haskellPackages.fourmolu cabal-install gnumake reuse python3 git makeWrapper ];
    in {
      packages = eachSystem (pkgs: {
        default = pkgs.stdenv.mkDerivation {
          pname = "yolo";
          version = "0.0.0";
          src = ./.;
          nativeBuildInputs = tools pkgs;
          preBuild = "export HOME=$TMPDIR; reuse lint";
          doCheck = true;
          checkTarget = "test fmt-check";
          installPhase = ''
            install -Dm755 "$(cabal --config-file=/dev/null list-bin exe:yolo)" "$out/bin/yolo"
            wrapProgram "$out/bin/yolo" --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.python3 ]} --suffix PATH : ${pkgs.lib.makeBinPath [ pkgs.git ]}
          '';
          meta.mainProgram = "yolo";
        };
      });

      checks = eachSystem (pkgs: {
        package = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
      });

      devShells = eachSystem (pkgs: {
        default = pkgs.mkShell { packages = tools pkgs; };
      });
    };
}
