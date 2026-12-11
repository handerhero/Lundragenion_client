package chunk_gpu

import "core:fmt"
import "core:mem"
import "core:slice"
import "vendor:vulkan"

import "../vk"

init :: proc(ctx: ^vk.Context, cg: ^Chunk_Gpu) -> bool {
    if !mem_chunk_gpu_alloc(ctx, cg) do return false
    op_init_free_headers(cg)
    op_init_rt_slots(cg)
    cg.pending_clear = true
    return true
}

destroy :: proc(device: vulkan.Device, cg: ^Chunk_Gpu) {
    mem_chunk_gpu_free(device, cg)
}

upload_mesh :: proc(cg: ^Chunk_Gpu, coord: [3]i32, quads: []u64) -> bool {
    meshes: [PASS_COUNT][]u64
    meshes[0] = quads
    return upload_mesh_passes(cg, coord, meshes)
}

vis_bits_slice :: proc "contextless" (cg: ^Chunk_Gpu, frame: u32) -> []u32 {
    ptr := ([^]u32)(cg.vis_bits[frame].mapped)
    if ptr == nil do return nil
    return ptr[:MAX_CHUNKS / 32]
}

upload_mesh_passes :: proc(cg: ^Chunk_Gpu, coord: [3]i32, meshes: [PASS_COUNT][]u64) -> bool {
    if !op_validate_meshes(cg, coord, meshes) do return false

    cg.stats.queued += 1
    copies := mem_clone_meshes(meshes)

    for &up in cg.pending {
        if up.coord == coord {
            mem_free_meshes(&up.meshes)
            up.meshes = copies
            cg.stats.replaced += 1
            return true
        }
    }

    append(&cg.pending, Pending_Upload{coord = coord, meshes = copies})
    return true
}

remove :: proc(cg: ^Chunk_Gpu, coord: [3]i32) {
    for i := 0; i < len(cg.pending); {
        if cg.pending[i].coord == coord {
            mem_free_meshes(&cg.pending[i].meshes)
            ordered_remove(&cg.pending, i)
        } else {
            i += 1
        }
    }

    index, found := cg.index_of[coord]
    if !found do return
    delete_key(&cg.index_of, coord)
    cg.stats.removed += 1

    zombies, z_count := op_extract_mem_zombies(&cg.pool[index], cg.frame_counter)
    for zi in 0 ..< z_count {
        append(&cg.mem_zombies, zombies[zi])
    }
    cg.pool[index] = {}
    op_mark_dirty(cg, index)
    append(&cg.header_zombies, Header_Zombie{index = index, frame = cg.frame_counter})
    remove_chunk_voxels(cg, coord)
}

upload_chunk_voxels :: proc(cg: ^Chunk_Gpu, coord: [3]i32, words: []u32) -> bool {
    if len(words) != RT_CHUNK_WORDS do return false
    cloned := slice.clone(words)
    for &up in cg.rt_pending {
        if up.coord == coord {
            delete(up.words)
            up.words = cloned
            return true
        }
    }
    append(&cg.rt_pending, RT_Pending_Upload{coord = coord, words = cloned})
    return true
}

remove_chunk_voxels :: proc(cg: ^Chunk_Gpu, coord: [3]i32) {
    for i := 0; i < len(cg.rt_pending); {
        if cg.rt_pending[i].coord == coord {
            delete(cg.rt_pending[i].words)
            ordered_remove(&cg.rt_pending, i)
        } else {
            i += 1
        }
    }
    if slot, found := cg.rt_slot_of[coord]; found {
        delete_key(&cg.rt_slot_of, coord)
        append(&cg.rt_slot_zombies, Header_Zombie{index = slot, frame = cg.frame_counter})
    }
}

begin_frame :: proc(cg: ^Chunk_Gpu, frame: u32) {
    cg.frame_counter += 1
    cg.staging_frame = int(frame)
    cg.staging_used = 0

    op_readback_visible_chunks(cg, frame)

    safe := cg.frame_counter - vk.MAX_FRAMES_IN_FLIGHT if cg.frame_counter >= vk.MAX_FRAMES_IN_FLIGHT else 0

    for i := 0; i < len(cg.header_zombies); {
        z := cg.header_zombies[i]
        if z.frame <= safe {
            append(&cg.free_headers, z.index)
            unordered_remove(&cg.header_zombies, i)
        } else {
            i += 1
        }
    }

    for i := 0; i < len(cg.mem_zombies); {
        z := cg.mem_zombies[i]
        if z.frame <= safe {
            mem_vram_free(cg, z.offset, z.size)
            unordered_remove(&cg.mem_zombies, i)
        } else {
            i += 1
        }
    }

    for i := 0; i < len(cg.rt_slot_zombies); {
        z := cg.rt_slot_zombies[i]
        if z.frame <= safe {
            append(&cg.rt_free_slots, z.index)
            unordered_remove(&cg.rt_slot_zombies, i)
        } else {
            i += 1
        }
    }
}

@(private = "file")
commit_one :: proc(cg: ^Chunk_Gpu, up: ^Pending_Upload, new_this_frame: ^int) -> bool {
    need := op_calc_mesh_bytes(up.meshes)
    if cg.staging_used + need > STAGING_BYTES {
        cg.stats.deferred_staging += 1
        if op_warn_due(cg, WARN_SLOT_STAGING) {
            fmt.eprintln("[chunk_gpu] staging-буфер кадра (", STAGING_BYTES / (1024 * 1024), "MiB) исчерпан, в очереди:", len(cg.pending))
        }
        return false
    }

    index, exists := cg.index_of[up.coord]
    if !exists {
        if new_this_frame^ >= MAX_NEW_PER_FRAME {
            cg.stats.deferred_new_limit += 1
            return false
        }
        if len(cg.free_headers) <= RESERVE_HEADERS {
            cg.stats.deferred_headers += 1
            if op_warn_due(cg, WARN_SLOT_HEADERS) {
                fmt.eprintln("[chunk_gpu] НЕТ СВОБОДНЫХ ЗАГОЛОВКОВ: занято", MAX_CHUNKS - len(cg.free_headers), "из", MAX_CHUNKS)
            }
            return false
        }
    }

    // Аллокация VRAM с откатом при неудаче
    offsets: [PASS_COUNT]u32
    allocated: [PASS_COUNT]bool
    for p in 0 ..< PASS_COUNT {
        bytes := u32(len(up.meshes[p]) * QUAD_SIZE)
        if bytes == 0 do continue

        offset, ok := mem_vram_alloc(cg, bytes, 8)
        if !ok {
            for q in 0 ..< p {
                if allocated[q] {
                    mem_vram_free(cg, offsets[q], u32(len(up.meshes[q]) * QUAD_SIZE))
                }
            }
            cg.stats.deferred_vram += 1
            if op_warn_due(cg, WARN_SLOT_VRAM) {
                used, total := op_vram_usage(cg)
                fmt.eprintln("[chunk_gpu] ВЕРШИННЫЙ SSBO ЗАПОЛНЕН:", used / (1024 * 1024), "из", total / (1024 * 1024), "MiB")
            }
            return false
        }
        offsets[p] = offset
        allocated[p] = true
    }

    // Применение изменений состояния
    if !exists {
        index = pop(&cg.free_headers)
        cg.index_of[up.coord] = index
        cg.pool[index] = {}
        if index + 1 > cg.high_water do cg.high_water = index + 1
        new_this_frame^ += 1
    } else {
        zombies, z_count := op_extract_mem_zombies(&cg.pool[index], cg.frame_counter)
        for zi in 0 ..< z_count {
            append(&cg.mem_zombies, zombies[zi])
        }
    }

    total_quads := op_write_header_to_staging(cg, index, up.coord, offsets, up.meshes)
    op_mark_dirty(cg, index)

    cg.stats.quads_committed += u64(total_quads)
    if total_quads == 0 do cg.stats.empty_meshes += 1
    if exists { cg.stats.committed_remesh += 1 } else { cg.stats.committed_new += 1 }
    return true
}

commit :: proc(cg: ^Chunk_Gpu) {
    if len(cg.pending) > 0 {
        new_this_frame := 0
        kept := 0
        for i in 0 ..< len(cg.pending) {
            up := cg.pending[i]
            if commit_one(cg, &up, &new_this_frame) {
                mem_free_meshes(&up.meshes)
            } else {
                cg.pending[kept] = up
                kept += 1
            }
        }
        resize(&cg.pending, kept)
    }

    if len(cg.rt_pending) > 0 {
        staging := ([^]byte)(cg.staging[cg.staging_frame].mapped)
        kept_rt := 0
        for i in 0 ..< len(cg.rt_pending) {
            up := cg.rt_pending[i]
            if cg.staging_used + RT_CHUNK_BYTES > STAGING_BYTES {
                cg.rt_pending[kept_rt] = up
                kept_rt += 1
                continue
            }
            slot, exists := cg.rt_slot_of[up.coord]
            if !exists {
                if len(cg.rt_free_slots) == 0 {
                    cg.rt_pending[kept_rt] = up
                    kept_rt += 1
                    continue
                }
                slot = pop(&cg.rt_free_slots)
                cg.rt_slot_of[up.coord] = slot
            }
            mem.copy(&staging[cg.staging_used], raw_data(up.words), RT_CHUNK_BYTES)
            append(&cg.rt_copies, vulkan.BufferCopy{
                srcOffset = vulkan.DeviceSize(cg.staging_used),
                dstOffset = vulkan.DeviceSize(u64(slot) * RT_CHUNK_BYTES),
                size      = vulkan.DeviceSize(RT_CHUNK_BYTES),
            })
            cg.staging_used += RT_CHUNK_BYTES
            delete(up.words)
        }
        resize(&cg.rt_pending, kept_rt)
    }
}