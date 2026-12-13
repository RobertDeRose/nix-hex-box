# A registry tag cannot satisfy a local recipe. The source path itself is
# unstable across flake revisions, so compare content and context separately.
let
  image = import ../modules/builder-image.nix;
  base = {
    imageRepository = "example/builder";
    nixVersion = "latest";
    imageContainerfile = null;
    imageBuildContext = null;
  };
  recipe = base // {
    imageContainerfile = ../images/builder/Containerfile;
  };
  copy = builtins.toFile "different-name" (builtins.readFile recipe.imageContainerfile);
  changed = builtins.toFile "different-name" "FROM alpine";
  local = image recipe;
in
assert builtins.readFile local.containerfile == builtins.readFile recipe.imageContainerfile;
assert (image base).containerfile == "";
assert local.reference == "localhost/hexbox-builder:${local.generation}";
assert local.generation != (image base).generation;
assert local == image (recipe // { imageContainerfile = copy; });
assert local.generation != (image (recipe // { imageContainerfile = changed; })).generation;
assert local.generation != (image (recipe // { imageBuildContext = "/some/context"; })).generation;
assert local.generation != (image (recipe // { nixVersion = "context-v2"; })).generation;
true
