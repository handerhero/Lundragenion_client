package server_io

import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"

// ============================================================================
// [Memory :: Physical]
// ============================================================================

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

// Фаза Exit (строго Memory, zero-init safe)
net_registry_exit :: proc(r: ^Net_Registry) {
    mem_net_reg_destroy(r)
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
        if r.pkt_names[hint_id] == name do return Packet_Id(hint_id), true
        return 0, false
    }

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

mem_buf_init_with_id :: proc(buf: ^[dynamic]byte, id: Packet_Id) {
    clear(buf)
    append(buf, u8(id), u8(id >> 8))
}

mem_buf_reserve_tail :: proc(buf: ^[dynamic]byte, extra: int) -> int {
    base_off := len(buf)
    if extra > 0 {
        resize(buf, base_off + extra)
    }
    return base_off
}

mem_buf_truncate :: proc(buf: ^[dynamic]byte, new_len: int) {
    resize(buf, new_len)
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

mem_clone_bytes_as_string :: proc(src: []byte) -> string {
    if len(src) == 0 do return ""
    out := make([]byte, len(src))
    copy(out, src)
    return string(out)
}

mem_free_string :: proc(s: string) {
    delete(s)
}

mem_alloc_slice_copy :: proc(src: []byte, $T: typeid, count: int) -> ([]T, bool) {
    need := count * size_of(T)
    if count < 0 || len(src) < need do return nil, false
    out := make([]T, count)
    if need > 0 do mem.copy(raw_data(out), raw_data(src), need)
    return out, true
}

mem_alloc_chunk_blocks :: proc(count: int) -> []u16 {
    return make([]u16, count)
}

mem_free_chunk_blocks :: proc(blocks: []u16) {
    delete(blocks)
}

// ============================================================================
// [Memory :: Resources]
// ============================================================================

res_palette_read :: proc(path: string) -> ([]byte, bool) {
    if len(path) == 0 || !os.exists(path) do return nil, false
    data, err := os.read_entire_file_from_path(path, context.allocator)
    return data, err == nil
}

res_palette_free :: proc(data: []byte) {
    if data != nil do delete(data)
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