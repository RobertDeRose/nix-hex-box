# Generate the standalone Bash parser. The activation wrapper supplies HB_*.
pkgs:
let
  source = ../scripts/hb.sh;
  digest = builtins.substring 0 12 (builtins.hashFile "sha256" source);
in
pkgs.runCommand "hb.sh" { nativeBuildInputs = [ pkgs.argc ]; } ''
  # argc takes the command name from the filename, excluding its suffix.
  substitute ${source} hb.sh --replace-fail '@source@' 'source-${digest}'
  argc --argc-build hb.sh "$out"
''
