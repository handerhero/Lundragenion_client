package network

import "core:net"

NET_CORE_VERSION :: 000002

// Константы ядра Linux для сокетов
SOL_SOCKET           :: 1
SO_SNDBUF            :: 7
SO_RCVBUF            :: 8
SIOCOUTQ             :: 0x8911
HIGH_WATERMARK_BYTES :: 256 * 1024

// Транспорт и каналы
MAX_MTU          :: 1200
MAX_CHANNELS     :: 32
QUEUE_CAP        :: 1024
FRAG_BODY_MAX    :: MAX_MTU - size_of(Datagram_Header) - size_of(Fragment_Header)
MAX_FRAGMENTS    :: 64
MAX_MESSAGE_SIZE :: MAX_FRAGMENTS * FRAG_BODY_MAX
TCP_MAX_FRAME    :: 1 << 20

RTO_INITIAL_MS         :: 300
RTO_MIN_MS             :: 100
RTO_MAX_MS             :: 3000
MAX_RETRIES            :: 8
MAX_BACKOFF_SHIFT      :: 4
KEEPALIVE_MS           :: 500
CONNECTION_TIMEOUT_MS  :: 5000
REASSEMBLY_TIMEOUT_MS  :: 4000
SEEN_MSG_ID_TTL_MS     :: 30000
ORDERED_GAP_TIMEOUT_MS :: 3000

// Базовые дефолты (используются только если Net_Config.channels пустой)
DEFAULT_CHANNELS :: [3]Channel_Config{
    {id = 0, reliable = false, ordered = false, priority = 2, bandwidth_budget_bps = 512 * 1024},
    {id = 1, reliable = true,  ordered = false, priority = 1, bandwidth_budget_bps = 128 * 1024},
    {id = 2, reliable = true,  ordered = true,  priority = 0, bandwidth_budget_bps = 64 * 1024},
}

Transport_Params :: struct {
    rto_initial_ms:         i64,
    rto_min_ms:             i64,
    rto_max_ms:             i64,
    max_retries:            u8,
    max_backoff_shift:      u8,
    keepalive_ms:           i64,
    connection_timeout_ms:  i64,
    reassembly_timeout_ms:  i64,
    seen_msg_id_ttl_ms:     i64,
    ordered_gap_timeout_ms: i64,
    kernel_high_watermark:  int,
}

Network_Chaos :: struct {
    enabled:          bool,
    packet_loss_rate: f32,
    simulated_rtt_ms: i64,
}

Packet_Type :: enum u8 {
    Data = 1,
    Ack  = 2,
    Ping = 3,
}

Expiration_Policy :: enum u8 {
    Never,
    Timeout,
    Replace_By_Key,
}

Frame_Status :: enum u8 {
    Incomplete,
    Ok,
    Invalid,
}

Replace_Key :: u64

Datagram_Header :: struct #packed {
    seq:             u32,
    ack_seq:         u32,
    ack_bitfield:    u64,
    packet_type:     Packet_Type,
    subpacket_count: u8,
}

Fragment_Header :: struct #packed {
    msg_id:      u32,
    channel_id:  u8,
    frag_idx:    u16,
    frag_total:  u16,
    payload_len: u16,
    order_seq:   u32,
}

Message :: struct {
    id:          u32,
    channel_id:  u8,
    priority:    u8,
    expire_at:   i64,
    policy:      Expiration_Policy,
    replace_key: Replace_Key,
    payload:     []byte,
    order_seq:   u32,
}

Channel_Config :: struct {
    id:                   u8,
    reliable:             bool,
    ordered:              bool,
    priority:             u8,
    bandwidth_budget_bps: u32,
}

Queue_Entry :: struct {
    msg:      Message,
    is_valid: bool,
}

Channel_Queue :: struct {
    config:            Channel_Config,
    entries:           [QUEUE_CAP]Queue_Entry,
    head:              u32,
    tail:              u32,
    key_to_slot:       map[Replace_Key]u32,
    tokens:            f32,
    last_token_ms:     i64,
    pushed_count:      u64,
    replaced_count:    u64,
    dropped_ttl:       u64,
    dropped_oversized: u64,
    next_order_seq:    u32,
}

Reassembly_Message :: struct {
    msg_id:        u32,
    channel_id:    u8,
    order_seq:     u32,
    total_frags:   u16,
    recvd_frags:   u16,
    recvd_mask:    [MAX_FRAGMENTS]bool,
    payload:       [dynamic]byte,
    real_len:      int,
    first_seen_ms: i64,
}

Sent_Fragment :: struct {
    channel_id: u8,
    msg:        Message,
}

Sent_Packet :: struct {
    seq:           u32,
    sent_at_ms:    i64,
    is_retransmit: bool,
    fragments:     [dynamic]Sent_Fragment,
}

Channel_Recv_State :: struct {
    next_expected_order: u32,
    reorder_buffer:      map[u32]Message,
    gap_started_ms:      i64,
}

Peer_Transport :: struct {
    channels:                 [MAX_CHANNELS]^Channel_Queue,
    next_msg_id:              u32,
    local_seq:                u32,
    remote_seq:               u32,
    recv_ack_mask:            u64,
    reassembly_map:           map[u32]Reassembly_Message,
    send_buf:                 [MAX_MTU]byte,
    send_offset:              int,
    pending_subpkts:          u8,
    chaos:                    Network_Chaos,
    params:                   Transport_Params,
    backpressure_events:      u64,
    sent_history:             map[u32]Sent_Packet,
    pending_reliable:         [dynamic]Sent_Fragment,
    retry_counts:             map[u32]u8,
    srtt_ms:                  f32,
    rttvar_ms:                f32,
    last_recv_ms:             i64,
    last_send_ms:             i64,
    retransmit_count:         u64,
    messages_dropped_retries: u64,
    recv_channel_state:       [MAX_CHANNELS]Channel_Recv_State,
    seen_msg_ids:             map[u32]i64,

    stale_u32_scratch:        [dynamic]u32,
    recv_msg_scratch:         [dynamic]Message,
}

Send_Options :: struct {
    ttl_ms:      i64,
    replace_key: u64,
}

Net_Config :: struct {
    channels:            []Channel_Config,
    transport:           Transport_Params,
    chaos:               Network_Chaos,
    socket_buffer_bytes: i32,
}

Peer_Stats :: struct {
    alive:               bool,
    srtt_ms:             f32,
    rttvar_ms:           f32,
    rto_ms:              i64,
    unacked_packets:     int,
    retransmits:         u64,
    dropped_retries:     u64,
    backpressure_events: u64,
}

Channel_Stats :: struct {
    pushed:            u64,
    replaced:          u64,
    dropped_ttl:       u64,
    dropped_oversized: u64,
}

Network_Event_Type :: enum u8 {
    Client_Connected,
    Client_Disconnected,
    Data_Received,
}

Network_Event :: struct {
    type:     Network_Event_Type,
    endpoint: net.Endpoint,
    channel:  u8,
    payload:  []byte, // Сырые байты (Packet_Id + тело пакета)
}

Client :: struct {
    open:                bool,
    socket:              net.UDP_Socket,
    server:              net.Endpoint,
    peer:                Peer_Transport,
    cfg:                 Net_Config,
    disconnect_reported: bool,
    events:              [dynamic]Network_Event,
    recv_buf:            [MAX_MTU]byte,
}

Server :: struct {
    open:         bool,
    socket:       net.UDP_Socket,
    peers:        map[net.Endpoint]^Peer_Transport,
    cfg:          Net_Config,
    events:       [dynamic]Network_Event,
    recv_buf:     [MAX_MTU]byte,
    dead_scratch: [dynamic]net.Endpoint,
}

TCP_Conn :: struct {
    socket:   net.TCP_Socket,
    endpoint: net.Endpoint,
    inbuf:    [dynamic]byte,
    outbuf:   [dynamic]byte,
    dead:     bool,
}

TCP_Client :: struct {
    open:                bool,
    conn:                ^TCP_Conn,
    events:              [dynamic]Network_Event,
    scratch:             [16 * 1024]byte,
    disconnect_reported: bool,
}

TCP_Server :: struct {
    open:         bool,
    listener:     net.TCP_Socket,
    conns:        map[net.Endpoint]^TCP_Conn,
    events:       [dynamic]Network_Event,
    scratch:      [16 * 1024]byte,
    dead_scratch: [dynamic]net.Endpoint,
}

Inbox :: struct {
    events: [dynamic]Network_Event,
}

Outbox_Target :: enum u8 {
    Peer,
    Endpoint,
    Broadcast,
}

Outgoing :: struct {
    target:   Outbox_Target,
    endpoint: net.Endpoint,
    channel:  u8,
    payload:  []byte,
    opts:     Send_Options,
}

Outbox :: struct {
    items:  [dynamic]Outgoing,
    failed: u64,
}