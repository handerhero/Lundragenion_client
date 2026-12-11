package ecs

// --- Операции чтения / индексации ---

entity_lane :: proc(w: ^World, e: Entity) -> (block, lane: u32, ok: bool) {
    idx, found := w.sparse[e]
    if !found do return 0, 0, false
    return idx / CHUNK_LANES, idx % CHUNK_LANES, true
}

op_next_entity_id :: proc(w: ^World) -> Entity {
    e := Entity(w.next_entity_id)
    w.next_entity_id += 1
    return e
}

// --- Операции над dense / sparse (без аллокаций при достаточном cap) ---

op_dense_push :: proc(w: ^World, e: Entity) -> u32 {
    assert(len(w.dense) < cap(w.dense))
    dense_idx := u32(len(w.dense))
    append(&w.dense, e)
    w.sparse[e] = dense_idx
    return dense_idx
}

op_dense_swap_remove :: proc(w: ^World, e: Entity) -> Swap_Info {
    deleted_idx, found := w.sparse[e]
    if !found do return Swap_Info{ok = false}

    last_idx := u32(len(w.dense)) - 1
    last_entity := w.dense[last_idx]
    swapped := (deleted_idx != last_idx)

    if swapped {
        w.dense[deleted_idx] = last_entity
        w.sparse[last_entity] = deleted_idx
    }

    delete_key(&w.sparse, e)
    pop(&w.dense)

    return Swap_Info{
        del_idx  = deleted_idx,
        last_idx = last_idx,
        swapped  = swapped,
        ok       = true,
    }
}

// --- Операции над чанками и слотами компонентов ---

op_chunks_push_empty :: proc(w: ^World) {
    assert(len(w.positions) < cap(w.positions))
    append(&w.positions,  Position_component{})
    append(&w.velocities, Velocity_component{})
    append(&w.aabbs,      AABB_component{})
    append(&w.flags,      Flags_component{})
    append(&w.models,     Model_component{})
}

op_chunks_pop :: proc(w: ^World) {
    pop(&w.positions)
    pop(&w.velocities)
    pop(&w.aabbs)
    pop(&w.flags)
    pop(&w.models)
}

op_slot_copy :: proc(w: ^World, dst_idx, src_idx: u32) {
    db := dst_idx / CHUNK_LANES
    ds := dst_idx % CHUNK_LANES
    sb := src_idx / CHUNK_LANES
    ss := src_idx % CHUNK_LANES

    w.positions[db].x[ds]  = w.positions[sb].x[ss]
    w.positions[db].y[ds]  = w.positions[sb].y[ss]
    w.positions[db].z[ds]  = w.positions[sb].z[ss]
    w.positions[db].w[ds]  = w.positions[sb].w[ss]

    w.velocities[db].x[ds] = w.velocities[sb].x[ss]
    w.velocities[db].y[ds] = w.velocities[sb].y[ss]
    w.velocities[db].z[ds] = w.velocities[sb].z[ss]
    w.velocities[db].w[ds] = w.velocities[sb].w[ss]

    w.aabbs[db].x[ds]      = w.aabbs[sb].x[ss]
    w.aabbs[db].y[ds]      = w.aabbs[sb].y[ss]
    w.aabbs[db].z[ds]      = w.aabbs[sb].z[ss]
    w.aabbs[db].w[ds]      = w.aabbs[sb].w[ss]

    w.flags[db].v[ds]      = w.flags[sb].v[ss]

    w.models[db].mesh_id[ds] = w.models[sb].mesh_id[ss]
    w.models[db].scale[ds]   = w.models[sb].scale[ss]
    w.models[db].color_r[ds] = w.models[sb].color_r[ss]
    w.models[db].color_g[ds] = w.models[sb].color_g[ss]
    w.models[db].color_b[ds] = w.models[sb].color_b[ss]
}

op_slot_clear :: proc(w: ^World, idx: u32) {
    b := idx / CHUNK_LANES
    s := idx % CHUNK_LANES

    w.positions[b].x[s]  = 0
    w.positions[b].y[s]  = 0
    w.positions[b].z[s]  = 0
    w.positions[b].w[s]  = 0

    w.velocities[b].x[s] = 0
    w.velocities[b].y[s] = 0
    w.velocities[b].z[s] = 0
    w.velocities[b].w[s] = 0

    w.aabbs[b].x[s]      = 0
    w.aabbs[b].y[s]      = 0
    w.aabbs[b].z[s]      = 0
    w.aabbs[b].w[s]      = 0

    w.flags[b].v[s]      = 0

    w.models[b].mesh_id[s] = 0
    w.models[b].scale[s]   = 0
    w.models[b].color_r[s] = 0
    w.models[b].color_g[s] = 0
    w.models[b].color_b[s] = 0
}