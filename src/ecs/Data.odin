package ecs

CHUNK_LANES :: 4

Entity :: distinct u32

Position_component :: struct {
    x, y, z, w: [CHUNK_LANES]f64,
}

Velocity_component :: struct {
    x, y, z, w: [CHUNK_LANES]f64,
}

AABB_component :: struct {
    x, y, z, w: [CHUNK_LANES]f64,
}

Flags_component :: struct {
    v: [CHUNK_LANES]u32,
}

Model_component :: struct {
    mesh_id: [CHUNK_LANES]u32,
    scale:   [CHUNK_LANES]f32,
    color_r: [CHUNK_LANES]f32,
    color_g: [CHUNK_LANES]f32,
    color_b: [CHUNK_LANES]f32,
}

World :: struct {
    dense:  [dynamic]Entity,
    sparse: map[Entity]u32,

    positions:  [dynamic]Position_component,
    velocities: [dynamic]Velocity_component,
    aabbs:      [dynamic]AABB_component,
    flags:      [dynamic]Flags_component,
    models:     [dynamic]Model_component,

    next_entity_id: u32,
}

// Вспомогательная структура-результат для операций (чистые данные)
Swap_Info :: struct {
    del_idx:  u32,
    last_idx: u32,
    swapped:  bool,
    ok:       bool,
}