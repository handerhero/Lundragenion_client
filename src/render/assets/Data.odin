package assets

import "core:image"

TILES_PER_ROW     :: 256
MAX_TILES         :: TILES_PER_ROW * TILES_PER_ROW
FACES_PER_BLOCK   :: 6
MIP_LEVELS_COUNT  :: 5
SOURCE_TEX_WIDTH  :: 16
SOURCE_TEX_HEIGHT :: 96

Obj_Vertex :: struct {
    pos:   [3]f32,
    color: [3]f32,
}

Tile_Pyramid :: struct {
    mips: [MIP_LEVELS_COUNT][]byte,
}

Atlas :: struct {
    levels: [MIP_LEVELS_COUNT]^image.Image,
}