package render

import "core:math"
import "core:mem"
import "vendor:vulkan"

import "../engine_math"
import "assets"
import "chunk_gpu"
import vk_pkg "vk"

IDENTITY4 :: matrix[4, 4]f32{
    1, 0, 0, 0,
    0, 1, 0, 0,
    0, 0, 1, 0,
    0, 0, 0, 1,
}

op_camera_init :: proc(camera: ^Camera) {
    camera.far           = 2048.0
    camera.near          = 0.08
    camera.fov_y         = 90
    camera.transposition = engine_math.rot4d_identity()
}

op_camera_near_corner_reach :: #force_inline proc "contextless" (near, fov_y_deg, aspect: f32) -> f32 {
    t := math.tan(math.to_radians(fov_y_deg) * 0.5)
    return near * math.sqrt(1.0 + t * t * (1.0 + aspect * aspect))
}

// Гарантирует, что углы near-плоскости не выходят за пределы полуширины AABB игрока
op_camera_safe_near :: proc "contextless" (player_half_width, fov_y_deg, aspect: f32, margin: f32 = 0.02) -> f32 {
    t := math.tan(math.to_radians(fov_y_deg) * 0.5)
    scale := math.sqrt(1.0 + t * t * (1.0 + aspect * aspect))
    return clamp((player_half_width - margin) / scale, f32(0.02), f32(0.12))
}

op_perspective_vk :: #force_inline proc "contextless" (fov_y_rad, aspect, near, far: f32) -> matrix[4, 4]f32 {
    f := 1.0 / math.tan(fov_y_rad / 2.0)
    return matrix[4, 4]f32{
        f / aspect, 0,  0,                  0,
        0,         -f,  0,                  0,
        0,          0,  far / (far - near), (near * far) / (near - far),
        0,          0,  1,                  0,
    }
}

op_frustum_planes_zo :: proc "contextless" (m: matrix[4, 4]f32) -> (planes: [6][4]f32) {
    row :: proc "contextless" (m: matrix[4, 4]f32, i: int) -> [4]f32 {
        return {m[i, 0], m[i, 1], m[i, 2], m[i, 3]}
    }
    r0, r1, r2, r3 := row(m, 0), row(m, 1), row(m, 2), row(m, 3)
    planes[0] = r3 + r0
    planes[1] = r3 - r0
    planes[2] = r3 + r1
    planes[3] = r3 - r1
    planes[4] = r2
    planes[5] = r3 - r2
    return
}

op_camera_chunk_split :: proc "contextless" (cam: Position_4D) -> (chunk: [3]i32, local: [3]f32) {
    p := [3]f64{cam.x, cam.y, cam.z}
    for i in 0 ..< 3 {
        c := math.floor(p[i] / CHUNK_EDGE_BLOCKS)
        chunk[i] = i32(c)
        local[i] = f32(p[i] - c * CHUNK_EDGE_BLOCKS)
    }
    return
}

op_compute_frustum :: proc(cam: Camera, aspect: f32) -> [6][4]f32 {
    fovy_rad := math.to_radians(cam.fov_y)
    proj := op_perspective_vk(fovy_rad, aspect, cam.near, cam.far)
    view := engine_math.rot4d_to_view_mat4(cam.transposition)
    return op_frustum_planes_zo(proj * view)
}

op_vertex_binding_desc :: proc "contextless" () -> vulkan.VertexInputBindingDescription {
    return {binding = 0, stride = size_of(Vertex), inputRate = .VERTEX}
}

op_vertex_attrib_descs :: proc "contextless" () -> [2]vulkan.VertexInputAttributeDescription {
    return [2]vulkan.VertexInputAttributeDescription{
        {binding = 0, location = 0, format = .R32G32B32_SFLOAT, offset = u32(offset_of(Vertex, pos))},
        {binding = 0, location = 1, format = .R32G32B32_SFLOAT, offset = u32(offset_of(Vertex, color))},
    }
}

op_default_triangle :: proc "contextless" () -> [6]Vertex {
    return {
        {pos = {-0.5, -0.5, 1}, color = {0.0, 0.0, 1.0}},
        {pos = {-0.5,  0.5, 1}, color = {1.0, 0.0, 1.0}},
        {pos = { 0.5,  0.5, 1}, color = {1.0, 0.0, 0.0}},
        {pos = { 0.5,  0.5, 1}, color = {1.0, 0.0, 0.0}},
        {pos = { 0.5, -0.5, 1}, color = {1.0, 0.0, 1.0}},
        {pos = {-0.5, -0.5, 1}, color = {0.0, 0.0, 1.0}},
    }
}

op_atlas_descriptor :: #force_inline proc "contextless" (a: ^Atlas_Gpu) -> vulkan.DescriptorImageInfo {
    return {sampler = a.sampler, imageView = a.view, imageLayout = .SHADER_READ_ONLY_OPTIMAL}
}

op_atlas_record_upload :: proc(
cmd: vulkan.CommandBuffer,
staging_buf: vulkan.Buffer,
dst_image: vulkan.Image,
atlas: ^assets.Atlas,
offsets: [assets.MIP_LEVELS_COUNT]vulkan.DeviceSize,
) {
    all_mips := vulkan.ImageSubresourceRange{
        aspectMask = {.COLOR}, baseMipLevel = 0, levelCount = assets.MIP_LEVELS_COUNT, baseArrayLayer = 0, layerCount = 1,
    }

    to_dst := vulkan.ImageMemoryBarrier{
        sType = .IMAGE_MEMORY_BARRIER, dstAccessMask = {.TRANSFER_WRITE},
        oldLayout = .UNDEFINED, newLayout = .TRANSFER_DST_OPTIMAL,
        srcQueueFamilyIndex = vulkan.QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex = vulkan.QUEUE_FAMILY_IGNORED,
        image = dst_image, subresourceRange = all_mips,
    }
    vulkan.CmdPipelineBarrier(cmd, {.TOP_OF_PIPE}, {.TRANSFER}, {}, 0, nil, 0, nil, 1, &to_dst)

    regions: [assets.MIP_LEVELS_COUNT]vulkan.BufferImageCopy
    for lvl in 0 ..< assets.MIP_LEVELS_COUNT {
        regions[lvl] = vulkan.BufferImageCopy{
            bufferOffset     = offsets[lvl],
            imageSubresource = {aspectMask = {.COLOR}, mipLevel = u32(lvl), baseArrayLayer = 0, layerCount = 1},
            imageExtent      = {width = u32(atlas.levels[lvl].width), height = u32(atlas.levels[lvl].height), depth = 1},
        }
    }
    vulkan.CmdCopyBufferToImage(cmd, staging_buf, dst_image, .TRANSFER_DST_OPTIMAL, assets.MIP_LEVELS_COUNT, &regions[0])

    to_read := vulkan.ImageMemoryBarrier{
        sType = .IMAGE_MEMORY_BARRIER, srcAccessMask = {.TRANSFER_WRITE}, dstAccessMask = {.SHADER_READ},
        oldLayout = .TRANSFER_DST_OPTIMAL, newLayout = .SHADER_READ_ONLY_OPTIMAL,
        srcQueueFamilyIndex = vulkan.QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex = vulkan.QUEUE_FAMILY_IGNORED,
        image = dst_image, subresourceRange = all_mips,
    }
    vulkan.CmdPipelineBarrier(cmd, {.TRANSFER}, {.FRAGMENT_SHADER}, {}, 0, nil, 0, nil, 1, &to_read)
}

// --- Операции записи в mapped-буферы ---

op_upload_vertices :: proc(r: ^State, vertices: []Vertex) -> bool {
    size := len(vertices) * size_of(Vertex)
    if size > int(r.vertex_buffer.size) || r.vertex_buffer.mapped == nil do return false
    mem.copy(r.vertex_buffer.mapped, raw_data(vertices), size)
    r.vertex_count = u32(len(vertices))
    return true
}

op_upload_matrices :: proc(r: ^State, ubo: ^Uniform_Buffer_Object) -> bool {
    buf := &r.uniform_buffers[r.vk.current_frame]
    if buf.mapped == nil do return false
    mem.copy(buf.mapped, ubo, size_of(Uniform_Buffer_Object))
    return true
}

op_load_matrices :: proc(r: ^State) -> bool {
    fovy_rad := math.to_radians(r.camera.fov_y)
    proj := op_perspective_vk(fovy_rad, r.window.aspect, r.camera.near, r.camera.far)
    view := engine_math.rot4d_to_view_mat4(r.camera.transposition)
    ubo := Uniform_Buffer_Object{model = IDENTITY4, view = view, projection = proj}
    return op_upload_matrices(r, &ubo)
}

op_upload_gui_commands :: proc(gui: ^Gui_Context, frame: u32, cmds: []Gui_Command) {
    count := min(u32(len(cmds)), MAX_GUI_COMMANDS)
    gui.cmd_counts[frame] = count
    if count > 0 {
        mem.copy(gui.buffers[frame].mapped, raw_data(cmds), int(count) * size_of(Gui_Command))
    }
}

// --- Операции записи draw-команд ---

op_record_entity_draw :: proc(
ctx: ^vk_pkg.Context, entity: ^Entity_Context, vertex_buf: vulkan.Buffer,
cmd: vulkan.CommandBuffer, model: matrix[4, 4]f32, vertex_count: u32,
) {
    if vertex_count == 0 do return

    vulkan.CmdBindPipeline(cmd, .GRAPHICS, entity.pipeline)
    vulkan.CmdBindDescriptorSets(cmd, .GRAPHICS, entity.layout, 0, 1, &ctx.descriptor_set, 0, nil)

    offsets := [1]vulkan.DeviceSize{0}
    buffers := [1]vulkan.Buffer{vertex_buf}
    vulkan.CmdBindVertexBuffers(cmd, 0, 1, &buffers[0], &offsets[0])

    push := Entity_Push{model = model, color = {1, 1, 1, 1}}
    vulkan.CmdPushConstants(cmd, entity.layout, {.VERTEX, .FRAGMENT}, 0, size_of(Entity_Push), &push)
    vulkan.CmdDraw(cmd, vertex_count, 1, 0, 0)
}

op_record_gui_draw :: proc(ctx: ^vk_pkg.Context, gui: ^Gui_Context, cmd: vulkan.CommandBuffer) {
    count := gui.cmd_counts[ctx.current_frame]
    if count == 0 do return

    vulkan.CmdBindPipeline(cmd, .GRAPHICS, gui.pipeline)
    vulkan.CmdBindDescriptorSets(cmd, .GRAPHICS, gui.layout, 0, 1, &ctx.descriptor_set, 0, nil)

    push := Gui_Push{screen_size = {f32(ctx.extent.width), f32(ctx.extent.height)}}
    vulkan.CmdPushConstants(cmd, gui.layout, {.VERTEX, .FRAGMENT}, 0, size_of(Gui_Push), &push)
    vulkan.CmdDraw(cmd, 6 * count, 1, 0, 0)
}

op_font_descriptor :: #force_inline proc "contextless" (f: ^Font_Gpu) -> vulkan.DescriptorImageInfo {
    return {sampler = f.sampler, imageView = f.view, imageLayout = .SHADER_READ_ONLY_OPTIMAL}
}

op_font_record_upload :: proc(cmd: vulkan.CommandBuffer, staging_buf: vulkan.Buffer, dst_image: vulkan.Image, w, h: u32) {
    sub := vulkan.ImageSubresourceRange{aspectMask = {.COLOR}, baseMipLevel = 0, levelCount = 1, baseArrayLayer = 0, layerCount = 1}
    to_dst := vulkan.ImageMemoryBarrier{
        sType = .IMAGE_MEMORY_BARRIER, dstAccessMask = {.TRANSFER_WRITE},
        oldLayout = .UNDEFINED, newLayout = .TRANSFER_DST_OPTIMAL,
        srcQueueFamilyIndex = vulkan.QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex = vulkan.QUEUE_FAMILY_IGNORED,
        image = dst_image, subresourceRange = sub,
    }
    vulkan.CmdPipelineBarrier(cmd, {.TOP_OF_PIPE}, {.TRANSFER}, {}, 0, nil, 0, nil, 1, &to_dst)

    region := vulkan.BufferImageCopy{
        imageSubresource = {aspectMask = {.COLOR}, mipLevel = 0, baseArrayLayer = 0, layerCount = 1},
        imageExtent      = {width = w, height = h, depth = 1},
    }
    vulkan.CmdCopyBufferToImage(cmd, staging_buf, dst_image, .TRANSFER_DST_OPTIMAL, 1, &region)

    to_read := vulkan.ImageMemoryBarrier{
        sType = .IMAGE_MEMORY_BARRIER, srcAccessMask = {.TRANSFER_WRITE}, dstAccessMask = {.SHADER_READ},
        oldLayout = .TRANSFER_DST_OPTIMAL, newLayout = .SHADER_READ_ONLY_OPTIMAL,
        srcQueueFamilyIndex = vulkan.QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex = vulkan.QUEUE_FAMILY_IGNORED,
        image = dst_image, subresourceRange = sub,
    }
    vulkan.CmdPipelineBarrier(cmd, {.TRANSFER}, {.FRAGMENT_SHADER}, {}, 0, nil, 0, nil, 1, &to_read)
}
// --- Публичный неаллоцирующий API для внешних модулей ---

upload_vertices :: op_upload_vertices

upload_gui_commands :: proc(r: ^State, cmds: []Gui_Command) {
    op_upload_gui_commands(&r.gui, r.vk.current_frame, cmds)
}

chunk_gpu_report :: proc(r: ^State) -> chunk_gpu.Chunk_Gpu_Report {
    return chunk_gpu.report(&r.chunk_gpu)
}

op_compute_view_proj :: proc(cam: Camera, aspect: f32) -> matrix[4, 4]f32 {
    fovy_rad := math.to_radians(cam.fov_y)
    proj := op_perspective_vk(fovy_rad, aspect, cam.near, cam.far)
    view := engine_math.rot4d_to_view_mat4(cam.transposition)
    return proj * view
}

op_cmd_image_barrier :: proc(
cmd: vulkan.CommandBuffer,
img: vulkan.Image,
aspect: vulkan.ImageAspectFlags,
old_layout, new_layout: vulkan.ImageLayout,
src_stage: vulkan.PipelineStageFlags, src_access: vulkan.AccessFlags,
dst_stage: vulkan.PipelineStageFlags, dst_access: vulkan.AccessFlags,
base_mip: u32 = 0, level_count: u32 = 1,
) {
    b := vulkan.ImageMemoryBarrier{
        sType               = .IMAGE_MEMORY_BARRIER,
        srcAccessMask       = src_access,
        dstAccessMask       = dst_access,
        oldLayout           = old_layout,
        newLayout           = new_layout,
        srcQueueFamilyIndex = vulkan.QUEUE_FAMILY_IGNORED,
        dstQueueFamilyIndex = vulkan.QUEUE_FAMILY_IGNORED,
        image               = img,
        subresourceRange    = {
            aspectMask = aspect, baseMipLevel = base_mip, levelCount = level_count,
            baseArrayLayer = 0, layerCount = 1,
        },
    }
    vulkan.CmdPipelineBarrier(cmd, src_stage, dst_stage, {}, 0, nil, 0, nil, 1, &b)
}

op_record_hiz_build :: proc(cmd: vulkan.CommandBuffer, ctx: ^vk_pkg.Context, hiz: ^HiZ_Gpu) {
    op_cmd_image_barrier(cmd, ctx.depth_image, {.DEPTH},
    .DEPTH_STENCIL_ATTACHMENT_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL,
    {.LATE_FRAGMENT_TESTS}, {.DEPTH_STENCIL_ATTACHMENT_WRITE},
    {.COMPUTE_SHADER}, {.SHADER_READ})

    op_cmd_image_barrier(cmd, hiz.image, {.COLOR},
    .UNDEFINED, .GENERAL,
    {.COMPUTE_SHADER}, {.SHADER_READ},
    {.COMPUTE_SHADER}, {.SHADER_WRITE}, 0, hiz.mip_count)

    vulkan.CmdBindPipeline(cmd, .COMPUTE, hiz.reduce_pipe)

    src_w, src_h := i32(hiz.width), i32(hiz.height)
    for m in 0 ..< hiz.mip_count {
        dst_w := src_w if m == 0 else max(i32(1), src_w >> 1)
        dst_h := src_h if m == 0 else max(i32(1), src_h >> 1)

        vulkan.CmdBindDescriptorSets(cmd, .COMPUTE, hiz.reduce_layout, 0, 1, &hiz.desc_sets[m], 0, nil)
        push := HiZ_Push{
            src_size = {src_w, src_h},
            dst_size = {dst_w, dst_h},
            is_copy  = 1 if m == 0 else 0,
        }
        vulkan.CmdPushConstants(cmd, hiz.reduce_layout, {.COMPUTE}, 0, size_of(HiZ_Push), &push)
        vulkan.CmdDispatch(cmd, u32((dst_w + 7) / 8), u32((dst_h + 7) / 8), 1)

        vk_pkg.cmd_barrier(cmd, {.COMPUTE_SHADER}, {.SHADER_WRITE}, {.COMPUTE_SHADER}, {.SHADER_READ})
        src_w, src_h = dst_w, dst_h
    }

    op_cmd_image_barrier(cmd, hiz.image, {.COLOR},
    .GENERAL, .SHADER_READ_ONLY_OPTIMAL,
    {.COMPUTE_SHADER}, {.SHADER_WRITE},
    {.COMPUTE_SHADER}, {.SHADER_READ}, 0, hiz.mip_count)

    op_cmd_image_barrier(cmd, ctx.depth_image, {.DEPTH},
    .SHADER_READ_ONLY_OPTIMAL, .DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
    {.COMPUTE_SHADER}, {.SHADER_READ},
    {.EARLY_FRAGMENT_TESTS, .LATE_FRAGMENT_TESTS}, {.DEPTH_STENCIL_ATTACHMENT_READ, .DEPTH_STENCIL_ATTACHMENT_WRITE})

    hiz.valid = true
}