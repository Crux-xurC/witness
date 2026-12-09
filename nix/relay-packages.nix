# The Hex packages witness runs on: cowlib/ranch/cowboy for its WebSocket
# server (tezcatl's relay connects out to it, as it does to Xipe Totec), and
# erlexec for the processes it manages (process groups, a whole group killed
# when a run ends). The same versions and hashes as Xipe Totec's and tezcatl's
# nix/relay-packages.nix, on the same nixpkgs revision and erlang_27; `gun` is
# kept so the three files stay one set.
{ pkgs, beamPackages }:

rec {
  cowlib = beamPackages.buildRebar3 rec {
    pname = "cowlib";
    version = "2.13.0";
    name = pname;
    src = pkgs.fetchHex {
      pkg = pname;
      version = version;
      sha256 = "sha256-4eEoTcP8Awpksa0Ng4KufpnaRsMka4FTGKS4SIc4AKQ=";
    };
  };

  ranch = beamPackages.buildRebar3 rec {
    pname = "ranch";
    version = "2.1.0";
    name = pname;
    src = pkgs.fetchHex {
      pkg = pname;
      version = version;
      sha256 = "sha256-JE7j+iphdScNjh/FkCT9nbx2KUoyEFfej4A7FHnnaRY=";
    };
  };

  cowboy = beamPackages.buildRebar3 rec {
    pname = "cowboy";
    version = "2.12.0";
    name = pname;
    src = pkgs.fetchHex {
      pkg = pname;
      version = version;
      sha256 = "sha256-inq+bRgzcs6yHKonCb7JKKsrcuGKORGqF3Fjm++CZR4=";
    };
    beamDeps = [ cowlib ranch ];
  };

  gun = beamPackages.buildRebar3 rec {
    pname = "gun";
    version = "2.1.0";
    name = pname;
    src = pkgs.fetchHex {
      pkg = pname;
      version = version;
      sha256 = "sha256-Uvx/wka/w7AOAa6hwoVMcKNmNIV0q1DFff55bSSgEB0=";
    };
    beamDeps = [ cowlib ];
  };

  erlexec = beamPackages.buildRebar3 rec {
    pname = "erlexec";
    version = "2.3.4";
    name = pname;
    src = pkgs.fetchHex {
      pkg = pname;
      version = version;
      sha256 = "sha256-qwxsNWmp+ZH7/mYklhqIaIYQc4WJ/5260k25uyeuIzs=";
    };
    nativeBuildInputs = [ pkgs.gnumake ];
  };
}
