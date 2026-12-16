#!/usr/bin/env bash
# Builds the release fff-nav-match binary and copies it to ../bin/.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

# Remap absolute build paths so the committed binary carries no username.
# rustc gives precedence to the LAST matching prefix, so broad prefixes come
# first and the more specific ones after them.
export RUSTFLAGS="${RUSTFLAGS:-} \
--remap-path-prefix=$HOME=/home/user \
--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/cargo \
--remap-path-prefix=$(rustc --print sysroot)=/rustc \
--remap-path-prefix=$(pwd)=/src"

cargo build --release
mkdir -p ../bin
cp target/release/fff-nav-match ../bin/fff-nav-match
echo "built ../bin/fff-nav-match"
