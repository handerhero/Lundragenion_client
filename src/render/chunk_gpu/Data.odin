package chunk_gpu

import "vendor:vulkan"

import "../gpu_mem"
import "../vk"

PASS_COUNT :: 3 // 0 = Opaque, 1 = Transparent (alpha-test), 2 = Blend (вода)
MAX_CHUNKS          :: 1 << 16
QUAD_SIZE           :: size_of(u64)
VERTEX_SSBO_BYTES   :: 512 * 1024 * 1024
STAGING_BYTES       :: 32 * 1024 * 1024
MAX_QUADS_PER_CHUNK :: 98304
RESERVE_HEADERS     :: 4
MAX_NEW_PER_FRAME   :: 64

RT_GRID_XZ          :: 33
RT_GRID_Y           :: 17
RT_GRID_HALF_XZ     :: RT_GRID_XZ / 2
RT_GRID_HALF_Y      :: RT_GRID_Y / 2
RT_GRID_CELLS       :: RT_GRID_XZ * RT_GRID_Y * RT_GRID_XZ
RT_MAX_CHUNKS       :: 2048
RT_CHUNK_WORDS      :: (32 * 32 * 32) / 2
RT_CHUNK_BYTES      :: RT_CHUNK_WORDS * size_of(u32)

RT_FLAG_ENABLED     :: u32(1 << 0)
RT_FLAG_AO_ENABLED  :: u32(1 << 1)
RT_FLAG_SHADOWS     :: u32(1 << 2)
RT_FLAG_REFLECTIONS :: u32(1 << 3)
RT_FLAG_RTAO        :: u32(1 << 4)

CHUNK_DEBUG_NO_CULL          :: false
CHUNK_DEBUG_NO_BACKFACE_CULL :: false

WARN_SLOT_HEADERS :: 0
WARN_SLOT_VRAM    :: 1
WARN_SLOT_STAGING :: 2
WARN_EVERY_FRAMES :: 600

Header :: struct {
    coords:       u64,
    first_offset: [PASS_COUNT]u32,
    count:        [PASS_COUNT]u32,
}
#assert(size_of(Header) == 32)

Cull_UBO :: struct {
    planes:         [6][4]f32,
    prev_view_proj: matrix[4, 4]f32,
    cur_view_proj:  matrix[4, 4]f32,
}
#assert(size_of(Cull_UBO) == 224)

Cull_Push :: struct {
    player_chunk: [3]i32,
    active_count: u32,
    cam_local:    [3]f32,
    max_dist_sq:  f32,
    phase:        u32,
    use_hiz:      u32,
    _pad:         [2]u32,
}
#assert(size_of(Cull_Push) == 48)

Draw_Push :: struct {
    player_chunk: [3]i32,
    fog_dist:     f32,
    cam_local:    [3]f32,
    pass_type:    u32,
    sun_dir:      [3]f32,
    rt_flags:     u32,
    time_sec:     f32,
    ao_strength:  f32,
    _pad:         [2]u32,
}
#assert(size_of(Draw_Push) == 64)

Pending_Upload :: struct {
    coord:  [3]i32,
    meshes: [PASS_COUNT][]u64,
}

RT_Pending_Upload :: struct {
    coord: [3]i32,
    words: []u32,
}

Header_Zombie :: struct {
    index: u32,
    frame: u64,
}

Mem_Zombie :: struct {
    offset, size: u32,
    frame:        u64,
}

Chunk_Gpu_Stats :: struct {
    queued:             u64,
    replaced:           u64,
    rejected:           u64,
    committed_new:      u64,
    committed_remesh:   u64,
    removed:            u64,
    empty_meshes:       u64,
    quads_committed:    u64,
    deferred_staging:   u64,
    deferred_new_limit: u64,
    deferred_headers:   u64,
    deferred_vram:      u64,
}

Chunk_Gpu_Report :: struct {
    stats:            Chunk_Gpu_Stats,
    pending:          int,
    headers_used:     int,
    headers_total:    int,
    high_water:       u32,
    vram_used_bytes:  u64,
    vram_total_bytes: u64,
    visible:          u32,
    visible_valid:    bool,
}

Chunk_Gpu :: struct {
    headers:  vk.Gpu_Buffer,
    vertices: vk.Gpu_Buffer,
    commands: [PASS_COUNT]vk.Gpu_Buffer,
    counters: vk.Gpu_Buffer,
    staging:  [vk.MAX_FRAMES_IN_FLIGHT]vk.Gpu_Buffer,
    vis_bits: [vk.MAX_FRAMES_IN_FLIGHT]vk.Gpu_Buffer,
    cull_ubo: [vk.MAX_FRAMES_IN_FLIGHT]vk.Gpu_Buffer,
    drawn_p1: vk.Gpu_Buffer,

    vram:         gpu_mem.Vram_Allocator,
    pool:         [dynamic]Header,
    free_headers: [dynamic]u32,
    index_of:     map[[3]i32]u32,
    high_water:   u32,

    pending:        [dynamic]Pending_Upload,
    header_zombies: [dynamic]Header_Zombie,
    mem_zombies:    [dynamic]Mem_Zombie,

    frame_counter: u64,
    staging_frame: int,
    staging_used:  u32,
    vertex_copies: [dynamic]vulkan.BufferCopy,
    dirty:         [dynamic]u32,
    is_dirty:      [dynamic]bool,
    pending_clear: bool,

    stats:          Chunk_Gpu_Stats,
    readback:       [vk.MAX_FRAMES_IN_FLIGHT]vk.Gpu_Buffer,
    readback_ready: [vk.MAX_FRAMES_IN_FLIGHT]bool,
    visible_chunks: u32,
    visible_valid:  bool,
    warn_frame:     [3]u64,

    // Raytracing GPU voxel world
    rt_grid:         [vk.MAX_FRAMES_IN_FLIGHT]vk.Gpu_Buffer,
    rt_voxels:       vk.Gpu_Buffer,
    rt_max_chunks:   u32,
    rt_free_slots:   [dynamic]u32,
    rt_slot_of:      map[[3]i32]u32,
    rt_slot_zombies: [dynamic]Header_Zombie,
    rt_pending:      [dynamic]RT_Pending_Upload,
    rt_copies:       [dynamic]vulkan.BufferCopy,
}