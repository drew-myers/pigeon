set shell := ["bash", "-euo", "pipefail", "-c"]

bin_dir := env_var_or_default("PIGEON_BIN_DIR", env_var("HOME") + "/.local/bin")
ext_dir := env_var_or_default("PI_EXTENSIONS_DIR", env_var("HOME") + "/.pi/agent/extensions")
skill_dir := env_var_or_default("PI_SKILLS_DIR", env_var("HOME") + "/.agents/skills/pigeon")

# List available recipes
default:
    @just --list

# Build the pgn binary with Nix
build:
    nix build

# Run Roc unit tests and CLI integration tests
check:
    nix flake check

# Build and install the pgn CLI binary into ~/.local/bin
install-pgn: build
    mkdir -p "{{bin_dir}}"
    rm -f "{{bin_dir}}/pgn"
    install -m 755 ./result/bin/pgn "{{bin_dir}}/pgn"
    @echo "Installed pgn to {{bin_dir}}/pgn"

# Symlink the pi extension into ~/.pi/agent/extensions
install-ext:
    mkdir -p "{{ext_dir}}"
    ln -sfn "{{justfile_directory()}}/pi-extension/pigeon.ts" "{{ext_dir}}/pigeon.ts"
    @echo "Linked extension to {{ext_dir}}/pigeon.ts"

# Install the pigeon SKILL.md stub into ~/.agents/skills/pigeon
install-skill: build
    mkdir -p "{{skill_dir}}"
    ./result/bin/pgn skill --stub > "{{skill_dir}}/SKILL.md"
    @echo "Installed skill stub to {{skill_dir}}/SKILL.md"

# Install pgn, the pi extension, and the agent skill
install: install-pgn install-ext install-skill

# Remove the installed pgn binary
uninstall-pgn:
    rm -f "{{bin_dir}}/pgn"
    @echo "Removed {{bin_dir}}/pgn"

# Remove the symlinked pi extension
uninstall-ext:
    rm -f "{{ext_dir}}/pigeon.ts"
    @echo "Removed {{ext_dir}}/pigeon.ts"

# Remove the installed pigeon skill
uninstall-skill:
    rm -f "{{skill_dir}}/SKILL.md"
    rmdir "{{skill_dir}}" 2>/dev/null || true
    @echo "Removed {{skill_dir}}/SKILL.md"

# Remove pgn, the pi extension, and the agent skill
uninstall: uninstall-pgn uninstall-ext uninstall-skill
