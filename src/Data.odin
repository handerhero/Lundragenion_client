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

Remote_Entity :: struct {
    entity_id:   u32,
    entity_type: u8,
    pos_blocks:  [3]f64,
    kind_mask:   u32,
    materia:     net_adapter.Materia_Data,
    soma:        net_adapter.Soma_Data,
}

Client_Blueprint_Cache :: struct {
    id:             u16,
    min_depth:      u8,
    result_item_id: u16,
    result_count:   u16,
    name:           string,
    ingredients:    []net_adapter.Wire_Blueprint_Ingr_Data,
}

Open_Chest_View :: struct {
    valid:     bool,
    coord:     [4]i64,
    kind:      u8,
    is_paired: bool,
    slots:     [54]net_adapter.Item_Slot_Data,
    slot_cnt:  int,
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

    // Динамический инвентарь и каталоги
    inv_selected_ext:   u32,
    inv_selected_local: u16,
    inv_extensions:     [dynamic]net_adapter.Inventory_Ext_Data,
    inv_slots:          [dynamic]net_adapter.Item_Slot_Data,
    item_defs:          map[u16]net_adapter.Wire_Item_Def_Data,
    materials:          map[u32]net_adapter.Event_Material_Def_Sync,
    blueprints:         [dynamic]Client_Blueprint_Cache,
    crafted_instances:  map[u16]net_adapter.Event_Crafted_Instance_Sync,
    catalogs_ready:     bool,

    // Удалённые сущности и состояние систем сервера
    remote_entities:    map[u32]Remote_Entity,
    char_sheet:         net_adapter.Event_Character_Sheet_Sync,
    soul_state:         net_adapter.Event_Soul_State_Sync,
    artifice_report:    net_adapter.Event_Artifice_Report,
    has_artifice_rep:   bool,
    mining_target:      [4]i64,
    mining_progress:    f32,
    mining_active:      bool,
    open_chest:         Open_Chest_View,
    exercise_kind:      u8,
    exercise_active:    bool,
    exercise_fatigue:   f32,
    frame_4d:           net_adapter.Event_Client_Frame_4D,
    last_lmb_down:      bool,
    exercise_key_prev:  bool,
    artifice_key_prev:  bool,
    chest_close_prev:   bool,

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