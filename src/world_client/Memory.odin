package world_client

import "core:slice"
import ck "../chunk"
import "../physics"

// ============================================================================
// [Memory :: Physical]
// ============================================================================

mem_space_map_alloc :: proc(sm: ^Space_Map, radius: i32) {
    sm^ = {}
    sm.radius = radius
    sm.side   = 2 * radius + 1
    sm.cells  = make([]Space_Cell, int(sm.side * sm.side * sm.side))

    r2 := radius * radius
    for dz in -radius ..= radius {
        for dy in -radius ..= radius {
            for dx in -radius ..= radius {
                if dx * dx + dy * dy + dz * dz <= r2 {
                    append(&sm.sphere, [3]i32{dx, dy, dz})
                }
            }
        }
    }
    slice.sort_by(sm.sphere[:], proc(a, b: [3]i32) -> bool {
        return a.x * a.x + a.y * a.y + a.z * a.z < b.x * b.x + b.y * b.y + b.z * b.z
    })
}

mem_space_map_free :: proc(sm: ^Space_Map) {
    if sm == nil do return
    delete(sm.cells)
    delete(sm.sphere)
    sm^ = {}
}

mem_world_alloc :: proc(wc: ^World_Client, radius: i32) {
    ck.chunk_store_init(&wc.chunks)
    wc.solid = physics.Solid_World{
        store       = &wc.chunks,
        blocks      = wc.blocks,
        min_chunk_y = CHUNK_WORLD_MIN_Y,
        max_chunk_y = CHUNK_WORLD_MAX_Y,
    }
    wc.tile_summaries         = make(map[ck.Chunk_Coord]^Tile_Summary, 1024)
    wc.free_summaries         = make([dynamic]^Tile_Summary, 0, 256)
    wc.mesh_queue             = make([dynamic]ck.Chunk_Coord, 0, 128)
    wc.mesh_queued_set        = make(map[ck.Chunk_Coord]struct{}, 128)
    wc.far_scratch            = make([dynamic]ck.Chunk_Coord, 0, 64)
    wc.cull_bfs_queue         = make([dynamic]Cull_BFS_Node, 0, 1024)
    wc.cull_touched           = make([dynamic]i32, 0, 1024)
    wc.cave_cull_enabled      = true
    wc.mesh_batch.tile_nb_lut = &wc.tile_nb_lut
    wc.mesh_batch.block_lut   = &wc.block_lut
    mem_space_map_alloc(&wc.space_map, radius)
    wc.mesh_scratch = new(Mesh_Scratch)
}

mem_world_free :: proc(wc: ^World_Client) {
    if wc == nil do return
    if wc.mesh_scratch != nil {
        free(wc.mesh_scratch)
        wc.mesh_scratch = nil
    }
    mem_space_map_free(&wc.space_map)
    ck.chunk_store_destroy(&wc.chunks)
    for _, sum in wc.tile_summaries do free(sum)
    for sum in wc.free_summaries    do free(sum)
    delete(wc.free_summaries)
    delete(wc.tile_summaries)

    for &sc in wc.mesh_batch.scratches {
        for p in 0 ..< PASS_COUNT do delete(sc.quads[p])
    }
    delete(wc.mesh_batch.scratches)
    delete(wc.mesh_batch.inputs)
    delete(wc.mesh_batch.results)
    delete(wc.mesh_queue)
    delete(wc.mesh_queued_set)
    delete(wc.far_scratch)
    delete(wc.cull_grid)
    delete(wc.cull_bfs_queue)
    delete(wc.cull_touched)
    wc.solid = {}
    wc.blocks = {}
    wc.lut_ready = false
}

mem_chunk_create :: proc(wc: ^World_Client, coord: ck.Chunk_Coord) -> ^ck.Chunk_Header {
    return ck.chunk_create(&wc.chunks, coord)
}

mem_chunk_remove :: proc(wc: ^World_Client, coord: ck.Chunk_Coord) -> bool {
    return ck.chunk_remove(&wc.chunks, coord)
}

mem_alloc_tile_summary :: proc(wc: ^World_Client, coord: ck.Chunk_Coord) -> (sum: ^Tile_Summary, created: bool) {
    if existing, ok := wc.tile_summaries[coord]; ok {
        return existing, false
    }
    if len(wc.free_summaries) > 0 {
        sum = pop(&wc.free_summaries)
    } else {
        sum = new(Tile_Summary)
    }
    wc.tile_summaries[coord] = sum
    return sum, true
}

mem_recycle_tile_summary :: proc(wc: ^World_Client, coord: ck.Chunk_Coord) {
    if sum, ok := wc.tile_summaries[coord]; ok {
        delete_key(&wc.tile_summaries, coord)
        append(&wc.free_summaries, sum)
    }
}

mem_queue_mesh :: proc(wc: ^World_Client, coord: ck.Chunk_Coord) {
    if coord in wc.mesh_queued_set do return
    wc.mesh_queued_set[coord] = {}
    append(&wc.mesh_queue, coord)
}

mem_unqueue_mesh :: proc(wc: ^World_Client, coord: ck.Chunk_Coord) {
    if coord in wc.mesh_queued_set {
        delete_key(&wc.mesh_queued_set, coord)
        for i := 0; i < len(wc.mesh_queue); i += 1 {
            if wc.mesh_queue[i] == coord {
                unordered_remove(&wc.mesh_queue, i)
                break
            }
        }
    }
}

mem_mesh_queues_clear :: proc(wc: ^World_Client) {
    clear(&wc.mesh_queue)
    clear(&wc.mesh_queued_set)
}

mem_alloc_worker_scratches :: proc(batch: ^Mesh_Batch_Ctx, count: int) {
    if count <= len(batch.scratches) do return
    old := len(batch.scratches)
    grown := make([]Worker_Mesh_Scratch, count)
    for i in 0 ..< old {
        grown[i] = batch.scratches[i]
    }
    delete(batch.scratches)
    for i in old ..< count {
        for p in 0 ..< PASS_COUNT {
            grown[i].quads[p] = make([]u64, len(Geometry_Buffer{}))
        }
    }
    batch.scratches = grown
}

mem_batch_reset :: proc(batch: ^Mesh_Batch_Ctx) {
    clear(&batch.inputs)
    clear(&batch.results)
}

mem_batch_push_input :: proc(batch: ^Mesh_Batch_Ctx, inp: Chunk_Mesh_Input) {
    append(&batch.inputs, inp)
}

mem_batch_resize_results :: proc(batch: ^Mesh_Batch_Ctx, count: int) {
    resize(&batch.results, count)
}

mem_batch_commit_worker_result :: proc(res: ^Mesh_Job_Result, passes: [PASS_COUNT][]u64, rt_words: []u32, has_rt: bool) {
    res.has_rt = false
    if !has_rt do return
    for p in 0 ..< PASS_COUNT {
        if len(passes[p]) > 0 {
            buf := make([]u64, len(passes[p]))
            copy(buf, passes[p])
            res.passes[p] = buf
        }
    }
    rt_buf := make([]u32, len(rt_words))
    copy(rt_buf, rt_words)
    res.rt_words = rt_buf
    res.has_rt   = true
}

mem_batch_free_result :: proc(res: ^Mesh_Job_Result) {
    for p in 0 ..< PASS_COUNT {
        delete(res.passes[p])
        res.passes[p] = nil
    }
    delete(res.rt_words)
    res.rt_words = nil
}

mem_cull_grid_resize :: proc(wc: ^World_Client, side: i32, total: int, need_r: i32) {
    if need_r != wc.cull_grid_radius || len(wc.cull_grid) != total {
        delete(wc.cull_grid)
        wc.cull_grid        = make([]Cull_Cell, total)
        wc.cull_grid_radius = need_r
        wc.cull_grid_side   = side
    }
}

mem_cull_queues_clear :: proc(wc: ^World_Client) {
    clear(&wc.cull_bfs_queue)
    clear(&wc.cull_touched)
}

mem_cull_touched_push :: proc(wc: ^World_Client, flat: i32) {
    append(&wc.cull_touched, flat)
}

mem_cull_bfs_push :: proc(wc: ^World_Client, node: Cull_BFS_Node) {
    append(&wc.cull_bfs_queue, node)
}

mem_far_scratch_reset :: proc(wc: ^World_Client) {
    clear(&wc.far_scratch)
}

mem_far_scratch_push :: proc(wc: ^World_Client, coord: ck.Chunk_Coord) {
    append(&wc.far_scratch, coord)
}