package render

import "core:fmt"
import "core:mem"
import "vendor:vulkan"
import "core:math"

import "assets"
import "chunk_gpu"
import "vk"

mem_frame_buffers_create :: proc(ctx: ^vk.Context, r: ^State) -> bool {
    ok: bool
    r.vertex_buffer, ok = vk.gpu_buffer_create(ctx, 1024 * 1024, {.VERTEX_BUFFER}, {.HOST_VISIBLE, .HOST_COHERENT})
    if !ok do return false

    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT {
        r.uniform_buffers[i], ok = vk.gpu_buffer_create(ctx, UNIFORM_BUFFER_SIZE, {.UNIFORM_BUFFER}, {.HOST_VISIBLE, .HOST_COHERENT})
        if !ok do return false
    }
    return true
}

mem_frame_buffers_destroy :: proc(device: vulkan.Device, r: ^State) {
    vk.gpu_buffer_destroy(device, &r.vertex_buffer)
    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT {
        vk.gpu_buffer_destroy(device, &r.uniform_buffers[i])
    }
}

mem_font_free_image :: proc(device: vulkan.Device, f: ^Font_Gpu) {
    if f.view   != 0 do vulkan.DestroyImageView(device, f.view, nil)
    if f.image  != 0 do vulkan.DestroyImage(device, f.image, nil)
    if f.memory != 0 do vulkan.FreeMemory(device, f.memory, nil)
    f.view, f.image, f.memory = 0, 0, 0
    f.width, f.height = 0, 0
}

mem_font_alloc_gpu :: proc(ctx: ^vk.Context, f: ^Font_Gpu, w, h: u32) -> bool {
    image_info := vulkan.ImageCreateInfo{
        sType = .IMAGE_CREATE_INFO, imageType = .D2, format = FONT_FORMAT,
        extent = {width = w, height = h, depth = 1},
        mipLevels = 1, arrayLayers = 1, samples = {._1},
        tiling = .OPTIMAL, usage = {.TRANSFER_DST, .SAMPLED},
        sharingMode = .EXCLUSIVE, initialLayout = .UNDEFINED,
    }
    if !vk.vk_ok(vulkan.CreateImage(ctx.device, &image_info, nil, &f.image)) do return false

    req: vulkan.MemoryRequirements
    vulkan.GetImageMemoryRequirements(ctx.device, f.image, &req)
    mem_ok: bool
    f.memory, mem_ok = vk.allocate_memory(ctx, req, {.DEVICE_LOCAL})
    if !mem_ok do return false
    if !vk.vk_ok(vulkan.BindImageMemory(ctx.device, f.image, f.memory, 0)) do return false

    view_info := vk.image_view_info(f.image, FONT_FORMAT, {.COLOR})
    if !vk.vk_ok(vulkan.CreateImageView(ctx.device, &view_info, nil, &f.view)) do return false

    if f.sampler == 0 {
        sampler_info := vulkan.SamplerCreateInfo{
            sType = .SAMPLER_CREATE_INFO, magFilter = .LINEAR, minFilter = .LINEAR,
            mipmapMode = .NEAREST, addressModeU = .CLAMP_TO_EDGE,
            addressModeV = .CLAMP_TO_EDGE, addressModeW = .CLAMP_TO_EDGE,
        }
        if !vk.vk_ok(vulkan.CreateSampler(ctx.device, &sampler_info, nil, &f.sampler)) do return false
    }
    f.width, f.height = w, h
    return true
}

mem_font_destroy :: proc(device: vulkan.Device, f: ^Font_Gpu) {
    mem_font_free_image(device, f)
    if f.sampler != 0 {
        vulkan.DestroySampler(device, f.sampler, nil)
        f.sampler = 0
    }
}

mem_gui_create :: proc(ctx: ^vk.Context, gui: ^Gui_Context) -> bool {
    size := vulkan.DeviceSize(size_of(Gui_Command) * MAX_GUI_COMMANDS)
    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT {
        buf, ok := vk.gpu_buffer_create(ctx, size, {.STORAGE_BUFFER}, {.HOST_VISIBLE, .HOST_COHERENT})
        if !ok do return false
        gui.buffers[i] = buf
    }
    if !vk.create_pipeline_layout(ctx, {.VERTEX, .FRAGMENT}, size_of(Gui_Push), &gui.layout) do return false

    // В render/Mem.odin -> mem_gui_create
    desc := vk.Pipeline_Desc{
        vert_path  = GUI_VERT_PATH,
        frag_path  = GUI_FRAG_PATH,
        topology   = .TRIANGLE_LIST,
        cull_mode  = {}, // <-- убираем back-face culling для 2D GUI
        front_face = .COUNTER_CLOCKWISE,
        blend      = true,
        depth_test = false,
        depth_write = false,
    }
    return vk.create_pipeline(ctx, desc, gui.layout, &gui.pipeline)
}

mem_gui_buffers_create :: proc(ctx: ^vk.Context, gui: ^Gui_Context) -> bool {
    size := vulkan.DeviceSize(size_of(Gui_Command) * MAX_GUI_COMMANDS)
    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT {
        buf, ok := vk.gpu_buffer_create(ctx, size, {.STORAGE_BUFFER}, {.HOST_VISIBLE, .HOST_COHERENT})
        if !ok do return false
        gui.buffers[i] = buf
    }
    return true
}

mem_gui_pipeline_create :: proc(ctx: ^vk.Context, gui: ^Gui_Context) -> bool {
    if !vk.create_pipeline_layout(ctx, {.VERTEX, .FRAGMENT}, size_of(Gui_Push), &gui.layout) do return false

    desc := vk.Pipeline_Desc{
        vert_path  = GUI_VERT_PATH,
        frag_path  = GUI_FRAG_PATH,
        topology   = .TRIANGLE_LIST,
        cull_mode  = {}, // для 2D GUI лучше отключить отсечение граней
        front_face = .COUNTER_CLOCKWISE,
        blend      = true,
        depth_test = false,
        depth_write = false,
    }
    return vk.create_pipeline(ctx, desc, gui.layout, &gui.pipeline)
}

mem_gui_destroy :: proc(device: vulkan.Device, gui: ^Gui_Context) {
    vulkan.DestroyPipeline(device, gui.pipeline, nil)
    vulkan.DestroyPipelineLayout(device, gui.layout, nil)
    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT {
        vk.gpu_buffer_destroy(device, &gui.buffers[i])
    }
    gui^ = {}
}

mem_entity_create :: proc(ctx: ^vk.Context, entity: ^Entity_Context) -> bool {
    if !vk.create_pipeline_layout(ctx, {.VERTEX, .FRAGMENT}, size_of(Entity_Push), &entity.layout) do return false

    bindings := [1]vulkan.VertexInputBindingDescription{op_vertex_binding_desc()}
    attribs  := op_vertex_attrib_descs()

    desc := vk.Pipeline_Desc{
        vert_path       = ENTITY_VERT_PATH,
        frag_path       = ENTITY_FRAG_PATH,
        topology        = .TRIANGLE_LIST,
        cull_mode       = {},
        front_face      = .CLOCKWISE,
        blend           = false,
        depth_test      = true,
        depth_write     = true,
        vertex_bindings = bindings[:],
        vertex_attribs  = attribs[:],
    }
    return vk.create_pipeline(ctx, desc, entity.layout, &entity.pipeline)
}

mem_entity_destroy :: proc(device: vulkan.Device, entity: ^Entity_Context) {
    vulkan.DestroyPipeline(device, entity.pipeline, nil)
    vulkan.DestroyPipelineLayout(device, entity.layout, nil)
    entity^ = {}
}

mem_chunk_pipelines_create :: proc(ctx: ^vk.Context, cp: ^Chunk_Pipelines) -> bool {
    if !vk.create_pipeline_layout(ctx, {.COMPUTE}, size_of(chunk_gpu.Cull_Push), &cp.cull_layout) do return false
    if !vk.create_compute_pipeline(ctx, CHUNK_CULL_PATH, cp.cull_layout, &cp.cull) do return false

    if !vk.create_pipeline_layout(ctx, {.VERTEX, .FRAGMENT}, size_of(chunk_gpu.Draw_Push), &cp.draw_layout) do return false

    // 1. Быстрые растеризационные пайплайны (без RT и отражений)
    desc := vk.Pipeline_Desc{
        vert_path = CHUNK_VERT_PATH, frag_path = CHUNK_OPAQUE_FRAG_PATH,
        topology = .TRIANGLE_STRIP, cull_mode = {.BACK}, front_face = .CLOCKWISE,
        blend = false, depth_test = true, depth_write = true,
    }
    if !vk.create_pipeline(ctx, desc, cp.draw_layout, &cp.draw[0]) do return false

    desc.frag_path = CHUNK_TRANSP_FRAG_PATH
    desc.cull_mode = {}
    if !vk.create_pipeline(ctx, desc, cp.draw_layout, &cp.draw[1]) do return false

    desc.frag_path   = CHUNK_BLEND_FRAG_PATH
    desc.blend       = true
    desc.depth_write = true
    if !vk.create_pipeline(ctx, desc, cp.draw_layout, &cp.draw[2]) do return false

    // 2. RT + отражения
    rt_desc := vk.Pipeline_Desc{
        vert_path = CHUNK_VERT_PATH, frag_path = CHUNK_OPAQUE_RT_FRAG_PATH,
        topology = .TRIANGLE_STRIP, cull_mode = {.BACK}, front_face = .CLOCKWISE,
        blend = false, depth_test = true, depth_write = true,
    }
    if !vk.create_pipeline(ctx, rt_desc, cp.draw_layout, &cp.draw_rt[0]) do return false

    rt_desc.frag_path = CHUNK_TRANSP_RT_FRAG_PATH
    rt_desc.cull_mode = {}
    if !vk.create_pipeline(ctx, rt_desc, cp.draw_layout, &cp.draw_rt[1]) do return false

    rt_desc.frag_path   = CHUNK_BLEND_RT_FRAG_PATH
    rt_desc.blend       = true
    rt_desc.depth_write = true
    return vk.create_pipeline(ctx, rt_desc, cp.draw_layout, &cp.draw_rt[2])
}

mem_chunk_pipelines_destroy :: proc(device: vulkan.Device, cp: ^Chunk_Pipelines) {
    vulkan.DestroyPipeline(device, cp.cull, nil)
    vulkan.DestroyPipelineLayout(device, cp.cull_layout, nil)
    for p in 0 ..< len(cp.draw) {
        if cp.draw[p] != 0    do vulkan.DestroyPipeline(device, cp.draw[p], nil)
        if cp.draw_rt[p] != 0 do vulkan.DestroyPipeline(device, cp.draw_rt[p], nil)
    }
    vulkan.DestroyPipelineLayout(device, cp.draw_layout, nil)
    cp^ = {}
}

mem_descriptors_create :: proc(r: ^State) -> bool {
    ctx := &r.vk
    cg  := &r.chunk_gpu

    bindings := [16]vulkan.DescriptorSetLayoutBinding{
        vk.layout_binding(0, .UNIFORM_BUFFER, {.VERTEX}),
        vk.layout_binding(1, .STORAGE_BUFFER, {.VERTEX, .COMPUTE}),
        vk.layout_binding(2, .STORAGE_BUFFER, {.VERTEX}),
        vk.layout_binding(3, .STORAGE_BUFFER, {.COMPUTE}),
        vk.layout_binding(4, .STORAGE_BUFFER, {.COMPUTE}),
        vk.layout_binding(5, .STORAGE_BUFFER, {.COMPUTE}),
        vk.layout_binding(6, .STORAGE_BUFFER, {.COMPUTE}),
        vk.layout_binding(ATLAS_BINDING, .COMBINED_IMAGE_SAMPLER, {.FRAGMENT}),
        vk.layout_binding(GUI_BINDING, .STORAGE_BUFFER, {.VERTEX, .FRAGMENT}),
        vk.layout_binding(FONT_BINDING, .COMBINED_IMAGE_SAMPLER, {.FRAGMENT}),
        vk.layout_binding(RT_GRID_BINDING, .STORAGE_BUFFER, {.FRAGMENT}),
        vk.layout_binding(RT_VOXELS_BINDING, .STORAGE_BUFFER, {.FRAGMENT}),
        vk.layout_binding(CAVE_VIS_BINDING, .STORAGE_BUFFER, {.COMPUTE}),
        vk.layout_binding(HIZ_BINDING, .COMBINED_IMAGE_SAMPLER, {.COMPUTE}),
        vk.layout_binding(CULL_UBO_BINDING, .UNIFORM_BUFFER, {.COMPUTE}),
        vk.layout_binding(DRAWN_P1_BINDING, .STORAGE_BUFFER, {.COMPUTE}),
    }
    layout_info := vulkan.DescriptorSetLayoutCreateInfo{
        sType = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        bindingCount = len(bindings), pBindings = &bindings[0],
    }
    if !vk.vk_ok(vulkan.CreateDescriptorSetLayout(ctx.device, &layout_info, nil, &ctx.descriptor_set_layout)) do return false

    pool_sizes := [3]vulkan.DescriptorPoolSize{
        {type = .UNIFORM_BUFFER, descriptorCount = 2 * vk.MAX_FRAMES_IN_FLIGHT},
        {type = .STORAGE_BUFFER, descriptorCount = 11 * vk.MAX_FRAMES_IN_FLIGHT},
        {type = .COMBINED_IMAGE_SAMPLER, descriptorCount = 3 * vk.MAX_FRAMES_IN_FLIGHT},
    }
    pool_info := vulkan.DescriptorPoolCreateInfo{
        sType = .DESCRIPTOR_POOL_CREATE_INFO,
        poolSizeCount = len(pool_sizes), pPoolSizes = &pool_sizes[0],
        maxSets = vk.MAX_FRAMES_IN_FLIGHT,
    }
    if !vk.vk_ok(vulkan.CreateDescriptorPool(ctx.device, &pool_info, nil, &ctx.descriptor_pool)) do return false

    layouts: [vk.MAX_FRAMES_IN_FLIGHT]vulkan.DescriptorSetLayout
    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT do layouts[i] = ctx.descriptor_set_layout

    alloc_info := vulkan.DescriptorSetAllocateInfo{
        sType = .DESCRIPTOR_SET_ALLOCATE_INFO,
        descriptorPool = ctx.descriptor_pool,
        descriptorSetCount = vk.MAX_FRAMES_IN_FLIGHT,
        pSetLayouts = &layouts[0],
    }
    if !vk.vk_ok(vulkan.AllocateDescriptorSets(ctx.device, &alloc_info, &ctx.descriptor_sets[0])) do return false

    b1 := vk.whole_buffer(cg.headers)
    b2 := vk.whole_buffer(cg.vertices)
    b3 := vk.whole_buffer(cg.commands[0])
    b4 := vk.whole_buffer(cg.commands[1])
    b5 := vk.whole_buffer(cg.commands[2])
    b6 := vk.whole_buffer(cg.counters)
    atlas_info := op_atlas_descriptor(&r.atlas)

    font_info := op_font_descriptor(&r.font)
    b_rt_voxels := vk.whole_buffer(cg.rt_voxels)

    for i in 0 ..< vk.MAX_FRAMES_IN_FLIGHT {
        b0 := vk.whole_buffer(r.uniform_buffers[i])
        b_gui := vk.whole_buffer(r.gui.buffers[i])
        b_rt_grid := vk.whole_buffer(cg.rt_grid[i])
        b_drawn_p1 := vk.whole_buffer(cg.drawn_p1)
        hiz_info := vulkan.DescriptorImageInfo{
            sampler = r.hiz.sampler, imageView = r.hiz.full_view, imageLayout = .SHADER_READ_ONLY_OPTIMAL,
        }
        b_cull_ubo := vk.whole_buffer(cg.cull_ubo[i])
        b_cave_vis := vk.whole_buffer(cg.vis_bits[i])

        writes := [16]vulkan.WriteDescriptorSet{
            vk.write_buffer(ctx.descriptor_sets[i], 0, .UNIFORM_BUFFER, &b0),
            vk.write_buffer(ctx.descriptor_sets[i], 1, .STORAGE_BUFFER, &b1),
            vk.write_buffer(ctx.descriptor_sets[i], 2, .STORAGE_BUFFER, &b2),
            vk.write_buffer(ctx.descriptor_sets[i], 3, .STORAGE_BUFFER, &b3),
            vk.write_buffer(ctx.descriptor_sets[i], 4, .STORAGE_BUFFER, &b4),
            vk.write_buffer(ctx.descriptor_sets[i], 5, .STORAGE_BUFFER, &b5),
            vk.write_buffer(ctx.descriptor_sets[i], 6, .STORAGE_BUFFER, &b6),
            vk.write_image_sampler(ctx.descriptor_sets[i], ATLAS_BINDING, &atlas_info),
            vk.write_buffer(ctx.descriptor_sets[i], GUI_BINDING, .STORAGE_BUFFER, &b_gui),
            vk.write_image_sampler(ctx.descriptor_sets[i], FONT_BINDING, &font_info),
            vk.write_buffer(ctx.descriptor_sets[i], RT_GRID_BINDING, .STORAGE_BUFFER, &b_rt_grid),
            vk.write_buffer(ctx.descriptor_sets[i], RT_VOXELS_BINDING, .STORAGE_BUFFER, &b_rt_voxels),
            vk.write_buffer(ctx.descriptor_sets[i], CAVE_VIS_BINDING, .STORAGE_BUFFER, &b_cave_vis),
            vk.write_image_sampler(ctx.descriptor_sets[i], HIZ_BINDING, &hiz_info),
            vk.write_buffer(ctx.descriptor_sets[i], CULL_UBO_BINDING, .UNIFORM_BUFFER, &b_cull_ubo),
            vk.write_buffer(ctx.descriptor_sets[i], DRAWN_P1_BINDING, .STORAGE_BUFFER, &b_drawn_p1),
        }
        vulkan.UpdateDescriptorSets(ctx.device, len(writes), &writes[0], 0, nil)
    }
    ctx.descriptor_set = ctx.descriptor_sets[0]
    return true
}

mem_descriptors_destroy :: proc(ctx: ^vk.Context) {
    vulkan.DestroyDescriptorPool(ctx.device, ctx.descriptor_pool, nil)
    vulkan.DestroyDescriptorSetLayout(ctx.device, ctx.descriptor_set_layout, nil)
}

// --- Атлас текстур (GPU ресурсы) ---

mem_atlas_free_image :: proc(device: vulkan.Device, a: ^Atlas_Gpu) {
    if a.view   != 0 do vulkan.DestroyImageView(device, a.view, nil)
    if a.image  != 0 do vulkan.DestroyImage(device, a.image, nil)
    if a.memory != 0 do vulkan.FreeMemory(device, a.memory, nil)
    a.view, a.image, a.memory = 0, 0, 0
}

mem_atlas_alloc_gpu :: proc(ctx: ^vk.Context, a: ^Atlas_Gpu, dim: u32) -> bool {
    image_info := vulkan.ImageCreateInfo{
        sType = .IMAGE_CREATE_INFO, imageType = .D2, format = ATLAS_FORMAT,
        extent = {width = dim, height = dim, depth = 1},
        mipLevels = assets.MIP_LEVELS_COUNT, arrayLayers = 1, samples = {._1},
        tiling = .OPTIMAL, usage = {.TRANSFER_DST, .SAMPLED},
        sharingMode = .EXCLUSIVE, initialLayout = .UNDEFINED,
    }
    if !vk.vk_ok(vulkan.CreateImage(ctx.device, &image_info, nil, &a.image)) do return false

    req: vulkan.MemoryRequirements
    vulkan.GetImageMemoryRequirements(ctx.device, a.image, &req)
    mem_ok: bool
    a.memory, mem_ok = vk.allocate_memory(ctx, req, {.DEVICE_LOCAL})
    if !mem_ok do return false
    if !vk.vk_ok(vulkan.BindImageMemory(ctx.device, a.image, a.memory, 0)) do return false

    view_info := vk.image_view_info(a.image, ATLAS_FORMAT, {.COLOR})
    view_info.subresourceRange.levelCount = assets.MIP_LEVELS_COUNT
    if !vk.vk_ok(vulkan.CreateImageView(ctx.device, &view_info, nil, &a.view)) do return false

    if a.sampler == 0 {
        sampler_info := vulkan.SamplerCreateInfo{
            sType = .SAMPLER_CREATE_INFO, magFilter = .NEAREST, minFilter = .NEAREST,
            mipmapMode = .LINEAR, addressModeU = .CLAMP_TO_EDGE,
            addressModeV = .CLAMP_TO_EDGE, addressModeW = .CLAMP_TO_EDGE,
            minLod = 0, maxLod = f32(assets.MIP_LEVELS_COUNT - 1), borderColor = .INT_OPAQUE_BLACK,
        }
        if !vk.vk_ok(vulkan.CreateSampler(ctx.device, &sampler_info, nil, &a.sampler)) do return false
    }
    return true
}

mem_atlas_destroy :: proc(device: vulkan.Device, a: ^Atlas_Gpu) {
    mem_atlas_free_image(device, a)
    if a.sampler != 0 {
        vulkan.DestroySampler(device, a.sampler, nil)
        a.sampler = 0
    }
}

// Hi-Z

mem_hiz_create :: proc(ctx: ^vk.Context, hiz: ^HiZ_Gpu) -> bool {
    w := max(u32(1), ctx.extent.width)
    h := max(u32(1), ctx.extent.height)
    mips := u32(math.floor(math.log2(f32(max(w, h))))) + 1

    hiz.width = w
    hiz.height = h
    hiz.mip_count = mips
    hiz.valid = false

    img_info := vulkan.ImageCreateInfo{
        sType = .IMAGE_CREATE_INFO, imageType = .D2, format = .R32_SFLOAT,
        extent = {width = w, height = h, depth = 1},
        mipLevels = mips, arrayLayers = 1, samples = {._1},
        tiling = .OPTIMAL, usage = {.SAMPLED, .STORAGE},
        sharingMode = .EXCLUSIVE, initialLayout = .UNDEFINED,
    }
    if !vk.vk_ok(vulkan.CreateImage(ctx.device, &img_info, nil, &hiz.image)) do return false

    req: vulkan.MemoryRequirements
    vulkan.GetImageMemoryRequirements(ctx.device, hiz.image, &req)
    mem_ok: bool
    hiz.memory, mem_ok = vk.allocate_memory(ctx, req, {.DEVICE_LOCAL})
    if !mem_ok do return false
    if !vk.vk_ok(vulkan.BindImageMemory(ctx.device, hiz.image, hiz.memory, 0)) do return false

    full_info := vk.image_view_info(hiz.image, .R32_SFLOAT, {.COLOR})
    full_info.subresourceRange.levelCount = mips
    if !vk.vk_ok(vulkan.CreateImageView(ctx.device, &full_info, nil, &hiz.full_view)) do return false

    resize(&hiz.mip_views, int(mips))
    for m in 0 ..< mips {
        vinfo := vk.image_view_info(hiz.image, .R32_SFLOAT, {.COLOR})
        vinfo.subresourceRange.baseMipLevel = m
        vinfo.subresourceRange.levelCount   = 1
        if !vk.vk_ok(vulkan.CreateImageView(ctx.device, &vinfo, nil, &hiz.mip_views[m])) do return false
    }

    samp_info := vulkan.SamplerCreateInfo{
        sType = .SAMPLER_CREATE_INFO, magFilter = .NEAREST, minFilter = .NEAREST,
        mipmapMode = .NEAREST, addressModeU = .CLAMP_TO_EDGE,
        addressModeV = .CLAMP_TO_EDGE, addressModeW = .CLAMP_TO_EDGE,
        minLod = 0, maxLod = f32(mips - 1),
    }
    if !vk.vk_ok(vulkan.CreateSampler(ctx.device, &samp_info, nil, &hiz.sampler)) do return false

    // Дескрипторы и пайплайн для hiz_reduce.comp
    bindings := [2]vulkan.DescriptorSetLayoutBinding{
        vk.layout_binding(0, .COMBINED_IMAGE_SAMPLER, {.COMPUTE}),
        vk.layout_binding(1, .STORAGE_IMAGE, {.COMPUTE}),
    }
    l_info := vulkan.DescriptorSetLayoutCreateInfo{
        sType = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO, bindingCount = 2, pBindings = &bindings[0],
    }
    if !vk.vk_ok(vulkan.CreateDescriptorSetLayout(ctx.device, &l_info, nil, &hiz.desc_layout)) do return false

    rng := vulkan.PushConstantRange{stageFlags = {.COMPUTE}, offset = 0, size = size_of(HiZ_Push)}
    pl_info := vulkan.PipelineLayoutCreateInfo{
        sType = .PIPELINE_LAYOUT_CREATE_INFO, setLayoutCount = 1, pSetLayouts = &hiz.desc_layout,
        pushConstantRangeCount = 1, pPushConstantRanges = &rng,
    }
    if !vk.vk_ok(vulkan.CreatePipelineLayout(ctx.device, &pl_info, nil, &hiz.reduce_layout)) do return false
    if !vk.create_compute_pipeline(ctx, HIZ_REDUCE_PATH, hiz.reduce_layout, &hiz.reduce_pipe) do return false

    psizes := [2]vulkan.DescriptorPoolSize{
        {type = .COMBINED_IMAGE_SAMPLER, descriptorCount = mips},
        {type = .STORAGE_IMAGE, descriptorCount = mips},
    }
    p_info := vulkan.DescriptorPoolCreateInfo{
        sType = .DESCRIPTOR_POOL_CREATE_INFO, poolSizeCount = 2, pPoolSizes = &psizes[0], maxSets = mips,
    }
    if !vk.vk_ok(vulkan.CreateDescriptorPool(ctx.device, &p_info, nil, &hiz.desc_pool)) do return false

    layouts := make([]vulkan.DescriptorSetLayout, mips, context.temp_allocator)
    for m in 0 ..< mips do layouts[m] = hiz.desc_layout
    resize(&hiz.desc_sets, int(mips))
    a_info := vulkan.DescriptorSetAllocateInfo{
        sType = .DESCRIPTOR_SET_ALLOCATE_INFO, descriptorPool = hiz.desc_pool,
        descriptorSetCount = mips, pSetLayouts = raw_data(layouts),
    }
    if !vk.vk_ok(vulkan.AllocateDescriptorSets(ctx.device, &a_info, raw_data(hiz.desc_sets))) do return false

    for m in 0 ..< mips {
        src_img := vulkan.DescriptorImageInfo{
            sampler     = hiz.sampler,
            imageView   = ctx.depth_image_view if m == 0 else hiz.mip_views[m - 1],
            imageLayout = .SHADER_READ_ONLY_OPTIMAL if m == 0 else .GENERAL,
        }
        dst_img := vulkan.DescriptorImageInfo{
            imageView   = hiz.mip_views[m],
            imageLayout = .GENERAL,
        }
        writes := [2]vulkan.WriteDescriptorSet{
            vk.write_image_sampler(hiz.desc_sets[m], 0, &src_img),
            {sType = .WRITE_DESCRIPTOR_SET, dstSet = hiz.desc_sets[m], dstBinding = 1,
            descriptorCount = 1, descriptorType = .STORAGE_IMAGE, pImageInfo = &dst_img},
        }
        vulkan.UpdateDescriptorSets(ctx.device, 2, &writes[0], 0, nil)
    }

    // Переводим hiz.image в SHADER_READ_ONLY_OPTIMAL до 1-го кадра (для валидации Vulkan)
    cmd, cmd_ok := vk.mem_alloc_one_time_cmd(ctx)
    if !cmd_ok do return false
    defer vk.mem_free_one_time_cmd(ctx, cmd)
    if !vk.cmd_begin_one_time(cmd) do return false
    op_cmd_image_barrier(cmd, hiz.image, {.COLOR}, .UNDEFINED, .SHADER_READ_ONLY_OPTIMAL,
    {.TOP_OF_PIPE}, {}, {.COMPUTE_SHADER}, {.SHADER_READ}, 0, mips)
    if !vk.vk_ok(vulkan.EndCommandBuffer(cmd)) do return false
    return vk.submit_one_time_and_wait(ctx, cmd)
}

mem_hiz_destroy :: proc(device: vulkan.Device, hiz: ^HiZ_Gpu) {
    if hiz.reduce_pipe   != 0 do vulkan.DestroyPipeline(device, hiz.reduce_pipe, nil)
    if hiz.reduce_layout != 0 do vulkan.DestroyPipelineLayout(device, hiz.reduce_layout, nil)
    if hiz.desc_pool     != 0 do vulkan.DestroyDescriptorPool(device, hiz.desc_pool, nil)
    if hiz.desc_layout   != 0 do vulkan.DestroyDescriptorSetLayout(device, hiz.desc_layout, nil)
    if hiz.sampler       != 0 do vulkan.DestroySampler(device, hiz.sampler, nil)
    if hiz.full_view     != 0 do vulkan.DestroyImageView(device, hiz.full_view, nil)
    for v in hiz.mip_views do vulkan.DestroyImageView(device, v, nil)
    if hiz.image         != 0 do vulkan.DestroyImage(device, hiz.image, nil)
    if hiz.memory        != 0 do vulkan.FreeMemory(device, hiz.memory, nil)
    delete(hiz.mip_views)
    delete(hiz.desc_sets)
    hiz^ = {}
}