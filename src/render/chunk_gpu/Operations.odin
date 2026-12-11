package chunk_gpu

import "core:fmt"
import "core:mem"
import "vendor:vulkan"

import "../vk"

pack_chunk_coords :: #force_inline proc "contextless" (x, y, z: i32) -> u64 {
lo := (u32(x) & 0xF_FFFF) | ((u32(y) & 0xFFF) << 20)
hi := (u32(z) & 0xF_FFFF)
return u64(lo) | (u64(hi) << 32)
}

op_init_free_headers :: proc(cg: ^Chunk_Gpu) {
    assert(cap(cg.free_headers) >= MAX_CHUNKS)
    clear(&cg.free_headers)
    for i := MAX_CHUNKS - 1; i >= 0; i -= 1 {
        append(&cg.free_headers, u32(i))
    }
}

op_init_rt_slots :: proc(cg: ^Chunk_Gpu) {
    clear(&cg.rt_free_slots)
    for i := int(cg.rt_max_chunks) - 1; i >= 0; i -= 1 {
        append(&cg.rt_free_slots, u32(i))
    }
}

op_update_rt_grid :: proc(cg: ^Chunk_Gpu, player_chunk: [3]i32) {
    mapped := cg.rt_grid[cg.staging_frame].mapped
    if mapped == nil do return
    grid := ([^]i32)(mapped)
    mem.set(mapped, 0xFF, RT_GRID_CELLS * size_of(i32))

    for coord, slot in cg.rt_slot_of {
        dx := coord.x - player_chunk.x
        dy := coord.y - player_chunk.y
        dz := coord.z - player_chunk.z
        if abs(dx) <= RT_GRID_HALF_XZ && abs(dy) <= RT_GRID_HALF_Y && abs(dz) <= RT_GRID_HALF_XZ {
            gx := int(dx + RT_GRID_HALF_XZ)
            gy := int(dy + RT_GRID_HALF_Y)
            gz := int(dz + RT_GRID_HALF_XZ)
            idx := gx + gy * RT_GRID_XZ + gz * RT_GRID_XZ * RT_GRID_Y
            grid[idx] = i32(slot)
        }
    }
}

op_validate_meshes :: proc(cg: ^Chunk_Gpu, coord: [3]i32, meshes: [PASS_COUNT][]u64) -> bool {
for p in 0 ..< PASS_COUNT {
if len(meshes[p]) > MAX_QUADS_PER_CHUNK {
fmt.eprintln("[chunk_gpu] меш чанка", coord, "отвергнут: слишком много квадов в проходе", p, ":", len(meshes[p]), "максимум", MAX_QUADS_PER_CHUNK)
cg.stats.rejected += 1
return false
}
if len(meshes[p]) * QUAD_SIZE > STAGING_BYTES {
fmt.eprintln("[chunk_gpu] меш чанка", coord, "отвергнут: больше staging-буфера (", len(meshes[p]) * QUAD_SIZE, "байт)")
cg.stats.rejected += 1
return false
}
}
return true
}

op_calc_mesh_bytes :: proc "contextless" (meshes: [PASS_COUNT][]u64) -> u32 {
need: u32 = 0
for p in 0 ..< PASS_COUNT {
need += u32(len(meshes[p]) * QUAD_SIZE)
}
return need
}

op_vram_usage :: proc "contextless" (cg: ^Chunk_Gpu) -> (used, total: u64) {
free_bytes: u64
for blk in cg.vram.free_list {
free_bytes += u64(blk.size)
}
total = u64(cg.vram.capacity)
return total - free_bytes, total
}

op_warn_due :: proc "contextless" (cg: ^Chunk_Gpu, slot: int) -> bool {
if cg.warn_frame[slot] == 0 || cg.frame_counter - cg.warn_frame[slot] >= WARN_EVERY_FRAMES {
cg.warn_frame[slot] = cg.frame_counter
return true
}
return false
}

op_mark_dirty :: proc(cg: ^Chunk_Gpu, index: u32) {
if !cg.is_dirty[index] {
assert(len(cg.dirty) < cap(cg.dirty))
cg.is_dirty[index] = true
append(&cg.dirty, index)
}
}

// Забирает диапазон VRAM из заголовка в чистую структуру-зомби и зануляет поля заголовка.
op_extract_mem_zombies :: proc "contextless" (h: ^Header, frame: u64) -> (zombies: [PASS_COUNT]Mem_Zombie, count: int) {
    for p in 0 ..< PASS_COUNT {
        if h.count[p] > 0 {
            zombies[count] = Mem_Zombie{
                offset = h.first_offset[p] * 4,
                size   = h.count[p] * QUAD_SIZE,
                frame  = frame,
            }
            count += 1
        }
        h.count[p]        = 0
        h.first_offset[p] = 0
    }
    return
}

op_write_header_to_staging :: proc(
cg: ^Chunk_Gpu,
index: u32,
coord: [3]i32,
offsets: [PASS_COUNT]u32,
meshes: [PASS_COUNT][]u64,
) -> (total_quads: int) {
    h := &cg.pool[index]
    staging := ([^]byte)(cg.staging[cg.staging_frame].mapped)

    for p in 0 ..< PASS_COUNT {
        mesh := meshes[p]
        bytes := u32(len(mesh) * QUAD_SIZE)
        total_quads += len(mesh)

        if bytes == 0 {
            h.first_offset[p] = 0
            h.count[p]        = 0
            continue
        }

        h.first_offset[p] = offsets[p] / 4
        h.count[p]        = u32(len(mesh))

        mem.copy(&staging[cg.staging_used], raw_data(mesh), int(bytes))
        assert(len(cg.vertex_copies) < cap(cg.vertex_copies))
        append(&cg.vertex_copies, vulkan.BufferCopy{
            srcOffset = vulkan.DeviceSize(cg.staging_used),
            dstOffset = vulkan.DeviceSize(offsets[p]),
            size      = vulkan.DeviceSize(bytes),
        })
        cg.staging_used += bytes
    }

    h.coords = pack_chunk_coords(coord.x, coord.y, coord.z)
    return total_quads
}

op_update_cull_ubo :: proc(
cg: ^Chunk_Gpu, frame: u32,
planes: [6][4]f32, prev_vp, cur_vp: matrix[4, 4]f32,
) {
    mapped := cg.cull_ubo[frame].mapped
    if mapped == nil do return
    ubo := (^Cull_UBO)(mapped)
    ubo.planes         = planes
    ubo.prev_view_proj = prev_vp
    ubo.cur_view_proj  = cur_vp
}

op_readback_visible_chunks :: proc "contextless" (cg: ^Chunk_Gpu, frame: u32) {
    if cg.readback_ready[frame] {
        counters := ([^]u32)(cg.readback[frame].mapped)
        // [0] = P1 opaque, [3..5] = P2 opaque/transp/blend
        cg.visible_chunks = counters[0] + counters[3] + counters[4] + counters[5]
        cg.visible_valid = true
        cg.readback_ready[frame] = false
    }
    if cg.high_water == 0 do cg.visible_valid = false
}



// --- Запись команд Vulkan (чистые операции над cmd) ---

record_transfers :: proc(cg: ^Chunk_Gpu, cmd: vulkan.CommandBuffer) {
vk.cmd_barrier(cmd,
{.COMPUTE_SHADER, .VERTEX_SHADER, .DRAW_INDIRECT, .TRANSFER},
{.SHADER_READ, .SHADER_WRITE, .INDIRECT_COMMAND_READ, .TRANSFER_WRITE},
{.TRANSFER}, {.TRANSFER_WRITE})

if cg.pending_clear {
vulkan.CmdFillBuffer(cmd, cg.headers.buffer, 0, vulkan.DeviceSize(vulkan.WHOLE_SIZE), 0)
vk.cmd_barrier(cmd, {.TRANSFER}, {.TRANSFER_WRITE}, {.TRANSFER}, {.TRANSFER_WRITE})
cg.pending_clear = false
}

vulkan.CmdFillBuffer(cmd, cg.counters.buffer, 0, PASS_COUNT * size_of(u32), 0)

if len(cg.vertex_copies) > 0 {
vulkan.CmdCopyBuffer(cmd, cg.staging[cg.staging_frame].buffer, cg.vertices.buffer,
u32(len(cg.vertex_copies)), raw_data(cg.vertex_copies))
clear(&cg.vertex_copies)
}

if len(cg.rt_copies) > 0 {
vulkan.CmdCopyBuffer(cmd, cg.staging[cg.staging_frame].buffer, cg.rt_voxels.buffer,
u32(len(cg.rt_copies)), raw_data(cg.rt_copies))
clear(&cg.rt_copies)
}

for index in cg.dirty {
vulkan.CmdUpdateBuffer(cmd, cg.headers.buffer,
vulkan.DeviceSize(index) * size_of(Header), size_of(Header),
&cg.pool[index])
cg.is_dirty[index] = false
}
clear(&cg.dirty)

vk.cmd_barrier(cmd,
{.TRANSFER}, {.TRANSFER_WRITE},
{.COMPUTE_SHADER, .VERTEX_SHADER, .FRAGMENT_SHADER}, {.SHADER_READ, .SHADER_WRITE})
}

record_cull :: proc(
cg: ^Chunk_Gpu, cmd: vulkan.CommandBuffer, ctx: ^vk.Context,
cull_pipeline: vulkan.Pipeline, cull_layout: vulkan.PipelineLayout,
player_chunk: [3]i32, cam_local: [3]f32, max_dist: f32,
phase: u32, use_hiz: bool,
) {
    if cg.high_water == 0 do return

    if phase == 1 {
        vk.cmd_barrier(cmd,
        {.DRAW_INDIRECT, .COMPUTE_SHADER}, {.INDIRECT_COMMAND_READ, .SHADER_WRITE},
        {.TRANSFER}, {.TRANSFER_WRITE})
        vulkan.CmdFillBuffer(cmd, cg.counters.buffer, 0, PASS_COUNT * size_of(u32), 0)
        vk.cmd_barrier(cmd, {.TRANSFER}, {.TRANSFER_WRITE}, {.COMPUTE_SHADER}, {.SHADER_READ, .SHADER_WRITE})
    }

    vulkan.CmdBindPipeline(cmd, .COMPUTE, cull_pipeline)
    vulkan.CmdBindDescriptorSets(cmd, .COMPUTE, cull_layout, 0, 1, &ctx.descriptor_set, 0, nil)

    push := Cull_Push{
        player_chunk = player_chunk,
        active_count = cg.high_water,
        cam_local    = cam_local,
        max_dist_sq  = -1 if CHUNK_DEBUG_NO_CULL else max_dist * max_dist,
        phase        = phase,
        use_hiz      = 1 if use_hiz else 0,
    }
    vulkan.CmdPushConstants(cmd, cull_layout, {.COMPUTE}, 0, size_of(Cull_Push), &push)
    vulkan.CmdDispatch(cmd, (cg.high_water + 63) / 64, 1, 1)

    vk.cmd_barrier(cmd, {.COMPUTE_SHADER}, {.SHADER_WRITE}, {.DRAW_INDIRECT}, {.INDIRECT_COMMAND_READ})
    vk.cmd_barrier(cmd, {.COMPUTE_SHADER}, {.SHADER_WRITE}, {.TRANSFER}, {.TRANSFER_READ})

    dst_off := vulkan.DeviceSize(0) if phase == 0 else vulkan.DeviceSize(PASS_COUNT * size_of(u32))
    region := vulkan.BufferCopy{srcOffset = 0, dstOffset = dst_off, size = PASS_COUNT * size_of(u32)}
    vulkan.CmdCopyBuffer(cmd, cg.counters.buffer, cg.readback[cg.staging_frame].buffer, 1, &region)
    if phase == 1 do cg.readback_ready[cg.staging_frame] = true
}


record_draw_pass :: proc(
cg: ^Chunk_Gpu, cmd: vulkan.CommandBuffer, ctx: ^vk.Context,
chunk_pipelines: [3]vulkan.Pipeline, chunk_layout: vulkan.PipelineLayout,
player_chunk: [3]i32, cam_local: [3]f32, fog_dist: f32,
pass: u32,
sun_dir: [3]f32, rt_flags: u32, time_sec: f32, ao_strength: f32,
) {
    if cg.high_water == 0 || pass >= PASS_COUNT do return

    vulkan.CmdBindDescriptorSets(cmd, .GRAPHICS, chunk_layout, 0, 1, &ctx.descriptor_set, 0, nil)
    vulkan.CmdBindPipeline(cmd, .GRAPHICS, chunk_pipelines[pass])

    push := Draw_Push{
        player_chunk = player_chunk,
        fog_dist     = fog_dist,
        cam_local    = cam_local,
        pass_type    = pass,
        sun_dir      = sun_dir,
        rt_flags     = rt_flags,
        time_sec     = time_sec,
        ao_strength  = ao_strength,
    }
    vulkan.CmdPushConstants(cmd, chunk_layout, {.VERTEX, .FRAGMENT}, 0, size_of(Draw_Push), &push)
    vulkan.CmdDrawIndirectCount(cmd,
    cg.commands[pass].buffer, 0,
    cg.counters.buffer, vulkan.DeviceSize(pass) * size_of(u32),
    cg.high_water, size_of(vulkan.DrawIndirectCommand))
}

report :: proc "contextless" (cg: ^Chunk_Gpu) -> Chunk_Gpu_Report {
used, total := op_vram_usage(cg)
return Chunk_Gpu_Report{
stats            = cg.stats,
pending          = len(cg.pending),
headers_used     = MAX_CHUNKS - len(cg.free_headers),
headers_total    = MAX_CHUNKS,
high_water       = cg.high_water,
vram_used_bytes  = used,
vram_total_bytes = total,
visible          = cg.visible_chunks,
visible_valid    = cg.visible_valid,
}
}