#!/bin/sh
# Compiles and runs the native editor's tests.
set -eu
cd "$(dirname -- "$0")/.."
mkdir -p build
xcrun clang -fobjc-arc -Wall -Wextra -Werror -framework AppKit -framework QuartzCore -framework ImageIO -framework UniformTypeIdentifiers -Inative tests/notes_host_tests.m -o build/editor-tests
exec build/editor-tests
