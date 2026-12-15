# Dev shell for the Upload client. Used by flake.nix (`nix develop`), and works
# on its own with `nix-shell`, pinned to the nixpkgs revision in flake.lock.
{ pkgs ? (
    let
      locked = (builtins.fromJSON (builtins.readFile ./flake.lock)).nodes.nixpkgs.locked;
    in
    import (fetchTarball {
      url = "https://github.com/NixOS/nixpkgs/archive/${locked.rev}.tar.gz";
      sha256 = locked.narHash;
    }) { }
  )
}:

pkgs.mkShell {
  packages = with pkgs; [
    godot_4_7 # provides `godot`, `godot4`, `godot4.7`
    bash # tools/*.sh
    curl # tools/api.sh
    python3 # tools/damage_report.py
  ];

  shellHook = ''
    echo "upload-client: Godot $(godot --version 2>/dev/null | head -1)"
    # .godot/ (class_name cache, imports) is gitignored; build it on a fresh checkout.
    if [ -f project.godot ] && [ ! -d .godot ]; then
      echo "first run: importing project into .godot/ ..."
      godot --headless --path . --import >/dev/null 2>&1 || echo "import failed: run 'godot --headless --path . --import'"
    fi
    [ -n "''${DUNGEON_TOKEN:-}" ] || [ -f .env ] || echo "note: no DUNGEON_TOKEN and no .env (see .env.example)"
  '';
}
