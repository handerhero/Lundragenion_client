package ecs

world_init :: proc(w: ^World, initial_entities: int = 64) {
w.next_entity_id = 0
mem_world_alloc(w, initial_entities)
}

world_destroy :: proc(w: ^World) {
mem_world_free(w)
w.next_entity_id = 0
}

create_entity :: proc(w: ^World) -> Entity {
// 1. Память
mem_world_ensure_slot(w)

// 2. Операции
e := op_next_entity_id(w)
dense_idx := op_dense_push(w, e)

if dense_idx % CHUNK_LANES == 0 {
op_chunks_push_empty(w)
}
// Если слот остался от предыдущего удаления, он уже очищен в remove_entity
return e
}

remove_entity :: proc(w: ^World, e: Entity) {
// 1. Операции над индексами
swap := op_dense_swap_remove(w, e)
if !swap.ok do return

// 2. Операции над компонентами
if swap.swapped {
op_slot_copy(w, swap.del_idx, swap.last_idx)
}

if len(w.dense) % CHUNK_LANES == 0 {
op_chunks_pop(w)
} else {
// Держим неактивный хвост чанка чистым для SIMD и будущих create_entity
op_slot_clear(w, swap.last_idx)
}
}