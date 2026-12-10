{
  description = "witness -- starts the applications it is given, and records and sends out what they do and the files they write";

  inputs = {
    # The same nixpkgs revision as tezcatl, Xipe Totec and Citlalpol: one Elixir/OTP build for all of them.
    nixpkgs.url = "github:NixOS/nixpkgs/6201e203d09599479a3b3450ed24fa81537ebc4e";
  };

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
      beamPackages = pkgs.beam.packages.erlang_27;
      hex = import ./nix/relay-packages.nix { inherit pkgs beamPackages; };
      # gun: `witness tui` dials witness with it
      deps = [ hex.cowlib hex.ranch hex.cowboy hex.erlexec hex.gun ];
      erlLibs = pkgs.lib.concatMapStringsSep ":" (d: "${d}/lib/erlang/lib") deps;

      # Not a Mix project (main.exs + Code.require_file, like tezcatl and Xipe Totec): the package is the
      # sources and a launcher with the Hex packages on ERL_LIBS. Nothing is written under the store:
      # the journal goes to $XDG_STATE_HOME/witness/journal.
      witness = pkgs.stdenvNoCC.mkDerivation {
        pname = "witness";
        version = "0.2.0";
        src = pkgs.lib.fileset.toSource {
          root = ./.;
          fileset = pkgs.lib.fileset.unions [ ./main.exs ./lib ./tui ./bin ];
        };
        nativeBuildInputs = [ pkgs.makeWrapper ];
        installPhase = ''
          mkdir -p $out/share/witness $out/bin
          cp -r main.exs lib tui bin $out/share/witness/
          # bin/witness: main.exs, except `witness tui`, which attaches to tmux itself (tmux from the
          # person's PATH; `mict check` looks for it)
          makeWrapper $out/share/witness/bin/witness $out/bin/witness \
            --prefix PATH : ${beamPackages.erlang}/bin \
            --set ERL_LIBS ${erlLibs} \
            --set ELIXIR_ERL_OPTIONS "+fnu" \
            --set WITNESS_ELIXIR ${beamPackages.elixir}/bin/elixir \
            --set WITNESS_MAIN $out/share/witness/main.exs \
            --set WITNESS_SHARE $out/share/witness/tui
        '';
      };
    in
    {
      packages.${system}.default = witness;

      apps.${system}.default = {
        type = "app";
        program = "${witness}/bin/witness";
      };

      devShells.${system}.default = pkgs.mkShell {
        # tmux: the tests of `witness tui` (a person's own tmux is used otherwise)
        buildInputs = [ beamPackages.elixir beamPackages.erlang pkgs.tmux ] ++ deps;
        shellHook = ''
          export ELIXIR_ERL_OPTIONS="+fnu"
          # run from the checkout: the sources as they are being edited, not the store's copy
          export WITNESS_DIR="$PWD"
          export WITNESS_ELIXIR="$(command -v elixir)" WITNESS_MAIN="$PWD/main.exs" WITNESS_SHARE="$PWD/tui"
          witness() { sh "$WITNESS_DIR/bin/witness" "$@"; }
        '';
      };
    };
}
