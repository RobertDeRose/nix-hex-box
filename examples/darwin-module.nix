{ ... }:
{
  # Include this module alongside inputs.hexbox.darwinModules.default.
  services.container-builder = {
    enable = true;
    memory = "8G";

    # Set user if system.primaryUser is unset or another user owns the runtime.
    # user = "myuser";
  };
}
