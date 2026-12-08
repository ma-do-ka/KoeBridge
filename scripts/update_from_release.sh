#!/usr/bin/env bash
# Explicit, interactive source-code update for KoeBridge only. The app must
# be quit first; do not turn this script into a silent elevated installer.
set -euo pipefail

if [[ "${1:-}" == "--syntax-check" ]]; then
  echo "KoeBridge source updater syntax OK"
  exit 0
fi

TAG="${1:-}"
if [[ ! "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+[a-z]?$ ]]; then
  echo "ERROR: expected an exact stable tag, e.g. v1.0.1d" >&2
  exit 1
fi

export GIT_TERMINAL_PROMPT=0
ROOT="$HOME/KoeBridge"
if [[ -L "$ROOT" || ! -d "$ROOT/.git" ]]; then
  echo "ERROR: $ROOT must be a real Git checkout directory. Follow the README installation guide." >&2
  exit 1
fi
if pgrep -x KoeBridge >/dev/null 2>&1; then
  echo "ERROR: Quit KoeBridge from the menu bar before updating." >&2
  exit 1
fi

cd "$ROOT"
ORIGIN="$(git remote get-url origin)"
case "${ORIGIN%.git}" in
  https://github.com/ma-do-ka/KoeBridge|git@github.com:ma-do-ka/KoeBridge) ;;
  *) echo "ERROR: refusing nonofficial Git remote: $ORIGIN" >&2; exit 1 ;;
esac

if [[ "$(git branch --show-current)" != "main" ]]; then
  echo "ERROR: switch to main after saving your work; updater will not replace another branch." >&2
  exit 1
fi
if [[ -n "$(git status --porcelain --untracked-files=normal)" ]]; then
  echo "ERROR: local modifications exist. Back them up or commit them first." >&2
  exit 1
fi

echo "[KoeBridge] Fetching the selected stable tag $TAG"
git -c core.hooksPath=/dev/null fetch --no-tags origin "refs/tags/$TAG:refs/tags/$TAG"
TARGET="$(git rev-parse "refs/tags/$TAG^{commit}")"
git merge-base --is-ancestor HEAD "$TARGET" || { echo "ERROR: target is behind or divergent." >&2; exit 1; }
META="$(mktemp)"
trap 'rm -f "$META"' EXIT
git show "$TARGET:scripts/Info.plist" > "$META"
read_info() { /usr/libexec/PlistBuddy -c "Print :$1" "$2"; }
EXPECTED_BUILD="$(read_info CFBundleVersion "$META")"
[[ "$EXPECTED_BUILD" =~ ^[1-9][0-9]*$ ]]
check_info() {
  test "$(read_info CFBundleIdentifier "$1")" = dev.koebridge.app &&
    test "$(read_info KoeBridgeReleaseLabel "$1")" = "${TAG#v}" &&
    test "$(read_info CFBundleVersion "$1")" = "$EXPECTED_BUILD"
}
check_info "$META"
git -c core.hooksPath=/dev/null merge --ff-only --no-edit "$TARGET"
test "$(git rev-parse HEAD)" = "$TARGET"
check_info scripts/Info.plist
unset KOEBRIDGE_BUILD_OUTPUT
bash scripts/verify_and_build.sh
test ! -L dist/KoeBridge.app
codesign --verify --deep --strict dist/KoeBridge.app
check_info dist/KoeBridge.app/Contents/Info.plist
if pgrep -x KoeBridge >/dev/null 2>&1; then
  echo "ERROR: KoeBridge started during update; aborting launch." >&2
  exit 1
fi
open dist/KoeBridge.app
