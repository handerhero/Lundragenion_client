package net_adapter

import "core:thread"
import ct "../contracts"
import "../../auth"
import "../../network"

DEFAULT_PROTOCOLS_DIR   :: "resources/protocols"
DETECT_PROBE_TIMEOUT_MS :: i64(2000)
QUANTS_PER_BLOCK        : f64 : 1 << 40

IO_CTRL_RING_CAP  :: 1024
IO_CHUNK_RING_CAP :: 512
IO_CMD_RING_CAP   :: 1024

Inventory_Ext_Data :: struct {
    id:          u32,
    kind:        u8,
    flags:       u32,
    priority:    i16,
    slot_offset: u32,
    slot_count:  u16,
    slot_cap:    u16,
}

Event_Inventory_Sync :: struct {
    selected_ext:   u32,
    selected_local: u16,
    extensions:     []Inventory_Ext_Data,
    slots:          []Item_Slot_Data,
}

Cmd_Select_Slot :: struct {
    ext_id:     u32,
    local_slot: u16,
}

Inventory_Action_Kind :: enum u8 {
    Swap_Or_Merge = 0,
    Split_Half    = 1,
    Drop          = 2,
}

Stats_Snapshot :: struct {
    hp, max_hp:           f32,
    stamina, max_stamina: f32,
    hunger, max_hunger:   f32,
    oxygen, max_oxygen:   f32,
    level:                u16,
    xp:                   u32,
}

Item_Slot_Data :: struct {
    item_id:    u16,
    count:      u16,
    durability: u16,
    meta:       u16,
}

Event_Stats_Sync :: struct {
    entity_id: u32,
    stats:     Stats_Snapshot,
}

Event_Inventory_Slot :: struct {
    slot: u16,
    item: Item_Slot_Data,
}

Standard_Kind :: enum u8 {
    Unknown = 0,
    Lundragenion_V1,
    Minecraft,
}

Standard_Hint :: enum u8 {
    Auto = 0,
    Lundragenion_V1,
    Minecraft,
}

Connection_Phase :: enum u8 {
    Disconnected = 0,
    Detecting,
    Connected,
}

Transport_Kind :: enum u8 {
    UDP = 0,
    TCP,
}

Coord_Mode :: enum u8 {
    Absolute_F64 = 0,
    Segment_F64,
    Quants_I64,
}

Chunk_Layout :: enum u8 {
    Morton_4x4x4 = 0,
    YZX_Linear,
}

Physics_Rules :: struct {
    gravity:         f64,
    terminal_vel:    f64,
    ground_friction: f64,
    air_control:     f64,
    air_horiz_drag:  f64,
    walk_speed:      f64,
    run_speed:       f64,
    jump_speed:      f64,
    eye_height:      f64,
}

World_Rules :: struct {
    min_chunk_y: i32,
    max_chunk_y: i32,
    sea_level:   i32,
}

Coord_Rules :: struct {
    mode:         Coord_Mode,
    segment_edge: f64,
    quant_shift:  u8,
}

Chunk_Rules :: struct {
    edge:   u32,
    layout: Chunk_Layout,
}

Conversion_Rules :: struct {
    standard:    Standard_Kind,
    coord:       Coord_Rules,
    chunk:       Chunk_Rules,
    world:       World_Rules,
    physics:     Physics_Rules,
    block_remap: map[u32]u16,
}

// Локальное описание кодека чанков (чтобы не зависеть от server_io)
Chunk_Codec_Hooks :: struct {
    max_encoded_bytes: int,
    alloc_scratch:     #type proc() -> rawptr,
    free_scratch:      #type proc(scratch: rawptr),
    encode_blocks:     #type proc(blocks: []u16, dst: []u8, scratch: rawptr) -> (written: int, ok: bool),
    decode_blocks:     #type proc(src: []u8, dst: []u16) -> bool,
}

// --- События и команды клиента ---

Event_Session_Ready :: struct {
    standard: Standard_Kind,
    world:    World_Rules,
    physics:  Physics_Rules,
}

Event_Server_Trusted :: struct {
    server_pub: [32]u8, // Для сохранения TOFU known_servers на диске клиента
}

Event_Auth_Failed :: struct {
    status: auth.Client_Auth_Status,
    reason: string,
}

Event_Join_Accepted :: struct {
    entity_id: u32,
}

Event_Entity_Spawn :: struct {
    entity_id:   u32,
    entity_type: u8,
    pos_blocks:  [3]f64,
}

Event_Entity_Move :: struct {
    entity_id:  u32,
    pos_blocks: [3]f64,
}

Event_Chunk_Data :: struct {
    coord:  [3]i32,
    blocks: []u16,
}

Event_Chat :: struct {
    message: string,
}

Event_Disconnected :: struct {}

Client_Event :: union {
    Event_Session_Ready,
    Event_Server_Trusted,
    Event_Auth_Failed,
    Event_Join_Accepted,
    Event_Entity_Spawn,
    Event_Entity_Move,
    Event_Entity_Despawn,
    Event_Chunk_Data,
    Event_Chunk_4D_Data,
    Event_Client_Frame_4D,
    Event_Chat,
    Event_Stats_Sync,
    Event_Inventory_Sync,
    Event_Inventory_Slot,
    Event_Item_Def_Sync,
    Event_Item_Def_Name,
    Event_Material_Def_Sync,
    Event_Blueprint_Def_Sync,
    Event_Catalog_Sync_Done,
    Event_Artifice_Report,
    Event_Crafted_Instance_Sync,
    Event_Character_Sheet_Sync,
    Event_Block_Mining_Progress,
    Event_Block_Delta,
    Event_Block_Batch_Delta,
    Event_Chest_Open,
    Event_Chest_Slot_Update,
    Event_Entity_Materia_Sync,
    Event_Entity_Morphology_Sync,
    Event_Soul_State_Sync,
    Event_Body_Hit_Event,
    Event_Vessel_State_Sync,
    Event_Exercise_State,
    Event_Training_Progress,
    Event_Disconnected,
}

Cmd_Request_Chunk_4D :: struct {
    coord: [4]i32,
}

Cmd_Artifice_Synthesize :: struct {
    depth:          u8,
    preview_only:   bool,
    target_item_id: u16,
}

Cmd_Block_Action :: struct {
    action:     u8, // 0=Mine_Tick, 1=Place, 2=Activate
    coord:      [4]i64,
    face:       u8, // 0..5
    yaw_facing: u8, // 0..3
    dt:         f32,
}

Cmd_Chest_Action :: struct {
    coord:       [4]i64,
    action:      u8, // 0=Transfer, 1=Split_Half, 2=Close
    chest_slot:  u16,
    player_slot: u16,
    to_player:   bool,
    count:       u16,
}

Cmd_Soul_Action :: struct {
    action:        u8,
    target_entity: u32,
    target_pos:    [3]f64,
    impulse_vec:   [3]f32,
    param_slot:    u16,
}

Cmd_Exercise_Command :: struct {
    kind:  u8,
    start: bool,
}

Client_Cmd :: union {
    Cmd_Player_Move,
    Cmd_Request_Chunk,
    Cmd_Request_Chunk_4D,
    Cmd_Chat,
    Cmd_Select_Slot,
    Cmd_Inventory_Action,
    Cmd_View_Distance,
    Cmd_Artifice_Synthesize,
    Cmd_Block_Action,
    Cmd_Chest_Action,
    Cmd_Soul_Action,
    Cmd_Exercise_Command,
}

Translator_Emit_Ctx :: struct {
    adapter:         ^Adapter,
    rules:           ^Conversion_Rules,
    emit_event:      #type proc(a: ^Adapter, ev: Client_Event),
    emit_chunk:      #type proc(a: ^Adapter, coord: [3]i32, raw_blocks: []u16),
    emit_chunk_4d:   #type proc(a: ^Adapter, coord: [4]i32, raw_blocks: []u16),
    emit_chat:       #type proc(a: ^Adapter, msg: string),
    emit_inv_sync:   #type proc(a: ^Adapter, sel_ext: u32, sel_local: u16, exts: []Inventory_Ext_Data, slots: []Item_Slot_Data),
    emit_item_name:  #type proc(a: ^Adapter, id: u16, name: string),
    emit_mat_def:    #type proc(a: ^Adapter, id: u32, name: string, raw: [16]f32),
    emit_bp_def:     #type proc(a: ^Adapter, id: u16, min_depth: u8, res_id, res_cnt: u16, name: string, ingr: []Wire_Blueprint_Ingr_Data),
    emit_blk_batch:  #type proc(a: ^Adapter, deltas: []Event_Block_Delta),
    emit_chest_open: #type proc(a: ^Adapter, coord: [4]i64, kind: u8, is_paired: bool, slots: []Item_Slot_Data),
    emit_morph_sync: #type proc(a: ^Adapter, entity_id, soul_id: u32, soma: Soma_Data, parts: []Body_Part_Data),
}

Cmd_Player_Move :: struct {
    entity_id:  u32,
    pos_blocks: [3]f64,
}

Cmd_Request_Chunk :: struct {
    coord: [3]i32,
}

Cmd_Chat :: struct {
    message: string,
}

Cmd_Inventory_Action :: struct {
    action:   Inventory_Action_Kind,
    src_slot: u16,
    dst_slot: u16,
    count:    u16,
}

Cmd_View_Distance :: struct {
    radius: u16,
}

// ============================================================================
// ИНТЕРФЕЙС ТРАНСЛЯТОРА ПРОТОКОЛА
// ============================================================================

// --- Расширенные события от сервера (покрывают весь протокол 1..46) ---

Wire_Item_Def_Data :: struct {
    id:                   u16,
    max_stack:            u16,
    slot_tags:            u32,
    material_id:          u32,
    place_block:          u16,
    dig_power:            f32,
    dig_tier:             u8,
    backpack_slots:       u16,
    artifact_slots_bonus: u16,
    base_phenomena:       [24]f32,
    name:                 string,
}

Wire_Blueprint_Ingr_Data :: struct {
    item_id: u16,
    count:   u16,
}

Event_Entity_Despawn :: struct {
    entity_id: u32,
    reason:    u8,
}

Event_Chunk_4D_Data :: struct {
    coord:  [4]i32,
    blocks: []u16,
}

Event_Client_Frame_4D :: struct {
    face:     u8,
    rot90:    u8,
    w_sheet:  i32,
    origin_x: i64,
    origin_z: i64,
}

Event_Item_Def_Sync :: struct {
    def: Wire_Item_Def_Data,
}

Event_Item_Def_Name :: struct {
    id:   u16,
    name: string,
}

Event_Material_Def_Sync :: struct {
    id:   u32,
    name: string,
    raw:  [16]f32,
}

Event_Blueprint_Def_Sync :: struct {
    id:             u16,
    min_depth:      u8,
    result_item_id: u16,
    result_count:   u16,
    name:           string,
    ingredients:    []Wire_Blueprint_Ingr_Data,
}

Event_Catalog_Sync_Done :: struct {
    total_items:      u32,
    total_materials:  u32,
    total_blueprints: u32,
}

Event_Artifice_Compass :: struct {
    radius:        f32,
    angle_deg:     f32,
    blur_half_deg: f32,
}

Event_Artifice_Report :: struct {
    is_preview:        bool,
    outcome:           u8,
    breached_axes:     u16,
    clean_probability: f32,
    result_slot:       Item_Slot_Data,
    collapsed_haar:    [16]f32,
    axis_sigmas:       [16]f32,
    compasses:         [4]Event_Artifice_Compass,
    phenomena:         [24]f32,
}

Event_Crafted_Instance_Sync :: struct {
    instance_id:    u16,
    base_item_id:   u16,
    depth:          u8,
    outcome:        u8,
    max_durability: u16,
    dig_power_mult: f32,
    phenomena:      [24]f32,
}

Event_Character_Sheet_Sync :: struct {
    entity_id:               u32,
    equipped_phenomena:      [24]f32,
    armor:                   f32,
    poise_damping:           f32,
    melee_power:             f32,
    armor_cleave:            f32,
    attack_speed_mult:       f32,
    equip_load:              f32,
    mana_conductivity:       f32,
    mana_reserve_bonus:      f32,
    cast_speed_mult:         f32,
    elemental_ward:          f32,
    life_leech:              f32,
    dig_power:               f32,
    dig_tier:                u8,
    unlocked_artifact_slots: u16,
    unlocked_backpack_slots: u16,
    crafts_total:            u32,
    crafts_pure:             u32,
    blocks_mined:            u64,
    blocks_placed:           u64,
}

Event_Block_Mining_Progress :: struct {
    entity_id: u32,
    coord:     [4]i64,
    progress:  f32,
    active:    bool,
}

Event_Block_Delta :: struct {
    coord:     [4]i64,
    new_block: u16,
}

Event_Block_Batch_Delta :: struct {
    deltas: []Event_Block_Delta,
}

Event_Chest_Open :: struct {
    coord:     [4]i64,
    kind:      u8,
    is_paired: bool,
    slots:     []Item_Slot_Data,
}

Event_Chest_Slot_Update :: struct {
    coord:      [4]i64,
    chest_slot: u16,
    item:       Item_Slot_Data,
}

Materia_Data :: struct {
    mass, density, rigidity, elasticity, form_factor, mana_conduct: f32,
}

Body_Part_Data :: struct {
    kind:        u8,
    equip_hands: u8,
    vital:       f32,
    manip:       f32,
    loco:        f32,
    perc:        f32,
    neural_cost: f32,
    materia:     Materia_Data,
}

Soma_Data :: struct {
    mass, volume, avg_rigidity, avg_mana_cond: f32,
    vital_sum, manip_sum, loco_sum, perc_sum, neural_cost: f32,
    hands: u8,
}

Anima_Data :: struct {
    will, aether, proj_range, stability, adapt: f32,
}

Event_Entity_Materia_Sync :: struct {
    entity_id: u32,
    kind_mask: u32,
    materia:   Materia_Data,
}

Event_Entity_Morphology_Sync :: struct {
    entity_id: u32,
    soul_id:   u32,
    soma:      Soma_Data,
    parts:     []Body_Part_Data,
}

Event_Soul_State_Sync :: struct {
    soul_id:        u32,
    anima:          Anima_Data,
    host_entity:    u32,
    is_native_host: bool,
    linked_materia: [4]u32,
    linked_count:   u8,
    mana:           f32,
    max_mana:       f32,
}

Event_Body_Hit_Event :: struct {
    target_entity: u32,
    attacker_id:   u32,
    part_index:    u8,
    ricochet:      bool,
    part_severed:  bool,
    damage:        f32,
    penetration:   f32,
}

Event_Vessel_State_Sync :: struct {
    entity_id:      u32,
    max_payload_kg: f32,
    cargo_mass_kg:  f32,
    submersion:     f32,
    floats:         bool,
}

Event_Exercise_State :: struct {
    entity_id:  u32,
    kind:       u8,
    active:     bool,
    fatigue:    f32,
    efficiency: f32,
}

Event_Training_Progress :: struct {
    entity_id:         u32,
    max_stamina_gain:  f32,
    total_max_stamina: f32,
    fatigue:           f32,
    branch:            u8,
    branch_skill:      f32,
    limb_kind:         u8,
    limb_delta:        f32,
}

Auth_Wire_Config :: struct {
    enabled:            bool,
    protocol_version:   u32,
    protocol_hash:      [32]u8,
    auth_channel:       u8,
    id_auth_hello:      u16,
    id_auth_challenge:  u16,
    id_auth_join:       u16,
    id_join_reject:     u16,
    decode_join_reject: #type proc(body: []byte) -> (reason: string, ok: bool), // опционально
}

Translator_Send_Ctx :: struct {
    adapter:   ^Adapter,
    rules:     ^Conversion_Rules,
    send_wire: #type proc(a: ^Adapter, channel: u8, raw_wire: []byte),
}

Protocol_Translator :: struct {
    standard:      Standard_Kind,
    transport:     Transport_Kind,
    user_ctx:      rawptr, // Непрозрачное состояние конкретного транслятора

    init_proto:    #type proc(user_ctx: rawptr, chunk_codec: Chunk_Codec_Hooks, out_channels: []network.Channel_Config) -> (ch_count: int, auth_cfg: Auth_Wire_Config, ok: bool),
    destroy_proto: #type proc(user_ctx: rawptr),
    on_connected:  #type proc(user_ctx: rawptr, nickname: string, tx: Translator_Send_Ctx), // Вызывается, если auth_cfg.enabled == false
    on_recv:       #type proc(user_ctx: rawptr, channel: u8, payload: []byte, rx: Translator_Emit_Ctx) -> (recognized: bool),
    on_send:       #type proc(user_ctx: rawptr, cmd: Client_Cmd, tx: Translator_Send_Ctx),
}

// ============================================================================
// ЕДИНЫЙ ДРАЙВЕР И АДАПТЕР
// ============================================================================

Transport_Driver :: struct {
    kind:           Transport_Kind,
    udp_conn:       network.Client,
    tcp_conn:       network.TCP_Client,
    inbox:          network.Inbox,
    outbox:         network.Outbox,
    channels_cfg:   [network.MAX_CHANNELS]network.Channel_Config,
    auth_cfg:       Auth_Wire_Config,
    crypto_scratch: [dynamic]byte,
    active:         bool,
}

Adapter :: struct {
    phase:                Connection_Phase,
    hint:                 Standard_Hint,
    standard:             Standard_Kind,
    host:                 string,
    port:                 int,
    nickname:             string,
    password:             string,
    has_expected_srv_pub: bool,
    expected_srv_pub:     [32]u8,
    rules_dir:            string,
    detect_started_ms:    i64,

    block_lookup:         ct.Block_Lookup_View,
    rules:                Conversion_Rules,
    events:               [dynamic]Client_Event,
    out_cmds:             [dynamic]Client_Cmd,
    chunk_scratch:        []u16,
    chunk_codec:          Chunk_Codec_Hooks,

    translator:           Protocol_Translator,
    has_translator:       bool,
    drv:                  Transport_Driver,
    auth_hs:              auth.Client_Handshake,
    auth_sess:            auth.Session_Cipher,
}

Cache_Line_U64 :: struct #align(64) {
    val: u64,
}
#assert(size_of(Cache_Line_U64) == 64)

SPSC_Ring :: struct($T: typeid) {
    head:  Cache_Line_U64,
    tail:  Cache_Line_U64,
    cap:   u64,
    mask:  u64,
    slots: []T,
}

IO_Box :: struct {
    adapter:         Adapter,
    host:            string,
    port:            int,

    rx_ctrl:         SPSC_Ring(Client_Event),
    rx_chunks:       SPSC_Ring(Event_Chunk_Data),
    tx_cmds:         SPSC_Ring(Client_Cmd),
    ctrl_batch:      [dynamic]Client_Event,

    pending_idx:     int,
    atomic_phase:    u32,
    atomic_standard: u32,
    stop_flag:       u32,
    worker:          ^thread.Thread,
}