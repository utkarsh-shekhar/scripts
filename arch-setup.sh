#!/bin/bash
# =============================================================================
#  arch-setup.sh — Modular Arch Linux setup utility
# =============================================================================
#  Install your Arch system in batches ("modules") instead of a single run.
#
#  Usage:
#    ./arch-setup.sh                  # interactive module selection
#    ./arch-setup.sh --all            # install every module
#    ./arch-setup.sh --only audio,gpu # install only listed modules
#    ./arch-setup.sh --list           # show available modules
#
#  Every module is idempotent (safe to re-run; uses --needed). Services are
#  enabled/started where appropriate. No file backup is needed: this file is
#  tracked in git (github.com/utkarsh-shekhar/scripts).
# =============================================================================
set -euo pipefail

mod_ollama() {
  step "Ollama (local LLM runtime for hyprwhspr cleaner)"
  # Base runtime (CPU inference) — this alone runs gemma3:1b for dictation cleanup.
  pac ollama

  # OPTIONAL GPU variant. Pulls the full ~5GB 'cuda' package. Skip unless you
  # want GPU inference (the dictation cleaner works fine on CPU).
  if [[ "${INSTALL_OLLAMA_CUDA:-no}" == "yes" ]]; then
    pac ollama-cuda 2>/dev/null || warn "ollama-cuda not available"
  else
    info "skipping ollama-cuda (optional GPU inference; set INSTALL_OLLAMA_CUDA=yes to enable)"
  fi

  # Prefer an existing user-scoped Ollama unit (e.g. ollama-minicpm.service).
  # The packaged system unit and a user unit both bind :11434 and will fight
  # each other, so only enable the system unit when no user unit exists.
  local user_unit
  user_unit="$(systemctl --user list-unit-files --no-legend 'ollama*.service' 2>/dev/null | awk '{print $1; exit}' || true)"
  if [[ -n "$user_unit" ]]; then
    info "using existing user-scoped Ollama unit: $user_unit (not enabling system ollama.service)"
    systemctl --user enable --now "$user_unit" 2>/dev/null || warn "could not start $user_unit"
    sleep 1
    ollama pull gemma3:1b || warn "could not pull gemma3:1b (is the ollama service running?)"
  elif systemctl list-unit-files | grep -q '^ollama.service'; then
    # NOTE: the system unit sets HOME=/var/lib/ollama, so models live there
    # (root-owned), independent of the user session.
    enable ollama
    sleep 1
    ollama pull gemma3:1b || warn "could not pull gemma3:1b (is the ollama service running?)"
  else
    warn "no ollama systemd unit; start 'ollama serve' manually, then pull gemma3:1b"
  fi
  install_ok
}

# ---------------------------------------------------------------- helpers ----
RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[0;33m'; BLUE=$'\033[0;34m'; NC=$'\033[0m'

step()   { echo; echo -e "${BLUE}══════ $* ══════${NC}"; }
info()   { echo -e "${GREEN}  ✓ $*${NC}"; }
warn()   { echo -e "${YELLOW}  ⚠ $*${NC}"; }
err()    { echo -e "${RED}  ✗ $*${NC}"; }

pac()    { sudo pacman -S --needed --noconfirm "$@"; }
yaypkg() { yay -S --needed --noconfirm "$@"; }
enable() { sudo systemctl enable --now "$1" 2>/dev/null || warn "could not enable $1"; }

declare -A INSTALLED_STATUS   # module -> "ok"|"skipped"

# ---------------------------------------------------------------- modules ----
mod_core() {
  step "Core system tools"
  pac base-devel git sudo bash-completion curl wget
  install_ok
}

mod_cli_tools() {
  step "CLI & terminal utilities"
  pac neovim less man-db man-pages which file tree \
      htop ncdu ripgrep fd bat eza jq fzf tmux vim nano zip unzip
  install_ok
}

mod_networking() {
  step "Networking"
  pac openssh net-tools inetutils iproute2 iputils \
      networkmanager network-manager-applet iwd bind wireless_tools
  enable NetworkManager
  install_ok
}

mod_dev_langs() {
  step "Programming languages & runtimes"
  pac python go rust nodejs npm python-pip tk \
      python-pillow python-pyqt5 pulumi
  install_ok
}

mod_media() {
  step "Media"
  pac mpv ffmpeg vlc vlc-plugins-all obs-studio feh yt-dlp transmission-qt \
      jellyfin-mpv-shim mpv-shim-default-shaders python-pystray
  install_ok
}

mod_audio() {
  step "Audio (PipeWire + production)"
  pac pipewire pipewire-pulse pipewire-alsa pipewire-jack wireplumber \
      gst-plugin-pipewire helvum libpulse \
      easyeffects qjackctl qpwgraph audacity lmms guitarix
  install_ok
}

mod_office() {
  step "Office"
  pac libreoffice-fresh
  install_ok
}

mod_fonts_i18n() {
  step "Fonts & input methods (fcitx5)"
  pac noto-fonts noto-fonts-cjk noto-fonts-emoji noto-fonts-extra \
      ttf-dejavu ttf-liberation \
      fcitx5 fcitx5-configtool fcitx5-gtk fcitx5-qt \
      fcitx5-mozc fcitx5-hangul fcitx5-chewing
  configure_fcitx5
  install_ok
}

mod_kde_desktop() {
  step "KDE Plasma desktop"
  pac plasma-meta
  # Display manager
  pac sddm sddm-kcm
  enable sddm
  install_ok
}

mod_gpu_nvidia() {
  step "NVIDIA GPU drivers"
  pac nvidia-open-dkms nvidia-utils libva-nvidia-driver dkms realtime-privileges
  install_ok
}

mod_bluetooth() {
  step "Bluetooth"
  pac bluez bluez-utils
  enable bluetooth
  install_ok
}

mod_hardware() {
  step "Hardware & firmware"
  pac sof-firmware efibootmgr intel-ucode linux-headers \
      smartmontools zram-generator alsa-utils xdg-utils xorg-xinit
  install_ok
}

mod_browsers() {
  step "Browsers"
  pac chromium firefox
  install_ok
}

mod_games_apps() {
  step "Games & desktop apps"
  pac steam discord
  install_ok
}

mod_aur() {
  # Ensure yay (AUR helper) is present first
  step "AUR helper (yay)"
  if ! command -v yay &>/dev/null; then
    info "yay not found — installing from AUR..."
    rm -rf "$HOME/.cache/yay-build"
    git clone https://aur.archlinux.org/yay.git "$HOME/.cache/yay-build"
    (cd "$HOME/.cache/yay-build" && makepkg -si --noconfirm)
    rm -rf "$HOME/.cache/yay-build"
  else
    info "yay already installed"
  fi

  step "AUR packages"
  # NOTE: jellyfin-mpv-shim, mpv-shim-default-shaders and python-pystray moved
  # to official repos (now in mod_media). wacomtablet is AUR-only now.
  # koan is a low-memory, bit-perfect Rust TUI music player for
  # OpenSubsonic/Navidrome servers (lightweight Firefox alternative while gaming).
  yaypkg \
    google-chrome \
    balena-etcher \
    armbian-imager-bin \
    jdownloader2 \
    vial-appimage \
    jellyfin-media-player \
    wacomtablet \
    hyprwhspr \
    koan
  install_ok
}

mod_hyprwhspr_setup() {
  step "Hyprwhspr post-install configuration (faster-whisper backend)"
  if command -v hyprwhspr &>/dev/null; then
    local REPO_DIR
    REPO_DIR="$(cd "$(dirname "$0")" && pwd)"

    # 1. Install the faster-whisper backend into hyprwhspr's own venv
    #    (~/.local/share/hyprwhspr/venv) using hyprwhspr's internal installer.
    #    On NVIDIA hosts it pulls nvidia-cublas-cu12 + nvidia-cudnn-cu12 into the
    #    venv, which are loaded at startup by hyprwhspr's faster-whisper backend.
    info "Installing faster-whisper backend (CUDA libs via pip)..."
    if HYPRWHSPR_ROOT=/usr/lib/hyprwhspr \
       PYTHONPATH="/usr/lib/hyprwhspr/lib${PYTHONPATH:+:$PYTHONPATH}" \
       python3 - <<'PY'
import sys
try:
    from src.backend_installer import install_backend
    ok = install_backend('faster-whisper')
except Exception as e:
    print(f"faster-whisper backend install error: {e}", file=sys.stderr)
    ok = False
raise SystemExit(0 if ok else 1)
PY
    then
      info "faster-whisper backend installed (CUDA when NVIDIA GPU present)"
    else
      # Fallback if a newer hyprwhspr package moves/renames its internal installer API:
      # install directly into hyprwhspr's venv (same packages as requirements-faster-whisper-cuda.txt).
      warn "hyprwhspr internal installer unavailable — falling back to direct venv pip install"
      local HW_VENV="$HOME/.local/share/hyprwhspr/venv"
      if [[ ! -x "$HW_VENV/bin/python" ]]; then
        python3 -m venv --system-site-packages "$HW_VENV" || warn "could not create $HW_VENV"
      fi
      if [[ -x "$HW_VENV/bin/pip" ]]; then
        "$HW_VENV/bin/pip" install --upgrade faster-whisper nvidia-cublas-cu12 nvidia-cudnn-cu12 \
          || warn "fallback faster-whisper pip install failed"
      fi
    fi

    # Pre-download the default model (~1.6 GB) so first dictation is instant.
    if [[ -x "$HOME/.local/share/hyprwhspr/venv/bin/python" ]]; then
      "$HOME/.local/share/hyprwhspr/venv/bin/python" - <<'PY' || warn "could not pre-download large-v3-turbo (will download on first use)"
from faster_whisper import WhisperModel
WhisperModel("large-v3-turbo", device="cpu", compute_type="float32")
print("large-v3-turbo ready in HuggingFace cache")
PY
    fi

    # 2. Install the LLM dictation cleaner (with name/place grounding) from this repo
    local SCRIPT_SRC="$REPO_DIR/hyprwhspr-cleantext.py"
    local SCRIPT_DST="$HOME/.local/bin/hyprwhspr-cleantext"
    mkdir -p "$HOME/.local/bin"
    if [[ -f "$SCRIPT_SRC" ]]; then
      install -m 0755 "$SCRIPT_SRC" "$SCRIPT_DST"
      info "installed cleaner to $SCRIPT_DST"
    else
      warn "hyprwhspr-cleantext.py not found next to arch-setup.sh"
    fi

    # 3. Seed config from the repo template if absent, then enforce the
    #    faster-whisper backend + shortcut settings (idempotent).
    CFG="$HOME/.config/hyprwhspr/config.json"
    TEMPLATE="$REPO_DIR/config/hyprwhspr/config.json"
    mkdir -p "$(dirname "$CFG")"
    if [[ ! -f "$CFG" && -f "$TEMPLATE" ]]; then
      install -m 0644 "$TEMPLATE" "$CFG"
      info "seeded $CFG from repo template"
    fi
    if [[ -f "$CFG" ]]; then
      python3 - "$CFG" "$SCRIPT_DST" <<'PY'
import json, sys
cfg, dst = sys.argv[1], sys.argv[2]
try:
    with open(cfg) as f:
        d = json.load(f)
except Exception:
    d = {}
d['post_transcription_hook'] = dst
d['transcription_backend'] = 'faster-whisper'
d['faster_whisper_model'] = 'large-v3-turbo'
d['faster_whisper_device'] = 'auto'
d['faster_whisper_compute_type'] = 'auto'
d['faster_whisper_vad_filter'] = True
d['backend'] = {'type': 'faster-whisper', 'device': 'auto'}
d.setdefault('primary_shortcut', 'CTRL+ALT+SUPER+D')
d.setdefault('hotkeys', {
    'toggle_recording': 'ctrl+alt+space',
    'push_to_talk': 'ctrl+alt+r',
})
with open(cfg, 'w') as f:
    json.dump(d, f, indent=2)
    f.write('\n')
print("configured faster-whisper backend in", cfg)
PY
      info "configured $CFG (faster-whisper / large-v3-turbo / auto CUDA)"
    else
      warn "hyprwhspr config not found at $CFG"
    fi

    # 4. Enable + restart the systemd user service so the new backend loads
    if systemctl --user enable hyprwhspr 2>/dev/null; then
      systemctl --user restart hyprwhspr 2>/dev/null \
        && info "hyprwhspr user service restarted" \
        || warn "could not restart hyprwhspr user service — start it at next login"
    else
      warn "hyprwhspr user service not found yet"
    fi
    info "hyprwhspr ready — Ctrl+Alt+Super+D toggles dictation (faster-whisper on GPU)"
  else
    warn "hyprwhspr not found — install it (AUR module) first"
  fi
  install_ok
}

# ---------------------------------------------------------------- helpers ----
configure_fcitx5() {
  local XPROFILE="$HOME/.xprofile"
  echo
  echo "🔧 Configuring fcitx5 environment variables in $XPROFILE ..."
  mkdir -p "$(dirname "$XPROFILE")"
  grep -qxF 'export GTK_IM_MODULE=fcitx5'   "$XPROFILE" 2>/dev/null || echo 'export GTK_IM_MODULE=fcitx5'   >> "$XPROFILE"
  grep -qxF 'export QT_IM_MODULE=fcitx5'    "$XPROFILE" 2>/dev/null || echo 'export QT_IM_MODULE=fcitx5'    >> "$XPROFILE"
  grep -qxF 'export XMODIFIERS=@im=fcitx5'  "$XPROFILE" 2>/dev/null || echo 'export XMODIFIERS=@im=fcitx5'  >> "$XPROFILE"
  info "fcitx5 env configured in $XPROFILE"
}

install_ok() {
  INSTALLED_STATUS["$CURRENT_MODULE"]="ok"
}

# --------------------------------------------------------- module registry ----
declare -A MODULES=(
  [core]="${BLUE}Core system tools${NC} — base-devel, git, sudo, curl"
  [cli_tools]="${BLUE}CLI & terminal${NC} — neovim, htop, ripgrep, fd, bat, eza, jq, fzf, tmux"
  [networking]="${BLUE}Networking${NC} — openssh, networkmanager, iwd, bind"
  [dev_langs]="${BLUE}Dev languages${NC} — python, go, rust, nodejs, npm, pulumi"
  [media]="${BLUE}Media${NC} — mpv, ffmpeg, vlc, obs-studio, yt-dlp"
  [audio]="${BLUE}Audio${NC} — pipewire, easyeffects, audacity, lmms, guitarix"
  [office]="${BLUE}Office${NC} — libreoffice"
  [fonts_i18n]="${BLUE}Fonts & IME${NC} — noto fonts, fcitx5 + mozc/hangul/chewing"
  [kde_desktop]="${BLUE}KDE Plasma${NC} — plasma-meta + sddm"
  [gpu_nvidia]="${BLUE}NVIDIA GPU${NC} — nvidia-open-dkms, nvidia-utils, realtime-privileges"
  [bluetooth]="${BLUE}Bluetooth${NC} — bluez + utils"
  [hardware]="${BLUE}Hardware/firmware${NC} — sof-firmware, intel-ucode, zram, tools"
  [browsers]="${BLUE}Browsers${NC} — chromium, firefox"
  [games_apps]="${BLUE}Games & apps${NC} — steam, discord"
  [aur]="${BLUE}AUR${NC} — yay + chrome, etcher, armbian, jellyfin, hyprwhspr, koan"
  [hyprwhspr_setup]="${BLUE}Hyprwhspr setup${NC} — faster-whisper CUDA backend, cleaner hook, shortcut"
  [ollama]="${BLUE}Ollama${NC} — local LLM runtime + gemma3:1b model for cleaner"
)

ORDER=(core cli_tools networking dev_langs media audio office fonts_i18n
       kde_desktop gpu_nvidia bluetooth hardware browsers games_apps aur
       ollama hyprwhspr_setup)

# ------------------------------------------------- plan metadata (dry-run) ----
# Each entry: mod|packages-to-install|optional-deps|heavy?|notes
# light = small, lean = the minimal set, heavy = large downloads/extra deps
declare -A PLAN=(
  [core]="base-devel git sudo bash-completion curl wget|-|light|essential build/base tools"
  [cli_tools]="neovim less man-db man-pages which file tree htop ncdu ripgrep fd bat eza jq fzf tmux vim nano zip unzip|-|light|core terminal tools"
  [networking]="openssh net-tools inetutils iproute2 iputils networkmanager network-manager-applet iwd bind wireless_tools|-|light|enables NetworkManager (bind provides dig/nslookup; dnsutils was retired)"
  [dev_langs]="python go rust nodejs npm python-pip tk python-pillow python-pyqt5 pulumi|-|medium|programming languages & runtimes (~1GB)"
  [media]="mpv ffmpeg vlc vlc-plugins-all obs-studio feh yt-dlp transmission-qt jellyfin-mpv-shim mpv-shim-default-shaders python-pystray|-|heavy|large media apps; obs+vlc+ffmpeg are big"
  [audio]="pipewire pipewire-pulse pipewire-alsa pipewire-jack wireplumber gst-plugin-pipewire helvum libpulse easyeffects qjackctl qpwgraph audacity lmms guitarix|-|heavy|full audio/production stack (large)"
  [office]="libreoffice-fresh|-|heavy|large office suite (~1GB)"
  [fonts_i18n]="noto-fonts noto-fonts-cjk noto-fonts-emoji noto-fonts-extra ttf-dejavu ttf-liberation fcitx5 fcitx5-configtool fcitx5-gtk fcitx5-qt fcitx5-mozc fcitx5-hangul fcitx5-chewing|-|medium|fonts + CJK IME (large font downloads)"
  [kde_desktop]="plasma-meta sddm sddm-kcm|-|heavy|full KDE Plasma desktop (very large)"
  [gpu_nvidia]="nvidia-open-dkms nvidia-utils libva-nvidia-driver dkms realtime-privileges|ollama-cuda (GPU inference)|heavy|NVIDIA drivers (~1GB)"
  [bluetooth]="bluez bluez-utils|-|light|enables bluetooth"
  [hardware]="sof-firmware efibootmgr intel-ucode linux-headers smartmontools zram-generator alsa-utils xdg-utils xorg-xinit|-|medium|firmware + hardware support"
  [browsers]="chromium firefox|-|medium|web browsers"
  [games_apps]="steam discord|-|heavy|steam is very large"
  [aur]="google-chrome balena-etcher armbian-imager-bin jdownloader2 vial-appimage jellyfin-media-player wacomtablet hyprwhspr koan|-|heavy|AUR builds from source (slow, many deps)"
  [ollama]="ollama|ollama-cuda (GPU, +5GB); gemma3:1b model (~800MB)|heavy|local LLM runtime + model download"
  [hyprwhspr_setup]="(post-install) faster-whisper + nvidia-cublas-cu12 + nvidia-cudnn-cu12 + large-v3-turbo (~1.6GB) + cleaner hook|~1.9GB (large-v3-turbo + CUDA libs)|heavy|installs faster-whisper venv backend, configures Ctrl+Alt+Super+D, restarts service — SKIP for lean"
)

# ---------------------------------------------------------------- runner ----
run_module() {
  CURRENT_MODULE="$1"
  local fn="mod_$1"
  if declare -F "$fn" >/dev/null; then
    INSTALLED_STATUS["$1"]="skip"   # default; install_ok() flips it
    "$fn"
  else
    err "Unknown module: $1"
  fi
}

# ---------------------------------------------------------------- plan -------
render_plan() {
  echo
  step "Installation plan (dry-run — nothing installed)"
  echo "${YELLOW}Legend:  [light] small deps   [medium] moderate   [heavy] LARGE downloads   [interactive] asks you${NC}"
  echo
  local o
  for m in "${ORDER[@]}"; do
    IFS='|' read -r pkgs opts heaviness note <<< "${PLAN[$m]}"
    printf "  ${BLUE}%-16s${NC} %s\n" "$m" "$note"
    if [[ "$heaviness" == "interactive" ]]; then
      printf "    action    : ${YELLOW}%s${NC}\n" "$pkgs"
    else
      printf "    packages  : %s\n" "${pkgs// /, }"
      if [[ -n "$opts" && "$opts" != "-" ]]; then
        printf "    optional  : ${YELLOW}%s${NC}\n" "$opts"
      fi
    fi
    printf "    size      : %s\n" "$heaviness"
    echo
  done
}

# Interactive confirm of heavy/interactive modules -> returns "selected" list
ask_select() {
  local chosen=()
  for m in "${ORDER[@]}"; do
    IFS='|' read -r pkgs opts heaviness note <<< "${PLAN[$m]}"
    if [[ "$heaviness" == "heavy" || "$heaviness" == "interactive" ]]; then
      read -p "  Install ${BLUE}${m}${NC}? [${note}] (y/N) " ans
      case "$ans" in
        y|Y|yes) chosen+=("$m"); info "include $m" ;;
        *) warn "skip $m (lean install)" ;;
      esac
    else
      chosen+=("$m")   # light/medium auto-include for lean baseline
    fi
  done
  SELECTED_MODULES=("${chosen[@]}")
}

usage() {
  echo "Usage:"
  echo "  $0                 interactive module selection"
  echo "  $0 --all           install every module (full, heavy)"
  echo "  $0 --lean          install light/medium only; prompts for heavy/interactive (SKIPS ollama model, hyprwhspr setup)"
  echo "  $0 --only a,b,c    install only the listed modules"
  echo "  $0 --list          show available modules"
  echo "  $0 --plan          dry-run: show what would be installed, optional deps, sizes"
}

if [[ $# -gt 0 ]]; then
  case "${1:-}" in
    --list)
      for m in "${ORDER[@]}"; do
        printf "  %-16s %s\n" "$m" "${MODULES[$m]}"
      done
      exit 0
      ;;
    --plan)
      render_plan
      exit 0
      ;;
    --lean)
      echo
      step "Lean install — showing heavy/interactive modules for confirmation"
      ask_select
      echo
      step "Installing selected modules"
      for m in "${SELECTED_MODULES[@]}"; do run_module "$m"; done
      ;;
    --all)
      for m in "${ORDER[@]}"; do run_module "$m"; done
      ;;
    --only)
      IFS=',' read -ra SELECTED <<< "$2"
      for m in "${SELECTED[@]}"; do
        case "${MODULES[$m]+x}" in
          x) run_module "$m" ;;
          *) err "Unknown module: $m" ;;
        esac
      done
      ;;
    *)
      usage; exit 1
      ;;
  esac
else
  # interactive selection
  echo "Available modules:"
  declare -A IDX
  i=1
  for m in "${ORDER[@]}"; do
    printf "  %2d) %-16s %s\n" "$i" "$m" "${MODULES[$m]}"; IDX[$i]="$m"; i=$((i+1))
  done
  echo "  a)  all"
  echo "Enter numbers to select (space/comma separated), or 'a' for all, or q to quit:"
  read -r choice
  for token in ${choice//,/ }; do
    case "$token" in
      q) echo "Aborted."; exit 0 ;;
      a) for m in "${ORDER[@]}"; do run_module "$m"; done; break ;;
      *) if [[ -n "${IDX[$token]:-}" ]]; then run_module "${IDX[$token]}"; else warn "invalid: $token"; fi ;;
    esac
  done
fi

# ---------------------------------------------------------------- summary ----
echo
step "Summary"
for m in "${ORDER[@]}"; do
  st="${INSTALLED_STATUS[$m]:-not run}"
  case "$st" in
    ok)      info "$m" ;;
    skip)    warn "$m — skipped (no packages)" ;;
    *)       warn "$m — $st" ;;
  esac
done
echo
echo -e "${GREEN}✅ Done. Log out/in or reboot if a reboot is required for new group memberships / kernel modules.${NC}"
echo "fcitx5: run fcitx5-configtool after login if using IME."
