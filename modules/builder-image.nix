cfg:
let
  hasCustomImageContainerfile = cfg.imageContainerfile != null;
  publishedImage = "${cfg.imageRepository}:${cfg.nixVersion}";
  # A generation change replaces the disk. Preserve the published image hash
  # for upgrades. External context edits require an explicit nixVersion bump.
  generation = builtins.hashString "sha256" (
    builtins.toJSON {
      recipeVersion = "2026-06-29-socat-proxy-v1";
      image = publishedImage;
      imageContainerfile =
        if hasCustomImageContainerfile then builtins.hashFile "sha256" cfg.imageContainerfile else null;
      imageBuildContext = cfg.imageBuildContext;
    }
  );
in
{
  inherit generation;
  reference =
    if hasCustomImageContainerfile then "localhost/hexbox-builder:${generation}" else publishedImage;
}
