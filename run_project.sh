#!/bin/sh

set -e
cd "$(dirname "$0")"

odin run . -extra-linker-flags:"-L./libs"
