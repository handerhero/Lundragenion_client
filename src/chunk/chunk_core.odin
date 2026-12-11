package chunk

// =====================================================================
// ЕДИНОЕ ЯДРО ЧАНКОВ для клиента и сервера: константы, Мортон-раскладка, Chunk_Header, доступ к блокам.
// Хранилище — chunk_store.odin. Всё, что есть только на одной стороне (регионы/zlib на сервере,
// меш и GPU на клиенте), живёт вне этого пакета.
// =====================================================================

CHUNK_EDGE        :: 32
TILE_EDGE         :: 4
TILES_PER_EDGE    :: CHUNK_EDGE / TILE_EDGE                            // 8
TILES_PER_CHUNK   :: TILES_PER_EDGE * TILES_PER_EDGE * TILES_PER_EDGE // 512
BLOCKS_PER_TILE   :: TILE_EDGE * TILE_EDGE * TILE_EDGE                // 64
CHUNK_BLOCK_COUNT :: TILES_PER_CHUNK * BLOCKS_PER_TILE                // 32768

TILE_BYTES  :: BLOCKS_PER_TILE * size_of(Block) // 128 байт (2 cache line)
CHUNK_BYTES :: TILES_PER_CHUNK * TILE_BYTES      // 64 KiB

// Раскладка Chunk_Header.flags (общая для клиента и сервера, биты не пересекаются):
//   бит 0      — CHUNK_FLAG_DIRTY: чанк изменён (ставит chunk_set_block; сервер по нему решает, писать ли регион)
//   биты 1..7  — зарезервированы под общие флаги
//   биты 8..31 — только клиент (меш, соседи — см. chunk_pipeline.odin)
CHUNK_FLAG_DIRTY :: 1 << 0

// ---------------------------------------------------------------------------
// Мортон-порядок (Z-order)
// ---------------------------------------------------------------------------

@(private)
morton_split_3d :: #force_inline proc "contextless" (n: u32) -> u32 {
    x := n & 0x3ff
    x = (x | (x << 16)) & 0x030000ff
    x = (x | (x <<  8)) & 0x0300f00f
    x = (x | (x <<  4)) & 0x030c30c3
    x = (x | (x <<  2)) & 0x09249249
    return x
}

@(private)
morton_compact_3d :: #force_inline proc "contextless" (n: u32) -> u32 {
    x := n & 0x09249249
    x = (x | (x >>  2)) & 0x030c30c3
    x = (x | (x >>  4)) & 0x0300f00f
    x = (x | (x >>  8)) & 0x030000ff
    x = (x | (x >> 16)) & 0x000003ff
    return x
}

// XYZ (0..1023) -> индекс Мортона
morton_encode_3d :: #force_inline proc "contextless" (x, y, z: u32) -> u32 {
    return (morton_split_3d(z) << 2) |
           (morton_split_3d(y) << 1) |
            morton_split_3d(x)
}

// Индекс Мортона -> XYZ
morton_decode_3d :: #force_inline proc "contextless" (code: u32) -> (x, y, z: u32) {
    x = morton_compact_3d(code)
    y = morton_compact_3d(code >> 1)
    z = morton_compact_3d(code >> 2)
    return
}

// ---------------------------------------------------------------------------
// Структуры
// ---------------------------------------------------------------------------

Block :: u16

Tile :: struct #align(128) {
    blocks: [BLOCKS_PER_TILE]Block,
}
#assert(size_of(Tile) == TILE_BYTES)

Chunk_Tiles :: [TILES_PER_CHUNK]Tile
#assert(size_of(Chunk_Tiles) == CHUNK_BYTES)

Chunk_Coord :: [3]i32

Chunk_Header :: struct {
    coord:   Chunk_Coord,
    tiles:   ^Chunk_Tiles,
    flags:   u32,
    version: u32,
}

// ---------------------------------------------------------------------------
// Доступ к блокам через Мортон-порядок
// ---------------------------------------------------------------------------

@(private)
tile_slot_of :: #force_inline proc(lx, ly, lz: int) -> (slot: u32, block_local: int) {
    slot = morton_encode_3d(u32(lx >> 2), u32(ly >> 2), u32(lz >> 2))
    block_local = (lx & 3) + (ly & 3) * TILE_EDGE + (lz & 3) * TILE_EDGE * TILE_EDGE
    return
}

chunk_get_block :: #force_inline proc(hdr: ^Chunk_Header, lx, ly, lz: int) -> Block {
    slot, block_local := tile_slot_of(lx, ly, lz)
    return hdr.tiles[slot].blocks[block_local]
}

chunk_set_block :: #force_inline proc(hdr: ^Chunk_Header, lx, ly, lz: int, value: Block) {
    slot, block_local := tile_slot_of(lx, ly, lz)
    hdr.tiles[slot].blocks[block_local] = value
    hdr.version += 1
    hdr.flags   |= CHUNK_FLAG_DIRTY
}
