package chunk_gpu

import "core:fmt"
import "core:mem"
import "core:slice"
import "vendor:vulkan"

import "../gpu_mem"
import "../vk"

mem_chunk_gpu_alloc :: proc(ctx: ^vk.Context, cg: ^Chunk_Gpu) -> bool {
    props: vulkan.PhysicalDeviceProperties
    vulkan.GetPhysicalDeviceProperties(ctx.physical_device, &props)

    vertex_bytes := vulkan.DeviceSize(VERTEX_SSBO_BYTES)
    if max_range := vulkan.DeviceSize(props.limits.maxStorageBufferRange); vertex_bytes > max_range {
        vertex_bytes = max_range &~ 7
        fmt.println("chunk_gpu_init: вершинный SSBO урезан до maxStorageBufferRange:", vertex_bytes / (1024 * 1024), "MiB")
    }

    dev_local := vulkan.MemoryPropertyFlags{.DEVICE_LOCAL}
    ok: bool

    cg.vertices, ok = vk.gpu_buffer_create(ctx, vertex_bytes, {.STORAGE_BUFFER, .TRANSFER_DST}, dev_local)
    if !ok do return false
    cg.headers, ok = vk.gpu_buffer_create(ctx, MAX_CHUNKS * size_of(Header), {.STORAGE_BUFFER, .TRANSFER_DST}, dev_local)
    if !ok do return false
    for p in 0 ..< PASS_COUNT {
        cg.commands[p], ok = vk.gpu_buffer_create(ctx, MAX_CHUNKS * size_of(vulkan.DrawIndirectCommand), {.STORAGE_BUFFER, .INDIRECT_BUFFER}, dev_local)
        if !ok do return false
    }
    cg.counters, ok = vk.gpu_buffer_create(ctx, PASS_COUNT * size_of(u32), {.STORAGE_BUFFER, .INDIRECT_BUFFER, .TRANSFER_DST, .TRANSFER_SRC}, dev_local)
    if !ok do return false
    cg.drawn_p1, ok = vk.gpu_buffer_create(ctx, MAX_CHUNKS * size_of(u32), {.STORAGE_BUFFER}, dev_local)
    if !ok do return false

    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT {
        cg.staging[i], ok = vk.gpu_buffer_create(ctx, STAGING_BYTES, {.TRANSFER_SRC}, {.HOST_VISIBLE, .HOST_COHERENT})
        if !ok do return false
    }
    vis_bytes := vulkan.DeviceSize((MAX_CHUNKS / 32) * size_of(u32))
    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT {
        cg.vis_bits[i], ok = vk.gpu_buffer_create(ctx, vis_bytes, {.STORAGE_BUFFER}, {.HOST_VISIBLE, .HOST_COHERENT})
        if !ok do return false
        mem.set(cg.vis_bits[i].mapped, 0xFF, int(vis_bytes))
    }
    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT {
        cg.cull_ubo[i], ok = vk.gpu_buffer_create(ctx, size_of(Cull_UBO), {.UNIFORM_BUFFER}, {.HOST_VISIBLE, .HOST_COHERENT})
        if !ok do return false
        mem.zero(cg.cull_ubo[i].mapped, size_of(Cull_UBO))
    }
    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT {
        cg.readback[i], ok = vk.gpu_buffer_create(ctx, 2 * PASS_COUNT * size_of(u32), {.TRANSFER_DST}, {.HOST_VISIBLE, .HOST_COHERENT})
        if !ok do return false
        mem.zero(cg.readback[i].mapped, 2 * PASS_COUNT * size_of(u32))
    }

    rt_bytes := vulkan.DeviceSize(RT_MAX_CHUNKS * RT_CHUNK_BYTES)
    if max_range := vulkan.DeviceSize(props.limits.maxStorageBufferRange); rt_bytes > max_range {
        rt_bytes = (max_range / RT_CHUNK_BYTES) * RT_CHUNK_BYTES
    }
    cg.rt_max_chunks = u32(rt_bytes / RT_CHUNK_BYTES)
    cg.rt_voxels, ok = vk.gpu_buffer_create(ctx, rt_bytes, {.STORAGE_BUFFER, .TRANSFER_DST}, dev_local)
    if !ok do return false

    grid_bytes := vulkan.DeviceSize(RT_GRID_CELLS * size_of(i32))
    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT {
        cg.rt_grid[i], ok = vk.gpu_buffer_create(ctx, grid_bytes, {.STORAGE_BUFFER}, {.HOST_VISIBLE, .HOST_COHERENT})
        if !ok do return false
        mem.set(cg.rt_grid[i].mapped, 0xFF, int(grid_bytes))
    }

    gpu_mem.vram_init(&cg.vram, u32(vertex_bytes))

    resize(&cg.pool, MAX_CHUNKS)
    resize(&cg.is_dirty, MAX_CHUNKS)
    reserve(&cg.free_headers, MAX_CHUNKS)
    reserve(&cg.dirty, MAX_CHUNKS)
    reserve(&cg.vertex_copies, MAX_CHUNKS * PASS_COUNT)
    reserve(&cg.header_zombies, MAX_CHUNKS)
    reserve(&cg.mem_zombies, MAX_CHUNKS * PASS_COUNT * 2)
    reserve(&cg.index_of, MAX_CHUNKS * 2)
    reserve(&cg.rt_free_slots, int(cg.rt_max_chunks))
    reserve(&cg.rt_slot_of, int(cg.rt_max_chunks) * 2)
    reserve(&cg.rt_slot_zombies, int(cg.rt_max_chunks))
    reserve(&cg.rt_pending, 256)
    reserve(&cg.rt_copies, 256)
    return true
}

mem_chunk_gpu_free :: proc(device: vulkan.Device, cg: ^Chunk_Gpu) {
    for &up in cg.pending do mem_free_meshes(&up.meshes)
    for &up in cg.rt_pending do delete(up.words)
    delete(cg.rt_pending)
    delete(cg.rt_copies)
    delete(cg.rt_slot_zombies)
    delete(cg.rt_slot_of)
    delete(cg.rt_free_slots)
    delete(cg.pending)
    delete(cg.header_zombies)
    delete(cg.mem_zombies)
    delete(cg.pool)
    delete(cg.free_headers)
    delete(cg.index_of)
    delete(cg.vertex_copies)
    delete(cg.dirty)
    delete(cg.is_dirty)
    gpu_mem.vram_destroy(&cg.vram)

    vk.gpu_buffer_destroy(device, &cg.vertices)
    vk.gpu_buffer_destroy(device, &cg.headers)
    vk.gpu_buffer_destroy(device, &cg.counters)
    vk.gpu_buffer_destroy(device, &cg.drawn_p1)
    vk.gpu_buffer_destroy(device, &cg.rt_voxels)
    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT do vk.gpu_buffer_destroy(device, &cg.rt_grid[i])
    for p in 0 ..< PASS_COUNT do vk.gpu_buffer_destroy(device, &cg.commands[p])
    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT do vk.gpu_buffer_destroy(device, &cg.staging[i])
    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT do vk.gpu_buffer_destroy(device, &cg.readback[i])
    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT do vk.gpu_buffer_destroy(device, &cg.vis_bits[i])
    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT do vk.gpu_buffer_destroy(device, &cg.cull_ubo[i])
}

mem_clone_meshes :: proc(meshes: [PASS_COUNT][]u64) -> (copies: [PASS_COUNT][]u64) {
    for p in 0 ..< PASS_COUNT do copies[p] = slice.clone(meshes[p])
    return copies
}

mem_free_meshes :: proc(meshes: ^[PASS_COUNT][]u64) {
    for p in 0 ..< PASS_COUNT do delete(meshes[p])
}

mem_vram_alloc :: proc(cg: ^Chunk_Gpu, bytes, align: u32) -> (u32, bool) {
    return gpu_mem.vram_alloc(&cg.vram, bytes, align)
}

mem_vram_free :: proc(cg: ^Chunk_Gpu, offset, size: u32) {
    gpu_mem.vram_free(&cg.vram, offset, size)
}