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
      deps = [ hex.cowlib hex.ranch hex.cowboy hex.erlexec ];
      erlLibs = pkgs.lib.concatMapStringsSep ":" (d: "${d}/lib/erlang/lib") deps;

      # Not a Mix project (main.exs + Code.require_file, like tezcatl and Xipe Totec): the package is the
      # sources and a launcher with the Hex packages on ERL_LIBS. Nothing is written under the store:
      # the journal goes to $XDG_STATE_HOME/witness/journal.
      witness = pkgs.stdenvNoCC.mkDerivation {
        pname = "witness";
        version = "0.1.0";
        src = pkgs.lib.fileset.toSource {
          root = ./.;
          fileset = pkgs.lib.fileset.unions [ ./main.exs ./lib ];
        };
        nativeBuildInputs = [ pkgs.makeWrapper ];
        installPhase = ''
          mkdir -p $out/share/witness $out/bin
          cp -r main.exs lib $out/share/witness/
          makeWrapper ${beamPackages.elixir}/bin/elixir $out/bin/witness \
            --prefix PATH : ${beamPackages.erlang}/bin \
            --set ERL_LIBS ${erlLibs} \
            --set ELIXIR_ERL_OPTIONS "+fnu" \
            --add-flags $out/share/witness/main.exs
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
        # gun: the tests dial the WebSocket with it
        buildInputs = [ beamPackages.elixir beamPackages.erlang hex.gun ] ++ deps;
        shellHook = ''
          export ELIXIR_ERL_OPTIONS="+fnu"
          # run from the checkout: the sources as they are being edited, not the store's copy
          export WITNESS_DIR="$PWD"
          witness() { elixir "$WITNESS_DIR/main.exs" "$@"; }
        '';
      };
    };
}
