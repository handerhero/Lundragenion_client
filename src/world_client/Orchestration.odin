package world_client

import "core:fmt"
import "core:mem"
import "core:math"

import ck "../chunk"
import ct "../contracts"
import "../net_adapter"
import "../render"
import "../render/chunk_gpu"
import core "../../AspidTS/aspid_core"
import tasks "../../AspidTS/aspid_tasks"

PIPELINE_DEBUG :: false

init :: proc(wc: ^World_Client, radius: i32 = CHUNK_LOAD_RADIUS, blocks_view: ct.Blocks_Read_View = {}) {
    mem_world_alloc(wc, radius)
    op_init_tile_nb_lut(&wc.tile_nb_lut)
    set_blocks_view(wc, blocks_view)
}

set_blocks_view :: proc(wc: ^World_Client, blocks_view: ct.Blocks_Read_View) {
    wc.blocks       = blocks_view
    wc.solid.blocks = blocks_view
    op_build_block_lut(blocks_view, &wc.block_lut)
    wc.lut_ready = len(blocks_view.hot) > 0
}

destroy :: proc(wc: ^World_Client) {
    mem_world_free(wc)
}

ensure_tile_summary :: proc(wc: ^World_Client, hdr: ^ck.Chunk_Header) -> ^Tile_Summary {
    sum, created := mem_alloc_tile_summary(wc, hdr.coord)
    if created {
        op_rebuild_tile_summary(sum, hdr, &wc.block_lut)
    }
    return sum
}

bind_scheduler :: proc(wc: ^World_Client, ts_sched: ^tasks.Task_Scheduler) {
    wc.task_sched = ts_sched
    n := int(core.core_num_threads(ts_sched.core))
    mem_alloc_worker_scratches(&wc.mesh_batch, n)
}

unbind_scheduler :: proc(wc: ^World_Client) {
    if wc.mesh_in_flight && wc.task_sched != nil {
        tasks.sched_wait_for_task(wc.task_sched, &wc.mesh_task.base)
        wc.mesh_in_flight = false
    }
    wc.task_sched = nil
}

queue_mesh :: proc(wc: ^World_Client, coord: ck.Chunk_Coord) {
    mem_queue_mesh(wc, coord)
}

submit_chunk :: proc(wc: ^World_Client, rs: ^render.State, hdr: ^ck.Chunk_Header, border_changed := false) -> bool {
    op_space_chunk_loaded(&wc.space_map, hdr.coord)
    queue_mesh(wc, hdr.coord)

    dirs := NEIGHBOR_DIRS
    for d in 0 ..< 6 {
        nb := ck.chunk_find(&wc.chunks, hdr.coord + dirs[d])
        if nb == nil do continue
        saw_me := nb.flags & neighbor_flag(d ~ 1) != 0
        if border_changed || !saw_me {
            queue_mesh(wc, nb.coord)
        }
    }
    return true
}

chunk_block_edited :: proc(wc: ^World_Client, rs: ^render.State, hdr: ^ck.Chunk_Header, lx, ly, lz: int) {
    slot := ck.morton_encode_3d(u32(lx >> 2), u32(ly >> 2), u32(lz >> 2))
    if sum, ok := wc.tile_summaries[hdr.coord]; ok {
        op_rebuild_tile_summary_slot(sum, hdr, slot, &wc.block_lut)
    } else {
        _ = ensure_tile_summary(wc, hdr)
    }
    queue_mesh(wc, hdr.coord)

    dirs := NEIGHBOR_DIRS
    l := [3]int{lx, ly, lz}
    for axis in 0 ..< 3 {
        for side in 0 ..< 2 {
            edge := ck.CHUNK_EDGE - 1 if side == 0 else 0
            if l[axis] != edge do continue
            nb := ck.chunk_find(&wc.chunks, hdr.coord + dirs[axis * 2 + side])
            if nb != nil do queue_mesh(wc, nb.coord)
        }
    }
}

unload_chunk :: proc(wc: ^World_Client, rs: ^render.State, coord: ck.Chunk_Coord) {
    hdr := ck.chunk_find(&wc.chunks, coord)
    if hdr == nil do return

    mem_recycle_tile_summary(wc, coord)

    if hdr.flags & CHUNK_FLAG_HAS_MESH != 0 {
        render.remove_chunk(rs, coord)
    }
    dirs := NEIGHBOR_DIRS
    for d in 0 ..< 6 {
        nb := ck.chunk_find(&wc.chunks, coord + dirs[d])
        if nb != nil do nb.flags &~= neighbor_flag(d ~ 1)
    }
    mem_unqueue_mesh(wc, coord)
    mem_chunk_remove(wc, coord)
    op_space_chunk_unloaded(&wc.space_map, coord)
}

mesh_chunk :: proc(wc: ^World_Client, rs: ^render.State, hdr: ^ck.Chunk_Header) -> bool {
    passes, mask := op_meshing(wc.blocks, &wc.chunks, wc.mesh_scratch, hdr)
    total_quads := len(passes[0]) + len(passes[1]) + len(passes[2])

    when PIPELINE_DEBUG {
        fmt.printfln("Чанк %v: %d квадов (opaque=%d, alpha=%d, blend=%d), соседи %06b",
        hdr.coord, total_quads, len(passes[0]), len(passes[1]), len(passes[2]), mask)
    }

    if total_quads == 0 {
        if hdr.flags & CHUNK_FLAG_HAS_MESH != 0 {
            render.remove_chunk(rs, hdr.coord)
            hdr.flags &~= CHUNK_FLAG_HAS_MESH
        } else {
            render.remove_chunk_voxels(rs, hdr.coord)
        }
    } else {
        if !render.upload_chunk_mesh_passes(rs, hdr.coord, passes) {
            fmt.println("mesh_chunk: upload_chunk_mesh_passes failed for chunk", hdr.coord)
            return false
        }
        op_pack_rt_voxels(wc.blocks, &wc.mesh_scratch.padded, wc.mesh_scratch.rt_words[:])
        render.upload_chunk_voxels(rs, hdr.coord, wc.mesh_scratch.rt_words[:])
        hdr.flags |= CHUNK_FLAG_HAS_MESH
    }

    hdr.flags = (hdr.flags &~ CHUNK_FLAG_NEIGHBOR_MASK) | (mask << CHUNK_FLAG_NEIGHBOR_SHIFT)
    return true
}

unload_far :: proc(wc: ^World_Client, rs: ^render.State) {
    mem_far_scratch_reset(wc)
    for coord, _ in wc.chunks.lookup {
        if op_is_far_chunk(&wc.space_map, coord) {
            mem_far_scratch_push(wc, coord)
        }
    }
    for coord in wc.far_scratch do unload_chunk(wc, rs, coord)
}

apply_chunk_packet :: proc(wc: ^World_Client, rs: ^render.State, coord: [3]i32, blocks: []u16) {
    if len(blocks) != ck.CHUNK_BLOCK_COUNT do return

    hdr := ck.chunk_find(&wc.chunks, coord)
    if hdr == nil {
        hdr = mem_chunk_create(wc, coord)
        if hdr == nil do return
    }

    op_chunk_copy_blocks(hdr, blocks)
    wc.solid.cache_valid = false
    sum := ensure_tile_summary(wc, hdr)
    op_rebuild_tile_summary(sum, hdr, &wc.block_lut)

    submit_chunk(wc, rs, hdr)
}

chunk_request :: proc(wc: ^World_Client, rs: ^render.State, net: ^net_adapter.IO_Box, now: f64) {
    if net_adapter.io_box_phase(net) != .Connected do return

    min_y := wc.solid.min_chunk_y
    max_y := wc.solid.max_chunk_y
    if min_y == 0 && max_y == 0 {
        min_y = CHUNK_WORLD_MIN_Y
        max_y = CHUNK_WORLD_MAX_Y
    }

    sm := &wc.space_map
    cam := rs.camera.position
    center := op_chunk_of_position({cam.x, cam.y, cam.z})

    if !sm.center_valid || center != sm.center {
        sm.center = center
        sm.center_valid = true
        sm.next_scan = 0
        unload_far(wc, rs)

        clipped := 0
        for off in sm.sphere {
            y := center.y + off.y
            if y < min_y || y > max_y do clipped += 1
        }
        if clipped > 0 {
            fmt.printfln("[chunk_work] центр %v: %d из %d чанков шара вне диапазона y [%d..%d] — не запрашиваются",
            center, clipped, len(sm.sphere), min_y, max_y)
        }
    }
    if now < sm.next_scan do return

    requests_sent := 0
    for off in sm.sphere {
        coord := center + off
        if coord.y < min_y || coord.y > max_y do continue

        cell := op_space_cell(sm, coord)
        switch cell.state {
        case .Loaded, .Unavailable:
            continue
        case .Unknown:
            if ck.chunk_find(&wc.chunks, coord) != nil {
                cell.state = .Loaded
                continue
            }
        case .Requested:
            if ck.chunk_find(&wc.chunks, coord) != nil {
                cell.state = .Loaded
                continue
            }
            if now - cell.sent < REQUEST_TIMEOUT_SEC do continue
            if cell.tries >= MAX_REQUEST_ATTEMPTS {
                cell.state = .Unavailable
                fmt.eprintln("[chunk_work] чанк", coord, "недоступен: нет ответа после", cell.tries, "запросов")
                continue
            }
        }

        cell.state = .Requested
        cell.sent  = now
        cell.tries += 1
        net_adapter.io_box_send(net, net_adapter.Cmd_Request_Chunk{coord = coord})

        requests_sent += 1
        if requests_sent >= MAX_REQUESTS_PER_FRAME do return
    }
    sm.next_scan = now + SCAN_INTERVAL_SEC
}

set_render_distance :: proc(wc: ^World_Client, rs: ^render.State, new_radius: i32) -> i32 {
    r := clamp(new_radius, MIN_RENDER_RADIUS, MAX_RENDER_RADIUS)
    if r == wc.space_map.radius do return r

    old_center := wc.space_map.center
    old_valid  := wc.space_map.center_valid

    mem_space_map_free(&wc.space_map)
    mem_space_map_alloc(&wc.space_map, r)

    wc.space_map.center       = old_center
    wc.space_map.center_valid = old_valid
    wc.space_map.next_scan    = 0

    if old_valid {
        unload_far(wc, rs)
    }
    for coord, _ in wc.chunks.lookup {
        op_space_chunk_loaded(&wc.space_map, coord)
    }

    rs.camera.far = max(f32(2048.0), f32(r + 2) * f32(ck.CHUNK_EDGE) * 2.0)
    return r
}

@(private = "file")
mesh_batch_worker :: proc(start, end, thread_num: u32, data: rawptr) {
    batch := (^Mesh_Batch_Ctx)(data)
    sc := &batch.scratches[thread_num]

    for i in start ..< end {
        inp := &batch.inputs[i]
        passes, mask, vis := op_meshing_tiled(inp, sc, batch.tile_nb_lut, batch.block_lut)

        res := &batch.results[i]
        res.coord         = inp.hdr.coord
        res.hdr           = inp.hdr
        res.neighbor_mask = mask
        res.vis_graph     = vis

        total := len(passes[0]) + len(passes[1]) + len(passes[2])
        if total > 0 {
            op_pack_rt_voxels_tiled(inp.hdr, inp.nb_sums[13], batch.block_lut, sc.rt_words[:])
            mem_batch_commit_worker_result(res, passes, sc.rt_words[:], true)
        } else {
            res.has_rt = false
        }
    }
}

kick_mesh_batch :: proc(wc: ^World_Client) {
    if len(wc.mesh_queue) == 0 || wc.mesh_in_flight do return
    if !wc.lut_ready {
        op_build_block_lut(wc.blocks, &wc.block_lut)
        wc.lut_ready = len(wc.blocks.hot) > 0
    }

    mem_batch_reset(&wc.mesh_batch)

    for coord in wc.mesh_queue {
        hdr := ck.chunk_find(&wc.chunks, coord)
        if hdr == nil do continue
        inp: Chunk_Mesh_Input
        inp.hdr = hdr
        for dz in -1 ..= 1 {
            for dy in -1 ..= 1 {
                for dx in -1 ..= 1 {
                    idx := (dx + 1) + (dy + 1) * 3 + (dz + 1) * 9
                    nc := coord + ck.Chunk_Coord{i32(dx), i32(dy), i32(dz)}
                    nh := ck.chunk_find(&wc.chunks, nc)
                    inp.nb_hdrs[idx] = nh
                    if nh != nil {
                        inp.nb_sums[idx] = ensure_tile_summary(wc, nh)
                    }
                }
            }
        }
        mem_batch_push_input(&wc.mesh_batch, inp)
    }
    mem_mesh_queues_clear(wc)

    count := len(wc.mesh_batch.inputs)
    if count == 0 do return
    mem_batch_resize_results(&wc.mesh_batch, count)

    if wc.task_sched != nil && len(wc.mesh_batch.scratches) > 0 {
        tasks.task_set_init(&wc.mesh_task, u32(count), mesh_batch_worker, &wc.mesh_batch, min_range = 1, priority = .High)
        tasks.sched_add_task_set(wc.task_sched, &wc.mesh_task)
        wc.mesh_in_flight = true
    } else {
        mem_alloc_worker_scratches(&wc.mesh_batch, 1)
        mesh_batch_worker(0, u32(count), 0, &wc.mesh_batch)
        wc.mesh_in_flight = true
    }
}

finish_mesh_batch :: proc(wc: ^World_Client, rs: ^render.State) {
    if !wc.mesh_in_flight do return
    if wc.task_sched != nil {
        tasks.sched_wait_for_task(wc.task_sched, &wc.mesh_task.base)
    }
    wc.mesh_in_flight = false

    for &res in wc.mesh_batch.results {
        hdr := res.hdr
        total_quads := len(res.passes[0]) + len(res.passes[1]) + len(res.passes[2])
        if total_quads == 0 {
            if (hdr.flags & CHUNK_FLAG_HAS_MESH) != 0 {
                render.remove_chunk(rs, hdr.coord)
                hdr.flags &~= CHUNK_FLAG_HAS_MESH
            } else {
                render.remove_chunk_voxels(rs, hdr.coord)
            }
        } else {
            if render.upload_chunk_mesh_passes(rs, hdr.coord, res.passes) {
                if res.has_rt do render.upload_chunk_voxels(rs, hdr.coord, res.rt_words)
                hdr.flags |= CHUNK_FLAG_HAS_MESH
            }
        }
        mem_batch_free_result(&res)

        hdr.flags = (hdr.flags &~ (CHUNK_FLAG_NEIGHBOR_MASK | CHUNK_FLAG_VIS_MASK)) |
        (res.neighbor_mask << CHUNK_FLAG_NEIGHBOR_SHIFT) |
        (u32(res.vis_graph) << CHUNK_FLAG_VIS_SHIFT) |
        CHUNK_FLAG_VIS_VALID
    }
    wc.cull_grid_valid = false
}

// ============================================================================
// [Orchestration :: Cave Culling]
// ============================================================================

@(private = "file")
rebuild_cull_grid :: proc(wc: ^World_Client, rs: ^render.State, center: ck.Chunk_Coord, cg_rev: u64) {
    need_r := max(wc.space_map.radius + CHUNK_UNLOAD_MARGIN + 2, i32(8))
    side := need_r * 2 + 1
    total := int(side * side * side)

    mem_cull_grid_resize(wc, side, total, need_r)

    for &c in wc.cull_grid {
        c = Cull_Cell{gpu_idx = -1, vis15 = 0x7FFF, loaded = 0, entered = 0}
    }

    origin := center - ck.Chunk_Coord{need_r, need_r, need_r}
    side2 := side * side

    for coord, hdr in wc.chunks.lookup {
        rel := coord - origin
        if rel.x < 0 || rel.x >= side || rel.y < 0 || rel.y >= side || rel.z < 0 || rel.z >= side {
            continue
        }
        flat := int(rel.x + rel.y * side + rel.z * side2)
        vis15 := u16(0x7FFF)
        if (hdr.flags & CHUNK_FLAG_VIS_VALID) != 0 {
            vis15 = u16((hdr.flags & CHUNK_FLAG_VIS_MASK) >> CHUNK_FLAG_VIS_SHIFT)
        }
        gpu_idx := i32(-1)
        if idx, ok := rs.chunk_gpu.index_of[coord]; ok {
            gpu_idx = i32(idx)
        }
        wc.cull_grid[flat] = Cull_Cell{
            gpu_idx = gpu_idx,
            vis15   = vis15,
            loaded  = 1,
            entered = 0,
        }
    }

    wc.cull_grid_center = center
    wc.cull_cg_rev      = cg_rev
    wc.cull_grid_valid  = true
}

update_cave_culling :: proc(wc: ^World_Client, rs: ^render.State, frame: u32) {
    vis_words := chunk_gpu.vis_bits_slice(&rs.chunk_gpu, frame)
    if vis_words == nil do return

    if !wc.cave_cull_enabled {
        mem.set(raw_data(vis_words), 0xFF, len(vis_words) * size_of(u32))
        return
    }

    cam_pos := [3]f64{rs.camera.position.x, rs.camera.position.y, rs.camera.position.z}
    start_ref := op_chunk_of_position(cam_pos)
    planes := render.op_compute_frustum(rs.camera, rs.window.aspect)
    player_chunk, cam_local := render.op_camera_chunk_split(rs.camera.position)
    max_dist_sq := rs.camera.far * rs.camera.far

    st := &rs.chunk_gpu.stats
    cg_rev := st.committed_new + st.committed_remesh + st.removed
    if !wc.cull_grid_valid || wc.cull_grid_center != start_ref || wc.cull_cg_rev != cg_rev {
        rebuild_cull_grid(wc, rs, start_ref, cg_rev)
    }

    start_hdr := ck.chunk_find(&wc.chunks, start_ref)
    start_sum := ensure_tile_summary(wc, start_hdr) if start_hdr != nil else nil
    start_cam_local := [3]f32{
        f32(cam_pos.x - f64(start_ref.x) * 32.0),
        f32(cam_pos.y - f64(start_ref.y) * 32.0),
        f32(cam_pos.z - f64(start_ref.z) * 32.0),
    }
    start_exits := op_compute_start_exit_mask(start_hdr, start_sum, start_cam_local, planes, &wc.start_bfs_queue, &wc.block_lut)

    mem.zero(raw_data(vis_words), len(vis_words) * size_of(u32))
    mem_cull_queues_clear(wc)

    side   := int(wc.cull_grid_side)
    side2  := side * side
    r      := wc.cull_grid_radius
    origin := start_ref - ck.Chunk_Coord{r, r, r}

    reach := f64(render.op_camera_near_corner_reach(rs.camera.near, rs.camera.fov_y, rs.window.aspect)) + 0.05
    min_c := op_chunk_of_position(cam_pos - reach)
    max_c := op_chunk_of_position(cam_pos + reach)

    for cz in min_c.z ..= max_c.z {
        for cy in min_c.y ..= max_c.y {
            for cx in min_c.x ..= max_c.x {
                c := ck.Chunk_Coord{cx, cy, cz}
                if c != start_ref {
                    if c.x > start_ref.x && (start_exits & (1 << 0)) == 0 do continue
                    if c.x < start_ref.x && (start_exits & (1 << 1)) == 0 do continue
                    if c.y > start_ref.y && (start_exits & (1 << 2)) == 0 do continue
                    if c.y < start_ref.y && (start_exits & (1 << 3)) == 0 do continue
                    if c.z > start_ref.z && (start_exits & (1 << 4)) == 0 do continue
                    if c.z < start_ref.z && (start_exits & (1 << 5)) == 0 do continue
                }

                lx := int(cx - origin.x)
                ly := int(cy - origin.y)
                lz := int(cz - origin.z)
                if uint(lx) >= uint(side) || uint(ly) >= uint(side) || uint(lz) >= uint(side) do continue

                flat := i32(lx + ly * side + lz * side2)
                cell := &wc.cull_grid[flat]
                if cell.entered == 0 do mem_cull_touched_push(wc, flat)
                cell.entered = 0x3F
                if cell.gpu_idx >= 0 {
                    idx := u32(cell.gpu_idx)
                    vis_words[idx >> 5] |= u32(1) << (idx & 31)
                }
                mem_cull_bfs_push(wc, Cull_BFS_Node{
                    flat_idx   = flat,
                    cx         = i16(lx),
                    cy         = i16(ly),
                    cz         = i16(lz),
                    enter_face = -1,
                })
            }
        }
    }

    stride := [6]i32{1, -1, i32(side), -i32(side), i32(side2), -i32(side2)}
    dx := [6]i16{1, -1, 0, 0, 0, 0}
    dy := [6]i16{0, 0, 1, -1, 0, 0}
    dz := [6]i16{0, 0, 0, 0, 1, -1}
    r_i16 := i16(r)
    pair_bit := PAIR_BIT

    base_x := f32(origin.x - player_chunk.x) * 32.0 + 16.0 - cam_local.x
    base_y := f32(origin.y - player_chunk.y) * 32.0 + 16.0 - cam_local.y
    base_z := f32(origin.z - player_chunk.z) * 32.0 + 16.0 - cam_local.z

    head := 0
    for head < len(wc.cull_bfs_queue) {
        cur := wc.cull_bfs_queue[head]
        head += 1

        is_start := cur.enter_face < 0 && cur.cx == r_i16 && cur.cy == r_i16 && cur.cz == r_i16
        vis15 := wc.cull_grid[cur.flat_idx].vis15

        for out_face in 0 ..< 6 {
            if is_start {
                if (start_exits & (u8(1) << u8(out_face))) == 0 do continue
            } else if cur.enter_face >= 0 {
                ef := int(cur.enter_face)
                if out_face == ef do continue
                if (vis15 & pair_bit[ef][out_face]) == 0 do continue
            }

            if out_face == 0 && cur.cx < r_i16 do continue
            if out_face == 1 && cur.cx > r_i16 do continue
            if out_face == 2 && cur.cy < r_i16 do continue
            if out_face == 3 && cur.cy > r_i16 do continue
            if out_face == 4 && cur.cz < r_i16 do continue
            if out_face == 5 && cur.cz > r_i16 do continue

            nx := cur.cx + dx[out_face]
            ny := cur.cy + dy[out_face]
            nz := cur.cz + dz[out_face]
            if uint(nx) >= uint(side) || uint(ny) >= uint(side) || uint(nz) >= uint(side) do continue

            n_flat := cur.flat_idx + stride[out_face]
            ncell := &wc.cull_grid[n_flat]
            enter_f := u8(out_face ~ 1)
            ebit := u8(1) << enter_f
            if (ncell.entered & ebit) != 0 do continue

            center := [3]f32{
                base_x + f32(nx) * 32.0,
                base_y + f32(ny) * 32.0,
                base_z + f32(nz) * 32.0,
            }
            if !op_aabb_in_dist_and_frustum(center, 16.0, max_dist_sq, planes) do continue

            if ncell.entered == 0 {
                mem_cull_touched_push(wc, n_flat)
                if ncell.gpu_idx >= 0 {
                    idx := u32(ncell.gpu_idx)
                    vis_words[idx >> 5] |= u32(1) << (idx & 31)
                }
            }
            ncell.entered |= ebit
            if ncell.loaded != 0 {
                mem_cull_bfs_push(wc, Cull_BFS_Node{
                    flat_idx   = n_flat,
                    cx         = nx,
                    cy         = ny,
                    cz         = nz,
                    enter_face = i8(enter_f),
                })
            }
        }
    }

    for flat in wc.cull_touched {
        wc.cull_grid[flat].entered = 0
    }
}

apply_block_delta :: proc(wc: ^World_Client, rs: ^render.State, coord: [4]i64, new_block: u16) {
    cc := ck.Chunk_Coord{
        i32(coord[0] >> ct.CHUNK_SHIFT),
        i32(coord[1] >> ct.CHUNK_SHIFT),
        i32(coord[2] >> ct.CHUNK_SHIFT),
    }
    hdr := ck.chunk_find(&wc.chunks, cc)
    if hdr == nil do return

    lx := int(coord[0] & ct.CHUNK_MASK)
    ly := int(coord[1] & ct.CHUNK_MASK)
    lz := int(coord[2] & ct.CHUNK_MASK)
    slot := ck.morton_encode_3d(u32(lx >> 2), u32(ly >> 2), u32(lz >> 2))
    loc  := (lx & 3) + (ly & 3) * ct.TILE_EDGE + (lz & 3) * ct.TILE_EDGE * ct.TILE_EDGE
    hdr.tiles[slot].blocks[loc] = ck.Block(new_block)
    hdr.version += 1

    wc.solid.cache_valid = false
    chunk_block_edited(wc, rs, hdr, lx, ly, lz)
}

// 3D Amanatides-Woo DDA рейкаст для копания/строительства/активации
raycast_solid_block :: proc (
wc: ^World_Client,
origin, dir: [3]f64,
max_dist: f64 = 5.5,
) -> (hit: bool, coord: [4]i64, face: u8) {
    if wc == nil do return false, {}, 0
    len_d := math.sqrt(dir.x * dir.x + dir.y * dir.y + dir.z * dir.z)
    if len_d < 1e-9 do return false, {}, 0
    d := dir / len_d

    bx := i64(math.floor(origin.x))
    by := i64(math.floor(origin.y))
    bz := i64(math.floor(origin.z))

    step_x := i64(1) if d.x >= 0 else i64(-1)
    step_y := i64(1) if d.y >= 0 else i64(-1)
    step_z := i64(1) if d.z >= 0 else i64(-1)

    inf := f64(1e30)
    tdx := abs(1.0 / d.x) if abs(d.x) > 1e-9 else inf
    tdy := abs(1.0 / d.y) if abs(d.y) > 1e-9 else inf
    tdz := abs(1.0 / d.z) if abs(d.z) > 1e-9 else inf

    tmx := ((f64(bx + 1) - origin.x) if step_x > 0 else (origin.x - f64(bx))) * tdx
    tmy := ((f64(by + 1) - origin.y) if step_y > 0 else (origin.y - f64(by))) * tdy
    tmz := ((f64(bz + 1) - origin.z) if step_z > 0 else (origin.z - f64(bz))) * tdz

    last_face: u8 = 3
    t: f64 = 0.0
    for t <= max_dist {
        cc := ck.Chunk_Coord{
            i32(bx >> ct.CHUNK_SHIFT),
            i32(by >> ct.CHUNK_SHIFT),
            i32(bz >> ct.CHUNK_SHIFT),
        }
        if hdr := ck.chunk_find(&wc.chunks, cc); hdr != nil {
            blk := ck.chunk_get_block(hdr, int(bx & ct.CHUNK_MASK), int(by & ct.CHUNK_MASK), int(bz & ct.CHUNK_MASK))
            if blk != 0 && blk != wc.blocks.core_ids.water {
                return true, {bx, by, bz, 0}, last_face
            }
        }
        if tmx < tmy && tmx < tmz {
            t = tmx; tmx += tdx; bx += step_x
            last_face = 0 if step_x > 0 else 1 // Neg_X / Pos_X
        } else if tmy < tmz {
            t = tmy; tmy += tdy; by += step_y
            last_face = 2 if step_y > 0 else 3 // Neg_Y / Pos_Y
        } else {
            t = tmz; tmz += tdz; bz += step_z
            last_face = 4 if step_z > 0 else 5 // Neg_Z / Pos_Z
        }
    }
    return false, {}, 0
}