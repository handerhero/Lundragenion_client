package server_io

import "core:mem"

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

op_read_u16_len_slice :: #force_inline proc "contextless" (b: []byte) -> (body: []byte, total_consumed: int, ok: bool) {
    n_u16, head_ok := op_read_struct(b, u16)
    if !head_ok do return nil, 0, false
    n := int(n_u16)
    end := size_of(u16) + n
    if len(b) < end do return nil, 0, false
    return b[size_of(u16):end], end, true
}

op_read_u32_count_slice :: #force_inline proc "contextless" (b: []byte, elem_size: int) -> (body: []byte, count: int, total_consumed: int, ok: bool) {
    c_u32, head_ok := op_read_struct(b, u32)
    if !head_ok do return nil, 0, 0, false
    count = int(c_u32)
    need := count * elem_size
    if count < 0 || len(b) - size_of(u32) < need do return nil, 0, 0, false
    end := size_of(u32) + need
    return b[size_of(u32):end], count, end, true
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

op_payload_allowed :: #force_inline proc "contextless" (payload: Packet_Payload, origin: Packet_Origin) -> bool {
    switch _ in payload {
    case Packet_Move, Packet_Chat:
        return true
    case Packet_Join, Packet_Need_Chunk, Packet_Distance_Of_Max_Visibility_Update, Packet_Select_Slot, Packet_Inventory_Action:
        return origin == .From_Client
    case Packet_Spawn, Packet_Chunk, Packet_Join_Accept, Packet_Join_Reject, Packet_Stats_Sync, Packet_Inventory_Sync, Packet_Inventory_Slot_Update:
        return origin == .From_Server
    }
    return false
}

packet_allowed :: op_payload_allowed

op_packet_channel :: #force_inline proc "contextless" (r: ^Net_Registry, id: Packet_Id) -> u8 {
    if r == nil || int(id) >= len(r.pkt_specs) do return 0
    return u8(r.pkt_specs[id].channel)
}