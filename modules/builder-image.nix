cfg:
let
  hasCustomImageContainerfile = cfg.imageContainerfile != null;
  # Hash and build the same snapshot, even if activation changes the work directory.
  recipe = if hasCustomImageContainerfile then builtins.readFile cfg.imageContainerfile else null;
  publishedImage = "${cfg.imageRepository}:${cfg.nixVersion}";
  # A generation change replaces the disk. Preserve the published image hash
  # for upgrades. External context edits require an explicit nixVersion bump.
  generation = builtins.hashString "sha256" (
    builtins.toJSON {
      recipeVersion = "2026-06-29-socat-proxy-v1";
      image = publishedImage;
      imageContainerfile =
        if hasCustomImageContainerfile then builtins.hashString "sha256" recipe else null;
      imageBuildContext = cfg.imageBuildContext;
    }
  );
in
{
  inherit generation;
  containerfile = if hasCustomImageContainerfile then builtins.toFile "Containerfile" recipe else "";
  reference =
    if hasCustomImageContainerfile then "localhost/hexbox-builder:${generation}" else publishedImage;
}
