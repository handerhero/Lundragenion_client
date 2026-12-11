package vk

import "base:runtime"
import "core:fmt"
import "core:reflect"
import "vendor:vulkan"

vk_ok :: #force_inline proc(res: vulkan.Result, expr := #caller_expression(res), loc := #caller_location) -> bool {
    if res != .SUCCESS {
        vk_fail(res, expr, loc)
        return false
    }
    return true
}

@(cold)
vk_fail :: proc(res: vulkan.Result, expr: string, loc: runtime.Source_Code_Location) {
    fmt.eprintfln("[vulkan] %v: %s  (%s:%d)", res, expr, loc.file_path, loc.line)
}

stage_ok :: #force_inline proc(ok: bool, expr := #caller_expression(ok)) -> bool {
    if !ok do stage_fail(expr)
    return ok
}

@(cold)
stage_fail :: proc(expr: string) {
    fmt.eprintln("[init_render] сбой на стадии:", expr)
}

print_vulkan_version :: proc(version: u32, info: ^Info) {
    info.major   = u16(vulkan.VERSION_MAJOR(version))
    info.minor   = u16(vulkan.VERSION_MINOR(version))
    info.path    = u16(vulkan.VERSION_PATCH(version))
    info.variant = u16(vulkan.API_VERSION_VARIANT(version))
    fmt.printfln("%d.%d.%d.%d", info.major, info.minor, info.path, info.variant)
}

whole_buffer :: #force_inline proc "contextless" (buf: Gpu_Buffer) -> vulkan.DescriptorBufferInfo {
    return {buffer = buf.buffer, offset = 0, range = buf.size}
}

shader_stage_info :: #force_inline proc "contextless" (stage: vulkan.ShaderStageFlags, module: vulkan.ShaderModule) -> vulkan.PipelineShaderStageCreateInfo {
    return {sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = stage, module = module, pName = "main"}
}

layout_binding :: #force_inline proc "contextless" (binding: u32, type: vulkan.DescriptorType, stages: vulkan.ShaderStageFlags) -> vulkan.DescriptorSetLayoutBinding {
    return {binding = binding, descriptorType = type, descriptorCount = 1, stageFlags = stages}
}

write_buffer :: #force_inline proc "contextless" (set: vulkan.DescriptorSet, binding: u32, type: vulkan.DescriptorType, info: ^vulkan.DescriptorBufferInfo) -> vulkan.WriteDescriptorSet {
    return {sType = .WRITE_DESCRIPTOR_SET, dstSet = set, dstBinding = binding, descriptorCount = 1, descriptorType = type, pBufferInfo = info}
}

write_image_sampler :: #force_inline proc "contextless" (set: vulkan.DescriptorSet, binding: u32, info: ^vulkan.DescriptorImageInfo) -> vulkan.WriteDescriptorSet {
    return {sType = .WRITE_DESCRIPTOR_SET, dstSet = set, dstBinding = binding, descriptorCount = 1, descriptorType = .COMBINED_IMAGE_SAMPLER, pImageInfo = info}
}

full_viewport :: #force_inline proc "contextless" (e: vulkan.Extent2D) -> vulkan.Viewport {
    return {x = 0, y = 0, width = f32(e.width), height = f32(e.height), minDepth = 0, maxDepth = 1}
}

full_scissor :: #force_inline proc "contextless" (e: vulkan.Extent2D) -> vulkan.Rect2D {
    return {offset = {0, 0}, extent = e}
}

image_view_info :: #force_inline proc "contextless" (image: vulkan.Image, format: vulkan.Format, aspect: vulkan.ImageAspectFlags) -> vulkan.ImageViewCreateInfo {
    return {
        sType            = .IMAGE_VIEW_CREATE_INFO,
        image            = image,
        viewType         = .D2,
        format           = format,
        components       = {.IDENTITY, .IDENTITY, .IDENTITY, .IDENTITY},
        subresourceRange = {aspectMask = aspect, baseMipLevel = 0, levelCount = 1, baseArrayLayer = 0, layerCount = 1},
    }
}

cmd_begin_one_time :: #force_inline proc(cmd: vulkan.CommandBuffer) -> bool {
    vulkan.ResetCommandBuffer(cmd, {})
    info := vulkan.CommandBufferBeginInfo{sType = .COMMAND_BUFFER_BEGIN_INFO, flags = {.ONE_TIME_SUBMIT}}
    return vk_ok(vulkan.BeginCommandBuffer(cmd, &info))
}

cmd_begin_render_pass :: #force_inline proc(cmd: vulkan.CommandBuffer, pass: vulkan.RenderPass, framebuffer: vulkan.Framebuffer, extent: vulkan.Extent2D, clears: []vulkan.ClearValue) {
    info := vulkan.RenderPassBeginInfo{
        sType = .RENDER_PASS_BEGIN_INFO, renderPass = pass, framebuffer = framebuffer,
        renderArea = full_scissor(extent), clearValueCount = u32(len(clears)), pClearValues = raw_data(clears),
    }
    vulkan.CmdBeginRenderPass(cmd, &info, .INLINE)
}

cmd_barrier :: #force_inline proc(
cmd: vulkan.CommandBuffer,
src_stage: vulkan.PipelineStageFlags, src_access: vulkan.AccessFlags,
dst_stage: vulkan.PipelineStageFlags, dst_access: vulkan.AccessFlags,
) {
    b := vulkan.MemoryBarrier{sType = .MEMORY_BARRIER, srcAccessMask = src_access, dstAccessMask = dst_access}
    vulkan.CmdPipelineBarrier(cmd, src_stage, dst_stage, {}, 1, &b, 0, nil, 0, nil)
}

submit_one_time_and_wait :: proc(ctx: ^Context, cmd: vulkan.CommandBuffer) -> bool {
    c := cmd
    submit := vulkan.SubmitInfo{sType = .SUBMIT_INFO, commandBufferCount = 1, pCommandBuffers = &c}
    if !vk_ok(vulkan.QueueSubmit(ctx.queue, 1, &submit, 0)) do return false
    return vk_ok(vulkan.QueueWaitIdle(ctx.queue))
}

wait_for_frame_fence :: proc(ctx: ^Context, frame: u32) -> bool {
    return vulkan.WaitForFences(ctx.device, 1, &ctx.in_flight_fences[frame], true, max(u64)) == .SUCCESS
}

reset_frame_fence :: proc(ctx: ^Context, frame: u32) {
    vulkan.ResetFences(ctx.device, 1, &ctx.in_flight_fences[frame])
}

acquire_next_image :: proc(ctx: ^Context, frame: u32) -> (image_index: u32, res: Acquire_Result) {
    r := vulkan.AcquireNextImageKHR(ctx.device, ctx.swap_chain, max(u64), ctx.image_available[frame], 0, &image_index)
    if r == .ERROR_OUT_OF_DATE_KHR do return 0, .Out_Of_Date
    if r != .SUCCESS && r != .SUBOPTIMAL_KHR do return 0, .Error
    return image_index, .Ok
}

submit_and_present :: proc(ctx: ^Context, frame, image_index: u32, cmd: vulkan.CommandBuffer) -> bool {
    c := cmd
    img_idx := image_index

    wait_stage := vulkan.PipelineStageFlags{.COLOR_ATTACHMENT_OUTPUT}
    submit_info := vulkan.SubmitInfo{
        sType = .SUBMIT_INFO, waitSemaphoreCount = 1, pWaitSemaphores = &ctx.image_available[frame],
        pWaitDstStageMask = &wait_stage, commandBufferCount = 1, pCommandBuffers = &c,
        signalSemaphoreCount = 1, pSignalSemaphores = &ctx.render_finished[img_idx],
    }
    if !vk_ok(vulkan.QueueSubmit(ctx.queue, 1, &submit_info, ctx.in_flight_fences[frame])) do return false

    present_info := vulkan.PresentInfoKHR{
        sType = .PRESENT_INFO_KHR, waitSemaphoreCount = 1, pWaitSemaphores = &ctx.render_finished[img_idx],
        swapchainCount = 1, pSwapchains = &ctx.swap_chain, pImageIndices = &img_idx,
    }
    res := vulkan.QueuePresentKHR(ctx.queue, &present_info)
    return res == .SUCCESS || res == .SUBOPTIMAL_KHR || res == .ERROR_OUT_OF_DATE_KHR
}

find_memory_type :: proc(physical_device: vulkan.PhysicalDevice, type_bits: u32, required: vulkan.MemoryPropertyFlags) -> (index: u32, found: bool) {
    properties: vulkan.PhysicalDeviceMemoryProperties
    vulkan.GetPhysicalDeviceMemoryProperties(physical_device, &properties)
    for i in u32(0) ..< properties.memoryTypeCount {
        if type_bits & (u32(1) << i) == 0 do continue
        if (properties.memoryTypes[i].propertyFlags & required) == required do return i, true
    }
    fmt.println("find_memory_type: нет типа памяти с нужными свойствами:", required)
    return 0, false
}

check_device_extensions :: proc(dev: vulkan.PhysicalDevice, api_version: u32, required: []Extension_Requirement) -> (reason: string, ok: bool) {
    count: u32
    if vulkan.EnumerateDeviceExtensionProperties(dev, nil, &count, nil) != .SUCCESS {
        return "EnumerateDeviceExtensionProperties failed", false
    }
    available := make([]vulkan.ExtensionProperties, count, context.temp_allocator)
    if vulkan.EnumerateDeviceExtensionProperties(dev, nil, &count, raw_data(available)) != .SUCCESS {
        return "EnumerateDeviceExtensionProperties failed", false
    }
    for req in required {
        if req.core_since != 0 && api_version >= req.core_since do continue
        found := false
        for &ext in available {
            if string(cstring(&ext.extensionName[0])) != string(req.name) do continue
            found = true
            if ext.specVersion < req.min_spec_version {
                return fmt.tprintf("%s: specVersion %d < %d", req.name, ext.specVersion, req.min_spec_version), false
            }
            break
        }
        if !found do return fmt.tprintf("extension not supported: %s", req.name), false
    }
    return "", true
}

check_device_features :: proc(required, available: vulkan.PhysicalDeviceFeatures) -> (reason: string, ok: bool) {
    req, have := required, available
    n := size_of(vulkan.PhysicalDeviceFeatures) / size_of(b32)
    r, h := ([^]b32)(&req), ([^]b32)(&have)
    names := reflect.struct_field_names(vulkan.PhysicalDeviceFeatures)
    for i in 0 ..< n {
        if bool(r[i]) && !bool(h[i]) do return fmt.tprintf("feature not supported: %s", names[i]), false
    }
    return "", true
}

check_device_features_ext :: proc(dev: vulkan.PhysicalDevice, api_version: u32, req: ^Device_Requirements) -> (reason: string, ok: bool) {
    if !(req.need_shader_draw_parameters || req.need_draw_indirect_count || req.need_subgroup_ballot) do return "", true
    if api_version < vulkan.API_VERSION_1_2 do return "api version < 1.2", false

    f12 := vulkan.PhysicalDeviceVulkan12Features{sType = .PHYSICAL_DEVICE_VULKAN_1_2_FEATURES}
    f11 := vulkan.PhysicalDeviceVulkan11Features{sType = .PHYSICAL_DEVICE_VULKAN_1_1_FEATURES, pNext = &f12}
    f2  := vulkan.PhysicalDeviceFeatures2{sType = .PHYSICAL_DEVICE_FEATURES_2, pNext = &f11}
    vulkan.GetPhysicalDeviceFeatures2(dev, &f2)

    if req.need_shader_draw_parameters && !f11.shaderDrawParameters do return "feature not supported: shaderDrawParameters", false
    if req.need_draw_indirect_count && !f12.drawIndirectCount do return "feature not supported: drawIndirectCount", false

    if req.need_subgroup_ballot {
        p11 := vulkan.PhysicalDeviceVulkan11Properties{sType = .PHYSICAL_DEVICE_VULKAN_1_1_PROPERTIES}
        p2  := vulkan.PhysicalDeviceProperties2{sType = .PHYSICAL_DEVICE_PROPERTIES_2, pNext = &p11}
        vulkan.GetPhysicalDeviceProperties2(dev, &p2)
        if .COMPUTE not_in p11.subgroupSupportedStages ||
        .BASIC   not_in p11.subgroupSupportedOperations ||
        .BALLOT  not_in p11.subgroupSupportedOperations {
            return "subgroup BASIC+BALLOT in compute not supported", false
        }
    }
    return "", true
}

device_local_vram :: proc(dev: vulkan.PhysicalDevice) -> vulkan.DeviceSize {
    props: vulkan.PhysicalDeviceMemoryProperties
    vulkan.GetPhysicalDeviceMemoryProperties(dev, &props)
    best: vulkan.DeviceSize
    for i in 0 ..< props.memoryHeapCount {
        heap := props.memoryHeaps[i]
        if .DEVICE_LOCAL in heap.flags && heap.size > best do best = heap.size
    }
    return best
}

find_queue_families :: proc(dev: vulkan.PhysicalDevice, surface: vulkan.SurfaceKHR, need_present: bool) -> (graphics, present: u32, ok: bool) {
    count: u32
    vulkan.GetPhysicalDeviceQueueFamilyProperties(dev, &count, nil)
    families := make([]vulkan.QueueFamilyProperties, count, context.temp_allocator)
    vulkan.GetPhysicalDeviceQueueFamilyProperties(dev, &count, raw_data(families))

    have_graphics, have_present := false, false
    for fam, i in families {
        idx := u32(i)
        can_graphics := .GRAPHICS in fam.queueFlags && fam.queueCount > 0
        can_present := false
        if need_present {
            supported: b32
            if vulkan.GetPhysicalDeviceSurfaceSupportKHR(dev, idx, surface, &supported) == .SUCCESS {
                can_present = bool(supported)
            }
        }
        if can_graphics && (can_present || !need_present) do return idx, idx, true
        if can_graphics && !have_graphics { graphics, have_graphics = idx, true }
        if can_present  && !have_present  { present,  have_present  = idx, true }
    }
    return graphics, present, have_graphics && (have_present || !need_present)
}

surface_usable :: proc(dev: vulkan.PhysicalDevice, surface: vulkan.SurfaceKHR) -> bool {
    formats, modes: u32
    vulkan.GetPhysicalDeviceSurfaceFormatsKHR(dev, surface, &formats, nil)
    vulkan.GetPhysicalDeviceSurfacePresentModesKHR(dev, surface, &modes, nil)
    return formats > 0 && modes > 0
}

score_device :: proc(props: ^vulkan.PhysicalDeviceProperties, vram: vulkan.DeviceSize) -> u64 {
    type_weight: u64
    #partial switch props.deviceType {
    case .DISCRETE_GPU:   type_weight = 4
    case .INTEGRATED_GPU: type_weight = 3
    case .VIRTUAL_GPU:    type_weight = 2
    case .CPU:            type_weight = 1
    }
    vram_mib := u64(vram) / (1024 * 1024)
    return type_weight << 56 | min(vram_mib, 1 << 24) << 24 | u64(props.limits.maxImageDimension2D)
}

device_extension_names :: proc(req: ^Device_Requirements, api_version: u32, allocator := context.temp_allocator) -> []cstring {
    names := make([dynamic]cstring, allocator)
    for ext in req.extensions {
        if ext.core_since != 0 && api_version >= ext.core_since do continue
        append(&names, ext.name)
    }
    return names[:]
}