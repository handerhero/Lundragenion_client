package world_client

import ck "../chunk"
import ct "../contracts"
import "../physics"
import tasks "../../AspidTS/aspid_tasks"

// Стриминг чанков
MIN_RENDER_RADIUS      :: i32(2)
MAX_RENDER_RADIUS      :: i32(16)
CHUNK_LOAD_RADIUS      :: 3
CHUNK_UNLOAD_MARGIN    :: 2
CHUNK_WORLD_MIN_Y      :: -1023
CHUNK_WORLD_MAX_Y      :: 1024
MAX_REQUESTS_PER_FRAME :: 2
REQUEST_TIMEOUT_SEC    :: 2.0
MAX_REQUEST_ATTEMPTS   :: 5
SCAN_INTERVAL_SEC      :: 0.1

// Клиентские биты Chunk_Header.flags
CHUNK_FLAG_HAS_MESH       :: u32(1 << 1)
CHUNK_FLAG_NEIGHBOR_SHIFT :: 8
CHUNK_FLAG_NEIGHBOR_MASK  :: u32(0b0011_1111) << CHUNK_FLAG_NEIGHBOR_SHIFT
CHUNK_FLAG_VIS_SHIFT      :: 14
CHUNK_FLAG_VIS_MASK       :: u32(0x7FFF) << CHUNK_FLAG_VIS_SHIFT
CHUNK_FLAG_VIS_VALID      :: u32(1 << 29)

// Мешинг и LUT
BLOCK_AIR :: ck.Block(0)
Geometry_Buffer :: [98304]u64

FACE_XP :: 0
FACE_XM :: 1
FACE_YP :: 2
FACE_YM :: 3
FACE_ZP :: 4
FACE_ZM :: 5

MISSING_NEIGHBOR_IS_SOLID :: false
MISSING_FILL :: ck.Block(0xFFFF) when MISSING_NEIGHBOR_IS_SOLID else BLOCK_AIR

MESH_PAD  :: ck.CHUNK_EDGE + 2
MESH_PAD2 :: MESH_PAD * MESH_PAD
MESH_PAD3 :: MESH_PAD2 * MESH_PAD

PASS_COUNT :: 3

LUT_PASS_MASK :: u8(0x03)
LUT_OPAQUE    :: u8(1 << 2)
LUT_SOLID     :: u8(1 << 3)
LUT_LIQUID    :: u8(1 << 4)
INTERIOR_6X6  :: u64(0x01E79E780)

@(rodata)
NEIGHBOR_DIRS := [6]ck.Chunk_Coord{
    { 1, 0, 0}, {-1, 0, 0},
    { 0, 1, 0}, { 0,-1, 0},
    { 0, 0, 1}, { 0, 0,-1},
}

@(rodata)
FACE_NORMALS := [6][3]int{
    { 1,  0,  0}, {-1,  0,  0},
    { 0,  1,  0}, { 0, -1,  0},
    { 0,  0,  1}, { 0,  0, -1},
}

@(rodata)
FACE_BASIS_W := [6][3]int{
    {0, 0, 1}, {0, 0, 1},
    {1, 0, 0}, {1, 0, 0},
    {1, 0, 0}, {1, 0, 0},
}

@(rodata)
FACE_BASIS_H := [6][3]int{
    {0, 1, 0}, {0, 1, 0},
    {0, 0, 1}, {0, 0, 1},
    {0, 1, 0}, {0, 1, 0},
}

@(rodata)
FACE_DIR_IDX := [6]int{14, 12, 16, 10, 22, 4}

@(rodata)
PAIR_BIT := [6][6]u16{
    {0,     1<<0,  1<<1,  1<<2,  1<<3,  1<<4},
    {1<<0,  0,     1<<5,  1<<6,  1<<7,  1<<8},
    {1<<1,  1<<5,  0,     1<<9,  1<<10, 1<<11},
    {1<<2,  1<<6,  1<<9,  0,     1<<12, 1<<13},
    {1<<3,  1<<7,  1<<10, 1<<12, 0,     1<<14},
    {1<<4,  1<<8,  1<<11, 1<<13, 1<<14, 0},
}

Mesh_Scratch :: struct {
    padded:   [MESH_PAD3]ck.Block,
    quads:    [PASS_COUNT]Geometry_Buffer,
    rt_words: [ck.CHUNK_BLOCK_COUNT / 2]u32,
}

Space_Stats :: struct {
    loaded:      int,
    requested:   int,
    unavailable: int,
    unknown:     int,
    total_store: int,
}

Chunk_State :: enum u8 {
    Unknown,
    Requested,
    Loaded,
    Unavailable,
}

Space_Cell :: struct {
    coord: ck.Chunk_Coord,
    sent:  f64,
    state: Chunk_State,
    tries: u8,
}

Space_Map :: struct {
    cells:        []Space_Cell,
    side:         i32,
    radius:       i32,
    sphere:       [dynamic][3]i32,
    center:       ck.Chunk_Coord,
    center_valid: bool,
    next_scan:    f64,
}

Tile_Ref :: struct {
    chunk_idx: u8,
    slot:      u16,
}

Tile_Summary :: struct {
    non_empty:   [8]u64,
    full_opaque: [8]u64,
    has_transp:  [8]u64,
}

Chunk_Mesh_Input :: struct {
    hdr:     ^ck.Chunk_Header,
    nb_hdrs: [27]^ck.Chunk_Header,
    nb_sums: [27]^Tile_Summary,
}

Worker_Mesh_Scratch :: struct {
    quads:     [PASS_COUNT][]u64, // фиксированный буфер len == len(Geometry_Buffer), 0 аллокаций в Operations
    rt_words:  [ck.CHUNK_BLOCK_COUNT / 2]u32,
    bfs_queue: [ck.CHUNK_BLOCK_COUNT]u16,
}

Mesh_Job_Result :: struct {
    coord:         ck.Chunk_Coord,
    hdr:           ^ck.Chunk_Header,
    passes:        [PASS_COUNT][]u64,
    neighbor_mask: u32,
    vis_graph:     u16,
    has_rt:        bool,
    rt_words:      []u32,
}

Mesh_Batch_Ctx :: struct {
    inputs:      [dynamic]Chunk_Mesh_Input,
    results:     [dynamic]Mesh_Job_Result,
    scratches:   []Worker_Mesh_Scratch,
    tile_nb_lut: ^[ck.TILES_PER_CHUNK][27]Tile_Ref,
    block_lut:   ^[8192]u8,
}

Cull_Cell :: struct {
    gpu_idx: i32,
    vis15:   u16,
    loaded:  u8,
    entered: u8,
}

Cull_BFS_Node :: struct {
    flat_idx:   i32,
    cx, cy, cz: i16,
    enter_face: i8,
}

World_Client :: struct {
    chunks:            ck.Chunk_Store,
    space_map:         Space_Map,
    solid:             physics.Solid_World,
    blocks:            ct.Blocks_Read_View, // read-only срез из Contracts
    mesh_scratch:      ^Mesh_Scratch,

    tile_nb_lut:       [ck.TILES_PER_CHUNK][27]Tile_Ref,
    block_lut:         [8192]u8,
    lut_ready:         bool,

    tile_summaries:    map[ck.Chunk_Coord]^Tile_Summary,
    free_summaries:    [dynamic]^Tile_Summary,
    mesh_queue:        [dynamic]ck.Chunk_Coord,
    mesh_queued_set:   map[ck.Chunk_Coord]struct{},
    far_scratch:       [dynamic]ck.Chunk_Coord,

    task_sched:        ^tasks.Task_Scheduler,
    mesh_task:         tasks.Task_Set,
    mesh_batch:        Mesh_Batch_Ctx,
    mesh_in_flight:    bool,
    cave_cull_enabled: bool,

    start_bfs_queue:   [ck.CHUNK_BLOCK_COUNT]u16,
    cull_grid:         []Cull_Cell,
    cull_grid_side:    i32,
    cull_grid_radius:  i32,
    cull_grid_center:  ck.Chunk_Coord,
    cull_cg_rev:       u64,
    cull_grid_valid:   bool,
    cull_bfs_queue:    [dynamic]Cull_BFS_Node,
    cull_touched:      [dynamic]i32,
}