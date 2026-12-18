#!/usr/bin/env python3
"""Skip default profile setup because the image links the Lix store path itself."""

import json
from pathlib import Path
import sys


def patch_plan(path: Path) -> None:
    """Mark Lix's default profile step complete in the supplied install plan.

    Args:
        path: JSON plan to update in place.

    Raises:
        OSError: The plan could not be read or written.
        ValueError: The JSON is invalid or lacks the expected installer step.
    """
    plan = json.loads(path.read_text(encoding="utf-8"))
    modified = False
    for step in plan.get("actions", []):
        action = step.get("action", {})
        if action.get("action_name") != "configure_nix":
            continue
        setup = action.get("setup_default_profile")
        if setup is not None:
            setup["state"] = "Completed"
            modified = True

    if not modified:
        raise ValueError("configure_nix.setup_default_profile not found in Lix install plan")
    path.write_text(json.dumps(plan, indent=2) + "\n", encoding="utf-8")


def main() -> int:
    """Patch the image build's plan.

    Returns:
        Zero on success, 1 for a plan error or 2 for invalid arguments.
    """
    if len(sys.argv) != 2:
        print("usage: patch-lix-plan.py PLAN", file=sys.stderr)
        return 2
    path = Path(sys.argv[1])
    try:
        patch_plan(path)
    except (OSError, ValueError) as error:
        print(f"ERROR: {path}: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
