package vk

import "vendor:vulkan"

MAX_FRAMES_IN_FLIGHT :: 2
GiB :: 1024 * 1024 * 1024

Window :: struct {
    handle: rawptr,
    aspect: f32,
    height: u16,
    width:  u16,
}

Info :: struct {
    major:   u16,
    minor:   u16,
    path:    u16,
    variant: u16,
}

Gpu_Buffer :: struct {
    buffer: vulkan.Buffer,
    memory: vulkan.DeviceMemory,
    size:   vulkan.DeviceSize,
    mapped: rawptr,
}

Pipeline_Desc :: struct {
    vert_path, frag_path: string,
    topology:             vulkan.PrimitiveTopology,
    cull_mode:            vulkan.CullModeFlags,
    front_face:           vulkan.FrontFace,
    depth_test:           bool,
    blend:                bool,
    depth_write:          bool,
    vertex_bindings:      []vulkan.VertexInputBindingDescription,
    vertex_attribs:       []vulkan.VertexInputAttributeDescription,
}

Extension_Requirement :: struct {
    name:             cstring,
    min_spec_version: u32,
    core_since:       u32,
}

Device_Requirements :: struct {
    min_api_version:             u32,
    allowed_types:               bit_set[vulkan.PhysicalDeviceType],
    min_vram:                    vulkan.DeviceSize,
    need_present:                bool,
    extensions:                  []Extension_Requirement,
    features:                    vulkan.PhysicalDeviceFeatures,
    need_shader_draw_parameters: bool,
    need_draw_indirect_count:    bool,
    need_subgroup_ballot:        bool,
}

Device_Info :: struct {
    index:           u32,
    name:            string,
    type:            vulkan.PhysicalDeviceType,
    vram:            vulkan.DeviceSize,
    max_image_dim:   u32,
    graphics_family: u32,
    present_family:  u32,
    score:           u64,
}

Choice :: struct {
    number:          u32,
    succes:          bool,
    graphics_family: u32,
    present_family:  u32,
}

Acquire_Result :: enum {
    Ok,
    Out_Of_Date,
    Error,
}

Context :: struct {
    instance:        vulkan.Instance,
    surface:         vulkan.SurfaceKHR,
    physical_device: vulkan.PhysicalDevice,
    device:          vulkan.Device,
    queue:           vulkan.Queue,
    queue_family:    u32,

    swap_chain:  vulkan.SwapchainKHR,
    format:      vulkan.Format,
    extent:      vulkan.Extent2D,
    images:      []vulkan.Image,
    image_views: []vulkan.ImageView,

    render_pass:  vulkan.RenderPass,
    render_pass_load: vulkan.RenderPass,
    framebuffers: []vulkan.Framebuffer,

    descriptor_set_layout: vulkan.DescriptorSetLayout,
    descriptor_pool:       vulkan.DescriptorPool,
    descriptor_sets:       [MAX_FRAMES_IN_FLIGHT]vulkan.DescriptorSet,
    descriptor_set:        vulkan.DescriptorSet,

    command_pool:     vulkan.CommandPool,
    command_buffers:  [MAX_FRAMES_IN_FLIGHT]vulkan.CommandBuffer,
    image_available:  [MAX_FRAMES_IN_FLIGHT]vulkan.Semaphore,
    in_flight_fences: [MAX_FRAMES_IN_FLIGHT]vulkan.Fence,
    render_finished:  []vulkan.Semaphore,
    current_frame:    u32,

    depth_image:      vulkan.Image,
    depth_memory:     vulkan.DeviceMemory,
    depth_image_view: vulkan.ImageView,
    depth_format:     vulkan.Format,
}

device_requirements := Device_Requirements{
    min_api_version = vulkan.API_VERSION_1_2,
    allowed_types   = {.DISCRETE_GPU, .INTEGRATED_GPU},
    min_vram        = 1 * GiB,
    need_present    = true,
    extensions = {
        {name = vulkan.KHR_SWAPCHAIN_EXTENSION_NAME,         min_spec_version = 70},
        {name = vulkan.KHR_DYNAMIC_RENDERING_EXTENSION_NAME, min_spec_version = 1, core_since = vulkan.API_VERSION_1_3},
    },
    features = {
        samplerAnisotropy         = true,
        multiDrawIndirect         = true,
        drawIndirectFirstInstance = true,
    },
    need_shader_draw_parameters = true,
    need_draw_indirect_count    = true,
    need_subgroup_ballot        = true,
}