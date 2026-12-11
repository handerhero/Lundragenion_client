package net_adapter

import "core:thread"
import ct "../contracts"
import "../../network"
import "../../server_io"

DEFAULT_PROTOCOLS_DIR   :: "resources/protocols"
DETECT_PROBE_TIMEOUT_MS :: i64(2000)
QUANTS_PER_BLOCK        : f64 : 1 << 40

INVENTORY_TOTAL_SLOTS :: 36

IO_CTRL_RING_CAP  :: 1024
IO_CHUNK_RING_CAP :: 512
IO_CMD_RING_CAP   :: 1024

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

Event_Inventory_Sync :: struct {
    selected_slot: u8,
    slots:         [INVENTORY_TOTAL_SLOTS]Item_Slot_Data,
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

// --- Единый контракт для клиента (блоки приведены к f64 и чанкам 32^3 Мортон) ---

Event_Session_Ready :: struct {
    standard: Standard_Kind,
    world:    World_Rules,
    physics:  Physics_Rules,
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
    Event_Join_Accepted,
    Event_Entity_Spawn,
    Event_Entity_Move,
    Event_Chunk_Data,
    Event_Chat,
    Event_Stats_Sync,
    Event_Inventory_Sync,
    Event_Inventory_Slot,
    Event_Disconnected,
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

Cmd_Select_Slot :: struct {
    slot: u8,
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

Client_Cmd :: union {
    Cmd_Player_Move,
    Cmd_Request_Chunk,
    Cmd_Chat,
    Cmd_Select_Slot,
    Cmd_Inventory_Action,
    Cmd_View_Distance,
}

// --- Состояние драйверов, адаптера и SPSC IO_Box ---

Lundragenion_Driver :: struct {
    conn:         network.Client,
    inbox:        network.Inbox,
    outbox:       network.Outbox,
    reg:          server_io.Net_Registry,
    channels_cfg: [server_io.MAX_CHANNELS]network.Channel_Config,
    tx_scratch:   [dynamic]byte,
    active:       bool,
}

Minecraft_Driver :: struct {
    tcp:    network.TCP_Client,
    active: bool,
}

Adapter :: struct {
    phase:             Connection_Phase,
    hint:              Standard_Hint,
    standard:          Standard_Kind,
    host:              string,
    port:              int,
    nickname:          string,
    rules_dir:         string,
    detect_started_ms: i64,

    block_lookup:      ct.Block_Lookup_View, // read-only view из Contracts (не владеет)
    rules:             Conversion_Rules,
    events:            [dynamic]Client_Event,
    out_cmds:          [dynamic]Client_Cmd,
    chunk_scratch:     []u16,
    chunk_codec:  server_io.Chunk_Codec_Hooks,

    drv_l1:            Lundragenion_Driver,
    drv_mc:            Minecraft_Driver,
}

Cache_Line_U64 :: struct #align(64) {
    val: u64,
}
#assert(size_of(Cache_Line_U64) == 64)

SPSC_Ring :: struct($T: typeid) {
    head:  Cache_Line_U64, // пишет только consumer
    tail:  Cache_Line_U64, // пишет только producer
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