#!/bin/sh

# Build Meow4k (meow4k) and the debug version (meow4k_dbg, with perft)

set -e
cd "$(dirname "$0")"
nasm -f bin -o meow4k meow4k.asm
nasm -f bin -DDEBUG -o meow4k_dbg meow4k.asm
chmod +x meow4k meow4k_dbg
for f in meow4k; do
    size=$(wc -c < "$f")
    echo "$f: $size bytes (límit 4096)"
    [ "$size" -le 4096 ] || { echo "ERROR: $f exceeds 4096 bytes"; exit 1; }
done