#!/bin/sh
# Regenerate the Staunton piece meshes (src/tk/gl_piece_data.h), the sprite
# PNGs (img/pieces_3d), the WebGL viewer meshes (web3d/pieces/pieces.bin) and, with PREVIEW=dir, lineup/knight preview renders.
#   sh tools/blender-pieces/regen.sh         # header + sprites
#   PREVIEW=tests/tmp-app/blender-pieces sh tools/blender-pieces/regen.sh
# This replaces all six pieces in pieces.bin; run tools/sculta-pieces/build.py afterwards to put the sculta ones back.
# Then: find src -name 'tk_glboard*.o' -delete && make -C src
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
blender=${BLENDER:-blender}
set -- --header "$root/src/tk/gl_piece_data.h" --web "$root/web3d/pieces/pieces.bin" --sprites "$root/img/pieces_3d" --samples "${SAMPLES:-128}"
[ -n "$PREVIEW" ] && set -- "$@" --preview "$PREVIEW"
"$blender" -b --factory-startup --python "$here/pieces.py" -- "$@"
