package server_io

import "core:net"
import "core:strings"

net_registry_init :: proc(r: ^Net_Registry, chunk_codec := Chunk_Codec_Hooks{}, palette_path := "") -> bool {
    mem_net_reg_init(r, chunk_codec)

    if _, ok := channel_register(r, {name = "base:unreliable", reliable = false, ordered = false, priority = 2, bandwidth_budget_bps = 512 * 1024}); !ok do return false
    if _, ok := channel_register(r, {name = "base:reliable",   reliable = true,  ordered = false, priority = 1, bandwidth_budget_bps = 128 * 1024}); !ok do return false
    if _, ok := channel_register(r, {name = "base:ordered",    reliable = true,  ordered = true,  priority = 0, bandwidth_budget_bps = 64 * 1024});  !ok do return false
    if _, ok := channel_register(r, {name = "base:world",      reliable = true,  ordered = false, priority = 1, bandwidth_budget_bps = 4 * 1024 * 1024}); !ok do return false

    if data, ok := res_palette_read(palette_path); ok {
        defer res_palette_free(data)
        rest := string(data)
        idx := 0
        for line in strings.split_lines_iterator(&rest) {
            name := strings.trim_space(line)
            if idx == 0 { idx += 1; continue }
            if len(name) > 0 {
                _, _ = mem_packet_alloc(r, name, u16(idx))
            }
            idx += 1
        }
    }

    return register_core_packets(r)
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

orch_read_string_alloc :: proc(b: []byte) -> (string, int, bool) {
    raw, consumed, ok := op_read_u16_len_slice(b)
    if !ok do return "", 0, false
    return mem_clone_bytes_as_string(raw), consumed, true
}

orch_read_slice_dyn_alloc :: proc(b: []byte, $T: typeid) -> ([]T, int, bool) {
    raw, count, consumed, ok := op_read_u32_count_slice(b, size_of(T))
    if !ok do return nil, 0, false
    s, sok := mem_alloc_slice_copy(raw, T, count)
    if !sok do return nil, 0, false
    return s, consumed, true
}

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