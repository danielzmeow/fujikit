#!/usr/bin/env bash
# Compare a trusted AAR with the pinned, unmodified source objects in a local checkout.
set -euo pipefail
if [[ $# != 2 || ! -f "$1" || ! -d "$2" ]]; then
    echo "Usage: bash check.sh PATH_TO_STARTER.aar PATH_TO_SHUTTERLINE_CHECKOUT" >&2
    exit 2
fi
case "$1" in
    /*) aar="$1" ;;
    *) aar="$PWD/$1" ;;
esac
checkout="$2"
kit="$(cd "$(dirname "$0")" && pwd)"
for tool in git unzip kotlinc java; do
    command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 2; }
done

umask 077
work="$(mktemp -d "${TMPDIR:-/tmp}/recipe-parity.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
revision=e2466e1569063b1560df92e25168b5ee5c419a55
src=app/src/main/java/dev/revaas/shutterline
read_source() {
    local object="$revision:$src/$1" expected="$2"
    if ! git --no-replace-objects -C "$checkout" cat-file blob "$object" > "$work/${1##*/}"; then
        echo "Provide a checkout with the pinned source revision from REPORT.md." >&2
        exit 2
    fi
    if [[ "$(git hash-object --no-filters "$work/${1##*/}")" != "$expected" ]]; then
        echo "Unexpected upstream source contents." >&2
        exit 2
    fi
}
read_source profiles/Settings.kt c85041e61e295daf051b17d4d1da5da7f6e96691
read_source ptp/CameraCodec.kt 9e38dc99379c5743652c38b7d37ddb09f6e54cf4
unzip -p "$aar" classes.jar > "$work/classes.jar"
test -s "$work/classes.jar"
kotlinc -jvm-target 1.8 -classpath "$work/classes.jar" \
    "$work/Settings.kt" "$work/CameraCodec.kt" "$kit/Parity.kt" \
    -include-runtime -d "$work/parity.jar"
java -Xmx256m -cp "$work/classes.jar:$work/parity.jar" ParityKt
