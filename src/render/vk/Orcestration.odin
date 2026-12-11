package vk

import "core:fmt"
import "vendor:vulkan"

evaluate_device :: proc(index: u32, dev: vulkan.PhysicalDevice, surface: vulkan.SurfaceKHR, req: ^Device_Requirements) -> (info: Device_Info, reason: string, ok: bool) {
    props: vulkan.PhysicalDeviceProperties
    vulkan.GetPhysicalDeviceProperties(dev, &props)

    info.index = index
    info.name  = fmt.tprint(cstring(&props.deviceName[0]))
    info.type  = props.deviceType

    if props.apiVersion < req.min_api_version {
        return info, fmt.tprintf("api version %d.%d < required %d.%d",
        vulkan.VERSION_MAJOR(props.apiVersion),    vulkan.VERSION_MINOR(props.apiVersion),
        vulkan.VERSION_MAJOR(req.min_api_version), vulkan.VERSION_MINOR(req.min_api_version)), false
    }
    if props.deviceType not_in req.allowed_types {
        return info, fmt.tprintf("device type %v not allowed", props.deviceType), false
    }
    if reason, ok = check_device_extensions(dev, props.apiVersion, req.extensions); !ok do return info, reason, false

    features: vulkan.PhysicalDeviceFeatures
    vulkan.GetPhysicalDeviceFeatures(dev, &features)
    if reason, ok = check_device_features(req.features, features); !ok do return info, reason, false
    if reason, ok = check_device_features_ext(dev, props.apiVersion, req); !ok do return info, reason, false

    info.vram = device_local_vram(dev)
    if info.vram < req.min_vram {
        return info, fmt.tprintf("vram %d MiB < required %d MiB", info.vram / (1024 * 1024), req.min_vram / (1024 * 1024)), false
    }

    graphics, present, queues_ok := find_queue_families(dev, surface, req.need_present)
    if !queues_ok do return info, "no suitable queue families", false
    info.graphics_family = graphics
    info.present_family  = present

    if req.need_present && !surface_usable(dev, surface) do return info, "surface has no formats or present modes", false

    info.max_image_dim = props.limits.maxImageDimension2D
    info.score = score_device(&props, info.vram)
    return info, "", true
}

device_choice :: proc(devices: [^]vulkan.PhysicalDevice, count: u32, surface: vulkan.SurfaceKHR, req: ^Device_Requirements) -> Choice {
    best: Device_Info
    found := false
    for i in 0 ..< count {
        info, reason, ok := evaluate_device(i, devices[i], surface, req)
        if !ok {
            fmt.printfln("device %d (%s) rejected: %s", i, info.name, reason)
            continue
        }
        fmt.printfln("device %d (%s) ok: vram=%d MiB score=%d", i, info.name, info.vram / (1024 * 1024), info.score)
        if !found || info.score > best.score do best, found = info, true
    }
    if !found {
        fmt.println("no suitable physical device")
        return {}
    }
    fmt.printfln("selected device %d (%s)", best.index, best.name)
    return {number = best.index, succes = true, graphics_family = best.graphics_family, present_family = best.present_family}
}

pick_physical_device :: proc(ctx: ^Context) -> bool {
    count: u32
    vulkan.EnumeratePhysicalDevices(ctx.instance, &count, nil)
    devices := make([]vulkan.PhysicalDevice, count, context.temp_allocator)
    vulkan.EnumeratePhysicalDevices(ctx.instance, &count, raw_data(devices))

    ans := device_choice(raw_data(devices), count, ctx.surface, &device_requirements)
    if !ans.succes do return false

    ctx.physical_device = devices[ans.number]
    ctx.queue_family = ans.graphics_family
    return true
}

init_platform :: proc(ctx: ^Context, win: ^Window, ver: ^Info, title: cstring) -> bool {
    exts, win_ok := init_window(win, title)
    if !win_ok do return false
    if !create_instance(ctx, ver, title, exts) do return false
    if !create_surface(ctx, win) do return false
    if !pick_physical_device(ctx) do return false
    if !create_logical_device(ctx) do return false
    return create_command_pool_and_buffers(ctx)
}

init_swapchain_and_pass :: proc(ctx: ^Context, win_handle: rawptr) -> bool {
    if !create_swapchain(ctx, win_handle) do return false
    if !create_image_views(ctx) do return false
    if !create_depth_resources(ctx) do return false
    if !create_render_pass(ctx) do return false
    if !create_framebuffers(ctx) do return false
    return create_sync_objects(ctx)
}