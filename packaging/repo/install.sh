#!/bin/bash
# Install Cloud Contacts (the cloud-contacts CLI and its GTK app)
# from its signed package repository, and keep it updating with the system:
#
#   sudo bash install.sh
#
# The README gives the two lines that download a release's copy of this file
# and run it only if its SHA-256 is the one written there.
#
# Every step is idempotent, so re-running is safe. It trusts the
# package-signing key (checked against the fingerprint pinned below), adds the
# [cloud-contacts] repository, installs an Omarchy hook that restores it after
# `omarchy refresh pacman` rewrites /etc/pacman.conf, and installs the package.
# It installs the agent skill for the desktop user (`cloud-contacts skill
# remove` takes it out), and brings a package that was already installed up to
# the repository's version.
set -euo pipefail

REPO=cloud-contacts
RELEASES=${CLOUD_CONTACTS_RELEASES_URL:-https://github.com/ferdousbhai/cloud-contacts/releases/latest/download}
SIGNING_KEY_FINGERPRINT=52130299581DAD685226900CA89CA1A6A1E74251
PACKAGES=(cloud-contacts)

# --- add_signed_repo (shared) ---
# Trust a project's package-signing key (checked against the pinned
# fingerprint), add its signed pacman repository, and keep the repository
# across `omarchy refresh pacman`, which rewrites /etc/pacman.conf from
# Omarchy's defaults and then runs the user's pre-refresh-pacman hooks.
# Works as root (`sudo bash`) or as a desktop user (sudo inside). Other
# installers carry copies, each pinned by its repository's test; a copy
# is only as safe as its last port, so carry a change to every one.
add_signed_repo() {
  local name="$1" release="$2" fingerprint="$3"
  local conf="/etc/pacman.d/$name.conf" include="Include = /etc/pacman.d/$name.conf"
  local sudo='' key user home hook_dir as_user
  (( EUID == 0 )) || sudo=sudo
  key="$(mktemp)"
  if ! curl -fsSL "$release/$name-signing-key.asc" -o "$key"; then
    rm -f "$key"
    echo "Could not download the package-signing key from $release." >&2
    return 1
  fi
  # Exactly one primary key, and it is the pinned one: a subkey with the
  # pinned fingerprint, or a second primary bundled alongside, is refused.
  if ! gpg --batch --with-colons --show-keys "$key" 2>/dev/null | awk -F: -v pin="$fingerprint" '
    $1 == "fpr" && after_pub { primary = $10 }
    { after_pub = 0 }
    $1 == "pub" { pubs++; after_pub = 1 }
    END { exit !(pubs == 1 && primary == pin) }
  '; then
    rm -f "$key"
    echo "The downloaded key does not match the pinned fingerprint $fingerprint; nothing was changed." >&2
    return 1
  fi
  $sudo pacman-key --add "$key"
  $sudo pacman-key --lsign-key "$fingerprint"
  rm -f "$key"
  printf '[%s]\nSigLevel = Required DatabaseRequired\nServer = %s\n' "$name" "$release" | $sudo tee "$conf" >/dev/null
  # ARM updates replace [omarchy] and everything below its header up to
  # the next section. Keep our Include before repository sections so it
  # cannot be mistaken for part of [omarchy], even on an existing install.
  restore_repo_include() {
    local include=$1 temporary sudo=''
    (( EUID == 0 )) || sudo=sudo
    temporary=$(mktemp)
    awk -v repo_include="$include" '
      $0 == repo_include { next }
      !added && /^[[:space:]]*\[/ && !/^[[:space:]]*\[options\]/ {
        print repo_include
        added = 1
      }
      { print }
      END { if (!added) print repo_include }
    ' /etc/pacman.conf > "$temporary"
    if ! cmp -s "$temporary" /etc/pacman.conf; then
      # Whole or not at all: a new file beside it, renamed over it. Where that
      # cannot be (pacman.conf is itself a mount), written in place as before.
      local new=/etc/pacman.conf.new.$$
      # A link (a managed dotfile) is written through, not replaced by a file.
      if [[ -L /etc/pacman.conf ]] || ! { $sudo install -m 644 "$temporary" "$new" && $sudo mv -f "$new" /etc/pacman.conf; } 2>/dev/null; then
        $sudo rm -f "$new" 2>/dev/null || true
        $sudo tee /etc/pacman.conf < "$temporary" >/dev/null
      fi
    fi
    rm -f "$temporary"
  }
  restore_repo_include "$include"
  user="${SUDO_USER:-${USER:-$(id -un)}}"
  home="$(getent passwd "$user" | cut -d: -f6)" || home=''   # no such account: no hook
  if [[ -n $home && -d $home/.config/omarchy ]]; then
    # The home is the user's: write there as them, so a symlink in it cannot
    # turn root's write onto a system file.
    as_user=()
    if (( EUID == 0 )) && [[ $(id -u "$user") != 0 ]]; then
      as_user=(runuser -u "$user" --)
    fi
    hook_dir="$home/.config/omarchy/hooks/pre-refresh-pacman.d"
    "${as_user[@]}" mkdir -p "$hook_dir"
    # The user's shell reads the pipe it inherits (root's pipe cannot be
    # reopened by path once runuser drops privileges), and mv replaces the
    # hook file, never writing through a link there.
    {
      printf '%s\n' '#!/bin/bash' 'set -euo pipefail' \
        "# Restore the [$name] repository before Omarchy's ARM source rewrite."
      declare -f restore_repo_include
      printf 'restore_repo_include %q\n' "$include"
    } | "${as_user[@]}" bash -c 'umask 022; t=$(mktemp "$1.XXXXXX") && cat >"$t" && chmod 755 "$t" && mv -fT "$t" "$1"' _ "$hook_dir/$name"
  fi
  $sudo pacman -Sy
}
# --- end add_signed_repo ---

if ! command -v pacman >/dev/null; then
  echo "pacman not found: this installer is for Omarchy and other Arch Linux systems." >&2
  exit 1
fi
case "$(uname -m)" in
  x86_64) ;;
  aarch64) REPO=cloud-contacts-aarch64 ;;
  *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

# Older/manual installs may have configured the x86_64 repository on ARM.
# Remove only this installer's exact include, config and refresh hook.
if [[ $REPO == cloud-contacts-aarch64 ]]; then
  sudo=''
  (( EUID == 0 )) || sudo=sudo
  $sudo sed -i '\|^Include = /etc/pacman.d/cloud-contacts.conf$|d' /etc/pacman.conf
  $sudo rm -f /etc/pacman.d/cloud-contacts.conf
  user="${SUDO_USER:-${USER:-$(id -un)}}"
  home="$(getent passwd "$user" | cut -d: -f6)"
  [[ -z $home ]] || $sudo rm -f "$home/.config/omarchy/hooks/pre-refresh-pacman.d/cloud-contacts"
fi

echo "Adding the [$REPO] repository"
add_signed_repo "$REPO" "$RELEASES" "$SIGNING_KEY_FINGERPRINT"

# Cloud Contacts takes over from iCloud for Omarchy's Contacts app (icloud-contacts):
# the two conflict, and pacman answers its own "Remove icloud-contacts?" with no
# when nobody is asked, so take the old one out first. Its data is a cache.
if pacman -Qq icloud-contacts >/dev/null 2>&1; then
  sudo=''
  (( EUID == 0 )) || sudo=sudo
  echo "Removing icloud-contacts: Cloud Contacts replaces it"
  $sudo pacman -R --noconfirm icloud-contacts
fi

echo "Installing ${PACKAGES[*]}"
sudo=''
(( EUID == 0 )) || sudo=sudo
if command -v omarchy-pkg-add >/dev/null; then
  # Omarchy refuses direct `pacman -Syu` (system upgrades go through `omarchy update`), so install
  # the way Omarchy installs its own apps; the next `omarchy update` brings everything current.
  omarchy-pkg-add "${PACKAGES[@]}"
  # omarchy-pkg-add only adds what is missing. A package that was already
  # installed is brought to this repository's version (nothing is done where
  # it is current).
  $sudo pacman -S --needed --noconfirm "${PACKAGES[@]}"
else
  # Upgrade and install in one transaction: add_signed_repo has just synced every database, and
  # installing from those without upgrading is a partial upgrade.
  $sudo pacman -Syu --needed --noconfirm "${PACKAGES[@]}"
fi

# The agent skill, for the desktop user and as them, in their home: coding
# agents then know the command line. A skill of that name the app did not
# install is left alone, and is said below; it stops nothing.
user="${SUDO_USER:-${USER:-$(id -un)}}"
home="$(getent passwd "$user" | cut -d: -f6)" || home=''
as_user=()
if (( EUID == 0 )) && [[ -n $home && $(id -u "$user") != 0 ]]; then
  as_user=(runuser -u "$user" --)
fi
skill=''
if [[ -n $home ]] && "${as_user[@]}" env HOME="$home" PATH="$PATH:/usr/bin" cloud-contacts skill install >/dev/null 2>&1; then
  skill=1
fi

cat <<EOT

Done. Launch "Contacts" from the app launcher (Super + Space), or run: cloud-contacts
Link accounts with: cloud-contacts account add icloud|google
EOT
if [[ -n $skill ]]; then
  echo 'Coding agents have the cloud-contacts skill (take it out with: cloud-contacts skill remove)'
else
  echo 'The agent skill was not installed. To see why: cloud-contacts skill install'
fi
echo 'Updates arrive with the rest of the system: omarchy update (or pacman -Syu elsewhere)'
