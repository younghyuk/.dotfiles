#!/usr/bin/env bash

set -u

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FAILURES=0
WARNINGS=0

pass() {
  printf 'PASS %s\n' "$1"
}

warn() {
  WARNINGS=$((WARNINGS + 1))
  printf 'WARN %s\n' "$1"
}

fail() {
  FAILURES=$((FAILURES + 1))
  printf 'FAIL %s\n' "$1"
}

section() {
  printf '\n## %s\n' "$1"
}

has_command() {
  command -v "$1" >/dev/null 2>&1
}

sync_git() {
  section 'Git'

  if ! has_command git; then
    fail 'git missing: install Xcode Command Line Tools or Homebrew git'
    return
  fi

  if [[ -n "$(git -C "$DOTFILES_DIR" status --short)" ]]; then
    warn 'dotfiles has local changes; skipped git pull'
    return
  fi

  if git -C "$DOTFILES_DIR" pull --ff-only; then
    pass 'dotfiles is up to date'
  else
    fail 'git pull --ff-only failed'
  fi
}

sync_codex_config() {
  section 'Codex config'

  local live="$HOME/.codex/config.toml"
  local template="$DOTFILES_DIR/codex/.codex/config.template.toml"
  local sync_script="$DOTFILES_DIR/scripts/codex-config-sync.py"

  if [[ ! -f "$template" ]]; then
    fail "config template missing: $template"
    return
  fi
  if [[ ! -f "$sync_script" ]]; then
    fail "config sync script missing: $sync_script"
    return
  fi
  if ! has_command uv; then
    fail 'uv missing: brew install uv'
    return
  fi

  mkdir -p "$HOME/.codex"

  if [[ -L "$live" ]]; then
    if [[ -e "$live" ]]; then
      # Old layout: symlink into the repo. Detach it, keeping current content.
      local tmp
      tmp="$(mktemp)"
      cat "$live" >"$tmp"
      rm "$live"
      mv "$tmp" "$live"
      pass 'live config detached from repo symlink (content preserved)'
    else
      # Dangling symlink: repo copy was removed by git pull before migration ran.
      rm "$live"
      warn 'dangling config symlink removed; rebuilding from template'
    fi
  fi

  if uv run --script "$sync_script" --template "$template" --live "$live"; then
    pass 'portable Codex settings synchronized (machine state preserved)'
  else
    fail 'Codex config synchronization failed'
  fi
}

sync_codex_agents() {
  section 'Codex agents'

  local source_dir="$DOTFILES_DIR/codex/.codex/agents"
  local target_dir="$HOME/.codex/agents"
  local sync_script="$DOTFILES_DIR/scripts/codex-agent-sync.sh"

  if [[ ! -f "$sync_script" ]]; then
    fail "Codex agent sync script missing: $sync_script"
    return
  fi

  if bash "$sync_script" "$source_dir" "$target_dir"; then
    pass 'portable Codex agent roles synchronized as regular files'
  else
    fail 'Codex agent role synchronization failed'
  fi
}

sync_codex_plugins() {
  section 'Codex plugins'

  if ! has_command codex; then
    warn 'codex missing; skipped Codex plugin sync'
    return
  fi
  if ! has_command jq; then
    warn 'jq missing; skipped Codex plugin sync'
    return
  fi
  if ! has_command python3 || ! python3 -c 'import tomllib' >/dev/null 2>&1; then
    warn 'Python 3.11+ missing; skipped Codex plugin sync'
    return
  fi

  local template="$DOTFILES_DIR/codex/.codex/config.template.toml"

  local marketplace_sources
  marketplace_sources="$(python3 - "$template" <<'PY'
import sys
import tomllib

with open(sys.argv[1], "rb") as handle:
    config = tomllib.load(handle)

for marketplace in config.get("marketplaces", {}).values():
    if marketplace.get("source_type") == "git":
        print(marketplace["source"])
PY
)"

  # `codex plugin list` and `add` fail while a configured marketplace has not been fetched.
  local marketplace_source
  while IFS= read -r marketplace_source; do
    [[ -n "$marketplace_source" ]] || continue
    if codex plugin marketplace add "$marketplace_source" --json >/dev/null; then
      pass "Codex marketplace available: $marketplace_source"
    else
      warn "Codex marketplace add failed: $marketplace_source"
    fi
  done <<<"$marketplace_sources"

  local installed_json
  if ! installed_json="$(codex plugin list --json 2>/dev/null)"; then
    warn 'Codex plugin registry unavailable; sign in/update Codex and rerun sync.sh'
    return
  fi

  local plugin_specs
  plugin_specs="$(python3 - "$template" <<'PY'
import sys
import tomllib

with open(sys.argv[1], "rb") as handle:
    config = tomllib.load(handle)

installable_marketplaces = {"openai-curated", *config.get("marketplaces", {})}

for plugin_id, plugin in config.get("plugins", {}).items():
    if (
        plugin_id.rpartition("@")[2] in installable_marketplaces
        and not plugin_id.startswith("app-")
        and plugin.get("enabled") is True
    ):
        print(plugin_id)
PY
)"

  local plugin_spec
  while IFS= read -r plugin_spec; do
    [[ -n "$plugin_spec" ]] || continue
    if printf '%s' "$installed_json" | jq -e --arg id "$plugin_spec" \
      '.installed[]? | select(.pluginId == $id and .installed == true)' >/dev/null; then
      pass "Codex plugin installed: $plugin_spec"
      continue
    fi

    if codex plugin add "$plugin_spec" --json >/dev/null; then
      pass "Codex plugin installed: $plugin_spec"
    else
      warn "Codex plugin install failed: $plugin_spec"
    fi
  done <<<"$plugin_specs"
}

sync_stow() {
  section 'Stow'

  if ! has_command stow; then
    fail 'stow missing: brew install stow'
    return 1
  fi

  local sync_script="$DOTFILES_DIR/scripts/stow-sync.sh"
  if [[ ! -f "$sync_script" ]]; then
    fail "stow sync script missing: $sync_script"
    return 1
  fi

  if bash "$sync_script" "$DOTFILES_DIR" "$HOME"; then
    pass 'stow packages restowed: codex zsh agents claude gcloud 1password ssh ghostty'
    return 0
  else
    fail 'stow --restow failed'
    return 1
  fi
}

sync_agent_instructions() {
  section 'Agent instructions'

  local sync_script="$DOTFILES_DIR/scripts/agent-instructions-sync.sh"
  if [[ ! -f "$sync_script" ]]; then
    fail "agent instruction sync script missing: $sync_script"
    return
  fi

  if bash "$sync_script" "$HOME" "$DOTFILES_DIR/agents/.agents/AGENTS.md"; then
    pass 'Codex and Claude share the global agent instructions'
  else
    fail 'agent instruction synchronization failed'
  fi
}

sync_claude_skills() {
  section 'Claude skills'

  local source_dir="$HOME/.agents/skills"
  local live_dir="$HOME/.claude/skills"

  if [[ ! -d "$source_dir" ]]; then
    fail "user skill source missing: $source_dir"
    return
  fi

  mkdir -p "$live_dir"

  local skill_link
  while IFS= read -r skill_link; do
    local link_target
    link_target="$(readlink "$skill_link")"
    if [[ "$link_target" == ../../.agents/skills/* && ! -e "$skill_link" ]]; then
      rm "$skill_link"
    fi
  done < <(find "$live_dir" -mindepth 1 -maxdepth 1 -type l -print)

  local linked_count=0
  local skill_dir
  for skill_dir in "$source_dir"/*; do
    [[ -d "$skill_dir" && -f "$skill_dir/SKILL.md" ]] || continue

    local skill_name="${skill_dir##*/}"
    local expected_target="../../.agents/skills/$skill_name"
    skill_link="$live_dir/$skill_name"

    if [[ -L "$skill_link" ]]; then
      local actual_target
      actual_target="$(readlink "$skill_link")"
      if [[ "$actual_target" == "$expected_target" ]]; then
        linked_count=$((linked_count + 1))
        continue
      fi
      if [[ "$actual_target" == ../../.agents/skills/* ]]; then
        ln -sfn "$expected_target" "$skill_link"
        linked_count=$((linked_count + 1))
        continue
      fi
      warn "Claude skill path already points elsewhere: $skill_link"
      continue
    fi

    if [[ -e "$skill_link" ]]; then
      warn "Claude skill path already exists: $skill_link"
      continue
    fi

    ln -s "$expected_target" "$skill_link"
    linked_count=$((linked_count + 1))
  done

  pass "Claude user skills synchronized: $linked_count"
}

# ~/.claude/settings.json is NOT stow-symlinked: Orca (the multi-agent cockpit)
# injects runtime `hooks` into it at launch, which would pollute the repo or
# break a symlink. Instead the repo holds the canonical base; here we merge the
# base into the machine-local live file while preserving Orca's runtime keys.
sync_claude_settings() {
  section 'Claude settings'

  local base="$DOTFILES_DIR/claude/.claude/settings.json"
  local live="$HOME/.claude/settings.json"

  if [[ ! -f "$base" ]]; then
    fail "claude settings base missing: $base"
    return
  fi

  if ! has_command jq; then
    fail 'jq missing: brew install jq (needed to merge claude settings)'
    return
  fi

  mkdir -p "$HOME/.claude"

  # Fresh machine: seed from base; Orca injects its hooks on next launch.
  if [[ ! -f "$live" ]]; then
    cp "$base" "$live"
    pass 'claude settings bootstrapped from base'
    return
  fi

  # Old layout: live was a repo symlink. Detach to a machine-local file so Orca
  # can inject without writing through into the repo.
  if [[ -L "$live" ]]; then
    local detached
    detached="$(mktemp)"
    cat "$live" >"$detached"
    rm "$live"
    mv "$detached" "$live"
    warn 'claude settings detached from repo symlink (now machine-local)'
  fi

  # Merge: base is authoritative for the keys it defines; jq `*` deep-merges
  # objects (base wins) and replaces arrays wholesale (intended for the
  # permission/allowlist arrays). Runtime/machine-local keys are preserved from
  # live: `hooks` (Orca/cmux inject these each launch) and `model` (per-session
  # choice). base.model still serves as the fresh-machine default via the cp path
  # above; on an existing machine the live value wins. The explicit re-assigns
  # also keep live's values even if these keys are added to base by mistake.
  local merged
  merged="$(mktemp)"
  if ! jq -s '
        .[0] as $live | .[1] as $base
        | ($live * $base)
        | if $live.hooks then .hooks = $live.hooks else . end
        | if $live.model then .model = $live.model else . end
      ' "$live" "$base" >"$merged" 2>/dev/null || [[ ! -s "$merged" ]]; then
    rm -f "$merged"
    fail 'claude settings merge failed (invalid JSON in base or live?)'
    return
  fi

  # Only rewrite on a semantic change, to avoid reformatting churn that would
  # fight Orca's own writes. Compare canonicalized (sorted-key) forms via temp
  # files rather than process substitution, so this works in restricted shells.
  local live_canon merged_canon
  live_canon="$(mktemp)"
  merged_canon="$(mktemp)"
  jq -S . "$live" >"$live_canon" 2>/dev/null
  jq -S . "$merged" >"$merged_canon" 2>/dev/null
  if cmp -s "$live_canon" "$merged_canon"; then
    rm -f "$merged" "$live_canon" "$merged_canon"
    pass 'claude settings already in sync'
  else
    rm -f "$live_canon" "$merged_canon"
    mv "$merged" "$live"
    pass 'claude settings: base merged (orca hooks preserved)'
  fi
}

sync_homebrew() {
  section 'Homebrew'

  if ! has_command brew; then
    fail 'brew missing: install Homebrew first'
    return
  fi

  if HOMEBREW_BUNDLE_NO_UPGRADE=1 brew bundle check --file="$DOTFILES_DIR/Brewfile"; then
    pass 'Brewfile dependencies are satisfied'
    return
  fi

  if HOMEBREW_BUNDLE_NO_UPGRADE=1 brew bundle install --file="$DOTFILES_DIR/Brewfile" --no-upgrade; then
    pass 'Brewfile dependencies installed'
  else
    fail 'brew bundle install failed'
  fi
}

sync_claude() {
  section 'Claude'

  if ! has_command claude; then
    warn 'claude missing; skipped Claude MCP sync'
    return
  fi

  if bash "$DOTFILES_DIR/scripts/claude-mcp-sync.sh"; then
    pass 'Claude MCP synced'
  else
    warn 'Claude MCP sync failed'
  fi
}

sync_google_adc() {
  section 'Google ADC'

  local bootstrap="$DOTFILES_DIR/gcloud/bootstrap.sh"
  if [[ ! -x "$bootstrap" ]]; then
    fail "Google ADC bootstrap missing or not executable: $bootstrap"
    return
  fi
  if ! has_command gcloud; then
    warn 'gcloud missing; Homebrew may require a new shell before Google ADC setup'
    return
  fi

  if "$bootstrap" --check; then
    pass 'Google CLI + default/GA/BQ ADC credentials are ready'
    return
  fi

  warn 'Google credentials need per-machine browser authentication'
  if [[ -t 0 ]]; then
    local reply
    printf 'Run gcloud keyless ADC bootstrap now? [y/N] '
    read -r reply
    if [[ "$reply" == "y" || "$reply" == "Y" ]]; then
      if "$bootstrap"; then
        pass 'Google keyless ADC bootstrap completed'
      else
        fail 'Google keyless ADC bootstrap failed'
      fi
      return
    fi
  fi

  warn "run manually: $bootstrap"
}

check_command() {
  local command_name="$1"
  local install_hint="$2"

  if has_command "$command_name"; then
    pass "$command_name: $(command -v "$command_name")"
  else
    fail "$command_name missing: $install_hint"
  fi
}

check_symlink() {
  local link_path="$1"
  local expected_target="$2"

  if [[ ! -L "$link_path" ]]; then
    fail "$link_path is not a symlink"
    return
  fi

  local actual_target
  actual_target="$(readlink "$link_path")"
  if [[ "$actual_target" == "$expected_target" ]]; then
    pass "$link_path -> $actual_target"
  else
    fail "$link_path points to $actual_target, expected $expected_target"
  fi
}

check_symlink_resolves_to() {
  local link_path="$1"
  local expected_path="$2"

  if [[ ! -L "$link_path" ]]; then
    fail "$link_path is not a symlink"
    return
  fi
  if [[ ! -e "$link_path" ]]; then
    fail "$link_path is a dangling symlink"
    return
  fi
  if [[ ! -e "$expected_path" ]]; then
    fail "expected symlink target missing: $expected_path"
    return
  fi

  local resolved_link_path
  local resolved_expected_path
  resolved_link_path="$(realpath "$link_path")"
  resolved_expected_path="$(realpath "$expected_path")"
  if [[ "$resolved_link_path" == "$resolved_expected_path" ]]; then
    pass "$link_path resolves to $resolved_link_path"
  else
    fail "$link_path resolves to $resolved_link_path, expected $resolved_expected_path"
  fi
}

check_path_resolves_to() {
  local path="$1"
  local expected_path="$2"

  if [[ ! -e "$path" ]]; then
    fail "$path is missing"
    return
  fi
  if [[ ! -e "$expected_path" ]]; then
    fail "expected path missing: $expected_path"
    return
  fi

  local resolved_path
  local resolved_expected_path
  resolved_path="$(realpath "$path")"
  resolved_expected_path="$(realpath "$expected_path")"
  if [[ "$resolved_path" == "$resolved_expected_path" ]]; then
    pass "$path resolves to $resolved_path"
  else
    fail "$path resolves to $resolved_path, expected $resolved_expected_path"
  fi
}

check_local_directory() {
  local directory_path="$1"

  if [[ -L "$directory_path" ]]; then
    fail "$directory_path should be a machine-local directory, not a symlink"
  elif [[ -d "$directory_path" ]]; then
    pass "$directory_path is a machine-local directory"
  else
    fail "$directory_path is missing"
  fi
}

find_ghostty_binary() {
  local bundled='/Applications/Ghostty.app/Contents/MacOS/ghostty'

  if [[ -x "$bundled" ]]; then
    printf '%s' "$bundled"
  elif has_command ghostty; then
    command -v ghostty
  fi
}

check_ghostty_config() {
  local config="$HOME/.config/ghostty/config"

  if [[ ! -e "$config" ]]; then
    fail "$config is missing (rerun sync.sh)"
    return
  fi

  local ghostty_binary
  ghostty_binary="$(find_ghostty_binary)"
  if [[ -z "$ghostty_binary" ]]; then
    warn 'ghostty missing; skipped ghostty config checks'
    return
  fi

  if "$ghostty_binary" +validate-config --config-file="$config" >/dev/null 2>&1; then
    pass 'ghostty config syntax valid'
  else
    fail "ghostty config invalid: $ghostty_binary +validate-config --config-file=$config"
  fi

  # The Brewfile only proves a font cask is installed, not that it still ships
  # the face the config names: font-meslo-lg-nerd-font 3.4.0 had no MesloLGS,
  # so brew bundle check passed while Ghostty silently fell back for every glyph.
  local installed_families
  installed_families="$("$ghostty_binary" +list-fonts 2>/dev/null | grep -v '^[[:space:]]')"

  local family
  while IFS= read -r family; do
    [[ -n "$family" ]] || continue

    if printf '%s\n' "$installed_families" | grep -qxF "$family"; then
      pass "ghostty font installed: $family"
    else
      fail "ghostty font missing: $family (add its cask to Brewfile, then rerun sync.sh)"
    fi
  done < <(
    grep -E '^font-family[a-z-]*[[:space:]]*=' "$config" |
      sed -e 's/^[^=]*=[[:space:]]*//' -e 's/^"//' -e 's/"$//'
  )
}

run_smoke_checks() {
  section 'Smoke checks'

  check_command zsh 'Use macOS zsh or install zsh.'
  check_command node 'Install Node via fnm, nvm, or Homebrew.'
  check_command npx 'Install Node/npm.'
  check_command codex 'Install Codex CLI/App first.'
  check_command claude 'Install Claude Code first.'
  check_command python3 'brew install python'
  check_command uvx 'brew install uv'
  check_command toolbox 'brew install mcp-toolbox'
  check_command gcloud 'brew install --cask gcloud-cli'
  check_command realpath 'Use a current macOS release or install coreutils.'

  check_local_directory "$HOME/.codex"
  check_local_directory "$HOME/.claude"
  check_local_directory "$HOME/.local"

  if [[ -f "$HOME/.codex/config.toml" && ! -L "$HOME/.codex/config.toml" ]]; then
    pass "$HOME/.codex/config.toml is a machine-local file"
  else
    fail "$HOME/.codex/config.toml should be a regular file, not a symlink (rerun sync.sh)"
  fi

  local codex_role_source
  local codex_role_count=0
  for codex_role_source in "$DOTFILES_DIR/codex/.codex/agents"/*.toml; do
    [[ -f "$codex_role_source" ]] || continue
    codex_role_count=$((codex_role_count + 1))

    local codex_role_target="$HOME/.codex/agents/${codex_role_source##*/}"
    if [[ -f "$codex_role_target" && ! -L "$codex_role_target" ]] &&
      cmp -s "$codex_role_source" "$codex_role_target"; then
      pass "$codex_role_target is a synchronized machine-local file"
    else
      fail "$codex_role_target should be a synchronized regular file (rerun sync.sh)"
    fi
  done
  if [[ $codex_role_count -eq 0 ]]; then
    fail 'no portable Codex agent roles found in dotfiles'
  fi

  if [[ -f "$HOME/.claude/settings.json" && ! -L "$HOME/.claude/settings.json" ]]; then
    if ! has_command jq || jq -e . "$HOME/.claude/settings.json" >/dev/null 2>&1; then
      pass "$HOME/.claude/settings.json is a machine-local file"
    else
      fail "$HOME/.claude/settings.json is invalid JSON"
    fi
  else
    fail "$HOME/.claude/settings.json should be a regular file, not a symlink (rerun sync.sh)"
  fi
  check_symlink "$HOME/.codex/AGENTS.md" "../.agents/AGENTS.md"
  check_symlink "$HOME/.claude/CLAUDE.md" "../.agents/AGENTS.md"
  check_symlink_resolves_to \
    "$HOME/.codex/AGENTS.md" \
    "$DOTFILES_DIR/agents/.agents/AGENTS.md"
  check_symlink_resolves_to \
    "$HOME/.claude/CLAUDE.md" \
    "$DOTFILES_DIR/agents/.agents/AGENTS.md"
  check_symlink_resolves_to \
    "$HOME/.codex/config.template.toml" \
    "$DOTFILES_DIR/codex/.codex/config.template.toml"
  check_symlink_resolves_to \
    "$HOME/.codex/hooks.json" \
    "$DOTFILES_DIR/codex/.codex/hooks.json"
  check_path_resolves_to \
    "$HOME/.agents/AGENTS.md" \
    "$DOTFILES_DIR/agents/.agents/AGENTS.md"
  check_symlink_resolves_to "$HOME/.zshrc" "$DOTFILES_DIR/zsh/.zshrc"
  check_symlink_resolves_to "$HOME/.zprofile" "$DOTFILES_DIR/zsh/.zprofile"

  if python3 -c 'import tomllib' >/dev/null 2>&1; then
    pass 'python3 tomllib available'
  else
    fail 'python3 tomllib missing; use Python 3.11+ from Homebrew and restart shell'
  fi

  if zsh -n "$HOME/.zshrc" && zsh -n "$HOME/.zprofile"; then
    pass 'zsh config syntax valid'
  else
    fail 'zsh config syntax failed'
  fi

  check_ghostty_config

  if bash "$DOTFILES_DIR/scripts/codex-config-diff.sh" >/dev/null 2>&1; then
    pass 'codex config matches template'
  else
    warn 'codex config drifted from template; run scripts/codex-config-diff.sh'
  fi

  if has_command shellcheck; then
    if shellcheck \
      "$DOTFILES_DIR/sync.sh" \
      "$DOTFILES_DIR/scripts/agent-instructions-sync.sh" \
      "$DOTFILES_DIR/scripts/claude-mcp-sync.sh" \
      "$DOTFILES_DIR/scripts/codex-agent-sync.sh" \
      "$DOTFILES_DIR/scripts/codex-config-diff.sh" \
      "$DOTFILES_DIR/scripts/stow-sync.sh" \
      "$DOTFILES_DIR/scripts/test-agent-instructions-sync.sh" \
      "$DOTFILES_DIR/scripts/test-codex-agent-sync.sh" \
      "$DOTFILES_DIR/scripts/test-stow-sync.sh" \
      "$DOTFILES_DIR/gcloud/bootstrap.sh" \
      "$DOTFILES_DIR/gcloud/.local/bin/ga-report"; then
      pass 'shellcheck passed'
    else
      fail 'shellcheck failed'
    fi
  else
    warn 'shellcheck missing: brew install shellcheck'
  fi

}

printf 'dotfiles: %s\n' "$DOTFILES_DIR"

sync_git
sync_homebrew
sync_codex_config
sync_codex_agents
sync_codex_plugins
if sync_stow; then
  sync_agent_instructions
  sync_claude_skills
else
  section 'Agent instructions and skills'
  warn 'skipped because Stow did not establish the dotfiles agent source'
fi
sync_claude_settings
sync_claude
sync_google_adc
run_smoke_checks

section 'Summary'
printf 'Failures: %s, warnings: %s\n' "$FAILURES" "$WARNINGS"

if [[ $FAILURES -gt 0 ]]; then
  exit 1
fi
