package render

import "core:fmt"
import "core:math/linalg"
import "core:mem"
import "vendor:glfw"
import "vendor:vulkan"

import "assets"
import "chunk_gpu"
import "vk"

block_atlas_upload :: proc(ctx: ^vk.Context, a: ^Atlas_Gpu, atlas: ^assets.Atlas) -> bool {
    for lvl in 0 ..< assets.MIP_LEVELS_COUNT {
        if atlas.levels[lvl] == nil {
            fmt.println("block_atlas_upload: нет уровня атласа", lvl)
            return false
        }
    }

    if a.image != 0 {
        vulkan.DeviceWaitIdle(ctx.device)
        mem_atlas_free_image(ctx.device, a)
    }

    if !mem_atlas_alloc_gpu(ctx, a, u32(atlas.levels[0].width)) do return false

    offsets: [assets.MIP_LEVELS_COUNT]vulkan.DeviceSize
    total: vulkan.DeviceSize
    for lvl in 0 ..< assets.MIP_LEVELS_COUNT {
        offsets[lvl] = total
        total += vulkan.DeviceSize(atlas.levels[lvl].width * atlas.levels[lvl].height * 4)
    }

    staging, staging_ok := vk.gpu_buffer_create(ctx, total, {.TRANSFER_SRC}, {.HOST_VISIBLE, .HOST_COHERENT})
    if !staging_ok do return false
    defer vk.gpu_buffer_destroy(ctx.device, &staging)

    for lvl in 0 ..< assets.MIP_LEVELS_COUNT {
        level := atlas.levels[lvl]
        dst := rawptr(uintptr(staging.mapped) + uintptr(offsets[lvl]))
        mem.copy(dst, raw_data(level.pixels), level.width * level.height * 4)
    }

    cmd, cmd_ok := vk.mem_alloc_one_time_cmd(ctx)
    if !cmd_ok do return false
    defer vk.mem_free_one_time_cmd(ctx, cmd)

    if !vk.cmd_begin_one_time(cmd) do return false
    op_atlas_record_upload(cmd, staging.buffer, a.image, atlas, offsets)
    if !vk.vk_ok(vulkan.EndCommandBuffer(cmd)) do return false
    if !vk.submit_one_time_and_wait(ctx, cmd) do return false

    // Фикс: обновляем ВСЕ descriptor sets (для всех кадров в полёте)
    if ctx.descriptor_sets[0] != 0 {
        info := op_atlas_descriptor(a)
        for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT {
            write := vk.write_image_sampler(ctx.descriptor_sets[i], ATLAS_BINDING, &info)
            vulkan.UpdateDescriptorSets(ctx.device, 1, &write, 0, nil)
        }
    }
    return true
}

init_render :: proc(r: ^State, block_names: []string = nil) -> bool {
    defer free_all(context.temp_allocator)

    op_camera_init(&r.camera)
    r.hooks.load_matrices = op_load_matrices
    r.rt_enabled     = true
    r.ao_enabled     = true
    r.rt_shadows     = true
    r.rt_reflections = true
    r.rtao_enabled   = true
    r.ao_strength    = 1.0
    r.sun_dir        = linalg.normalize([3]f32{0.45, 0.82, 0.35})

    if !vk.stage_ok(vk.init_platform(&r.vk, &r.window, &r.vulkan_version, "Lundragenion")) do return false
    if !vk.stage_ok(vk.init_swapchain_and_pass(&r.vk, r.window.handle)) do return false

    if !vk.stage_ok(mem_frame_buffers_create(&r.vk, r)) do return false
    if !vk.stage_ok(mem_gui_buffers_create(&r.vk, &r.gui)) do return false // <-- ДО mem_descriptors_create
    if !vk.stage_ok(chunk_gpu.init(&r.vk, &r.chunk_gpu)) do return false

    atlas, atlas_ok := assets.build_block_texture_atlas(BLOCK_TEXTURES_DIR, block_names)
    if !vk.stage_ok(atlas_ok) do return false
    defer assets.atlas_destroy(&atlas)
    if !vk.stage_ok(block_atlas_upload(&r.vk, &r.atlas, &atlas)) do return false
    empty_font := make([]u8, 1024 * 1024, context.temp_allocator)
    if !vk.stage_ok(upload_font_atlas(r, empty_font, 1024, 1024)) do return false
    if !vk.stage_ok(mem_hiz_create(&r.vk, &r.hiz)) do return false
    if !vk.stage_ok(mem_descriptors_create(r)) do return false
    if !vk.stage_ok(mem_chunk_pipelines_create(&r.vk, &r.chunk_pipelines)) do return false
    if !vk.stage_ok(mem_gui_pipeline_create(&r.vk, &r.gui)) do return false // <-- ПОСЛЕ mem_descriptors_create
    if !vk.stage_ok(mem_entity_create(&r.vk, &r.entity)) do return false

    verts := op_default_triangle()
    op_upload_vertices(r, verts[:])
    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT {
        r.vk.current_frame = u32(i)
        op_load_matrices(r)
    }
    r.vk.current_frame = 0
    return true
}

run_load_stage :: proc(r: ^State) -> bool {
    if r.hooks.load_vertices != nil do if !r.hooks.load_vertices(r) do return false
    if r.hooks.load_matrices != nil do if !r.hooks.load_matrices(r) do return false
    return true
}

record_frame_commands :: proc(r: ^State, cmd: vulkan.CommandBuffer, image_index: u32) -> bool {
    ctx := &r.vk
    if !vk.cmd_begin_one_time(cmd) do return false

    chunk_gpu.record_transfers(&r.chunk_gpu, cmd)

    planes := op_compute_frustum(r.camera, r.window.aspect)
    cur_vp := op_compute_view_proj(r.camera, r.window.aspect)
    player_chunk, cam_local := op_camera_chunk_split(r.camera.position)
    if r.rt_enabled {
        chunk_gpu.op_update_rt_grid(&r.chunk_gpu, player_chunk)
    }
    r.time_sec = f32(glfw.GetTime())

    cur_cam := [3]f64{r.camera.position.x, r.camera.position.y, r.camera.position.z}
    prev_vp := cur_vp
    if r.has_prev_frame {
        delta := [3]f32{
            f32(cur_cam.x - r.prev_cam_pos.x),
            f32(cur_cam.y - r.prev_cam_pos.y),
            f32(cur_cam.z - r.prev_cam_pos.z),
        }
        prev_vp = r.prev_vp_raw * linalg.matrix4_translate_f32(delta)
    }
    chunk_gpu.op_update_cull_ubo(&r.chunk_gpu, ctx.current_frame, planes, prev_vp, cur_vp)

    rt_flags: u32 = 0
    if r.ao_enabled do rt_flags |= chunk_gpu.RT_FLAG_AO_ENABLED
    if r.rt_enabled {
        rt_flags |= chunk_gpu.RT_FLAG_ENABLED
        if r.rt_shadows     do rt_flags |= chunk_gpu.RT_FLAG_SHADOWS
        if r.rt_reflections do rt_flags |= chunk_gpu.RT_FLAG_REFLECTIONS
        if r.rtao_enabled   do rt_flags |= chunk_gpu.RT_FLAG_RTAO
    }

    draw_pipelines := r.chunk_pipelines.draw_rt if r.rt_enabled else r.chunk_pipelines.draw

    // Фаза 1: Cull по прошлому Hi-Z (только Opaque)
    chunk_gpu.record_cull(
    &r.chunk_gpu, cmd, ctx,
    r.chunk_pipelines.cull, r.chunk_pipelines.cull_layout,
    player_chunk, cam_local, r.camera.far,
    phase = 0, use_hiz = r.hiz.valid,
    )

    // Render Pass 1: Clear + рисуем Opaque Фазы 1
    clears := [2]vulkan.ClearValue{
        {color = {float32 = {0.32, 0.52, 0.80, 1.0}}},
        {depthStencil = {depth = 1.0, stencil = 0}},
    }
    vk.cmd_begin_render_pass(cmd, ctx.render_pass, ctx.framebuffers[image_index], ctx.extent, clears[:])
    chunk_gpu.record_draw_pass(&r.chunk_gpu, cmd, ctx, draw_pipelines, r.chunk_pipelines.draw_layout, player_chunk, cam_local, r.camera.far, 0, r.sun_dir, rt_flags, r.time_sec, r.ao_strength)
    vulkan.CmdEndRenderPass(cmd)

    // Строим пирамиду Hi-Z из актуального буфера глубины текущего кадра
    op_record_hiz_build(cmd, ctx, &r.hiz)

    // Фаза 2: Cull по свежему Hi-Z (пропущенный Opaque + весь Transp и Blend)
    chunk_gpu.record_cull(
    &r.chunk_gpu, cmd, ctx,
    r.chunk_pipelines.cull, r.chunk_pipelines.cull_layout,
    player_chunk, cam_local, r.camera.far,
    phase = 1, use_hiz = true,
    )

    // Render Pass 2: Load color/depth + дорисовка
    vk.cmd_begin_render_pass(cmd, ctx.render_pass_load, ctx.framebuffers[image_index], ctx.extent, nil)
    chunk_gpu.record_draw_pass(&r.chunk_gpu, cmd, ctx, draw_pipelines, r.chunk_pipelines.draw_layout, player_chunk, cam_local, r.camera.far, 0, r.sun_dir, rt_flags, r.time_sec, r.ao_strength)
    chunk_gpu.record_draw_pass(&r.chunk_gpu, cmd, ctx, draw_pipelines, r.chunk_pipelines.draw_layout, player_chunk, cam_local, r.camera.far, 1, r.sun_dir, rt_flags, r.time_sec, r.ao_strength)

    for e in r.entity_draws {
        op_record_entity_draw(ctx, &r.entity, r.vertex_buffer.buffer, cmd, e.model, e.vertex_count)
    }

    chunk_gpu.record_draw_pass(&r.chunk_gpu, cmd, ctx, draw_pipelines, r.chunk_pipelines.draw_layout, player_chunk, cam_local, r.camera.far, 2, r.sun_dir, rt_flags, r.time_sec, r.ao_strength)
    op_record_gui_draw(ctx, &r.gui, cmd)
    vulkan.CmdEndRenderPass(cmd)

    r.prev_vp_raw    = cur_vp
    r.prev_cam_pos   = cur_cam
    r.has_prev_frame = true
    return vk.vk_ok(vulkan.EndCommandBuffer(cmd))
}

render_frame :: proc(r: ^State) -> bool {
    defer free_all(context.temp_allocator)

    ctx := &r.vk
    frame := ctx.current_frame

    if vulkan.WaitForFences(ctx.device, 1, &ctx.in_flight_fences[frame], true, max(u64)) != .SUCCESS do return false

    ctx.descriptor_set = ctx.descriptor_sets[frame]
    chunk_gpu.begin_frame(&r.chunk_gpu, frame)

    if !run_load_stage(r) do return false
    chunk_gpu.commit(&r.chunk_gpu)
    if r.hooks.prepare_cull != nil {
        r.hooks.prepare_cull(r, frame, r.hooks.user_data)
    }

    image_index: u32
    acq := vulkan.AcquireNextImageKHR(ctx.device, ctx.swap_chain, max(u64), ctx.image_available[frame], 0, &image_index)
    if acq == .ERROR_OUT_OF_DATE_KHR do return true
    if acq != .SUCCESS && acq != .SUBOPTIMAL_KHR do return false

    vulkan.ResetFences(ctx.device, 1, &ctx.in_flight_fences[frame])

    cmd := ctx.command_buffers[frame]
    if !record_frame_commands(r, cmd, image_index) do return false

    wait_stage := vulkan.PipelineStageFlags{.COLOR_ATTACHMENT_OUTPUT}
    submit_info := vulkan.SubmitInfo{
        sType = .SUBMIT_INFO, waitSemaphoreCount = 1, pWaitSemaphores = &ctx.image_available[frame],
        pWaitDstStageMask = &wait_stage, commandBufferCount = 1, pCommandBuffers = &cmd,
        signalSemaphoreCount = 1, pSignalSemaphores = &ctx.render_finished[image_index],
    }
    if !vk.vk_ok(vulkan.QueueSubmit(ctx.queue, 1, &submit_info, ctx.in_flight_fences[frame])) do return false

    present_info := vulkan.PresentInfoKHR{
        sType = .PRESENT_INFO_KHR, waitSemaphoreCount = 1, pWaitSemaphores = &ctx.render_finished[image_index],
        swapchainCount = 1, pSwapchains = &ctx.swap_chain, pImageIndices = &image_index,
    }
    pres := vulkan.QueuePresentKHR(ctx.queue, &present_info)
    if pres != .SUCCESS && pres != .SUBOPTIMAL_KHR && pres != .ERROR_OUT_OF_DATE_KHR do return false

    ctx.current_frame = (frame + 1) % vk.MAX_FRAMES_IN_FLIGHT
    glfw.PollEvents()
    return true
}

shutdown_render :: proc(r: ^State) {
    ctx := &r.vk
    vulkan.DeviceWaitIdle(ctx.device)

    mem_gui_destroy(ctx.device, &r.gui)
    mem_entity_destroy(ctx.device, &r.entity)
    delete(r.entity_draws)

    chunk_gpu.destroy(ctx.device, &r.chunk_gpu)
    mem_frame_buffers_destroy(ctx.device, r)
    mem_atlas_destroy(ctx.device, &r.atlas)

    mem_chunk_pipelines_destroy(ctx.device, &r.chunk_pipelines)
    mem_hiz_destroy(ctx.device, &r.hiz)
    mem_descriptors_destroy(ctx)

    vk.shutdown_core(ctx, &r.window)
}

// --- Публичный API для Orchestration.odin / chunk_pipeline.odin ---

load_obj_model :: assets.load_obj_model

upload_chunk_mesh :: proc(r: ^State, coord: [3]i32, quads: []u64) -> bool {
    return chunk_gpu.upload_mesh(&r.chunk_gpu, coord, quads)
}

upload_chunk_mesh_passes :: proc(r: ^State, coord: [3]i32, meshes: [chunk_gpu.PASS_COUNT][]u64) -> bool {
    return chunk_gpu.upload_mesh_passes(&r.chunk_gpu, coord, meshes)
}

upload_font_atlas :: proc(r: ^State, pixels: []u8, w, h: u32) -> bool {
    ctx := &r.vk
    f := &r.font
    if w == 0 || h == 0 || len(pixels) < int(w * h) do return false

    vulkan.DeviceWaitIdle(ctx.device)

    resized := f.image == 0 || f.width != w || f.height != h
    if resized {
        mem_font_free_image(ctx.device, f)
        if !mem_font_alloc_gpu(ctx, f, w, h) do return false
    }

    size := vulkan.DeviceSize(w * h)
    staging, ok := vk.gpu_buffer_create(ctx, size, {.TRANSFER_SRC}, {.HOST_VISIBLE, .HOST_COHERENT})
    if !ok do return false
    defer vk.gpu_buffer_destroy(ctx.device, &staging)

    mem.copy(staging.mapped, raw_data(pixels), int(size))

    cmd, cmd_ok := vk.mem_alloc_one_time_cmd(ctx)
    if !cmd_ok do return false
    defer vk.mem_free_one_time_cmd(ctx, cmd)

    if !vk.cmd_begin_one_time(cmd) do return false
    op_font_record_upload(cmd, staging.buffer, f.image, w, h)
    if !vk.vk_ok(vulkan.EndCommandBuffer(cmd)) do return false
    if !vk.submit_one_time_and_wait(ctx, cmd) do return false

    if resized && ctx.descriptor_sets[0] != 0 {
        info := op_font_descriptor(f)
        for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT {
            write := vk.write_image_sampler(ctx.descriptor_sets[i], FONT_BINDING, &info)
            vulkan.UpdateDescriptorSets(ctx.device, 1, &write, 0, nil)
        }
    }
    return true
}

remove_chunk :: proc(r: ^State, coord: [3]i32) {
    chunk_gpu.remove(&r.chunk_gpu, coord)
}

upload_chunk_voxels :: proc(r: ^State, coord: [3]i32, words: []u32) -> bool {
    return chunk_gpu.upload_chunk_voxels(&r.chunk_gpu, coord, words)
}

remove_chunk_voxels :: proc(r: ^State, coord: [3]i32) {
    chunk_gpu.remove_chunk_voxels(&r.chunk_gpu, coord)
}