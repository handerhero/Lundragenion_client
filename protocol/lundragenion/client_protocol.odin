// AUTO-GENERATED STANDALONE PROTOCOL — DO NOT EDIT
package protocol

import "core:mem"
import "core:net"
import "core:os"
import "core:slice"
import "core:strings"

PROTOCOL_HASH :: [32]u8{0x48, 0x9c, 0x4f, 0xbd, 0x2a, 0xc1, 0xf2, 0xe6, 0xef, 0x31, 0x5b, 0x4d, 0xa0, 0x40, 0x29, 0xaa, 0x2e, 0x0a, 0xa9, 0x3a, 0x32, 0x13, 0x66, 0x45, 0x94, 0xc4, 0x70, 0x4f, 0x45, 0xb0, 0x31, 0x93}
PROTOCOL_HASH_HEX :: "489c4fbd2ac1f2e6ef315b4da04029aa2e0aa93a3213664594c4704f45b03193"

// --- CONTRACTS WIRE SUBSET ---
CHUNK_EDGE        :: 32

CHUNK_BLOCK_COUNT :: CHUNK_EDGE * CHUNK_EDGE * CHUNK_EDGE

Inventory_Action :: enum u8 {
    Swap_Or_Merge = 0,
    Split_Half    = 1,
    Drop          = 2,
}

Player_Stats :: struct #packed {
    hp, max_hp:           f32,
    stamina, max_stamina: f32,
    hunger, max_hunger:   f32,
    oxygen, max_oxygen:   f32,
    level:                u16,
    xp:                   u32,
}

Item_Slot :: struct #packed {
    item_id:    u16,
    count:      u16,
    durability: u16,
    meta:       u16,
}

Artifice_Depth :: enum u8 {
    Crude_Form     = 4,  // Ступень I:  4 макро-аспекта
    Tempered_Alloy = 8,  // Ступень II: 8 осей с полярностями
    High_Artifice  = 16, // Ступень III: 16 микро-осей и фазовые резонансы
}

Extended_Kind :: enum u8 {
    None     = 0,
    Chest    = 1,
    Crucible = 2, // Тауматургический тигель
}

Collapse_Outcome :: enum u8 {
    Pure_Collapse  = 0, // Облако уложилось в допуски по всем активным осям
    Flawed_Cast    = 1, // Пробой по 1..N осям (изделие с дефектом/искажением)
    Slag_Breakdown = 2, // Критический распад структуры
}

Block_Interact_Action :: enum u8 {
    Mine_Tick = 0, // Прогресс копания (или мгновенное ломание в креативе)
    Place     = 1, // Установка блока / двери / сундука из активного слота
    Activate  = 2, // ПКМ по двери, люку или сундуку
}

Block_Face :: enum u8 {
    Neg_X = 0,
    Pos_X = 1,
    Neg_Y = 2,
    Pos_Y = 3,
    Neg_Z = 4,
    Pos_Z = 5,
}

Facing_4 :: enum u8 {
    North = 0, // -Z
    East  = 1, // +X
    South = 2, // +Z
    West  = 3, // -X
}

Body_Part_Kind :: enum u8 {
    Head        = 0,
    Torso       = 1,
    Manipulator = 2, // Рука, щупальце, клешня (даёт слот под меч/инструмент)
    Locomotor   = 3, // Нога, копыто, паучья лапа
    Wing        = 4,
    Neural_Node = 5, // Доп. нервный узел (снижает neural_cost)
}

Exercise_Kind :: enum u8 {
    None             = 0,
    Push_Ups         = 1, // Руки, корпус, max_hp
    Squats           = 2, // Ноги, max_stamina
    Burpees          = 3, // Взрывная выносливость
    Shadow_Sparring  = 4, // Координация воли (Anima.will) для мульти-оружия
    Aether_Breathing = 5, // Эфирный исток (Anima.aether) и снятие усталости
}

Ext_Kind :: enum u8 {
    Hotbar           = 0,
    Main             = 1,
    Body             = 2,
    Artifact         = 3,
    Backpack_Equip   = 4,
    Backpack_Storage = 5,
    Craft_Input      = 6,
    Container        = 7,
    Custom           = 8,
}

// --- WIRE DATA ---
PROTOCOL_VERSION :: 000005

MAX_PACKETS         :: 1 << 16
MAX_CHANNELS        :: 32
PACKET_CHUNK_HEADER :: size_of([4]i32)
PACKET_CHUNK_BYTES  :: 1 + PACKET_CHUNK_HEADER + CHUNK_BLOCK_COUNT * size_of(u16)

Position :: [4]i64

Packet_Id  :: distinct u16
Channel_Id :: distinct u8

Packet_Direction :: enum u8 {
    Both,
    Client_To_Server,
    Server_To_Client,
}

Packet_Origin :: enum u8 {
    From_Client,
    From_Server,
}

Channel_Spec :: struct {
    id:                   Channel_Id,
    name:                 string,
    reliable:             bool,
    ordered:              bool,
    priority:             u8,
    bandwidth_budget_bps: u32,
}

Chunk_Codec_Hooks :: struct {
    max_encoded_bytes: int,
    alloc_scratch:     #type proc() -> rawptr,
    free_scratch:      #type proc(scratch: rawptr),
    encode_blocks:     #type proc(blocks: []u16, dst: []u8, scratch: rawptr) -> (written: int, ok: bool),
    decode_blocks:     #type proc(src: []u8, dst: []u16) -> bool,
}

Codec_Context :: struct {
    chunk_codec:   Chunk_Codec_Hooks,
    chunk_scratch: rawptr,
}

Packet_Reply_Fn :: #type proc(ctx: rawptr, endpoint: net.Endpoint, channel: u8, raw_wire: []byte)
Packet_Handler  :: #type proc(
mod_state: rawptr,
endpoint:  net.Endpoint,
packet_id: Packet_Id,
body:      []byte,
reply_ctx: rawptr,
reply_fn:  Packet_Reply_Fn,
)

Packet_Spec :: struct {
    id:        Packet_Id,
    name:      string,
    direction: Packet_Direction,
    channel:   Channel_Id,
    handler:   Packet_Handler,
    mod_state: rawptr,
}

Packet_Def_Meta :: struct {
    id_hint:   u16,
    name:      string,
    direction: Packet_Direction,
    channel:   string,
    type:      typeid,
}

Net_Registry :: struct {
    ch_names:    [dynamic]string,
    ch_by_name:  map[string]Channel_Id,
    ch_specs:    [dynamic]Channel_Spec,

    pkt_names:   [dynamic]string,
    pkt_by_name: map[string]Packet_Id,
    pkt_specs:   [dynamic]Packet_Spec,

    chunk_codec: Chunk_Codec_Hooks,
    codec_ctx:   Codec_Context,
}

// ============================================================================
// WIRE-ПРИМИТИВЫ (#packed) ДЛЯ ВЛОЖЕНИЯ В ПАКЕТЫ
// ============================================================================

Wire_Coord_4D :: struct #packed {
    x, y, z, w: i64,
}

Wire_Compass :: struct #packed {
    radius:        f32,
    angle_deg:     f32,
    blur_half_deg: f32,
}

Wire_Block_Delta :: struct #packed {
    coord:     Wire_Coord_4D,
    new_block: u16,
}

Wire_Blueprint_Ingredient :: struct #packed {
    item_id: u16,
    count:   u16,
}

Wire_Materia :: struct #packed {
    mass:         f32,
    density:      f32,
    rigidity:     f32,
    elasticity:   f32,
    form_factor:  f32,
    mana_conduct: f32,
}

Wire_Body_Part :: struct #packed {
    kind:        Body_Part_Kind,
    equip_hands: u8,
    vital:       f32,
    manip:       f32,
    loco:        f32,
    perc:        f32,
    neural_cost: f32,
    materia:     Wire_Materia,
}

Wire_Soma :: struct #packed {
    mass:          f32,
    volume:        f32,
    avg_rigidity:  f32,
    avg_mana_cond: f32,
    vital_sum:     f32,
    manip_sum:     f32,
    loco_sum:      f32,
    perc_sum:      f32,
    neural_cost:   f32,
    hands:         u8,
}

Wire_Anima :: struct #packed {
    will:       f32,
    aether:     f32,
    proj_range: f32,
    stability:  f32,
    adapt:      f32,
}

Chest_Action_Kind :: enum u8 {
    Transfer   = 0,
    Split_Half = 1,
    Close      = 2,
}

Soul_Action_Kind :: enum u8 {
    Possess_Attempt  = 0, // Вселиться в target_entity
    Release_Host     = 1, // Выйти из тела в астральную форму
    Telekinesis_Bind = 2, // Захватить объект Материи (target_entity)
    Telekinesis_Cast = 3, // Импульс/вектор на захваченную Материю
    Astral_Spell     = 4, // Бестелесная/волевая магия в точку target_pos
    Graft_Body_Part  = 5, // Пришить/заменить часть тела из слота инвентаря (param_slot)
}

// ============================================================================
// 1..14: БАЗОВЫЕ ПАКЕТЫ ЯДРА
// ============================================================================

Packet_Auth_Hello :: struct #packed {
    protocol_version: u32,
    protocol_hash:    [32]u8,
    client_eph_pub:   [32]u8,
    client_nonce:     [16]u8,
}

Packet_Join_Accept :: struct #packed {
    entity_id:       u32,
    min_chunk_y:     i32,
    max_chunk_y:     i32,
    sea_level:       i32,
    gravity:         f64,
    terminal_vel:    f64,
    ground_friction: f64,
    air_control:     f64,
    air_horiz_drag:  f64,
    jump_speed:      f64,
    walk_speed:      f64,
    run_speed:       f64,
    eye_height:      f64,
}

Packet_Join_Reject :: struct {
    reason: string,
}

Packet_Spawn :: struct #packed {
    entity_id:   u32,
    entity_type: u8,
    pos:         Position,
}

Packet_Move :: struct #packed {
    entity_id: u32,
    pos:       Position,
}

Packet_Chat :: struct {
    message: string,
}

Packet_Chunk :: struct {
    coord:  [3]i32,
    blocks: []u16 `net:"len=CHUNK_BLOCK_COUNT"`,
}

Packet_Need_Chunk :: struct #packed {
    x, y, z:   i32,
    dead_time: u64,
}

Packet_Distance_Of_Max_Visibility_Update :: struct #packed {
    new_radius: u16,
}

Packet_Stats_Sync :: struct #packed {
    entity_id: u32,
    stats:     Player_Stats,
}

Wire_Inventory_Ext :: struct #packed {
    id:          u32,
    kind:        Ext_Kind,
    flags:       u32,
    priority:    i16,
    slot_offset: u32,
    slot_count:  u16,
    slot_cap:    u16,
}

Packet_Inventory_Sync :: struct {
    selected_ext:   u32,
    selected_local: u16,
    extensions:     []Wire_Inventory_Ext,
    slots:          []Item_Slot,
}

Packet_Inventory_Slot_Update :: struct #packed {
    slot: u16,
    item: Item_Slot,
}

Packet_Select_Slot :: struct #packed {
    ext_id:     u32, // 0 = первый .Hotbar
    local_slot: u16,
}

Packet_Inventory_Action :: struct #packed {
    action:   Inventory_Action,
    src_slot: u16,
    dst_slot: u16,
    count:    u16,
}

// ============================================================================
// 15..17: 4D-КУБОСФЕРА И ДЕСПАВН
// ============================================================================

Packet_Chunk_4D :: struct {
    coord:  [4]i32,
    blocks: []u16 `net:"len=CHUNK_BLOCK_COUNT"`,
}

Packet_Need_Chunk_4D :: struct #packed {
    x, y, z, w: i32,
    dead_time:  u64,
}

Packet_Client_Frame_4D :: struct #packed {
    face:     u8,
    rot90:    u8,
    w_sheet:  i32,
    origin_x: i64,
    origin_z: i64,
}

Packet_Despawn :: struct #packed {
    entity_id: u32,
    reason:    u8, // 0 = вышел из радиуса, 1 = разрушен/уничтожен
}

// ============================================================================
// 18..21: СИНХРОНИЗАЦИЯ КАТАЛОГОВ (ПРЕДМЕТЫ, МАТЕРИАЛЫ, СХЕМЫ)
// ============================================================================

Packet_Item_Def_Sync :: struct #packed {
    id:                   u16,
    max_stack:            u16,
    slot_tags:            u32, // bit_set[Item_Slot_Tag; u32]
    material_id:          u32,
    place_block:          u16,
    dig_power:            f32,
    dig_tier:             u8,
    backpack_slots:       u16,
    artifact_slots_bonus: u16,
    base_phenomena:       [24]f32,
}

Packet_Item_Def_Name :: struct {
    id:   u16,
    name: string,
}

Packet_Material_Def_Sync :: struct {
    id:   u32,
    name: string,
    raw:  [16]f32,
}

Packet_Blueprint_Def_Sync :: struct {
    id:             u16,
    min_depth:      Artifice_Depth,
    result_item_id: u16,
    result_count:   u16,
    name:           string,
    ingredients:    []Wire_Blueprint_Ingredient,
}

Packet_Catalog_Sync_Done :: struct #packed {
    total_items:      u32,
    total_materials:  u32,
    total_blueprints: u32,
}

// ============================================================================
// 22..25: ТАУМАТУРГИЧЕСКИЙ КРАФТ, УНИКАЛЬНЫЕ ЭКЗЕМПЛЯРЫ И СТАТИСТИКА
// ============================================================================

Packet_Artifice_Synthesize :: struct #packed {
    depth:          Artifice_Depth,
    preview_only:   bool, // true = только просмотр шансов/компасов; false = реальная плавка
    target_item_id: u16,  // Какое шасси/форму куём (0 = авто по доминанте)
}

Packet_Artifice_Report :: struct #packed {
    is_preview:        bool,
    outcome:           Collapse_Outcome,
    breached_axes:     u16,
    clean_probability: f32,
    result_slot:       Item_Slot,
    collapsed_haar:    [16]f32,
    axis_sigmas:       [16]f32,
    compasses:         [4]Wire_Compass,
    phenomena:         [24]f32,
}

Packet_Crafted_Instance_Sync :: struct #packed {
    instance_id:    u16, // Индекс, на который ссылается Item_Slot.meta
    base_item_id:   u16,
    depth:          Artifice_Depth,
    outcome:        Collapse_Outcome,
    max_durability: u16,
    dig_power_mult: f32,
    phenomena:      [24]f32,
}

Packet_Character_Sheet_Sync :: struct #packed {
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
    // Счётчики активности
    crafts_total:            u32,
    crafts_pure:             u32,
    blocks_mined:            u64,
    blocks_placed:           u64,
}

// ============================================================================
// 26..32: КОПАНИЕ, СТРОИТЕЛЬСТВО, АКТИВНЫЕ БЛОКИ (ДВЕРИ/ЛЮКИ) И СУНДУКИ
// ============================================================================

Packet_Block_Action :: struct #packed {
    action:     Block_Interact_Action,
    coord:      Wire_Coord_4D,
    face:       Block_Face,
    yaw_facing: Facing_4,
    dt:         f32,
}

Packet_Block_Mining_Progress :: struct #packed {
    entity_id: u32,
    coord:     Wire_Coord_4D,
    progress:  f32,
    active:    bool,
}

Packet_Block_Delta :: struct #packed {
    coord:     Wire_Coord_4D,
    new_block: u16,
}

Packet_Block_Batch_Delta :: struct {
    deltas: []Wire_Block_Delta, // Атомарно для 2-блочных дверей и парных сундуков
}

Packet_Chest_Open :: struct {
    coord:      Wire_Coord_4D,
    kind:       Extended_Kind,
    is_paired:  bool,
    slots:      []Item_Slot, // 27 слотов для одиночного, 54 для двойного
}

Packet_Chest_Slot_Update :: struct #packed {
    coord:      Wire_Coord_4D,
    chest_slot: u16,
    item:       Item_Slot,
}

Packet_Chest_Action :: struct #packed {
    coord:       Wire_Coord_4D,
    action:      Chest_Action_Kind,
    chest_slot:  u16,
    player_slot: u16,
    to_player:   bool,
    count:       u16,
}

// ============================================================================
// 33..39: ТРИ СВЕРХТИПА ECS (МАТЕРИЯ, ТЕЛО ИЗ ЧАСТЕЙ, НЕПРОСТРАНСТВЕННАЯ ДУША)
// ============================================================================

Packet_Entity_Materia_Sync :: struct #packed {
    entity_id:  u32,
    kind_mask:  u32, // Entity_Kind_Mask (Spatial / Materia / Body)
    materia:    Wire_Materia,
}

Packet_Entity_Morphology_Sync :: struct {
    entity_id: u32,
    soul_id:   u32, // INVALID_SOUL = пустая оболочка/труп
    soma:      Wire_Soma,
    parts:     []Wire_Body_Part,
}

Packet_Soul_State_Sync :: struct #packed {
    soul_id:        u32,
    anima:          Wire_Anima,
    host_entity:    u32, // INVALID_ENTITY = бестелесный ИИ / астральный дух
    is_native_host: bool,
    linked_materia: [4]u32,
    linked_count:   u8,
    mana:           f32,
    max_mana:       f32,
}

Packet_Soul_Action :: struct #packed {
    action:        Soul_Action_Kind,
    target_entity: u32,
    target_pos:    Position, // Для телекинеза / астрального каста
    impulse_vec:   [3]f32,   // Направление броска Материи
    param_slot:    u16,      // Слот инвентаря (для Graft_Body_Part или заклинания)
}

Packet_Body_Hit_Event :: struct #packed {
    target_entity: u32,
    attacker_id:   u32,
    part_index:    u8,
    ricochet:      bool,
    part_severed:  bool,
    damage:        f32,
    penetration:   f32,
}

Packet_Vessel_State_Sync :: struct #packed {
    entity_id:      u32,
    max_payload_kg: f32,
    cargo_mass_kg:  f32,
    submersion:     f32, // >= 1.0 -> лодка тонет
    floats:         bool,
}

// ============================================================================
// 40..42 ПАКЕТЫ ФИЗИЧЕСКИХ УПРАЖНЕНИЙ
// ============================================================================

Packet_Exercise_Command :: struct #packed {
    kind:  Exercise_Kind,
    start: bool, // true = начать упражнение, false = остановить
}

Packet_Exercise_State :: struct #packed {
    entity_id:  u32,
    kind:       Exercise_Kind,
    active:     bool,
    fatigue:    f32, // [0..1]
    efficiency: f32, // [0.1..1.0] текущий КПД тренировки
}

Packet_Training_Progress :: struct #packed {
    entity_id:         u32,
    max_stamina_gain:  f32,
    total_max_stamina: f32,
    fatigue:           f32,
    branch:            u8,             // Какая ветка навыков выросла
    branch_skill:      f32,
    limb_kind:         Body_Part_Kind, // Какая группа частей тела укрепилась
    limb_delta:        f32,
}


// ============================================================================
// 44..46: АУТЕНТИФИКАЦИЯ И ХЭНДШЕЙК (X25519 + Ed25519 + ChaCha20-Poly1305)
// ============================================================================


Packet_Auth_Challenge :: struct #packed {
    server_eph_pub: [32]u8,
    server_nonce:   [32]u8,
    server_pub:     [32]u8,
    server_sig:     [64]u8,
}

Packet_Auth_Join :: struct #packed {
    sealed_auth: [137]u8,
}

// ============================================================================
// РЕЕСТР ПАКЕТОВ ЯДРА
// ============================================================================

CORE_PACKET_DEFS :: [?]Packet_Def_Meta{
// База (1..14)
    {1, "base:auth_hello",     .Client_To_Server, "base:reliable", Packet_Auth_Hello},
    {2,  "base:spawn",                 .Server_To_Client, "base:reliable",   Packet_Spawn},
    {3,  "base:move",                  .Both,             "base:unreliable", Packet_Move},
    {4,  "base:chat",                  .Both,             "base:reliable",   Packet_Chat},
    {5,  "base:chunk",                 .Server_To_Client, "base:world",      Packet_Chunk},
    {6,  "base:chunk_request",         .Client_To_Server, "base:reliable",   Packet_Need_Chunk},
    {7,  "base:view_radius",           .Client_To_Server, "base:reliable",   Packet_Distance_Of_Max_Visibility_Update},
    {8,  "base:join_accept",           .Server_To_Client, "base:reliable",   Packet_Join_Accept},
    {9,  "base:join_reject",           .Server_To_Client, "base:reliable",   Packet_Join_Reject},
    {10, "base:stats_sync",            .Server_To_Client, "base:reliable",   Packet_Stats_Sync},
    {11, "base:inventory_sync",        .Server_To_Client, "base:reliable",   Packet_Inventory_Sync},
    {12, "base:inventory_slot",        .Server_To_Client, "base:reliable",   Packet_Inventory_Slot_Update},
    {13, "base:select_slot",           .Client_To_Server, "base:reliable",   Packet_Select_Slot},
    {14, "base:inventory_action",      .Client_To_Server, "base:reliable",   Packet_Inventory_Action},

    // 4D-мир и жизненный цикл (15..18)
    {15, "base:chunk_4d",              .Server_To_Client, "base:world",      Packet_Chunk_4D},
    {16, "base:chunk_request_4d",      .Client_To_Server, "base:reliable",   Packet_Need_Chunk_4D},
    {17, "base:client_frame_4d",       .Server_To_Client, "base:ordered",    Packet_Client_Frame_4D},
    {18, "base:despawn",               .Server_To_Client, "base:reliable",   Packet_Despawn},

    // Синхронизация каталогов (19..23)
    {19, "base:item_def_sync",         .Server_To_Client, "base:reliable",   Packet_Item_Def_Sync},
    {20, "base:item_def_name",         .Server_To_Client, "base:reliable",   Packet_Item_Def_Name},
    {21, "base:material_def_sync",     .Server_To_Client, "base:reliable",   Packet_Material_Def_Sync},
    {22, "base:blueprint_def_sync",    .Server_To_Client, "base:reliable",   Packet_Blueprint_Def_Sync},
    {23, "base:catalog_sync_done",     .Server_To_Client, "base:reliable",   Packet_Catalog_Sync_Done},

    // Крафт и таблица статистики (24..27)
    {24, "base:artifice_synthesize",   .Client_To_Server, "base:reliable",   Packet_Artifice_Synthesize},
    {25, "base:artifice_report",       .Server_To_Client, "base:ordered",    Packet_Artifice_Report},
    {26, "base:crafted_instance_sync", .Server_To_Client, "base:reliable",   Packet_Crafted_Instance_Sync},
    {27, "base:character_sheet_sync",  .Server_To_Client, "base:reliable",   Packet_Character_Sheet_Sync},

    // Копание, строительство, двери/люки и сундуки (28..34)
    {28, "base:block_action",          .Client_To_Server, "base:reliable",   Packet_Block_Action},
    {29, "base:block_mining_progress", .Server_To_Client, "base:unreliable", Packet_Block_Mining_Progress},
    {30, "base:block_delta",           .Server_To_Client, "base:ordered",    Packet_Block_Delta},
    {31, "base:block_batch_delta",     .Server_To_Client, "base:ordered",    Packet_Block_Batch_Delta},
    {32, "base:chest_open",            .Server_To_Client, "base:ordered",    Packet_Chest_Open},
    {33, "base:chest_slot",            .Server_To_Client, "base:ordered",    Packet_Chest_Slot_Update},
    {34, "base:chest_action",          .Client_To_Server, "base:reliable",   Packet_Chest_Action},

    // Материя, Тело из частей и непространственная Душа (35..40)
    {35, "base:entity_materia_sync",   .Server_To_Client, "base:reliable",   Packet_Entity_Materia_Sync},
    {36, "base:entity_morphology_sync",.Server_To_Client, "base:reliable",   Packet_Entity_Morphology_Sync},
    {37, "base:soul_state_sync",       .Server_To_Client, "base:reliable",   Packet_Soul_State_Sync},
    {38, "base:soul_action",           .Client_To_Server, "base:reliable",   Packet_Soul_Action},
    {39, "base:body_hit_event",        .Server_To_Client, "base:reliable",   Packet_Body_Hit_Event},
    {40, "base:vessel_state_sync",     .Server_To_Client, "base:unreliable", Packet_Vessel_State_Sync},

    {41, "base:exercise_command",  .Client_To_Server, "base:reliable",   Packet_Exercise_Command},
    {42, "base:exercise_state",    .Server_To_Client, "base:reliable",   Packet_Exercise_State},
    {43, "base:training_progress", .Server_To_Client, "base:unreliable", Packet_Training_Progress},

    {44, "base:auth_challenge", .Server_To_Client, "base:reliable", Packet_Auth_Challenge},
    {45, "base:auth_join",      .Client_To_Server, "base:reliable", Packet_Auth_Join},
}

Core_Packet_Ids :: struct {
    spawn, move, chat, chunk, chunk_request, view_radius:       Packet_Id,
    join_accept, join_reject, stats_sync, inventory_sync:       Packet_Id,
    inventory_slot, select_slot, inventory_action:              Packet_Id,
    chunk_4d, chunk_request_4d, client_frame_4d, despawn:       Packet_Id,
    item_def_sync, item_def_name, material_def_sync:            Packet_Id,
    blueprint_def_sync, catalog_sync_done:                      Packet_Id,
    artifice_synthesize, artifice_report:                       Packet_Id,
    crafted_instance_sync, character_sheet_sync:                Packet_Id,
    block_action, block_mining_progress:                        Packet_Id,
    block_delta, block_batch_delta:                             Packet_Id,
    chest_open, chest_slot, chest_action:                       Packet_Id,
    entity_materia_sync, entity_morphology_sync:                Packet_Id,
    soul_state_sync, soul_action, body_hit_event:               Packet_Id,
    vessel_state_sync:                                          Packet_Id,
    exercise_command, exercise_state, training_progress:        Packet_Id,
    auth_hello, auth_challenge, auth_join:                      Packet_Id,
}


// --- WIRE MEMORY ---
// [Memory :: Physical]
mem_net_reg_init :: proc(r: ^Net_Registry, codec: Chunk_Codec_Hooks = {}) {
    mem_net_reg_destroy(r)
    r.chunk_codec = codec
    r.codec_ctx.chunk_codec = codec
    if codec.alloc_scratch != nil {
        r.codec_ctx.chunk_scratch = codec.alloc_scratch()
    }
    // ID 0 для пакетов зарезервирован как Invalid
    append(&r.pkt_names, strings.clone("base:none"))
    append(&r.pkt_specs, Packet_Spec{id = 0, name = r.pkt_names[0]})
    r.pkt_by_name[r.pkt_names[0]] = 0
}

mem_net_reg_destroy :: proc(r: ^Net_Registry) {
    if r == nil do return
    if r.codec_ctx.chunk_scratch != nil && r.chunk_codec.free_scratch != nil {
        r.chunk_codec.free_scratch(r.codec_ctx.chunk_scratch)
    }
    for n in r.ch_names do delete(n)
    delete(r.ch_names)
    delete(r.ch_by_name)
    delete(r.ch_specs)

    for n in r.pkt_names do delete(n)
    delete(r.pkt_names)
    delete(r.pkt_by_name)
    delete(r.pkt_specs)
    r^ = {}
}

mem_channel_alloc :: proc(r: ^Net_Registry, spec: Channel_Spec) -> (Channel_Id, bool) {
    if existing, ok := r.ch_by_name[spec.name]; ok do return existing, true
    if len(r.ch_names) >= MAX_CHANNELS do return 0, false

    cid := Channel_Id(len(r.ch_names))
    owned := strings.clone(spec.name)
    s := spec
    s.id = cid
    s.name = owned
    append(&r.ch_names, owned)
    append(&r.ch_specs, s)
    r.ch_by_name[owned] = cid
    return cid, true
}

mem_packet_alloc :: proc(r: ^Net_Registry, name: string, hint_id: u16 = 0) -> (Packet_Id, bool) {
    if existing, ok := r.pkt_by_name[name]; ok do return existing, true
    if len(r.pkt_names) >= MAX_PACKETS do return 0, false

    if hint_id > 0 && int(hint_id) < len(r.pkt_names) {
    // Слот уже занят именем из палитры или ядра
        if r.pkt_names[hint_id] == name do return Packet_Id(hint_id), true
        return 0, false
    }

    // Если передан hint_id больше текущего размера — заполняем дыры заглушками или идём последовательно
    for hint_id > 0 && len(r.pkt_names) < int(hint_id) {
        pad := strings.clone("")
        append(&r.pkt_names, pad)
        append(&r.pkt_specs, Packet_Spec{})
    }

    pid := Packet_Id(len(r.pkt_names))
    owned := strings.clone(name)
    append(&r.pkt_names, owned)
    append(&r.pkt_specs, Packet_Spec{id = pid, name = owned})
    r.pkt_by_name[owned] = pid
    return pid, true
}

// Буферные хелперы для Gen_Codecs.odin
mem_buf_init_with_id :: proc(buf: ^[dynamic]byte, id: Packet_Id) {
    clear(buf)
    append(buf, u8(id), u8(id >> 8))
}

mem_append_struct :: proc(buf: ^[dynamic]byte, data: $T) {
    d := data
    append(buf, ..slice.from_ptr((^byte)(&d), size_of(T)))
}

mem_append_string :: proc(buf: ^[dynamic]byte, str: string) -> bool {
    if len(str) > 0xFFFF do return false
    mem_append_struct(buf, u16(len(str)))
    append(buf, ..transmute([]byte)str)
    return true
}

mem_append_slice_dyn :: proc(buf: ^[dynamic]byte, s: []$T) {
    mem_append_struct(buf, u32(len(s)))
    if len(s) > 0 do append(buf, ..slice.to_bytes(s))
}

mem_append_bytes :: proc(buf: ^[dynamic]byte, raw: []byte) {
    if len(raw) > 0 do append(buf, ..raw)
}

mem_read_string_alloc :: proc(b: []byte) -> (string, bool) {
    n_u16, ok := op_read_struct(b, u16)
    if !ok do return "", false
    n := int(n_u16)
    if len(b) < size_of(u16) + n do return "", false
    out := make([]byte, n)
    if n > 0 do copy(out, b[size_of(u16) : size_of(u16) + n])
    return string(out), true
}

mem_read_slice_fixed_alloc :: proc(b: []byte, $T: typeid, count: int) -> ([]T, bool) {
    need := count * size_of(T)
    if len(b) < need do return nil, false
    out := make([]T, count)
    if need > 0 do mem.copy(raw_data(out), &b[0], need)
    return out, true
}

mem_read_slice_dyn_alloc :: proc(b: []byte, $T: typeid) -> ([]T, int, bool) {
    count_u32, ok := op_read_struct(b, u32)
    if !ok do return nil, 0, false
    count := int(count_u32)
    need := count * size_of(T)
    if count < 0 || len(b) - size_of(u32) < need do return nil, 0, false
    out := make([]T, count)
    if need > 0 do mem.copy(raw_data(out), &b[size_of(u32)], need)
    return out, size_of(u32) + need, true
}

// [Memory :: Resources]
res_palette_read :: proc(path: string) -> ([]byte, bool) {
    if len(path) == 0 || !os.exists(path) do return nil, false
    data, err := os.read_entire_file_from_path(path, context.allocator)
    return data, err == nil
}

res_palette_write :: proc(path: string, names: []string) -> bool {
    if len(path) == 0 do return true
    sb: strings.Builder
    strings.builder_init(&sb)
    defer strings.builder_destroy(&sb)
    for n in names {
        strings.write_string(&sb, n)
        strings.write_byte(&sb, '\n')
    }
    return os.write_entire_file(path, transmute([]byte)strings.to_string(sb)) == nil
}
// --- WIRE OPERATIONS ---
op_read_packet_id :: #force_inline proc "contextless" (raw: []byte) -> (id: Packet_Id, body: []byte, ok: bool) {
    if len(raw) < 2 do return 0, nil, false
    id = Packet_Id(u16(raw[0]) | (u16(raw[1]) << 8))
    return id, raw[2:], true
}

op_read_struct :: #force_inline proc "contextless" (b: []byte, $T: typeid) -> (val: T, ok: bool) {
    if len(b) < size_of(T) do return {}, false
    mem.copy(&val, raw_data(b), size_of(T))
    return val, true
}

op_packet_lookup :: #force_inline proc "contextless" (r: ^Net_Registry, name: string) -> (Packet_Id, bool) {
    if r == nil do return 0, false
    return r.pkt_by_name[name]
}

op_channel_lookup :: #force_inline proc "contextless" (r: ^Net_Registry, name: string) -> (Channel_Id, bool) {
    if r == nil do return 0, false
    return r.ch_by_name[name]
}

op_packet_allowed :: #force_inline proc "contextless" (r: ^Net_Registry, id: Packet_Id, origin: Packet_Origin) -> bool {
    if r == nil || int(id) == 0 || int(id) >= len(r.pkt_specs) do return false
    switch r.pkt_specs[id].direction {
    case .Both:             return true
    case .Client_To_Server: return origin == .From_Client
    case .Server_To_Client: return origin == .From_Server
    }
    return false
}

op_packet_channel :: #force_inline proc "contextless" (r: ^Net_Registry, id: Packet_Id) -> u8 {
    if r == nil || int(id) >= len(r.pkt_specs) do return 0
    return u8(r.pkt_specs[id].channel)
}

op_resolve_core_packet_ids :: proc(r: ^Net_Registry, ids: ^Core_Packet_Ids) -> bool {
    Entry :: struct { name: string, dst: ^Packet_Id }
    table := [?]Entry{
        {"base:auth_hello",        &ids.auth_hello},
        {"base:spawn",                  &ids.spawn},
        {"base:move",                   &ids.move},
        {"base:chat",                   &ids.chat},
        {"base:chunk",                  &ids.chunk},
        {"base:chunk_request",          &ids.chunk_request},
        {"base:view_radius",            &ids.view_radius},
        {"base:join_accept",            &ids.join_accept},
        {"base:join_reject",            &ids.join_reject},
        {"base:stats_sync",             &ids.stats_sync},
        {"base:inventory_sync",         &ids.inventory_sync},
        {"base:inventory_slot",         &ids.inventory_slot},
        {"base:select_slot",            &ids.select_slot},
        {"base:inventory_action",       &ids.inventory_action},
        {"base:chunk_4d",               &ids.chunk_4d},
        {"base:chunk_request_4d",       &ids.chunk_request_4d},
        {"base:client_frame_4d",        &ids.client_frame_4d},
        {"base:despawn",                &ids.despawn},
        {"base:item_def_sync",          &ids.item_def_sync},
        {"base:item_def_name",          &ids.item_def_name},
        {"base:material_def_sync",      &ids.material_def_sync},
        {"base:blueprint_def_sync",     &ids.blueprint_def_sync},
        {"base:catalog_sync_done",      &ids.catalog_sync_done},
        {"base:artifice_synthesize",    &ids.artifice_synthesize},
        {"base:artifice_report",        &ids.artifice_report},
        {"base:crafted_instance_sync",  &ids.crafted_instance_sync},
        {"base:character_sheet_sync",   &ids.character_sheet_sync},
        {"base:block_action",           &ids.block_action},
        {"base:block_mining_progress",  &ids.block_mining_progress},
        {"base:block_delta",            &ids.block_delta},
        {"base:block_batch_delta",      &ids.block_batch_delta},
        {"base:chest_open",             &ids.chest_open},
        {"base:chest_slot",             &ids.chest_slot},
        {"base:chest_action",           &ids.chest_action},
        {"base:entity_materia_sync",    &ids.entity_materia_sync},
        {"base:entity_morphology_sync", &ids.entity_morphology_sync},
        {"base:soul_state_sync",        &ids.soul_state_sync},
        {"base:soul_action",            &ids.soul_action},
        {"base:body_hit_event",         &ids.body_hit_event},
        {"base:vessel_state_sync",      &ids.vessel_state_sync},
        {"base:exercise_command",       &ids.exercise_command},
        {"base:exercise_state",         &ids.exercise_state},
        {"base:training_progress",      &ids.training_progress},
        {"base:auth_challenge", &ids.auth_challenge},
        {"base:auth_join",      &ids.auth_join},
    }
    for e in table {
        pid, ok := op_packet_lookup(r, e.name)
        if !ok do return false
        e.dst^ = pid
    }
    return true
}


// --- WIRE ORCHESTRATION ---
net_registry_init :: proc(r: ^Net_Registry, chunk_codec := Chunk_Codec_Hooks{}, palette_path := "") -> bool {
    mem_net_reg_init(r, chunk_codec)

    // 1. Детерминированные каналы ядра (0..3)
    if _, ok := channel_register(r, {name = "base:unreliable", reliable = false, ordered = false, priority = 2, bandwidth_budget_bps = 512 * 1024}); !ok do return false
    if _, ok := channel_register(r, {name = "base:reliable",   reliable = true,  ordered = false, priority = 1, bandwidth_budget_bps = 128 * 1024}); !ok do return false
    if _, ok := channel_register(r, {name = "base:ordered",    reliable = true,  ordered = true,  priority = 0, bandwidth_budget_bps = 64 * 1024});  !ok do return false
    if _, ok := channel_register(r, {name = "base:world",      reliable = true,  ordered = false, priority = 1, bandwidth_budget_bps = 4 * 1024 * 1024}); !ok do return false

    // 2. Опциональная палитра пакетов (фиксирует ID модовых пакетов между перезапусками)
    if data, ok := res_palette_read(palette_path); ok {
        defer delete(data)
        rest := string(data)
        idx := 0
        for line in strings.split_lines_iterator(&rest) {
            name := strings.trim_space(line)
            if idx == 0 { idx += 1; continue } // base:none
            if len(name) > 0 {
                _, _ = mem_packet_alloc(r, name, u16(idx))
            }
            idx += 1
        }
    }

    // 3. Базовые пакеты из Gen_Codecs.odin
    return register_core_packets(r)
}

net_registry_exit :: proc(r: ^Net_Registry) {
    mem_net_reg_destroy(r)
}

net_registry_save_palette :: proc(r: ^Net_Registry, palette_path: string) -> bool {
    if r == nil do return false
    return res_palette_write(palette_path, r.pkt_names[:])
}

channel_register :: proc(r: ^Net_Registry, spec: Channel_Spec) -> (Channel_Id, bool) {
    return mem_channel_alloc(r, spec)
}

packet_register :: proc(
r: ^Net_Registry,
name: string,
dir: Packet_Direction,
channel_name: string,
hint_id: u16 = 0,
handler: Packet_Handler = nil,
mod_state: rawptr = nil,
) -> (Packet_Id, bool) {
    ch_id, ch_ok := op_channel_lookup(r, channel_name)
    if !ch_ok do return 0, false

    pid, ok := mem_packet_alloc(r, name, hint_id)
    if !ok do return 0, false

    spec := &r.pkt_specs[pid]
    spec.direction = dir
    spec.channel   = ch_id
    if handler != nil {
        spec.handler   = handler
        spec.mod_state = mod_state
    }
    return pid, true
}

packet_set_handler :: proc(r: ^Net_Registry, pid: Packet_Id, handler: Packet_Handler, mod_state: rawptr = nil) -> bool {
    if r == nil || int(pid) == 0 || int(pid) >= len(r.pkt_specs) do return false
    r.pkt_specs[pid].handler   = handler
    r.pkt_specs[pid].mod_state = mod_state
    return true
}

// Универсальная упаковка любого пакета (ядра или мода) в проводной []byte
packet_pack :: proc(
r: ^Net_Registry,
scratch_buf: ^[dynamic]byte,
pid: Packet_Id,
pkt: $T,
encode_fn: proc(buf: ^[dynamic]byte, p: T, ctx: ^Codec_Context) -> bool,
) -> (wire: []byte, channel: u8, ok: bool) {
    if r == nil || int(pid) == 0 || int(pid) >= len(r.pkt_specs) do return nil, 0, false
    mem_buf_init_with_id(scratch_buf, pid)
    if !encode_fn(scratch_buf, pkt, &r.codec_ctx) do return nil, 0, false
    return scratch_buf^[:], u8(r.pkt_specs[pid].channel), true
}

// Маршрутизация входящего пакета в зарегистрированный обработчик (для модов и ядра)
packet_dispatch :: proc(
r: ^Net_Registry,
endpoint: net.Endpoint,
raw_wire: []byte,
origin: Packet_Origin,
reply_ctx: rawptr = nil,
reply_fn: Packet_Reply_Fn = nil,
) -> (handled: bool) {
    pid, body, ok := op_read_packet_id(raw_wire)
    if !ok || !op_packet_allowed(r, pid, origin) do return false
    spec := &r.pkt_specs[pid]
    if spec.handler == nil do return false
    spec.handler(spec.mod_state, endpoint, pid, body, reply_ctx, reply_fn)
    return true
}
// --- WIRE CODECS ---
register_core_packets :: proc(r: ^Net_Registry) -> bool {
    if _, ok := packet_register(r, "base:auth_hello", .Client_To_Server, "base:reliable", 1); !ok do return false
    if _, ok := packet_register(r, "base:spawn", .Server_To_Client, "base:reliable", 2); !ok do return false
    if _, ok := packet_register(r, "base:move", .Both, "base:unreliable", 3); !ok do return false
    if _, ok := packet_register(r, "base:chat", .Both, "base:reliable", 4); !ok do return false
    if _, ok := packet_register(r, "base:chunk", .Server_To_Client, "base:world", 5); !ok do return false
    if _, ok := packet_register(r, "base:chunk_request", .Client_To_Server, "base:reliable", 6); !ok do return false
    if _, ok := packet_register(r, "base:view_radius", .Client_To_Server, "base:reliable", 7); !ok do return false
    if _, ok := packet_register(r, "base:join_accept", .Server_To_Client, "base:reliable", 8); !ok do return false
    if _, ok := packet_register(r, "base:join_reject", .Server_To_Client, "base:reliable", 9); !ok do return false
    if _, ok := packet_register(r, "base:stats_sync", .Server_To_Client, "base:reliable", 10); !ok do return false
    if _, ok := packet_register(r, "base:inventory_sync", .Server_To_Client, "base:reliable", 11); !ok do return false
    if _, ok := packet_register(r, "base:inventory_slot", .Server_To_Client, "base:reliable", 12); !ok do return false
    if _, ok := packet_register(r, "base:select_slot", .Client_To_Server, "base:reliable", 13); !ok do return false
    if _, ok := packet_register(r, "base:inventory_action", .Client_To_Server, "base:reliable", 14); !ok do return false
    if _, ok := packet_register(r, "base:chunk_4d", .Server_To_Client, "base:world", 15); !ok do return false
    if _, ok := packet_register(r, "base:chunk_request_4d", .Client_To_Server, "base:reliable", 16); !ok do return false
    if _, ok := packet_register(r, "base:client_frame_4d", .Server_To_Client, "base:ordered", 17); !ok do return false
    if _, ok := packet_register(r, "base:despawn", .Server_To_Client, "base:reliable", 18); !ok do return false
    if _, ok := packet_register(r, "base:item_def_sync", .Server_To_Client, "base:reliable", 19); !ok do return false
    if _, ok := packet_register(r, "base:item_def_name", .Server_To_Client, "base:reliable", 20); !ok do return false
    if _, ok := packet_register(r, "base:material_def_sync", .Server_To_Client, "base:reliable", 21); !ok do return false
    if _, ok := packet_register(r, "base:blueprint_def_sync", .Server_To_Client, "base:reliable", 22); !ok do return false
    if _, ok := packet_register(r, "base:catalog_sync_done", .Server_To_Client, "base:reliable", 23); !ok do return false
    if _, ok := packet_register(r, "base:artifice_synthesize", .Client_To_Server, "base:reliable", 24); !ok do return false
    if _, ok := packet_register(r, "base:artifice_report", .Server_To_Client, "base:ordered", 25); !ok do return false
    if _, ok := packet_register(r, "base:crafted_instance_sync", .Server_To_Client, "base:reliable", 26); !ok do return false
    if _, ok := packet_register(r, "base:character_sheet_sync", .Server_To_Client, "base:reliable", 27); !ok do return false
    if _, ok := packet_register(r, "base:block_action", .Client_To_Server, "base:reliable", 28); !ok do return false
    if _, ok := packet_register(r, "base:block_mining_progress", .Server_To_Client, "base:unreliable", 29); !ok do return false
    if _, ok := packet_register(r, "base:block_delta", .Server_To_Client, "base:ordered", 30); !ok do return false
    if _, ok := packet_register(r, "base:block_batch_delta", .Server_To_Client, "base:ordered", 31); !ok do return false
    if _, ok := packet_register(r, "base:chest_open", .Server_To_Client, "base:ordered", 32); !ok do return false
    if _, ok := packet_register(r, "base:chest_slot", .Server_To_Client, "base:ordered", 33); !ok do return false
    if _, ok := packet_register(r, "base:chest_action", .Client_To_Server, "base:reliable", 34); !ok do return false
    if _, ok := packet_register(r, "base:entity_materia_sync", .Server_To_Client, "base:reliable", 35); !ok do return false
    if _, ok := packet_register(r, "base:entity_morphology_sync", .Server_To_Client, "base:reliable", 36); !ok do return false
    if _, ok := packet_register(r, "base:soul_state_sync", .Server_To_Client, "base:reliable", 37); !ok do return false
    if _, ok := packet_register(r, "base:soul_action", .Client_To_Server, "base:reliable", 38); !ok do return false
    if _, ok := packet_register(r, "base:body_hit_event", .Server_To_Client, "base:reliable", 39); !ok do return false
    if _, ok := packet_register(r, "base:vessel_state_sync", .Server_To_Client, "base:unreliable", 40); !ok do return false
    if _, ok := packet_register(r, "base:exercise_command", .Client_To_Server, "base:reliable", 41); !ok do return false
    if _, ok := packet_register(r, "base:exercise_state", .Server_To_Client, "base:reliable", 42); !ok do return false
    if _, ok := packet_register(r, "base:training_progress", .Server_To_Client, "base:unreliable", 43); !ok do return false
    if _, ok := packet_register(r, "base:auth_challenge", .Server_To_Client, "base:reliable", 44); !ok do return false
    if _, ok := packet_register(r, "base:auth_join", .Client_To_Server, "base:reliable", 45); !ok do return false
    return true
}

encode_Packet_Auth_Hello :: proc(buf: ^[dynamic]byte, pkt: Packet_Auth_Hello, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Auth_Hello :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Auth_Hello, bool) {
    return op_read_struct(data, Packet_Auth_Hello)
}

encode_Packet_Spawn :: proc(buf: ^[dynamic]byte, pkt: Packet_Spawn, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Spawn :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Spawn, bool) {
    return op_read_struct(data, Packet_Spawn)
}

encode_Packet_Move :: proc(buf: ^[dynamic]byte, pkt: Packet_Move, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Move :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Move, bool) {
    return op_read_struct(data, Packet_Move)
}

encode_Packet_Chat :: proc(buf: ^[dynamic]byte, pkt: Packet_Chat, ctx: ^Codec_Context = nil) -> bool {
    if !mem_append_string(buf, pkt.message) do return false
    return true
}

decode_Packet_Chat :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Chat, bool) {
    off := 0
    v_message, ok_message := mem_read_string_alloc(data[off:])
    if !ok_message {
        return {}, false
    }
    off += size_of(u16) + len(v_message)
    return Packet_Chat{
        message = v_message,
    }, true
}

destroy_Packet_Chat :: proc(pkt: ^Packet_Chat) {
    delete(pkt.message)
}

encode_Packet_Chunk :: proc(buf: ^[dynamic]byte, pkt: Packet_Chunk, ctx: ^Codec_Context = nil) -> bool {
    if len(pkt.blocks) != CHUNK_BLOCK_COUNT do return false
    mem_append_struct(buf, pkt.coord)
    if ctx != nil && ctx.chunk_codec.encode_blocks != nil {
        base_off := len(buf)
        resize(buf, base_off + ctx.chunk_codec.max_encoded_bytes)
        written, ok := ctx.chunk_codec.encode_blocks(pkt.blocks, buf[base_off:], ctx.chunk_scratch)
        if !ok do return false
        resize(buf, base_off + written)
        return true
    }
    mem_append_bytes(buf, slice.to_bytes(pkt.blocks))
    return true
}

decode_Packet_Chunk :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Chunk, bool) {
    v_coord, ok_coord := op_read_struct(data, [3]i32)
    if !ok_coord do return {}, false
    payload := data[size_of([3]i32):]
    if len(payload) == CHUNK_BLOCK_COUNT * size_of(u16) {
        blocks, ok := mem_read_slice_fixed_alloc(payload, u16, CHUNK_BLOCK_COUNT)
        return Packet_Chunk{coord = v_coord, blocks = blocks}, ok
    }
    if ctx == nil || ctx.chunk_codec.decode_blocks == nil do return {}, false
    blocks := make([]u16, CHUNK_BLOCK_COUNT)
    if !ctx.chunk_codec.decode_blocks(payload, blocks) { delete(blocks); return {}, false }
    return Packet_Chunk{coord = v_coord, blocks = blocks}, true
}

destroy_Packet_Chunk :: proc(pkt: ^Packet_Chunk) {
    delete(pkt.blocks)
}

encode_Packet_Need_Chunk :: proc(buf: ^[dynamic]byte, pkt: Packet_Need_Chunk, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Need_Chunk :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Need_Chunk, bool) {
    return op_read_struct(data, Packet_Need_Chunk)
}

encode_Packet_Distance_Of_Max_Visibility_Update :: proc(buf: ^[dynamic]byte, pkt: Packet_Distance_Of_Max_Visibility_Update, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Distance_Of_Max_Visibility_Update :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Distance_Of_Max_Visibility_Update, bool) {
    return op_read_struct(data, Packet_Distance_Of_Max_Visibility_Update)
}

encode_Packet_Join_Accept :: proc(buf: ^[dynamic]byte, pkt: Packet_Join_Accept, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Join_Accept :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Join_Accept, bool) {
    return op_read_struct(data, Packet_Join_Accept)
}

encode_Packet_Join_Reject :: proc(buf: ^[dynamic]byte, pkt: Packet_Join_Reject, ctx: ^Codec_Context = nil) -> bool {
    if !mem_append_string(buf, pkt.reason) do return false
    return true
}

decode_Packet_Join_Reject :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Join_Reject, bool) {
    off := 0
    v_reason, ok_reason := mem_read_string_alloc(data[off:])
    if !ok_reason {
        return {}, false
    }
    off += size_of(u16) + len(v_reason)
    return Packet_Join_Reject{
        reason = v_reason,
    }, true
}

destroy_Packet_Join_Reject :: proc(pkt: ^Packet_Join_Reject) {
    delete(pkt.reason)
}

encode_Packet_Stats_Sync :: proc(buf: ^[dynamic]byte, pkt: Packet_Stats_Sync, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Stats_Sync :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Stats_Sync, bool) {
    return op_read_struct(data, Packet_Stats_Sync)
}

encode_Packet_Inventory_Sync :: proc(buf: ^[dynamic]byte, pkt: Packet_Inventory_Sync, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt.selected_ext)
    mem_append_struct(buf, pkt.selected_local)
    mem_append_slice_dyn(buf, pkt.extensions)
    mem_append_slice_dyn(buf, pkt.slots)
    return true
}

decode_Packet_Inventory_Sync :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Inventory_Sync, bool) {
    off := 0
    v_selected_ext, ok_selected_ext := op_read_struct(data[off:], u32)
    if !ok_selected_ext {
        return {}, false
    }
    off += size_of(u32)
    v_selected_local, ok_selected_local := op_read_struct(data[off:], u16)
    if !ok_selected_local {
        return {}, false
    }
    off += size_of(u16)
    v_extensions, step_extensions, ok_extensions := mem_read_slice_dyn_alloc(data[off:], Wire_Inventory_Ext)
    if !ok_extensions {
        return {}, false
    }
    off += step_extensions
    v_slots, step_slots, ok_slots := mem_read_slice_dyn_alloc(data[off:], Item_Slot)
    if !ok_slots {
        delete(v_extensions)
        return {}, false
    }
    off += step_slots
    return Packet_Inventory_Sync{
        selected_ext = v_selected_ext,
        selected_local = v_selected_local,
        extensions = v_extensions,
        slots = v_slots,
    }, true
}

destroy_Packet_Inventory_Sync :: proc(pkt: ^Packet_Inventory_Sync) {
    delete(pkt.extensions)
    delete(pkt.slots)
}

encode_Packet_Inventory_Slot_Update :: proc(buf: ^[dynamic]byte, pkt: Packet_Inventory_Slot_Update, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Inventory_Slot_Update :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Inventory_Slot_Update, bool) {
    return op_read_struct(data, Packet_Inventory_Slot_Update)
}

encode_Packet_Select_Slot :: proc(buf: ^[dynamic]byte, pkt: Packet_Select_Slot, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Select_Slot :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Select_Slot, bool) {
    return op_read_struct(data, Packet_Select_Slot)
}

encode_Packet_Inventory_Action :: proc(buf: ^[dynamic]byte, pkt: Packet_Inventory_Action, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Inventory_Action :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Inventory_Action, bool) {
    return op_read_struct(data, Packet_Inventory_Action)
}

encode_Packet_Chunk_4D :: proc(buf: ^[dynamic]byte, pkt: Packet_Chunk_4D, ctx: ^Codec_Context = nil) -> bool {
    if len(pkt.blocks) != CHUNK_BLOCK_COUNT do return false
    mem_append_struct(buf, pkt.coord)
    if ctx != nil && ctx.chunk_codec.encode_blocks != nil {
        base_off := len(buf)
        resize(buf, base_off + ctx.chunk_codec.max_encoded_bytes)
        written, ok := ctx.chunk_codec.encode_blocks(pkt.blocks, buf[base_off:], ctx.chunk_scratch)
        if !ok do return false
        resize(buf, base_off + written)
        return true
    }
    mem_append_bytes(buf, slice.to_bytes(pkt.blocks))
    return true
}

decode_Packet_Chunk_4D :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Chunk_4D, bool) {
    v_coord, ok_coord := op_read_struct(data, [4]i32)
    if !ok_coord do return {}, false
    payload := data[size_of([4]i32):]
    if len(payload) == CHUNK_BLOCK_COUNT * size_of(u16) {
        blocks, ok := mem_read_slice_fixed_alloc(payload, u16, CHUNK_BLOCK_COUNT)
        return Packet_Chunk_4D{coord = v_coord, blocks = blocks}, ok
    }
    if ctx == nil || ctx.chunk_codec.decode_blocks == nil do return {}, false
    blocks := make([]u16, CHUNK_BLOCK_COUNT)
    if !ctx.chunk_codec.decode_blocks(payload, blocks) { delete(blocks); return {}, false }
    return Packet_Chunk_4D{coord = v_coord, blocks = blocks}, true
}

destroy_Packet_Chunk_4D :: proc(pkt: ^Packet_Chunk_4D) {
    delete(pkt.blocks)
}

encode_Packet_Need_Chunk_4D :: proc(buf: ^[dynamic]byte, pkt: Packet_Need_Chunk_4D, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Need_Chunk_4D :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Need_Chunk_4D, bool) {
    return op_read_struct(data, Packet_Need_Chunk_4D)
}

encode_Packet_Client_Frame_4D :: proc(buf: ^[dynamic]byte, pkt: Packet_Client_Frame_4D, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Client_Frame_4D :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Client_Frame_4D, bool) {
    return op_read_struct(data, Packet_Client_Frame_4D)
}

encode_Packet_Despawn :: proc(buf: ^[dynamic]byte, pkt: Packet_Despawn, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Despawn :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Despawn, bool) {
    return op_read_struct(data, Packet_Despawn)
}

encode_Packet_Item_Def_Sync :: proc(buf: ^[dynamic]byte, pkt: Packet_Item_Def_Sync, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Item_Def_Sync :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Item_Def_Sync, bool) {
    return op_read_struct(data, Packet_Item_Def_Sync)
}

encode_Packet_Item_Def_Name :: proc(buf: ^[dynamic]byte, pkt: Packet_Item_Def_Name, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt.id)
    if !mem_append_string(buf, pkt.name) do return false
    return true
}

decode_Packet_Item_Def_Name :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Item_Def_Name, bool) {
    off := 0
    v_id, ok_id := op_read_struct(data[off:], u16)
    if !ok_id {
        return {}, false
    }
    off += size_of(u16)
    v_name, ok_name := mem_read_string_alloc(data[off:])
    if !ok_name {
        return {}, false
    }
    off += size_of(u16) + len(v_name)
    return Packet_Item_Def_Name{
        id = v_id,
        name = v_name,
    }, true
}

destroy_Packet_Item_Def_Name :: proc(pkt: ^Packet_Item_Def_Name) {
    delete(pkt.name)
}

encode_Packet_Material_Def_Sync :: proc(buf: ^[dynamic]byte, pkt: Packet_Material_Def_Sync, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt.id)
    if !mem_append_string(buf, pkt.name) do return false
    mem_append_struct(buf, pkt.raw)
    return true
}

decode_Packet_Material_Def_Sync :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Material_Def_Sync, bool) {
    off := 0
    v_id, ok_id := op_read_struct(data[off:], u32)
    if !ok_id {
        return {}, false
    }
    off += size_of(u32)
    v_name, ok_name := mem_read_string_alloc(data[off:])
    if !ok_name {
        return {}, false
    }
    off += size_of(u16) + len(v_name)
    v_raw, ok_raw := op_read_struct(data[off:], [16]f32)
    if !ok_raw {
        delete(v_name)
        return {}, false
    }
    off += size_of([16]f32)
    return Packet_Material_Def_Sync{
        id = v_id,
        name = v_name,
        raw = v_raw,
    }, true
}

destroy_Packet_Material_Def_Sync :: proc(pkt: ^Packet_Material_Def_Sync) {
    delete(pkt.name)
}

encode_Packet_Blueprint_Def_Sync :: proc(buf: ^[dynamic]byte, pkt: Packet_Blueprint_Def_Sync, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt.id)
    mem_append_struct(buf, pkt.min_depth)
    mem_append_struct(buf, pkt.result_item_id)
    mem_append_struct(buf, pkt.result_count)
    if !mem_append_string(buf, pkt.name) do return false
    mem_append_slice_dyn(buf, pkt.ingredients)
    return true
}

decode_Packet_Blueprint_Def_Sync :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Blueprint_Def_Sync, bool) {
    off := 0
    v_id, ok_id := op_read_struct(data[off:], u16)
    if !ok_id {
        return {}, false
    }
    off += size_of(u16)
    v_min_depth, ok_min_depth := op_read_struct(data[off:], Artifice_Depth)
    if !ok_min_depth {
        return {}, false
    }
    off += size_of(Artifice_Depth)
    v_result_item_id, ok_result_item_id := op_read_struct(data[off:], u16)
    if !ok_result_item_id {
        return {}, false
    }
    off += size_of(u16)
    v_result_count, ok_result_count := op_read_struct(data[off:], u16)
    if !ok_result_count {
        return {}, false
    }
    off += size_of(u16)
    v_name, ok_name := mem_read_string_alloc(data[off:])
    if !ok_name {
        return {}, false
    }
    off += size_of(u16) + len(v_name)
    v_ingredients, step_ingredients, ok_ingredients := mem_read_slice_dyn_alloc(data[off:], Wire_Blueprint_Ingredient)
    if !ok_ingredients {
        delete(v_name)
        return {}, false
    }
    off += step_ingredients
    return Packet_Blueprint_Def_Sync{
        id = v_id,
        min_depth = v_min_depth,
        result_item_id = v_result_item_id,
        result_count = v_result_count,
        name = v_name,
        ingredients = v_ingredients,
    }, true
}

destroy_Packet_Blueprint_Def_Sync :: proc(pkt: ^Packet_Blueprint_Def_Sync) {
    delete(pkt.name)
    delete(pkt.ingredients)
}

encode_Packet_Catalog_Sync_Done :: proc(buf: ^[dynamic]byte, pkt: Packet_Catalog_Sync_Done, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Catalog_Sync_Done :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Catalog_Sync_Done, bool) {
    return op_read_struct(data, Packet_Catalog_Sync_Done)
}

encode_Packet_Artifice_Synthesize :: proc(buf: ^[dynamic]byte, pkt: Packet_Artifice_Synthesize, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Artifice_Synthesize :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Artifice_Synthesize, bool) {
    return op_read_struct(data, Packet_Artifice_Synthesize)
}

encode_Packet_Artifice_Report :: proc(buf: ^[dynamic]byte, pkt: Packet_Artifice_Report, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Artifice_Report :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Artifice_Report, bool) {
    return op_read_struct(data, Packet_Artifice_Report)
}

encode_Packet_Crafted_Instance_Sync :: proc(buf: ^[dynamic]byte, pkt: Packet_Crafted_Instance_Sync, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Crafted_Instance_Sync :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Crafted_Instance_Sync, bool) {
    return op_read_struct(data, Packet_Crafted_Instance_Sync)
}

encode_Packet_Character_Sheet_Sync :: proc(buf: ^[dynamic]byte, pkt: Packet_Character_Sheet_Sync, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Character_Sheet_Sync :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Character_Sheet_Sync, bool) {
    return op_read_struct(data, Packet_Character_Sheet_Sync)
}

encode_Packet_Block_Action :: proc(buf: ^[dynamic]byte, pkt: Packet_Block_Action, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Block_Action :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Block_Action, bool) {
    return op_read_struct(data, Packet_Block_Action)
}

encode_Packet_Block_Mining_Progress :: proc(buf: ^[dynamic]byte, pkt: Packet_Block_Mining_Progress, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Block_Mining_Progress :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Block_Mining_Progress, bool) {
    return op_read_struct(data, Packet_Block_Mining_Progress)
}

encode_Packet_Block_Delta :: proc(buf: ^[dynamic]byte, pkt: Packet_Block_Delta, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Block_Delta :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Block_Delta, bool) {
    return op_read_struct(data, Packet_Block_Delta)
}

encode_Packet_Block_Batch_Delta :: proc(buf: ^[dynamic]byte, pkt: Packet_Block_Batch_Delta, ctx: ^Codec_Context = nil) -> bool {
    mem_append_slice_dyn(buf, pkt.deltas)
    return true
}

decode_Packet_Block_Batch_Delta :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Block_Batch_Delta, bool) {
    off := 0
    v_deltas, step_deltas, ok_deltas := mem_read_slice_dyn_alloc(data[off:], Wire_Block_Delta)
    if !ok_deltas {
        return {}, false
    }
    off += step_deltas
    return Packet_Block_Batch_Delta{
        deltas = v_deltas,
    }, true
}

destroy_Packet_Block_Batch_Delta :: proc(pkt: ^Packet_Block_Batch_Delta) {
    delete(pkt.deltas)
}

encode_Packet_Chest_Open :: proc(buf: ^[dynamic]byte, pkt: Packet_Chest_Open, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt.coord)
    mem_append_struct(buf, pkt.kind)
    mem_append_struct(buf, pkt.is_paired)
    mem_append_slice_dyn(buf, pkt.slots)
    return true
}

decode_Packet_Chest_Open :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Chest_Open, bool) {
    off := 0
    v_coord, ok_coord := op_read_struct(data[off:], Wire_Coord_4D)
    if !ok_coord {
        return {}, false
    }
    off += size_of(Wire_Coord_4D)
    v_kind, ok_kind := op_read_struct(data[off:], Extended_Kind)
    if !ok_kind {
        return {}, false
    }
    off += size_of(Extended_Kind)
    v_is_paired, ok_is_paired := op_read_struct(data[off:], bool)
    if !ok_is_paired {
        return {}, false
    }
    off += size_of(bool)
    v_slots, step_slots, ok_slots := mem_read_slice_dyn_alloc(data[off:], Item_Slot)
    if !ok_slots {
        return {}, false
    }
    off += step_slots
    return Packet_Chest_Open{
        coord = v_coord,
        kind = v_kind,
        is_paired = v_is_paired,
        slots = v_slots,
    }, true
}

destroy_Packet_Chest_Open :: proc(pkt: ^Packet_Chest_Open) {
    delete(pkt.slots)
}

encode_Packet_Chest_Slot_Update :: proc(buf: ^[dynamic]byte, pkt: Packet_Chest_Slot_Update, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Chest_Slot_Update :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Chest_Slot_Update, bool) {
    return op_read_struct(data, Packet_Chest_Slot_Update)
}

encode_Packet_Chest_Action :: proc(buf: ^[dynamic]byte, pkt: Packet_Chest_Action, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Chest_Action :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Chest_Action, bool) {
    return op_read_struct(data, Packet_Chest_Action)
}

encode_Packet_Entity_Materia_Sync :: proc(buf: ^[dynamic]byte, pkt: Packet_Entity_Materia_Sync, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Entity_Materia_Sync :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Entity_Materia_Sync, bool) {
    return op_read_struct(data, Packet_Entity_Materia_Sync)
}

encode_Packet_Entity_Morphology_Sync :: proc(buf: ^[dynamic]byte, pkt: Packet_Entity_Morphology_Sync, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt.entity_id)
    mem_append_struct(buf, pkt.soul_id)
    mem_append_struct(buf, pkt.soma)
    mem_append_slice_dyn(buf, pkt.parts)
    return true
}

decode_Packet_Entity_Morphology_Sync :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Entity_Morphology_Sync, bool) {
    off := 0
    v_entity_id, ok_entity_id := op_read_struct(data[off:], u32)
    if !ok_entity_id {
        return {}, false
    }
    off += size_of(u32)
    v_soul_id, ok_soul_id := op_read_struct(data[off:], u32)
    if !ok_soul_id {
        return {}, false
    }
    off += size_of(u32)
    v_soma, ok_soma := op_read_struct(data[off:], Wire_Soma)
    if !ok_soma {
        return {}, false
    }
    off += size_of(Wire_Soma)
    v_parts, step_parts, ok_parts := mem_read_slice_dyn_alloc(data[off:], Wire_Body_Part)
    if !ok_parts {
        return {}, false
    }
    off += step_parts
    return Packet_Entity_Morphology_Sync{
        entity_id = v_entity_id,
        soul_id = v_soul_id,
        soma = v_soma,
        parts = v_parts,
    }, true
}

destroy_Packet_Entity_Morphology_Sync :: proc(pkt: ^Packet_Entity_Morphology_Sync) {
    delete(pkt.parts)
}

encode_Packet_Soul_State_Sync :: proc(buf: ^[dynamic]byte, pkt: Packet_Soul_State_Sync, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Soul_State_Sync :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Soul_State_Sync, bool) {
    return op_read_struct(data, Packet_Soul_State_Sync)
}

encode_Packet_Soul_Action :: proc(buf: ^[dynamic]byte, pkt: Packet_Soul_Action, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Soul_Action :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Soul_Action, bool) {
    return op_read_struct(data, Packet_Soul_Action)
}

encode_Packet_Body_Hit_Event :: proc(buf: ^[dynamic]byte, pkt: Packet_Body_Hit_Event, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Body_Hit_Event :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Body_Hit_Event, bool) {
    return op_read_struct(data, Packet_Body_Hit_Event)
}

encode_Packet_Vessel_State_Sync :: proc(buf: ^[dynamic]byte, pkt: Packet_Vessel_State_Sync, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Vessel_State_Sync :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Vessel_State_Sync, bool) {
    return op_read_struct(data, Packet_Vessel_State_Sync)
}

encode_Packet_Exercise_Command :: proc(buf: ^[dynamic]byte, pkt: Packet_Exercise_Command, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Exercise_Command :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Exercise_Command, bool) {
    return op_read_struct(data, Packet_Exercise_Command)
}

encode_Packet_Exercise_State :: proc(buf: ^[dynamic]byte, pkt: Packet_Exercise_State, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Exercise_State :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Exercise_State, bool) {
    return op_read_struct(data, Packet_Exercise_State)
}

encode_Packet_Training_Progress :: proc(buf: ^[dynamic]byte, pkt: Packet_Training_Progress, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Training_Progress :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Training_Progress, bool) {
    return op_read_struct(data, Packet_Training_Progress)
}

encode_Packet_Auth_Challenge :: proc(buf: ^[dynamic]byte, pkt: Packet_Auth_Challenge, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Auth_Challenge :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Auth_Challenge, bool) {
    return op_read_struct(data, Packet_Auth_Challenge)
}

encode_Packet_Auth_Join :: proc(buf: ^[dynamic]byte, pkt: Packet_Auth_Join, ctx: ^Codec_Context = nil) -> bool {
    mem_append_struct(buf, pkt)
    return true
}

decode_Packet_Auth_Join :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (Packet_Auth_Join, bool) {
    return op_read_struct(data, Packet_Auth_Join)
}



protocol_compatible :: proc "contextless" (remote_version: u32, remote_hash: [32]u8) -> bool {
    if remote_version != PROTOCOL_VERSION do return false
    expected := PROTOCOL_HASH
    for i in 0 ..< 32 {
        if remote_hash[i] != expected[i] do return false
    }
    return true
}

