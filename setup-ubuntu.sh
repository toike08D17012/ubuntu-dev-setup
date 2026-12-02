
#!/usr/bin/env bash
set -Eeuo pipefail
trap 'echo "ERROR at line $LINENO: $BASH_COMMAND" >&2' ERR

[[ $EUID -ne 0 ]] || { echo 'Run as a regular user, not root.' >&2; exit 1; }
source /etc/os-release
[[ ${ID:-} == ubuntu && ${VERSION_ID:-} == 24.04 ]] || { echo 'This script targets Ubuntu 24.04.' >&2; exit 1; }
[[ $(dpkg --print-architecture) == amd64 ]] || { echo 'This setup currently supports amd64 only.' >&2; exit 1; }

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
fetch() {
  if [[ -t 2 ]]; then
    curl --fail --location --show-error --progress-bar --retry 3 "$@"
  else
    curl --fail --location --silent --show-error --retry 3 "$@"
  fi
}
TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT
sudo -v

log 'Base packages'
sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
  ca-certificates curl wget gnupg git unzip zip jq build-essential \
  software-properties-common ripgrep fd-find fzf htop btop tree \
  git-lfs direnv tmux shellcheck bat zoxide cmake ninja-build clang-format rsync openssh-client openssh-server
sudo install -d -m 0755 /etc/apt/keyrings

log 'OpenSSH server (remote access)'
# Keep password authentication at the Ubuntu default until SSH key login is verified.
# Do not change the firewall here: doing so remotely could lock out the operator.
sudo install -d -m 0755 /etc/ssh/sshd_config.d
printf '%s\n' \
  '# Managed by setup-ubuntu.sh' \
  'PermitRootLogin no' \
  'PubkeyAuthentication yes' | sudo tee /etc/ssh/sshd_config.d/50-ubuntu-dev-setup.conf >/dev/null
sudo /usr/sbin/sshd -t
sudo systemctl enable --now ssh
sudo systemctl reload ssh

log 'Git LFS and user-friendly CLI command aliases'
git lfs install --skip-repo
mkdir -p "$HOME/.local/bin"
# Ubuntu 24.04 names these executables fdfind and batcat.
ln -sfn /usr/bin/fdfind "$HOME/.local/bin/fd"
ln -sfn /usr/bin/batcat "$HOME/.local/bin/bat"

log 'lazygit (latest stable GitHub release)'
LAZYGIT_TAG=$(fetch https://api.github.com/repos/jesseduffield/lazygit/releases/latest | jq -r '.tag_name')
[[ "$LAZYGIT_TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Invalid lazygit release tag' >&2; exit 1; }
LAZYGIT_VERSION=${LAZYGIT_TAG#v}
fetch "https://github.com/jesseduffield/lazygit/releases/download/${LAZYGIT_TAG}/lazygit_${LAZYGIT_VERSION}_Linux_x86_64.tar.gz" -o "$TMP_DIR/lazygit.tar.gz"
mkdir -p "$TMP_DIR/lazygit"
tar -xzf "$TMP_DIR/lazygit.tar.gz" -C "$TMP_DIR/lazygit" lazygit
sudo install -m 0755 "$TMP_DIR/lazygit/lazygit" /usr/local/bin/lazygit

log 'Google Chrome (stable)'
fetch https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb -o "$TMP_DIR/chrome.deb"
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y "$TMP_DIR/chrome.deb"

log 'VS Code (stable official apt repository)'
fetch https://packages.microsoft.com/keys/microsoft.asc | gpg --dearmor > "$TMP_DIR/microsoft.gpg"
sudo install -m 0644 "$TMP_DIR/microsoft.gpg" /etc/apt/keyrings/microsoft.gpg
sudo tee /etc/apt/sources.list.d/vscode.sources >/dev/null <<'REPO'
Types: deb
URIs: https://packages.microsoft.com/repos/code
Suites: stable
Components: main
Architectures: amd64
Signed-By: /etc/apt/keyrings/microsoft.gpg
REPO

log 'GitHub CLI (official apt repository)'
fetch https://cli.github.com/packages/githubcli-archive-keyring.gpg -o "$TMP_DIR/gh.gpg"
sudo install -m 0644 "$TMP_DIR/gh.gpg" /etc/apt/keyrings/githubcli-archive-keyring.gpg
printf 'deb [arch=amd64 signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main\n' | sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null
sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y code gh

log 'Codex CLI (official native installer)'
fetch https://chatgpt.com/codex/install.sh -o "$TMP_DIR/codex-install.sh"
CODEX_NON_INTERACTIVE=1 sh "$TMP_DIR/codex-install.sh"

log 'Codex / Bubblewrap AppArmor compatibility (Ubuntu 24.04)'
# Ubuntu 24.04 may transition unprivileged user namespaces into a restrictive
# AppArmor profile that denies bwrap net_admin, setpcap and uid_map operations.
# Scope this exception to /usr/bin/bwrap instead of disabling the global sysctl.
# SECURITY: flags=(unconfined) relaxes AppArmor confinement for bwrap itself;
# any local user or application executing this binary can benefit from it.
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y bubblewrap apparmor apparmor-utils
BWRAP_PROFILE=/etc/apparmor.d/usr.bin.bwrap
if [[ -e "$BWRAP_PROFILE" ]]; then
  log "Existing AppArmor profile preserved: $BWRAP_PROFILE (review manually if Codex still fails)"
else
  cat > "$TMP_DIR/usr.bin.bwrap" <<'APPARMOR'
abi <abi/4.0>,

include <tunables/global>

profile bwrap /usr/bin/bwrap flags=(unconfined) {
  userns,
  include if exists <local/usr.bin.bwrap>
}
APPARMOR
  sudo install -m 0644 "$TMP_DIR/usr.bin.bwrap" "$BWRAP_PROFILE"
  if ! sudo apparmor_parser -r "$BWRAP_PROFILE"; then
    sudo rm -f "$BWRAP_PROFILE"
    echo 'ERROR: bwrap AppArmor profile failed validation and was removed.' >&2
    exit 1
  fi
  log 'Loaded bwrap-specific AppArmor profile (global userns restrictions unchanged)'
fi

log 'Claude Code (official native installer)'
fetch https://claude.ai/install.sh -o "$TMP_DIR/claude-install.sh"
bash "$TMP_DIR/claude-install.sh"

log 'uv and newest supported stable CPython'
fetch https://astral.sh/uv/install.sh -o "$TMP_DIR/uv-install.sh"
sh "$TMP_DIR/uv-install.sh"
export PATH="$HOME/.local/bin:$PATH"
uv self update || true
# Avoid reading a project's .python-version when selecting global Python.
(cd "$TMP_DIR" && uv python install)
PYTHON_BIN=$(cd "$TMP_DIR" && uv python find --managed-python)
GLOBAL_VENV="$HOME/.local/share/uv-global"
if [[ ! -x "$GLOBAL_VENV/bin/python" ]]; then
  uv venv --python "$PYTHON_BIN" "$GLOBAL_VENV"
else
  log "Preserving existing global virtualenv: $GLOBAL_VENV"
fi

# VIRTUAL_ENV is for uv pip commands; do not set UV_PROJECT_ENVIRONMENT globally,
# since that would cause uv sync to share/overwrite environments across projects.
PROFILE_BLOCK=$(cat <<'PROFILE'
# >>> ubuntu-dev-setup >>>
export UV_GLOBAL_ENV="$HOME/.local/share/uv-global"
export VIRTUAL_ENV="$UV_GLOBAL_ENV"
export PATH="$HOME/.local/bin:$UV_GLOBAL_ENV/bin:$PATH"
# Directory-aware environment variables and fast directory navigation
if command -v direnv >/dev/null 2>&1; then eval "$(direnv hook bash)"; fi
if command -v zoxide >/dev/null 2>&1; then eval "$(zoxide init bash)"; fi
# <<< ubuntu-dev-setup <<<
PROFILE
)
for shell in bash zsh; do
  rc="$HOME/.$( [[ $shell == bash ]] && echo bashrc || echo zshrc )"
  touch "$rc"
  # Replace only our managed block so re-running upgrades earlier setups.
  awk '/^# >>> ubuntu-dev-setup >>>$/{skip=1;next} /^# <<< ubuntu-dev-setup <<<$/{skip=0;next} !skip{print}' "$rc" > "$TMP_DIR/${shell}rc"
  cat "$TMP_DIR/${shell}rc" > "$rc"
  printf '\n%s\n' "$PROFILE_BLOCK" | sed "s/direnv hook bash/direnv hook $shell/; s/zoxide init bash/zoxide init $shell/" >> "$rc"
done

log 'Docker Engine + Compose + Buildx (official Docker apt repository)'
fetch https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor > "$TMP_DIR/docker.gpg"
sudo install -m 0644 "$TMP_DIR/docker.gpg" /etc/apt/keyrings/docker.gpg
printf 'deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu noble stable\n' | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
  docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
sudo systemctl enable --now docker

# Docker group membership permits root-equivalent access. This is intended
# for a trusted personal development machine; it is not rootless Docker.
if ! getent group docker >/dev/null; then
  sudo groupadd docker
fi
if id -nG "$USER" | tr ' ' '\n' | grep -Fxq docker; then
  log "User $USER is already in docker group"
else
  sudo usermod -aG docker "$USER"
  log "Added user $USER to docker group (re-login required)"
fi

log 'Tailscale (official stable apt repository)'
fetch https://pkgs.tailscale.com/stable/ubuntu/noble.noarmor.gpg -o "$TMP_DIR/tailscale.gpg"
sudo install -m 0644 "$TMP_DIR/tailscale.gpg" /etc/apt/keyrings/tailscale.gpg
printf 'deb [signed-by=/etc/apt/keyrings/tailscale.gpg] https://pkgs.tailscale.com/stable/ubuntu noble main\n' | sudo tee /etc/apt/sources.list.d/tailscale.list >/dev/null
sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y tailscale
sudo systemctl enable --now tailscaled
# Joining the tailnet requires an interactive login; never embed auth keys here.
log 'Tailscale installed. Join your tailnet later with: sudo tailscale up'

log 'Installed versions'
for cmd in google-chrome code git gh codex claude uv rg fd fzf jq direnv tmux shellcheck bat zoxide lazygit tailscale; do
  if command -v "$cmd" >/dev/null 2>&1; then
    printf '%-16s ' "$cmd"
    "$cmd" --version 2>&1 | head -n 1 || true
  else
    echo "WARN: $cmd not found in current PATH"
  fi
done
"$GLOBAL_VENV/bin/python" --version
if command -v docker >/dev/null 2>&1; then
  docker --version
  docker compose version
  docker buildx version
  sudo docker info --format 'Docker server: {{.ServerVersion}}' || true
fi

log 'Install nodejs (LTS) via nvm'
NVM_VERSION=$(curl -fsSL https://api.github.com/repos/nvm-sh/nvm/releases/latest | jq -er '.tag_name') &&
curl -fsSL "https://raw.githubusercontent.com/nvm-sh/nvm/${NVM_VERSION}/install.sh" | bash

export NVM_DIR="$HOME/.nvm"
source "$NVM_DIR/nvm.sh"

# 最新のNode.js
nvm install node
nvm alias default node


log 'Post-install configuration checklist'
cat <<'NEXT'

========== NEXT STEPS (run as your normal user) ==========

[1] Open a NEW terminal (or log out and back in) to apply PATH and shell hooks.
    source ~/.bashrc                  # Bash only; new terminal is preferred

[2] Connect Tailscale (interactive browser authentication):
    sudo tailscale up
    tailscale status
    tailscale ip -4

[3] SSH remote access (from another computer, after Tailscale login):
    ssh <ubuntu-user>@<tailscale-ip>
    # Recommended: set up SSH public-key authentication first.
    # Password authentication remains at the Ubuntu default for initial access.
    # After testing key login, consider disabling password authentication.
    # SSH listens on host interfaces, not exclusively on Tailscale.

[4] Authenticate developer tools:
    gh auth login
    codex                             # Follow interactive sign-in prompts
    claude                            # Follow interactive sign-in prompts

[5] Docker (user added to docker group automatically):
    # Log out and back in before running these without sudo:
    docker run --rm hello-world
    docker compose version
    docker buildx version
    # WARNING: docker group membership grants root-equivalent access.
    # This is not rootless Docker.

[6] Python / uv:
    python --version
    echo "$VIRTUAL_ENV"
    uv pip list
    # Global environment is activated via VIRTUAL_ENV and PATH in shell rc.
    # uv sync inside a project still manages its own project environment.

[7] Codex sandbox / AppArmor:
    codex sandbox linux -- /bin/true
    # A bwrap-specific AppArmor exception was installed if absent.
    # It uses flags=(unconfined), so review the security tradeoff.

[8] Remote server maintenance:
    sudo systemctl status ssh tailscaled docker
    sudo apt update && sudo apt upgrade

=========================================================
NEXT

printf 'Current user: %s\n' "$USER"
printf 'Global Python environment: %s\n' "$GLOBAL_VENV"
printf 'SSH service: '; systemctl is-active ssh || true
printf 'Tailscale service: '; systemctl is-active tailscaled || true
printf 'Docker service: '; systemctl is-active docker || true
if tailscale status >/dev/null 2>&1; then
  printf 'Tailscale IPv4: '; tailscale ip -4 2>/dev/null || true
else
  printf 'Tailscale: not connected yet (run sudo tailscale up)\n'
fi
printf 'Docker group: user %s added/confirmed; re-login required if newly added.\n' "$USER"
printf '\nSetup finished.\n'
