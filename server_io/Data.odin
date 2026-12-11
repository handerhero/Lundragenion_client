package server_io

import "core:net"
import ct "../src/contracts"

PROTOCOL_VERSION :: 000002

MAX_PACKETS         :: 1 << 16
MAX_CHANNELS        :: 32
CHUNK_BLOCK_COUNT   :: ct.CHUNK_BLOCK_COUNT
PACKET_CHUNK_HEADER :: size_of([3]i32)
PACKET_CHUNK_BYTES  :: 1 + PACKET_CHUNK_HEADER + CHUNK_BLOCK_COUNT * size_of(u16)

INVENTORY_HOTBAR_SLOTS :: ct.INVENTORY_HOTBAR_SLOTS
INVENTORY_MAIN_SLOTS   :: ct.INVENTORY_MAIN_SLOTS
INVENTORY_TOTAL_SLOTS  :: ct.INVENTORY_TOTAL_SLOTS

Inventory_Action :: ct.Inventory_Action
Player_Stats     :: ct.Player_Stats
Item_Slot        :: ct.Item_Slot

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

Packet_Join :: struct {
    protocol_version: u32,
    nickname:         string,
    hash_key:         string,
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

Packet_Inventory_Sync :: struct #packed {
    selected_slot: u8,
    slots:         [INVENTORY_TOTAL_SLOTS]Item_Slot,
}

Packet_Inventory_Slot_Update :: struct #packed {
    slot: u16,
    item: Item_Slot,
}

Packet_Select_Slot :: struct #packed {
    slot: u8,
}

Packet_Inventory_Action :: struct #packed {
    action:   Inventory_Action,
    src_slot: u16,
    dst_slot: u16,
    count:    u16,
}

CORE_PACKET_DEFS :: [?]Packet_Def_Meta{
    {1,  "base:join",             .Client_To_Server, "base:reliable",   Packet_Join},
    {2,  "base:spawn",            .Server_To_Client, "base:reliable",   Packet_Spawn},
    {3,  "base:move",             .Both,             "base:unreliable", Packet_Move},
    {4,  "base:chat",             .Both,             "base:reliable",   Packet_Chat},
    {5,  "base:chunk",            .Server_To_Client, "base:world",      Packet_Chunk},
    {6,  "base:chunk_request",    .Client_To_Server, "base:reliable",   Packet_Need_Chunk},
    {7,  "base:view_radius",      .Client_To_Server, "base:reliable",   Packet_Distance_Of_Max_Visibility_Update},
    {8,  "base:join_accept",      .Server_To_Client, "base:reliable",   Packet_Join_Accept},
    {9,  "base:join_reject",      .Server_To_Client, "base:reliable",   Packet_Join_Reject},
    {10, "base:stats_sync",       .Server_To_Client, "base:reliable",   Packet_Stats_Sync},
    {11, "base:inventory_sync",   .Server_To_Client, "base:reliable",   Packet_Inventory_Sync},
    {12, "base:inventory_slot",   .Server_To_Client, "base:reliable",   Packet_Inventory_Slot_Update},
    {13, "base:select_slot",      .Client_To_Server, "base:reliable",   Packet_Select_Slot},
    {14, "base:inventory_action", .Client_To_Server, "base:reliable",   Packet_Inventory_Action},
}

Packet_Payload :: union {
    Packet_Join,
    Packet_Join_Accept,
    Packet_Join_Reject,
    Packet_Spawn,
    Packet_Move,
    Packet_Chat,
    Packet_Chunk,
    Packet_Need_Chunk,
    Packet_Distance_Of_Max_Visibility_Update,
    Packet_Stats_Sync,
    Packet_Inventory_Sync,
    Packet_Inventory_Slot_Update,
    Packet_Select_Slot,
    Packet_Inventory_Action,
}