package main

import "core:time"
import "../AspidTS/aspid_core"
import "../AspidTS/aspid_tasks"

import "engine_math"
import "gui"
import "input"
import "net_adapter"
import "physics"
import "registers"
import "render"
import "world_client"

SERVER_HOST :: "127.0.0.1"
SERVER_PORT :: 7777

PLAYER_WALK_SPEED  :: 4.3
PLAYER_RUN_SPEED   :: 7.2
PLAYER_ACCEL       :: 45.0
EYE_HEIGHT         :: 1.62
THIRD_PERSON_DIST  :: 4.0
FLY_DOUBLE_TAP_SEC :: 0.30

CLIENT_WORKER_THREADS :: 6
CHUNK_APPLY_BUDGET_MS :: 1.5

Prof_Startup :: enum {
    Blocks_Setup,
    Storage_And_GUI,
    Render_Init,
    Player_Model,
    Net_Connect,
}

Prof_Section :: enum {
    Frame_Total,
    Net_Tick,
    Net_Poll,
    Net_Chunks,
    Net_Flush,
    Chunk_Request,
    Render,
    Input_Total,
    Debug_Overlay,
    GUI,
    Physics,
    Entity_And_Cam,
}

@(rodata)
PROF_STARTUP_NAMES := [Prof_Startup]string{
    .Blocks_Setup    = "Blocks setup",
    .Storage_And_GUI = "Storage & GUI",
    .Render_Init     = "Render init",
    .Player_Model    = "Player model",
    .Net_Connect     = "Net connect",
}

@(rodata)
PROF_SECTION_NAMES := [Prof_Section]string{
    .Frame_Total    = "Frame Total",
    .Net_Tick       = "Net Tick",
    .Net_Poll       = "  Net Poll",
    .Net_Chunks     = "  Net Chunks",
    .Net_Flush      = "  Net Flush",
    .Chunk_Request  = "Chunk Request",
    .Render         = "Render",
    .Input_Total    = "Input Total",
    .Debug_Overlay  = "  Debug UI",
    .GUI            = "  GUI",
    .Physics        = "  Physics",
    .Entity_And_Cam = "  Cam & Draw",
}

Prof_Entry :: struct {
    frame_accum:    time.Duration,
    calls_in_frame: u32,
    last_calls:     u32,
    last_ms:        f64,
    avg_ms:         f64,
    max_ms:         f64,
    total_ms:       f64,
    total_calls:    u64,
}

Profiler :: struct {
    startup_ms:  [Prof_Startup]f64,
    entries:     [Prof_Section]Prof_Entry,
    frame_count: u64,
}

My_Error :: enum {
    None                      = 0,
    BlocksInitializationFail  = 9,
    RenderInitializationFail  = 10,
    RenderFail                = 11,
    NetworkInitializationFail = 12,
}

Flags :: struct {
    loop_live:           bool,
    blocks_initialized:  bool,
    storage_initialized: bool,
    render_initialized:  bool,
    net_initialized:     bool,
    sched_initialized:   bool,
}

Client :: struct {
    blocks_cfg:          registers.Blocks_Init_Config,
    blocks_state:        registers.Blocks_State,
    render_state:        render.State,
    input:               input.Input_State,
    net:                 net_adapter.IO_Box,
    gui:                 gui.Gui_State,
    phys_rules:          net_adapter.Physics_Rules,
    world_rules:         net_adapter.World_Rules,
    world:               world_client.World_Client,
    sched_core:          aspid_core.Core_Scheduler,
    ts_sched:            aspid_tasks.Task_Scheduler,
    flags:               Flags,
    frames:              u64,

    player_body:         physics.Body,
    player_entity_id:    u32,
    has_spawned:         bool,
    physics_accumulator: f64,
    last_frame_time:     f64,
    last_sent_pos:       [3]f64,
    f5_pressed_prev:     bool,
    fly_key_prev:        bool,
    space_was_down:      bool,
    space_last_press:    f64,
    is_flying:           bool,
    rt_key_prev:         bool,
    ao_key_prev:         bool,
    player_model_verts:  u32,
    camera_mode:         render.Camera_Mode,
    player_rot:          engine_math.Rot4D,
    debug_last_time:     f64,
    debug_fps:           f64,
    debug_frame_ms:      f64,
    debug_next_ui_time:  f64,

    prof:                Profiler,
}