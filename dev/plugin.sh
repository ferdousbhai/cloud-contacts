#!/usr/bin/env bash
# The shell panel's checks (manifest.json, plugin/): the manifest against Omarchy's own validator, taken of the
# repository as `omarchy plugin add` clones it; what the plugin's files must hold to (every Text plain, no timer
# that repeats, English for every string asked for, one fixed command handed to the bar); qmllint; and the scenes in
# dev/plugin/shell.qml, which load the real panel offscreen in a Quickshell of its own and drive it with key events
# against dev/plugin/fake-cloud-contacts, dev/plugin/fake-wl-copy and dev/plugin/fake-uwsm-app. No account, cache, network or display is
# needed; the running shell, the installed plugins and the real clipboard are never touched, and the people in it
# are made up.
#
#   dev/plugin.sh                                  every check
#   dev/plugin.sh --look DIR [--theme NAME|DIR] [--scale N]
#                                                  pictures of the panel's views, for looking at layout; N times
#                                                  the pixels (preview.png is `--scale 2`'s list.png)
#
# Needs an Omarchy shell (OMARCHY_PATH, default /usr/share/omarchy; a checkout of omacom/omarchy works), quickshell,
# qmllint (qt6-declarative) and jq.
set -euo pipefail
cd "$(dirname "$0")/.."

root=$PWD
plugin=$root/plugin
look="" theme="" scale=1
while (($#)); do
  case $1 in
    --look) look=$2; shift 2 ;;
    --theme) theme=$2; shift 2 ;;
    --scale) scale=$2; shift 2 ;;
    *) echo "usage: dev/plugin.sh [--look DIR [--theme NAME|DIR] [--scale N]]" >&2; exit 2 ;;
  esac
done
[[ $scale =~ ^[1-4]$ ]] || { echo "dev/plugin.sh: --scale takes 1 to 4." >&2; exit 2; }

omarchy=${OMARCHY_PATH:-/usr/share/omarchy}
[[ -f $omarchy/shell/Commons/Translations.qml ]] || {
  echo "dev/plugin.sh: no Omarchy shell in $omarchy; set OMARCHY_PATH to an Omarchy installation or a checkout of it." >&2
  exit 1
}
# Qt 6's, which Arch keeps out of PATH; a plain `qmllint` may be an older Qt's.
qmllint=/usr/lib/qt6/bin/qmllint
[[ -x $qmllint ]] || qmllint=$(command -v qmllint6 || command -v qmllint || echo qmllint)
for tool in "$qmllint" quickshell jq; do
  command -v "$tool" >/dev/null || { echo "dev/plugin.sh: $tool is missing (packages: qt6-declarative, quickshell, jq)." >&2; exit 1; }
done

# Short: Quickshell puts a socket under the runtime directory, and a socket's path has little room.
work=$(mktemp -d /tmp/contacts-plugin.XXXXXX)
trap 'rm -rf "$work"' EXIT

# A Quickshell configuration that is the shell's own modules plus the harness; `qs.Commons` and `qs.Ui` resolve
# against it at run time, and against the `qs` link for qmllint.
mkdir -p "$work/config" "$work/imports" "$work/runtime"
chmod 700 "$work/runtime"
# First in the scenes' PATH: the real uwsm-app would start what it is given in this desktop's session.
mkdir "$work/bin"
cp dev/plugin/fake-uwsm-app "$work/bin/uwsm-app"
for item in "$omarchy"/shell/*; do
  [[ $(basename "$item") == shell.qml ]] || ln -s "$item" "$work/config/$(basename "$item")"
done
cp dev/plugin/shell.qml "$work/config/shell.qml"
ln -s "$omarchy/shell" "$work/imports/qs"

# Scenes read English, whatever language this desktop is set to, and are drawn in this desktop's theme unless
# another is named: from a scratch home holding only its palette, so nothing of the real one is read or written.
printf 'en\n' > "$work/language"
home=$work/home
mkdir -p "$home/.local/state/omarchy/current/theme" "$home/.config/omarchy"
colors=""
if [[ -n $theme ]]; then
  for dir in "$theme" "$HOME/.config/omarchy/themes/$theme" "$omarchy/themes/$theme"; do
    [[ -f $dir/colors.toml ]] && { colors=$dir/colors.toml; break; }
  done
  [[ -n $colors ]] || { echo "dev/plugin.sh: no theme $theme with a colors.toml." >&2; exit 1; }
elif [[ -f $HOME/.local/state/omarchy/current/theme/colors.toml ]]; then
  colors=$HOME/.local/state/omarchy/current/theme/colors.toml
fi
[[ -z $colors ]] || cp "$colors" "$home/.local/state/omarchy/current/theme/colors.toml"

# Runs one scene: its name, the stand-in's mode, where to save a picture of how it ended, and the command to run
# as `cloud-contacts` (the stand-in, unless the scene is about there being none).
scene() {
  local name=$1 mode=${2:-ok} shot=${3:-} command=${4:-$root/dev/plugin/fake-cloud-contacts} log=$work/$1.log
  mkdir -p "$work/$name.cwd"
  (
    # Anything a value shaped like a command would do, it would do here.
    cd "$work/$name.cwd"
    env -i PATH="$work/bin:$PATH" HOME="$home" XDG_STATE_HOME="$home/.local/state" XDG_CONFIG_HOME="$home/.config" \
      XDG_RUNTIME_DIR="$work/runtime" OMARCHY_PATH="$omarchy" OMARCHY_LANGUAGE_FILE="$work/language" \
      QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_SCALE_FACTOR="$scale" LANG=C.UTF-8 \
      CONTACTS_PLUGIN="$plugin" CONTACTS_COMMAND="$command" CONTACTS_COPY="$root/dev/plugin/fake-wl-copy" \
      CONTACTS_SCENE="$name" CONTACTS_SHOT="$shot" CONTACTS_FAKE_MODE="$mode" \
      CONTACTS_FAKE_LOG="$work/$name.calls" CONTACTS_FAKE_CLIP="$work/$name.clip" \
      timeout 90 quickshell -p "$work/config" --no-color >"$log" 2>&1 </dev/null || true
  )
  # Anything the plugin's own files warn about counts, even when the scene's assertions pass.
  local problems
  problems=$(grep -E "WARN|ERROR" "$log" | grep -F "$plugin" | sed -E 's/^ *(WARN|ERROR)[^:]*: //' | sort -u || true)
  if [[ -n $(ls -A "$work/$name.cwd") ]]; then
    problems+=$'\n'"something the panel ran wrote: $(ls -A "$work/$name.cwd" | tr '\n' ' ')"
  fi
  if grep -q "HARNESS_OK $name" "$log" && [[ -z $problems ]]; then
    echo "ok   $name${shot:+  $shot}"
  else
    echo "FAIL $name"
    grep -o "HARNESS_FAIL.*" "$log" || true
    [[ -z $problems ]] || echo "$problems"
    grep -q "HARNESS_" "$log" || tail -n 15 "$log"
    return 1
  fi
}

# Each scene is a Quickshell of its own with its own log, so they run side by side: `beside` starts one, and `gather`
# waits for them all and prints what each said, in the order they were started.
failed=0 names=() pids=()
beside() {
  : > "$work/$1.calls"
  scene "$@" >"$work/$1.out" 2>&1 &
  names+=("$1") pids+=($!)
}
gather() {
  local i
  for i in "${!pids[@]}"; do
    wait "${pids[i]}" || failed=1
    cat "$work/${names[i]}.out"
  done
  names=() pids=()
}

if [[ -n $look ]]; then
  mkdir -p "$look"
  look=$(realpath "$look")
  beside look-list ok "$look/list.png"
  beside look-contact ok "$look/contact.png"
  beside look-copied ok "$look/copied.png"
  beside look-start ok "$look/start.png"
  beside look-many ok "$look/many.png"
  beside look-no-match ok "$look/no-match.png"
  beside look-not-installed ok "$look/not-installed.png" "$work/no-such-cloud-contacts"
  beside look-no-account unlinked "$look/no-account.png"
  beside look-signed-out signed-out "$look/signed-out.png"
  beside look-failing failing "$look/failing.png"
  gather
  exit $failed
fi

echo "Manifest"
# Omarchy's own check, of the folder a plugin is installed as: the repository as git has it, which is what
# `omarchy plugin add` clones and then validates whole. It refuses a symbolic link anywhere in it, so the repository
# may hold none.
jq -e '.id == "ferdousbhai.cloud-contacts" and .entryPoints.panel == "plugin/Panel.qml" and .entryPoints.barWidget == "plugin/Widget.qml"' \
  manifest.json >/dev/null || { echo "FAIL manifest.json names another plugin or other entry points"; exit 1; }
# The plugin marketplace takes an id of at most 128 characters, a name, author and license of at most 120, a version of
# at most 64 and a description of at most 500.
jq -e '(.id | length) <= 128 and (.name | length) <= 120 and (.author | length) <= 120 and (.license | length) <= 120
  and (.version | length) <= 64 and (.description | length) <= 500' \
  manifest.json >/dev/null || { echo "FAIL manifest.json: a field is longer than the plugin marketplace takes"; exit 1; }
as_cloned=$work/as-cloned
mkdir "$as_cloned"
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  links=$(git ls-files -s | awk '$1 == 120000 { print $4 }')
  [[ -z $links ]] || { echo "FAIL the repository holds symbolic links, and Omarchy installs no plugin that has one: $links"; exit 1; }
  git ls-files -z --cached --others --exclude-standard | while IFS= read -r -d '' file; do
    [[ -e $file ]] || continue
    mkdir -p "$as_cloned/$(dirname "$file")"
    cp -P "$file" "$as_cloned/$file"
  done
else
  cp -r manifest.json plugin "$as_cloned/"
fi
"$omarchy/bin/omarchy-plugin-validate" "$as_cloned" || { echo "FAIL omarchy plugin validate"; exit 1; }
echo "ok   omarchy plugin validate, on the repository as it is cloned"

echo "Plugin files"
# Every catalog is a flat object of strings, or for a string that counts, of the forms its language has; and English
# has every string the plugin asks for.
for catalog in "$plugin"/i18n/*.json; do
  jq -e 'type == "object" and all(.[]; type == "string" or (type == "object" and has("other") and all(.[]; type == "string")))' \
    "$catalog" >/dev/null || { echo "FAIL $catalog is not a flat catalog"; exit 1; }
done
while IFS= read -r key; do
  jq -e --arg k "$key" 'has($k)' "$plugin/i18n/en.json" >/dev/null || { echo "FAIL en.json lacks '$key'"; exit 1; }
done < <(grep -ohE 'strings\.tn?\("[^"]*"' "$plugin"/*.qml | sed 's/.*("//; s/"$//' | sort -u)
while IFS= read -r key; do
  grep -qF "\"$key\"" "$plugin"/*.qml || { echo "FAIL en.json has '$key', which nothing shows"; exit 1; }
done < <(jq -r 'keys[]' "$plugin/i18n/en.json")
# A Text reads its words as markup unless told not to, and the panel's words are an address book's: every Text the
# plugin writes says it is plain, on its next line.
for qml in "$plugin"/*.qml; do
  if awk '/(^|[^A-Za-z_.])Text \{/ { getline next_line; if (next_line !~ /textFormat: Text\.PlainText/) { print FILENAME ":" NR ": " $0; bad = 1 } } END { exit !bad }' "$qml"; then
    echo "FAIL a Text that is not plain text"
    exit 1
  fi
done
# A timer that repeats is a poll, and the plugin has nothing to poll.
if grep -n 'repeat: *true' "$plugin"/*.qml; then
  echo "FAIL the plugin polls"
  exit 1
fi
# The plugin talks to nothing but the commands it runs.
if grep -nE 'XMLHttpRequest|WebSocket|https?://|fetch\(' "$plugin"/*.qml "$plugin"/*.js; then
  echo "FAIL the plugin names something on a network"
  exit 1
fi
# The bar is handed one command, whose every word is written in the file; the panel starts three, each a fixed
# script with the command and its arguments as positional parameters. The one argument that is not the panel's own
# words or what was typed is a contact's ID for the window, and only through `Contacts.contactId`.
ran=$(grep -ohE '\.run\(.*\)' "$plugin"/*.qml)
[[ $ran == ".run(\"omarchy-shell shell toggle ferdousbhai.cloud-contacts '{}'\")" ]] \
  || { echo "FAIL the bar is handed: $ran"; exit 1; }
scripts=$(grep -ohE "\"/bin/sh\", \"-c\",.*|^ *'if \[.*|^ *\+ 'command -v.*|^ *backend\.command, .*" "$plugin"/*.qml | sed 's/^ *//')
expected=$(cat <<'SCRIPTS'
"/bin/sh", "-c", 'exec "$0" "$@"', backend.command].concat(argv)
"/bin/sh", "-c",
'if [ -n "$1" ] && "$0" open --help 2>/dev/null | grep -q CONTACT_ID; then set -- open "$1"; else set -- open; fi; '
+ 'command -v uwsm-app >/dev/null 2>&1 && exec uwsm-app -- "$0" "$@"; exec "$0" "$@"',
backend.command, Contacts.contactId(contactId)])
"/bin/sh", "-c", 'exec "$0"', backend.copyCommand]
SCRIPTS
)
[[ $scripts == "$expected" ]] || { echo "FAIL the panel's commands are no longer the ones checked here:"; echo "$scripts"; exit 1; }
[[ $(grep -cE 'execDetached|command: *\[|\.command = ' "$plugin"/*.qml | awk -F: '{ n += $2 } END { print n }') == 3 ]] \
  || { echo "FAIL the panel starts a command this check has not read"; exit 1; }
echo "ok   catalogs, plain text, no polling, no network, fixed commands"

echo "qmllint"
# Two kinds of warning are the shell's typing and qmllint's reach, not mistakes here: the shell declares Style.font,
# Style.spacing and Style.bar as plain QtObjects, so their tokens look undeclared, and qmllint does not read what a
# JavaScript file (Contacts.js) declares. Everything else qmllint says fails the check.
lint=$("$qmllint" -I "$work/imports" "$plugin"/*.qml 2>&1 | awk '
  /^(Warning|Error|Info):/ {
    header = $0; getline source
    if (header ~ /not found on type "QObject"/) {
      split(header, part, ":"); before = substr(source, 1, part[4] - 1)
      if (before ~ /Style\.(font|spacing|bar)\.$/) next
    }
    if (header ~ /not found on type "Contacts"/) next
    print header; print source
  }') || true
if [[ -n $lint ]]; then
  echo "$lint"
  echo "FAIL qmllint"
  exit 1
fi
echo "ok   $(ls "$plugin"/*.qml | wc -l) files"

echo "Panel scenes"
for name in search-and-copy email-and-number escape typing words-are-one-argument no-match many no-values open-app \
  open-contact timeout copy-fails forgets; do
  beside "$name"
done
beside open-contact-older-app old-app
beside hostile-id hostile
beside not-installed ok "" "$work/no-such-cloud-contacts"
beside no-account unlinked
beside signed-out signed-out
beside failing failing
beside hostile hostile
gather

((failed == 0)) || { echo "Plugin checks failed."; exit 1; }
echo "Plugin checks passed."
