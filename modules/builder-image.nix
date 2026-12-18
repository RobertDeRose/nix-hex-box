# Resolve a registry image or snapshot the inputs to a local image build.
# Arguments:
#   cfg supplies imageRepository, nixVersion, imageContainerfile and imageBuildContext.
# Returns:
#   isLocal selects the build mode. generation identifies the disk's image inputs.
#   context and containerfile are build paths (both empty for a registry image).
#   reference is the registry name or the local tag derived from generation.
cfg:
let
  isLocal = cfg.imageContainerfile != null;
  # Read once so the tag and the recipe sent to the builder always agree.
  recipe = if isLocal then builtins.readFile cfg.imageContainerfile else null;
  publishedImage = "${cfg.imageRepository}:${cfg.nixVersion}";

  # Never implicitly copy the recipe's parent directory. A copied or edited
  # recipe gets the same bundled scripts as the reference recipe.
  input = cfg.imageBuildContext;
  context =
    if !isLocal then
      null
    else if input == null then
      builtins.path {
        path = ../images/builder;
        name = "hexbox-context";
        filter = path: type: type == "regular" && builtins.match ".*[.](sh|py)" path != null;
      }
    else if builtins.isPath input then
      builtins.path {
        path = input;
        name = "hexbox-context";
      }
    else if
      builtins.hasContext (toString input)
      && builtins.match "${builtins.storeDir}/.*" (toString input) != null
    then
      # A store reference already identifies the exact directory to build.
      toString input
    else
      throw "services.container-builder.imageBuildContext requires a Nix directory path such as ./builder-image or a Nix store reference. A quoted host path cannot track file changes.";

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
  inherit isLocal generation;
  context = if isLocal then context else "";
  containerfile = if isLocal then builtins.toFile "Containerfile" recipe else "";
  reference = if isLocal then "localhost/hexbox-builder:${generation}" else publishedImage;
}
