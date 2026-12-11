package vk

import "core:dynlib"
import "core:fmt"
import "core:os"
import "vendor:glfw"
import "vendor:vulkan"

load_vulkan :: proc() -> bool {
    lib_name := "vulkan-1.dll" when ODIN_OS == .Windows else "libvulkan.so.1"
    lib, ok := dynlib.load_library(lib_name)
    if !ok {
        fmt.println("load_vulkan: library", lib_name, "not found")
        return false
    }
    addr, ok2 := dynlib.symbol_address(lib, "vkGetInstanceProcAddr")
    if !ok2 || addr == nil {
        fmt.println("load_vulkan: failed to get symbol vkGetInstanceProcAddr")
        return false
    }
    vulkan.load_proc_addresses(addr)
    return true
}

allocate_memory :: proc(ctx: ^Context, req: vulkan.MemoryRequirements, props: vulkan.MemoryPropertyFlags) -> (memory: vulkan.DeviceMemory, ok: bool) {
    memory_type, found := find_memory_type(ctx.physical_device, req.memoryTypeBits, props)
    if !found do return 0, false

    info := vulkan.MemoryAllocateInfo{
        sType = .MEMORY_ALLOCATE_INFO, allocationSize = req.size, memoryTypeIndex = memory_type,
    }
    if !vk_ok(vulkan.AllocateMemory(ctx.device, &info, nil, &memory)) do return 0, false
    return memory, true
}

gpu_buffer_create :: proc(ctx: ^Context, size: vulkan.DeviceSize, usage: vulkan.BufferUsageFlags, props: vulkan.MemoryPropertyFlags) -> (buf: Gpu_Buffer, ok: bool) {
    info := vulkan.BufferCreateInfo{
        sType = .BUFFER_CREATE_INFO, size = size, usage = usage, sharingMode = .EXCLUSIVE,
    }
    if !vk_ok(vulkan.CreateBuffer(ctx.device, &info, nil, &buf.buffer)) do return {}, false

    req: vulkan.MemoryRequirements
    vulkan.GetBufferMemoryRequirements(ctx.device, buf.buffer, &req)

    mem_ok: bool
    buf.memory, mem_ok = allocate_memory(ctx, req, props)
    if !mem_ok {
        vulkan.DestroyBuffer(ctx.device, buf.buffer, nil)
        return {}, false
    }
    if !vk_ok(vulkan.BindBufferMemory(ctx.device, buf.buffer, buf.memory, 0)) {
        vulkan.FreeMemory(ctx.device, buf.memory, nil)
        vulkan.DestroyBuffer(ctx.device, buf.buffer, nil)
        return {}, false
    }

    buf.size = size
    if .HOST_VISIBLE in props {
        if !vk_ok(vulkan.MapMemory(ctx.device, buf.memory, 0, size, {}, &buf.mapped)) {
            vulkan.FreeMemory(ctx.device, buf.memory, nil)
            vulkan.DestroyBuffer(ctx.device, buf.buffer, nil)
            return {}, false
        }
    }
    return buf, true
}

gpu_buffer_destroy :: proc(device: vulkan.Device, buf: ^Gpu_Buffer) {
    if buf.mapped != nil do vulkan.UnmapMemory(device, buf.memory)
    vulkan.DestroyBuffer(device, buf.buffer, nil)
    vulkan.FreeMemory(device, buf.memory, nil)
    buf^ = {}
}

mem_alloc_one_time_cmd :: proc(ctx: ^Context) -> (cmd: vulkan.CommandBuffer, ok: bool) {
    info := vulkan.CommandBufferAllocateInfo{
        sType = .COMMAND_BUFFER_ALLOCATE_INFO, commandPool = ctx.command_pool,
        level = .PRIMARY, commandBufferCount = 1,
    }
    if !vk_ok(vulkan.AllocateCommandBuffers(ctx.device, &info, &cmd)) do return nil, false
    return cmd, true
}

mem_free_one_time_cmd :: proc(ctx: ^Context, cmd: vulkan.CommandBuffer) {
    c := cmd
    vulkan.FreeCommandBuffers(ctx.device, ctx.command_pool, 1, &c)
}

create_shader_module :: proc(device: vulkan.Device, code: []byte) -> vulkan.ShaderModule {
    info := vulkan.ShaderModuleCreateInfo{
        sType = .SHADER_MODULE_CREATE_INFO, codeSize = len(code), pCode = (^u32)(raw_data(code)),
    }
    mod: vulkan.ShaderModule
    if !vk_ok(vulkan.CreateShaderModule(device, &info, nil, &mod)) do return 0
    return mod
}

load_shader_module :: proc(device: vulkan.Device, path: string) -> (module: vulkan.ShaderModule, ok: bool) {
    code, err := os.read_entire_file(path, context.temp_allocator)
    if err != {} {
        fmt.println("load_shader_module: не удалось прочитать шейдер:", path)
        return 0, false
    }
    module = create_shader_module(device, code)
    if module == 0 do return 0, false
    return module, true
}

create_pipeline_layout :: proc(ctx: ^Context, push_stages: vulkan.ShaderStageFlags, push_size: u32, layout: ^vulkan.PipelineLayout) -> bool {
    range := vulkan.PushConstantRange{stageFlags = push_stages, offset = 0, size = push_size}
    info := vulkan.PipelineLayoutCreateInfo{
        sType = .PIPELINE_LAYOUT_CREATE_INFO,
        setLayoutCount = 1, pSetLayouts = &ctx.descriptor_set_layout,
        pushConstantRangeCount = 1, pPushConstantRanges = &range,
    }
    return vk_ok(vulkan.CreatePipelineLayout(ctx.device, &info, nil, layout))
}

create_pipeline :: proc(ctx: ^Context, desc: Pipeline_Desc, layout: vulkan.PipelineLayout, pipeline: ^vulkan.Pipeline) -> bool {
    vert_module, vert_ok := load_shader_module(ctx.device, desc.vert_path)
    if !vert_ok do return false
    defer vulkan.DestroyShaderModule(ctx.device, vert_module, nil)

    frag_module, frag_ok := load_shader_module(ctx.device, desc.frag_path)
    if !frag_ok do return false
    defer vulkan.DestroyShaderModule(ctx.device, frag_module, nil)

    stages := [2]vulkan.PipelineShaderStageCreateInfo{
        shader_stage_info({.VERTEX}, vert_module),
        shader_stage_info({.FRAGMENT}, frag_module),
    }

    vertex_input := vulkan.PipelineVertexInputStateCreateInfo{sType = .PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO}
    if len(desc.vertex_bindings) > 0 {
        vertex_input.vertexBindingDescriptionCount   = u32(len(desc.vertex_bindings))
        vertex_input.pVertexBindingDescriptions      = raw_data(desc.vertex_bindings)
        vertex_input.vertexAttributeDescriptionCount = u32(len(desc.vertex_attribs))
        vertex_input.pVertexAttributeDescriptions    = raw_data(desc.vertex_attribs)
    }

    input_assembly := vulkan.PipelineInputAssemblyStateCreateInfo{
        sType = .PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO, topology = desc.topology,
    }
    viewport := full_viewport(ctx.extent)
    scissor  := full_scissor(ctx.extent)
    viewport_state := vulkan.PipelineViewportStateCreateInfo{
        sType = .PIPELINE_VIEWPORT_STATE_CREATE_INFO,
        viewportCount = 1, pViewports = &viewport, scissorCount = 1, pScissors = &scissor,
    }
    rasterizer := vulkan.PipelineRasterizationStateCreateInfo{
        sType = .PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
        polygonMode = .FILL, lineWidth = 1.0, cullMode = desc.cull_mode, frontFace = desc.front_face,
    }
    multisampling := vulkan.PipelineMultisampleStateCreateInfo{
        sType = .PIPELINE_MULTISAMPLE_STATE_CREATE_INFO, rasterizationSamples = {._1},
    }
    blend_attachment := vulkan.PipelineColorBlendAttachmentState{
        blendEnable = b32(desc.blend),
        srcColorBlendFactor = .SRC_ALPHA, dstColorBlendFactor = .ONE_MINUS_SRC_ALPHA, colorBlendOp = .ADD,
        srcAlphaBlendFactor = .ONE, dstAlphaBlendFactor = .ZERO, alphaBlendOp = .ADD,
        colorWriteMask = {.R, .G, .B, .A},
    }
    color_blending := vulkan.PipelineColorBlendStateCreateInfo{
        sType = .PIPELINE_COLOR_BLEND_STATE_CREATE_INFO, logicOp = .COPY,
        attachmentCount = 1, pAttachments = &blend_attachment,
    }
    depth_stencil := vulkan.PipelineDepthStencilStateCreateInfo{
        sType = .PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
        depthTestEnable = b32(desc.depth_test), depthWriteEnable = b32(desc.depth_write), depthCompareOp = .LESS,
    }

    create_info := vulkan.GraphicsPipelineCreateInfo{
        sType = .GRAPHICS_PIPELINE_CREATE_INFO,
        stageCount = len(stages), pStages = &stages[0],
        pVertexInputState = &vertex_input, pInputAssemblyState = &input_assembly,
        pViewportState = &viewport_state, pRasterizationState = &rasterizer,
        pMultisampleState = &multisampling, pDepthStencilState = &depth_stencil,
        pColorBlendState = &color_blending, layout = layout, renderPass = ctx.render_pass, subpass = 0,
    }
    return vk_ok(vulkan.CreateGraphicsPipelines(ctx.device, 0, 1, &create_info, nil, pipeline))
}

create_compute_pipeline :: proc(ctx: ^Context, path: string, layout: vulkan.PipelineLayout, pipeline: ^vulkan.Pipeline) -> bool {
    module, ok := load_shader_module(ctx.device, path)
    if !ok do return false
    defer vulkan.DestroyShaderModule(ctx.device, module, nil)

    info := vulkan.ComputePipelineCreateInfo{
        sType = .COMPUTE_PIPELINE_CREATE_INFO, stage = shader_stage_info({.COMPUTE}, module), layout = layout,
    }
    return vk_ok(vulkan.CreateComputePipelines(ctx.device, 0, 1, &info, nil, pipeline))
}

init_window :: proc(win: ^Window, title: cstring) -> (extensions: []cstring, ok: bool) {
    if !glfw.Init() do return nil, false
    glfw.WindowHint(glfw.CLIENT_API, glfw.NO_API)

    monitors := glfw.GetMonitors()
    mode := glfw.GetVideoMode(monitors[0])
    win.handle = glfw.CreateWindow(mode.width, mode.height, title, monitors[0], nil)
    if win.handle == nil do return nil, false

    win.width  = u16(mode.width)
    win.height = u16(mode.height)
    win.aspect = 16.0 / 9.0
    return glfw.GetRequiredInstanceExtensions(), true
}

create_instance :: proc(ctx: ^Context, ver: ^Info, title: cstring, extensions: []cstring) -> bool {
    if !load_vulkan() do return false

    version: u32
    if !vk_ok(vulkan.EnumerateInstanceVersion(&version)) do return false
    print_vulkan_version(version, ver)

    app_info := vulkan.ApplicationInfo{
        sType = .APPLICATION_INFO, pApplicationName = title, apiVersion = vulkan.API_VERSION_1_2,
    }
    create_info := vulkan.InstanceCreateInfo{
        sType = .INSTANCE_CREATE_INFO, pApplicationInfo = &app_info,
        enabledExtensionCount = u32(len(extensions)), ppEnabledExtensionNames = raw_data(extensions),
    }
    if !vk_ok(vulkan.CreateInstance(&create_info, nil, &ctx.instance)) do return false
    vulkan.load_proc_addresses_instance(ctx.instance)
    return true
}

create_surface :: proc(ctx: ^Context, win: ^Window) -> bool {
    return vk_ok(glfw.CreateWindowSurface(ctx.instance, glfw.WindowHandle(win.handle), nil, &ctx.surface))
}

create_logical_device :: proc(ctx: ^Context) -> bool {
    priorities: f32 = 1.0
    queue_info := vulkan.DeviceQueueCreateInfo{
        sType = .DEVICE_QUEUE_CREATE_INFO, queueFamilyIndex = ctx.queue_family,
        queueCount = 1, pQueuePriorities = &priorities,
    }

    props: vulkan.PhysicalDeviceProperties
    vulkan.GetPhysicalDeviceProperties(ctx.physical_device, &props)
    exts := device_extension_names(&device_requirements, props.apiVersion, context.temp_allocator)

    f12 := vulkan.PhysicalDeviceVulkan12Features{sType = .PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, drawIndirectCount = true}
    f11 := vulkan.PhysicalDeviceVulkan11Features{sType = .PHYSICAL_DEVICE_VULKAN_1_1_FEATURES, pNext = &f12, shaderDrawParameters = true}
    f2  := vulkan.PhysicalDeviceFeatures2{sType = .PHYSICAL_DEVICE_FEATURES_2, pNext = &f11, features = device_requirements.features}

    device_info := vulkan.DeviceCreateInfo{
        sType = .DEVICE_CREATE_INFO, pNext = &f2,
        queueCreateInfoCount = 1, pQueueCreateInfos = &queue_info,
        enabledExtensionCount = u32(len(exts)), ppEnabledExtensionNames = raw_data(exts),
    }
    if !vk_ok(vulkan.CreateDevice(ctx.physical_device, &device_info, nil, &ctx.device)) do return false

    vulkan.load_proc_addresses_device(ctx.device)
    vulkan.GetDeviceQueue(ctx.device, ctx.queue_family, 0, &ctx.queue)
    return true
}

create_command_pool_and_buffers :: proc(ctx: ^Context) -> bool {
    pool_info := vulkan.CommandPoolCreateInfo{
        sType = .COMMAND_POOL_CREATE_INFO, flags = {.RESET_COMMAND_BUFFER}, queueFamilyIndex = ctx.queue_family,
    }
    if !vk_ok(vulkan.CreateCommandPool(ctx.device, &pool_info, nil, &ctx.command_pool)) do return false

    alloc_info := vulkan.CommandBufferAllocateInfo{
        sType = .COMMAND_BUFFER_ALLOCATE_INFO, commandPool = ctx.command_pool,
        level = .PRIMARY, commandBufferCount = MAX_FRAMES_IN_FLIGHT,
    }
    return vk_ok(vulkan.AllocateCommandBuffers(ctx.device, &alloc_info, &ctx.command_buffers[0]))
}

create_swapchain :: proc(ctx: ^Context, win_handle: rawptr) -> bool {
    capabilities: vulkan.SurfaceCapabilitiesKHR
    vulkan.GetPhysicalDeviceSurfaceCapabilitiesKHR(ctx.physical_device, ctx.surface, &capabilities)

    count: u32
    vulkan.GetPhysicalDeviceSurfaceFormatsKHR(ctx.physical_device, ctx.surface, &count, nil)
    formats := make([]vulkan.SurfaceFormatKHR, count, context.temp_allocator)
    vulkan.GetPhysicalDeviceSurfaceFormatsKHR(ctx.physical_device, ctx.surface, &count, raw_data(formats))

    ctx.format = formats[0].format
    for f in formats {
        if f.format == .B8G8R8A8_SRGB && f.colorSpace == .SRGB_NONLINEAR do ctx.format = f.format
    }

    if capabilities.currentExtent.width != max(u32) {
        ctx.extent = capabilities.currentExtent
    } else {
        fb_w, fb_h := glfw.GetFramebufferSize(glfw.WindowHandle(win_handle))
        ctx.extent.width  = clamp(u32(fb_w), capabilities.minImageExtent.width, capabilities.maxImageExtent.width)
        ctx.extent.height = clamp(u32(fb_h), capabilities.minImageExtent.height, capabilities.maxImageExtent.height)
    }

    img_count := max(u32(3), capabilities.minImageCount)
    if capabilities.maxImageCount > 0 && img_count > capabilities.maxImageCount {
        img_count = capabilities.maxImageCount
    }

    info := vulkan.SwapchainCreateInfoKHR{
        sType = .SWAPCHAIN_CREATE_INFO_KHR, surface = ctx.surface,
        minImageCount = img_count, imageFormat = ctx.format, imageColorSpace = .SRGB_NONLINEAR,
        imageExtent = ctx.extent, imageArrayLayers = 1, imageUsage = {.COLOR_ATTACHMENT},
        imageSharingMode = .EXCLUSIVE, preTransform = capabilities.currentTransform,
        compositeAlpha = {.OPAQUE}, presentMode = .IMMEDIATE, clipped = true,
    }
    if !vk_ok(vulkan.CreateSwapchainKHR(ctx.device, &info, nil, &ctx.swap_chain)) do return false

    vulkan.GetSwapchainImagesKHR(ctx.device, ctx.swap_chain, &count, nil)
    ctx.images = make([]vulkan.Image, count)
    vulkan.GetSwapchainImagesKHR(ctx.device, ctx.swap_chain, &count, raw_data(ctx.images))
    return true
}

create_image_views :: proc(ctx: ^Context) -> bool {
    ctx.image_views = make([]vulkan.ImageView, len(ctx.images))
    for img, i in ctx.images {
        info := image_view_info(img, ctx.format, {.COLOR})
        if !vk_ok(vulkan.CreateImageView(ctx.device, &info, nil, &ctx.image_views[i])) do return false
    }
    return true
}

create_depth_resources :: proc(ctx: ^Context) -> bool {
    ctx.depth_format = .D32_SFLOAT
    image_info := vulkan.ImageCreateInfo{
        sType = .IMAGE_CREATE_INFO, imageType = .D2,
        extent = {width = ctx.extent.width, height = ctx.extent.height, depth = 1},
        mipLevels = 1, arrayLayers = 1, format = ctx.depth_format, tiling = .OPTIMAL,
        initialLayout = .UNDEFINED,
        usage = {.DEPTH_STENCIL_ATTACHMENT, .SAMPLED}, // .SAMPLED нужен для Hi-Z
        samples = {._1}, sharingMode = .EXCLUSIVE,
    }
    if !vk_ok(vulkan.CreateImage(ctx.device, &image_info, nil, &ctx.depth_image)) do return false

    req: vulkan.MemoryRequirements
    vulkan.GetImageMemoryRequirements(ctx.device, ctx.depth_image, &req)

    mem_ok: bool
    ctx.depth_memory, mem_ok = allocate_memory(ctx, req, {.DEVICE_LOCAL})
    if !mem_ok do return false

    vulkan.BindImageMemory(ctx.device, ctx.depth_image, ctx.depth_memory, 0)
    view_info := image_view_info(ctx.depth_image, ctx.depth_format, {.DEPTH})
    return vk_ok(vulkan.CreateImageView(ctx.device, &view_info, nil, &ctx.depth_image_view))
}

create_render_pass :: proc(ctx: ^Context) -> bool {
// Pass 1: Clear + сохраняем color & depth для Hi-Z и Pass 2
    color := vulkan.AttachmentDescription{
        format = ctx.format, samples = {._1}, loadOp = .CLEAR, storeOp = .STORE,
        initialLayout = .UNDEFINED, finalLayout = .COLOR_ATTACHMENT_OPTIMAL,
    }
    depth := vulkan.AttachmentDescription{
        format = ctx.depth_format, samples = {._1}, loadOp = .CLEAR, storeOp = .STORE,
        initialLayout = .UNDEFINED, finalLayout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
    }
    color_ref := vulkan.AttachmentReference{attachment = 0, layout = .COLOR_ATTACHMENT_OPTIMAL}
    depth_ref := vulkan.AttachmentReference{attachment = 1, layout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL}

    subpass := vulkan.SubpassDescription{
        pipelineBindPoint = .GRAPHICS, colorAttachmentCount = 1,
        pColorAttachments = &color_ref, pDepthStencilAttachment = &depth_ref,
    }
    dep := vulkan.SubpassDependency{
        srcSubpass = vulkan.SUBPASS_EXTERNAL, dstSubpass = 0,
        srcStageMask = {.COLOR_ATTACHMENT_OUTPUT, .EARLY_FRAGMENT_TESTS},
        dstStageMask = {.COLOR_ATTACHMENT_OUTPUT, .EARLY_FRAGMENT_TESTS},
        dstAccessMask = {.COLOR_ATTACHMENT_WRITE, .DEPTH_STENCIL_ATTACHMENT_WRITE},
    }
    attachments := [2]vulkan.AttachmentDescription{color, depth}
    info := vulkan.RenderPassCreateInfo{
        sType = .RENDER_PASS_CREATE_INFO, attachmentCount = 2, pAttachments = &attachments[0],
        subpassCount = 1, pSubpasses = &subpass, dependencyCount = 1, pDependencies = &dep,
    }
    if !vk_ok(vulkan.CreateRenderPass(ctx.device, &info, nil, &ctx.render_pass)) do return false

    // Pass 2: Load color & depth -> Present
    color_load := vulkan.AttachmentDescription{
        format = ctx.format, samples = {._1}, loadOp = .LOAD, storeOp = .STORE,
        initialLayout = .COLOR_ATTACHMENT_OPTIMAL, finalLayout = .PRESENT_SRC_KHR,
    }
    depth_load := vulkan.AttachmentDescription{
        format = ctx.depth_format, samples = {._1}, loadOp = .LOAD, storeOp = .DONT_CARE,
        initialLayout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL, finalLayout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
    }
    dep_load := vulkan.SubpassDependency{
        srcSubpass = vulkan.SUBPASS_EXTERNAL, dstSubpass = 0,
        srcStageMask = {.COLOR_ATTACHMENT_OUTPUT, .LATE_FRAGMENT_TESTS, .COMPUTE_SHADER},
        dstStageMask = {.COLOR_ATTACHMENT_OUTPUT, .EARLY_FRAGMENT_TESTS, .LATE_FRAGMENT_TESTS},
        srcAccessMask = {.COLOR_ATTACHMENT_WRITE, .DEPTH_STENCIL_ATTACHMENT_WRITE, .SHADER_READ},
        dstAccessMask = {.COLOR_ATTACHMENT_READ, .COLOR_ATTACHMENT_WRITE, .DEPTH_STENCIL_ATTACHMENT_READ, .DEPTH_STENCIL_ATTACHMENT_WRITE},
    }
    att_load := [2]vulkan.AttachmentDescription{color_load, depth_load}
    info_load := vulkan.RenderPassCreateInfo{
        sType = .RENDER_PASS_CREATE_INFO, attachmentCount = 2, pAttachments = &att_load[0],
        subpassCount = 1, pSubpasses = &subpass, dependencyCount = 1, pDependencies = &dep_load,
    }
    return vk_ok(vulkan.CreateRenderPass(ctx.device, &info_load, nil, &ctx.render_pass_load))
}



create_framebuffers :: proc(ctx: ^Context) -> bool {
    ctx.framebuffers = make([]vulkan.Framebuffer, len(ctx.images))
    for i in 0 ..< len(ctx.images) {
        attachments := [2]vulkan.ImageView{ctx.image_views[i], ctx.depth_image_view}
        info := vulkan.FramebufferCreateInfo{
            sType = .FRAMEBUFFER_CREATE_INFO, renderPass = ctx.render_pass,
            attachmentCount = 2, pAttachments = &attachments[0],
            width = ctx.extent.width, height = ctx.extent.height, layers = 1,
        }
        if !vk_ok(vulkan.CreateFramebuffer(ctx.device, &info, nil, &ctx.framebuffers[i])) do return false
    }
    return true
}

create_sync_objects :: proc(ctx: ^Context) -> bool {
    s_info := vulkan.SemaphoreCreateInfo{sType = .SEMAPHORE_CREATE_INFO}
    f_info := vulkan.FenceCreateInfo{sType = .FENCE_CREATE_INFO, flags = {.SIGNALED}}

    for i in 0 ..< MAX_FRAMES_IN_FLIGHT {
        if !vk_ok(vulkan.CreateSemaphore(ctx.device, &s_info, nil, &ctx.image_available[i])) do return false
        if !vk_ok(vulkan.CreateFence(ctx.device, &f_info, nil, &ctx.in_flight_fences[i])) do return false
    }
    ctx.render_finished = make([]vulkan.Semaphore, len(ctx.images))
    for i in 0 ..< len(ctx.images) {
        if !vk_ok(vulkan.CreateSemaphore(ctx.device, &s_info, nil, &ctx.render_finished[i])) do return false
    }
    return true
}

shutdown_core :: proc(ctx: ^Context, win: ^Window) {
    for i in 0 ..< MAX_FRAMES_IN_FLIGHT {
        vulkan.DestroySemaphore(ctx.device, ctx.image_available[i], nil)
        vulkan.DestroyFence(ctx.device, ctx.in_flight_fences[i], nil)
    }
    for s in ctx.render_finished do vulkan.DestroySemaphore(ctx.device, s, nil)
    for fb in ctx.framebuffers do vulkan.DestroyFramebuffer(ctx.device, fb, nil)
    vulkan.DestroyRenderPass(ctx.device, ctx.render_pass_load, nil)
    vulkan.DestroyRenderPass(ctx.device, ctx.render_pass, nil)
    for v in ctx.image_views do vulkan.DestroyImageView(ctx.device, v, nil)

    vulkan.DestroyImageView(ctx.device, ctx.depth_image_view, nil)
    vulkan.DestroyImage(ctx.device, ctx.depth_image, nil)
    vulkan.FreeMemory(ctx.device, ctx.depth_memory, nil)
    vulkan.DestroySwapchainKHR(ctx.device, ctx.swap_chain, nil)

    vulkan.DestroyCommandPool(ctx.device, ctx.command_pool, nil)
    vulkan.DestroyDevice(ctx.device, nil)
    vulkan.DestroySurfaceKHR(ctx.instance, ctx.surface, nil)
    vulkan.DestroyInstance(ctx.instance, nil)

    delete(ctx.framebuffers)
    delete(ctx.render_finished)
    delete(ctx.image_views)
    delete(ctx.images)

    glfw.DestroyWindow(glfw.WindowHandle(win.handle))
    glfw.Terminate()
}