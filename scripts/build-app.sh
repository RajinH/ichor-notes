#!/bin/sh
# Builds build/Ichor.app. --debug and --live build separate apps beside it, with their own settings.
set -eu

project_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
build_dir="$project_dir/build"
mode=${1:-}
case "$mode" in
    --debug) build_dir="$build_dir/debug"; label=Debug; set -- ;;
    --live) build_dir="$build_dir/live"; label=Live; set -- --export-rt --state-type ichor.DrawFrame ;;
    "") set -- ;;
    *) printf 'Usage: %s [--debug|--live]\n' "$0" >&2; exit 2 ;;
esac
app_dir="$build_dir/Ichor.app"
contents="$app_dir/Contents"

cd "$project_dir"
mkdir -p "$contents/MacOS" "$contents/Resources"

cp resources/Info.plist "$contents/Info.plist"
if [ -n "$mode" ]; then
    "${BLOOD:-blood}" build --frozen --dev --symbols "$@" -o "$build_dir/Ichor"
    cp "$build_dir/Ichor" "$contents/MacOS/Ichor"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier io.github.rajinh.ichor.${mode#--}" "$contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName Ichor $label" "$contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleName Ichor $label" "$contents/Info.plist"
else
    "${BLOOD:-blood}" build --frozen -o "$contents/MacOS/Ichor"
fi
cp resources/Ichor.icns "$contents/Resources/Ichor.icns"
cp resources/LICENSE-BLOOD "$contents/Resources/Blood-LICENSE.txt"
cp resources/UNICODE-LICENSE.txt "$contents/Resources/UNICODE-LICENSE.txt"

/usr/bin/plutil -lint "$contents/Info.plist"
/usr/bin/codesign --force --sign - "$app_dir"
/usr/bin/codesign --verify --strict "$app_dir"
printf '%s\n' "$app_dir"
