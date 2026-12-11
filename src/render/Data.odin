package render

import "vendor:vulkan"

import "../engine_math"
import "assets"
import "chunk_gpu"
import vk_pkg "vk"

BLOCK_TEXTURES_DIR :: "resources/textures/blocks"
ATLAS_BINDING      :: 7
ATLAS_FORMAT       :: vulkan.Format.R8G8B8A8_SRGB

CHUNK_VERT_PATH    :: "resources/shaders/chunk_vert.spv"
CHUNK_OPAQUE_FRAG_PATH :: "resources/shaders/chunk_opaque_frag.spv"
CHUNK_TRANSP_FRAG_PATH :: "resources/shaders/chunk_transp_frag.spv"
CHUNK_BLEND_FRAG_PATH  :: "resources/shaders/chunk_blend_frag.spv"
CHUNK_CULL_PATH    :: "resources/shaders/chunk_cull_comp.spv"
ENTITY_VERT_PATH   :: "resources/shaders/entity_vert.spv"
ENTITY_FRAG_PATH   :: "resources/shaders/entity_frag.spv"
GUI_VERT_PATH      :: "resources/shaders/gui_vert.spv"
GUI_FRAG_PATH      :: "resources/shaders/gui_frag.spv"
CHUNK_OPAQUE_RT_FRAG_PATH   :: "resources/shaders/chunk_opaque_rt_frag.spv"
CHUNK_TRANSP_RT_FRAG_PATH   :: "resources/shaders/chunk_transp_rt_frag.spv"
CHUNK_BLEND_RT_FRAG_PATH    :: "resources/shaders/chunk_blend_rt_frag.spv"
HIZ_REDUCE_PATH   :: "resources/shaders/hiz_reduce_comp.spv"

CHUNK_EDGE_BLOCKS   :: 32
GUI_BINDING         :: 8
MAX_GUI_COMMANDS :: 4096
UNIFORM_BUFFER_SIZE :: size_of(Uniform_Buffer_Object)
CAVE_VIS_BINDING :: 12
HIZ_BINDING       :: 13
CULL_UBO_BINDING  :: 14
DRAWN_P1_BINDING  :: 15

HiZ_Push :: struct {
    src_size: [2]i32,
    dst_size: [2]i32,
    is_copy:  u32,
}


Vertex :: assets.Obj_Vertex

Uniform_Buffer_Object :: struct {
    model:      matrix[4, 4]f32,
    projection: matrix[4, 4]f32,
    view:       matrix[4, 4]f32,
}

Position_4D :: struct {
    x, y, z, w: f64,
}

Camera_Mode :: enum {
    First_Person,
    Third_Person_Back,
    Third_Person_Front,
}

Camera :: struct {
    transposition: engine_math.Rot4D,
    position:      Position_4D,
    fov_y:         f32,
    far:           f32,
    near:          f32,
    yaw:           f32,
    pitch:         f32,
}

Entity_Draw_Cmd :: struct {
    model:        matrix[4, 4]f32,
    vertex_count: u32,
}

FONT_BINDING      :: 9
FONT_FORMAT       :: vulkan.Format.R8_UNORM
FONT_TEX_ID       :: max(u32) // 0xFFFFFFFF
RT_GRID_BINDING   :: 10
RT_VOXELS_BINDING :: 11

Gui_Command :: struct {
    bounds:  [4]f32,
    uv_rect: [4]f32,
    color:   [4]f32,
    tex_id:  u32,
    _pad:    [3]u32,
}

Font_Gpu :: struct {
    image:   vulkan.Image,
    memory:  vulkan.DeviceMemory,
    view:    vulkan.ImageView,
    sampler: vulkan.Sampler,
    width:   u32,
    height:  u32,
}

Gui_Push :: struct {
    screen_size: [2]f32,
}

Entity_Push :: struct {
    model: matrix[4, 4]f32,
    color: [4]f32,
}

Gui_Context :: struct {
    layout:     vulkan.PipelineLayout,
    pipeline:   vulkan.Pipeline,
    buffers:    [vk_pkg.MAX_FRAMES_IN_FLIGHT]vk_pkg.Gpu_Buffer,
    cmd_counts: [vk_pkg.MAX_FRAMES_IN_FLIGHT]u32,
}

Entity_Context :: struct {
    layout:   vulkan.PipelineLayout,
    pipeline: vulkan.Pipeline,
}

Atlas_Gpu :: struct {
    image:   vulkan.Image,
    memory:  vulkan.DeviceMemory,
    view:    vulkan.ImageView,
    sampler: vulkan.Sampler,
}

Chunk_Pipelines :: struct {
    cull_layout: vulkan.PipelineLayout,
    cull:        vulkan.Pipeline,
    draw_layout: vulkan.PipelineLayout,
    draw:        [3]vulkan.Pipeline, // Чистый быстрый растеризатор (без RT и отражений)
    draw_rt:     [3]vulkan.Pipeline, // RT + отражения
}

HiZ_Gpu :: struct {
    image:        vulkan.Image,
    memory:       vulkan.DeviceMemory,
    full_view:    vulkan.ImageView,   // все mip-уровни, для sampler2D uHiZ
    mip_views:    [dynamic]vulkan.ImageView, // по 1 view на каждый mip для image2D (r32f)
    sampler:      vulkan.Sampler,     // NEAREST, CLAMP_TO_EDGE, mipmapMode = .NEAREST
    desc_sets:    [dynamic]vulkan.DescriptorSet, // по 1 set на mip (binding 0 = src, binding 1 = dst)
    reduce_layout: vulkan.PipelineLayout,
    reduce_pipe:   vulkan.Pipeline,
    desc_layout:   vulkan.DescriptorSetLayout,
    desc_pool:     vulkan.DescriptorPool,
    width, height: u32,
    mip_count:     u32,
    valid:         bool,
}

Frame_Hooks :: struct {
    load_vertices: proc(render: ^State) -> bool,
    load_matrices: proc(render: ^State) -> bool,
    prepare_cull:  proc(render: ^State, frame: u32, user_data: rawptr),
    user_data:     rawptr,
}

State :: struct {
    window:          vk_pkg.Window,
    vulkan_version:  vk_pkg.Info,
    vk:              vk_pkg.Context,
    hooks:           Frame_Hooks,
    camera:          Camera,

    chunk_gpu:       chunk_gpu.Chunk_Gpu,
    chunk_pipelines: Chunk_Pipelines,
    gui:             Gui_Context,
    entity:          Entity_Context,
    atlas:           Atlas_Gpu,
    font:            Font_Gpu,

    vertex_buffer:   vk_pkg.Gpu_Buffer,
    vertex_count:    u32,
    uniform_buffers: [vk_pkg.MAX_FRAMES_IN_FLIGHT]vk_pkg.Gpu_Buffer,
    entity_draws:    [dynamic]Entity_Draw_Cmd,

    rt_enabled:      bool,
    ao_enabled:      bool,
    rt_shadows:      bool,
    rt_reflections:  bool,
    rtao_enabled:    bool,
    ao_strength:     f32,
    sun_dir:         [3]f32,
    time_sec:        f32,
    hiz:             HiZ_Gpu,
    prev_vp_raw:     matrix[4, 4]f32,
    prev_cam_pos:    [3]f64,
    has_prev_frame:  bool,
}