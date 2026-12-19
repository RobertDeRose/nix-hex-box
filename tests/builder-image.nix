# A registry tag cannot satisfy a local recipe. The source path itself is
# unstable across flake revisions, so compare content and context separately.
# Arguments:
#   emptyDirectory provides a Nix store reference for an explicit empty build context.
emptyDirectory:
let
  versions = (import ../modules/runtime-versions.nix).builderImage;
  alpine = builtins.match "alpine-([0-9.]+)-lix-.*" versions.releaseTag;
  lines = builtins.split "\n" (builtins.readFile recipe.imageContainerfile);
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
  changed = builtins.toFile "edited" (
    builtins.readFile recipe.imageContainerfile + "\n# local edit\n"
  );
  edited = image (recipe // { imageContainerfile = changed; });
  explicit = recipe // {
    imageBuildContext = ../scripts/guest;
  };
  store = image (recipe // { imageBuildContext = "${emptyDirectory}"; });
  local = image recipe;
in
assert alpine != null && builtins.elem "FROM alpine:${builtins.head alpine}" lines;
assert builtins.elem "ARG LIX_VERSION=${versions.lixVersion}" lines;
assert builtins.readFile local.containerfile == builtins.readFile recipe.imageContainerfile;
assert (image base).containerfile == "";
assert local.isLocal && !(image base).isLocal;
assert (image base).context == "";
assert local.context != "";
assert store.context == "${emptyDirectory}";
assert store.generation != local.generation;
assert builtins.all (file: builtins.pathExists (local.context + "/" + file)) [
  "create-user.sh"
  "hexbox-nix-daemon.sh"
  "init.sh"
  "patch-lix-plan.py"
];
assert !(builtins.pathExists (local.context + "/Containerfile"));
assert edited.context == local.context;
assert edited.generation != local.generation;
assert (image explicit).context == (image (explicit // { imageContainerfile = changed; })).context;
assert local.generation != (image explicit).generation;
assert
  !(builtins.tryEval (image (recipe // { imageBuildContext = "/some/context"; })).generation).success;
assert local.reference == "localhost/hexbox-builder:${local.generation}";
assert local.generation != (image base).generation;
assert local == image (recipe // { imageContainerfile = copy; });
assert local.generation != (image (recipe // { nixVersion = "context-v2"; })).generation;
true
