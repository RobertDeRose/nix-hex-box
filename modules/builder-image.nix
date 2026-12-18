# Resolve the image reference, recipe and build context for a builder configuration.
# The generation identifies the inputs that require replacing an existing disk.
cfg:
let
  isLocal = cfg.imageContainerfile != null;
  # Hash and build the same snapshot, even if activation changes the work directory.
  recipe = if isLocal then builtins.readFile cfg.imageContainerfile else null;
  publishedImage = "${cfg.imageRepository}:${cfg.nixVersion}";
  # The reference recipe needs its four companion files even when copied.
  # An arbitrary recipe must never implicitly include its parent directory.
  input =
    if cfg.imageBuildContext != null then
      cfg.imageBuildContext
    else if isLocal && recipe == builtins.readFile ../images/builder/Containerfile then
      ../images/builder
    else
      null;
  # Snapshot Nix paths under a stable name. Absolute strings stay on the host
  # for existing users whose build context is outside the flake.
  context =
    if builtins.isPath input then
      builtins.path {
        path = input;
        name = "hexbox-context";
      }
    else
      input;
  # Preserve the registry image generation across upgrades.
  generation = builtins.hashString "sha256" (
    builtins.toJSON {
      recipeVersion = "2026-06-29-socat-proxy-v1";
      image = publishedImage;
      imageContainerfile = if isLocal then builtins.hashString "sha256" recipe else null;
      imageBuildContext = context;
    }
  );
in
{
  inherit isLocal generation context;
  containerfile = if isLocal then builtins.toFile "Containerfile" recipe else "";
  reference = if isLocal then "localhost/hexbox-builder:${generation}" else publishedImage;
}
