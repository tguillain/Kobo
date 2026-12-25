#!/bin/zsh
# Kōbō on demo projects, apart from the installed copy.
#
#   scripts/demo/demo.sh build                              generate and build KoboDemo
#   scripts/demo/demo.sh capture <screen> <file.png> [WxH]  picture of one screen, then quits
#   scripts/demo/demo.sh run <screen> [WxH]                 open one screen and leave it open
#   scripts/demo/demo.sh clean                              forget KoboDemo in LaunchServices, and its preferences
#
# KOBO_DEMO_DO plays steps in the window before the picture, without touching the pointer or the keyboard of the Mac:
#   KOBO_DEMO_DO="click 300,325; wait 1; type bonjour; key return" scripts/demo/demo.sh capture toile out.png
# KOBO_DEMO_ASK="ls wait:2 write+edit" picks what Claude asks for on the autorisation screen, or on a card of the canvas:
# one after the other, or together with « + ». On the canvas, « ls / rm » has another session of the project ask as well.
# The names are in scripts/demo/claude.
# KOBO_DEMO_LONG=1 adds a project where every text is too long, KOBO_DEMO_EMPTY=1 starts without any session.
# What the window sends to claude is kept in build/demo/home-<screen>/claude-received.jsonl, and its answers to the requests,
# in short, in claude-answers.txt. KOBO_DEMO_HOME is another folder for them, to run several copies at once.
#
# Screens: toile, fiche, fiche-sessions, fiche-regles, fiche-workflow, autorisation, bilan, tableau, workflow,
# workflow-editeur, workflow-vide, compagnon.
set -euo pipefail
root=${0:A:h:h:h}
app=$root/build/Build/Products/Debug/KoboDemo.app
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

prepare() {
    screen=$1
    home_folder=${KOBO_DEMO_HOME:-$root/build/demo/home-$screen}
    extra=()
    export KOBO_DEMO_SCREEN=$screen
    case $screen in
        autorisation) extra=(--asking); KOBO_DEMO_SCREEN=session ;;
        bilan) KOBO_DEMO_SCREEN=session ;;
    esac
    [[ -n ${KOBO_DEMO_LONG:-} ]] && extra+=(--long)
    [[ -n ${KOBO_DEMO_EMPTY:-} ]] && extra+=(--empty)
    python3 "$root/scripts/readme-demo.py" "$home_folder" $extra >/dev/null
    # The pictures of the screens and the preferences go to the demo home as well.
    export KOBO_HOME=$home_folder CFFIXED_USER_HOME=$home_folder KOBO_CLAUDE=$root/scripts/demo/claude
    [[ -n ${2:-} ]] && export KOBO_DEMO_SIZE=$2
    return 0
}

photograph() {
    # Now and then the system refuses a picture: ask again before giving up.
    for _ in 1 2 3; do
        screencapture -x -o -l "$1" "$2" && break
        sleep 0.5
    done
    [[ -f $2 ]] || { echo "Pas d'image de la fenêtre $1." >&2; return 0; }
    # Same colour space as the mockups, so the values can be compared.
    sips -m "/System/Library/ColorSync/Profiles/sRGB Profile.icc" "$2" >/dev/null
}

case ${1:-} in
    build)
        mkdir -p "$root/build/demo"
        xcodegen generate --quiet --spec "$root/scripts/demo/project.yml" --project "$root/build/demo"
        xcodebuild -project "$root/build/demo/KoboDemo.xcodeproj" -scheme KoboDemo -configuration Debug \
            -derivedDataPath "$root/build" build
        "$lsregister" -u "$app" || true
        ;;
    run)
        prepare "$2" "${3:-}"
        exec "$app/Contents/MacOS/KoboDemo"
        ;;
    capture)
        prepare "$2" "${4:-}"
        export KOBO_DEMO_STILL=1
        output=$(mktemp)
        "$app/Contents/MacOS/KoboDemo" >"$output" 2>/dev/null &
        process=$!
        trap 'kill $process 2>/dev/null || true; rm -f "$output"' EXIT
        for _ in {1..300}; do
            grep -q '^WINDOW' "$output" && break
            kill -0 $process 2>/dev/null || { echo "KoboDemo s'est arrêté." >&2; exit 1; }
            sleep 0.1
        done
        window=$(awk '/^WINDOW/ { print $2; exit }' "$output")
        [[ -n $window ]] || { echo "Aucune fenêtre après 30 s." >&2; exit 1; }
        # The local AI takes a few seconds to write the summary of the project page.
        case $2 in fiche*) pause=12 ;; *) pause=1 ;; esac
        sleep "${KOBO_DEMO_WAIT:-$pause}"
        mkdir -p "${3:h}"
        photograph "$window" "$3"
        # A sheet, a popover or a window opened by KOBO_DEMO_DO is a picture of its own.
        index=2
        for over in $(awk '/^OVER/ { print $2 }' "$output"); do
            photograph "$over" "${3:r}-$index.png"
            index=$((index + 1))
        done
        cat "$output"
        ;;
    clean)
        "$lsregister" -u "$app" || true
        defaults delete com.tguillain.kobo.demo 2>/dev/null || true
        ;;
    *)
        sed -n '2,19p' "$0"
        exit 1
        ;;
esac
