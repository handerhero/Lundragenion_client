package ecs

mem_world_alloc :: proc(w: ^World, initial_entities: int = 0) {
    initial_chunks := (initial_entities + CHUNK_LANES - 1) / CHUNK_LANES

    w.dense      = make([dynamic]Entity, 0, initial_entities)
    w.sparse     = make(map[Entity]u32, initial_entities * 2) // запас под load factor
    w.positions  = make([dynamic]Position_component, 0, initial_chunks)
    w.velocities = make([dynamic]Velocity_component, 0, initial_chunks)
    w.aabbs      = make([dynamic]AABB_component, 0, initial_chunks)
    w.flags      = make([dynamic]Flags_component, 0, initial_chunks)
    w.models     = make([dynamic]Model_component, 0, initial_chunks)
}

mem_world_free :: proc(w: ^World) {
    delete(w.dense)
    delete(w.sparse)
    delete(w.positions)
    delete(w.velocities)
    delete(w.aabbs)
    delete(w.flags)
    delete(w.models)
}

// Гарантирует место минимум под +1 сущность (и +1 чанк при необходимости)
mem_world_ensure_slot :: proc(w: ^World) {
    need_entities := len(w.dense) + 1
    if cap(w.dense) < need_entities {
        new_cap := max(cap(w.dense) * 2, 16)
        reserve(&w.dense, new_cap)
    }

    // Запас х2 от нужных элементов из-за ~75% load factor и tombstones в map Odin
    if cap(w.sparse) < need_entities * 2 {
        new_map_cap := max(cap(w.sparse) * 2, 32)
        reserve(&w.sparse, new_map_cap)
    }

    if len(w.dense) % CHUNK_LANES == 0 {
        need_chunks := len(w.positions) + 1
        if cap(w.positions) < need_chunks {
            new_chunk_cap := max(cap(w.positions) * 2, 4)
            reserve(&w.positions,  new_chunk_cap)
            reserve(&w.velocities, new_chunk_cap)
            reserve(&w.aabbs,      new_chunk_cap)
            reserve(&w.flags,      new_chunk_cap)
            reserve(&w.models,     new_chunk_cap)
        }
    }
}

// Явное сжатие (вызывается по решению оркестратора, если нужно вернуть память ОС)
mem_world_shrink :: proc(w: ^World) {
    shrink(&w.dense)
    shrink(&w.sparse)
    shrink(&w.positions)
    shrink(&w.velocities)
    shrink(&w.aabbs)
    shrink(&w.flags)
    shrink(&w.models)
}