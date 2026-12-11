package net_adapter

import "core:encoding/json"
import "core:math"
import "core:sync"
import "../../network"

import ct "../contracts"
import "../../server_io"

op_build_network_channels :: proc "contextless" (specs: []server_io.Channel_Spec, out: []network.Channel_Config) -> int {
    n := min(len(specs), len(out))
    for i in 0 ..< n {
        s := specs[i]
        out[i] = network.Channel_Config{
            id                   = u8(s.id),
            reliable             = s.reliable,
            ordered              = s.ordered,
            priority             = s.priority,
            bandwidth_budget_bps = s.bandwidth_budget_bps,
        }
    }
    return n
}

op_standard_filename :: proc "contextless" (std: Standard_Kind) -> string {
    switch std {
    case .Lundragenion_V1: return "lundragenion_v1"
    case .Minecraft:       return "minecraft"
    case .Unknown:         return ""
    }
    return ""
}

op_format_rule_path_into :: proc "contextless" (buf: []u8, rules_dir, filename: string) -> (string, bool) {
    ext := ".json"
    need := len(rules_dir) + 1 + len(filename) + len(ext)
    if need > len(buf) do return "", false
    off := 0
    for i in 0 ..< len(rules_dir) { buf[off] = rules_dir[i]; off += 1 }
    buf[off] = '/'; off += 1
    for i in 0 ..< len(filename)  { buf[off] = filename[i];  off += 1 }
    for i in 0 ..< len(ext)       { buf[off] = ext[i];       off += 1 }
    return string(buf[:off]), true
}

op_default_rules :: proc "contextless" (std: Standard_Kind) -> Conversion_Rules {
    switch std {
    case .Lundragenion_V1:
        return Conversion_Rules{
            standard = .Lundragenion_V1,
            coord    = {mode = .Quants_I64, quant_shift = 40},
            chunk    = {edge = 32, layout = .Morton_4x4x4},
            world    = {min_chunk_y = -1023, max_chunk_y = 1024},
            physics  = {gravity = 19.0, walk_speed = 4.3, run_speed = 7.2, jump_speed = 7.0, eye_height = 1.62},
        }
    case .Minecraft:
        return Conversion_Rules{
            standard = .Minecraft,
            coord    = {mode = .Absolute_F64},
            chunk    = {edge = 16, layout = .YZX_Linear},
            world    = {min_chunk_y = -2, max_chunk_y = 10},
            physics  = {gravity = 32.0, walk_speed = 4.317, run_speed = 5.612, jump_speed = 8.4, eye_height = 1.62},
        }
    case .Unknown:
    }
    return {}
}

@(private = "file")
op_json_num :: proc "contextless" (obj: json.Object, key: string) -> (f64, bool) {
    #partial switch v in obj[key] {
    case json.Float:   return f64(v), true
    case json.Integer: return f64(v), true
    }
    return 0, false
}

op_parse_uint_ascii :: proc "contextless" (s: string) -> (u32, bool) {
    if len(s) == 0 do return 0, false
    val := u64(0)
    for i in 0 ..< len(s) {
        c := s[i]
        if c < '0' || c > '9' do return 0, false
        val = val * 10 + u64(c - '0')
        if val > u64(max(u32)) do return 0, false
    }
    return u32(val), true
}

op_lookup_block_id :: #force_inline proc "contextless" (lookup: ct.Block_Lookup_View, name: string) -> (u16, bool) {
    if blk, ok := lookup.by_name[name]; ok do return u16(blk), true
    return 0, false
}

op_apply_json_rules :: proc "contextless" (rules: ^Conversion_Rules, top: json.Object) {
    if coord_obj, ok := top["coord"].(json.Object); ok {
        if m, has := coord_obj["mode"].(json.String); has {
            switch string(m) {
            case "absolute_f64": rules.coord.mode = .Absolute_F64
            case "segment_f64":  rules.coord.mode = .Segment_F64
            case "quants_i64":   rules.coord.mode = .Quants_I64
            }
        }
        if v, has := op_json_num(coord_obj, "segment_edge"); has do rules.coord.segment_edge = v
        if v, has := op_json_num(coord_obj, "quant_shift");  has do rules.coord.quant_shift  = u8(v)
    }

    if chunk_obj, ok := top["chunk"].(json.Object); ok {
        if v, has := op_json_num(chunk_obj, "edge"); has do rules.chunk.edge = u32(v)
        if l, has := chunk_obj["layout"].(json.String); has {
            switch string(l) {
            case "morton_4x4x4": rules.chunk.layout = .Morton_4x4x4
            case "yzx_linear":   rules.chunk.layout = .YZX_Linear
            }
        }
    }

    if world_obj, ok := top["world"].(json.Object); ok {
        if v, has := op_json_num(world_obj, "min_chunk_y"); has do rules.world.min_chunk_y = i32(v)
        if v, has := op_json_num(world_obj, "max_chunk_y"); has do rules.world.max_chunk_y = i32(v)
    }

    if phys_obj, ok := top["physics"].(json.Object); ok {
        if v, has := op_json_num(phys_obj, "gravity");    has do rules.physics.gravity    = v
        if v, has := op_json_num(phys_obj, "walk_speed"); has do rules.physics.walk_speed = v
        if v, has := op_json_num(phys_obj, "run_speed");  has do rules.physics.run_speed  = v
        if v, has := op_json_num(phys_obj, "jump_speed"); has do rules.physics.jump_speed = v
        if v, has := op_json_num(phys_obj, "eye_height"); has do rules.physics.eye_height = v
    }
}

op_segment_to_blocks :: proc "contextless" (rules: ^Conversion_Rules, seg: [3]i32, local: [3]f64) -> [3]f64 {
    switch rules.coord.mode {
    case .Absolute_F64, .Quants_I64:
        return local
    case .Segment_F64:
        edge := rules.coord.segment_edge
        return {
            f64(seg.x) * edge + local.x,
            f64(seg.y) * edge + local.y,
            f64(seg.z) * edge + local.z,
        }
    }
    return local
}

op_blocks_to_segment :: proc "contextless" (rules: ^Conversion_Rules, pos_blocks: [3]f64) -> (seg: [3]i32, local: [3]f64) {
    switch rules.coord.mode {
    case .Absolute_F64, .Quants_I64:
        return {0, 0, 0}, pos_blocks
    case .Segment_F64:
        edge := rules.coord.segment_edge
        if edge <= 0 do return {0, 0, 0}, pos_blocks
        for i in 0 ..< 3 {
            s := math.floor(pos_blocks[i] / edge)
            seg[i]   = i32(s)
            local[i] = pos_blocks[i] - s * edge
        }
        return
    }
    return {0, 0, 0}, pos_blocks
}

@(private = "file")
op_part1by2 :: #force_inline proc "contextless" (n: u32) -> u32 {
    x := n & 0x000003ff
    x = (x | (x << 16)) & 0x030000ff
    x = (x | (x << 8))  & 0x0300f00f
    x = (x | (x << 4))  & 0x030c30c3
    x = (x | (x << 2))  & 0x09249249
    return x
}

op_morton_encode_3d :: #force_inline proc "contextless" (x, y, z: u32) -> u32 {
    return op_part1by2(x) | (op_part1by2(y) << 1) | (op_part1by2(z) << 2)
}

op_remap_block :: #force_inline proc "contextless" (rules: ^Conversion_Rules, ext_id: u32) -> u16 {
    if len(rules.block_remap) == 0 do return u16(ext_id)
    if mapped, ok := rules.block_remap[ext_id]; ok do return mapped
    return u16(ext_id)
}

op_convert_chunk_to_morton :: proc "contextless" (rules: ^Conversion_Rules, src: []u16, dst_morton: []u16) {
    if len(src) != ct.CHUNK_BLOCK_COUNT || len(dst_morton) != ct.CHUNK_BLOCK_COUNT do return

    switch rules.chunk.layout {
    case .Morton_4x4x4:
        for i in 0 ..< ct.CHUNK_BLOCK_COUNT {
            dst_morton[i] = op_remap_block(rules, u32(src[i]))
        }
    case .YZX_Linear:
        for y in 0 ..< ct.CHUNK_EDGE {
            for z in 0 ..< ct.CHUNK_EDGE {
                for x in 0 ..< ct.CHUNK_EDGE {
                    raw_id := src[y * ct.CHUNK_EDGE * ct.CHUNK_EDGE + z * ct.CHUNK_EDGE + x]
                    slot := op_morton_encode_3d(u32(x >> 2), u32(y >> 2), u32(z >> 2))
                    loc  := (x & 3) + (y & 3) * ct.TILE_EDGE + (z & 3) * ct.TILE_EDGE * ct.TILE_EDGE
                    dst_morton[int(slot) * ct.BLOCKS_PER_TILE + loc] = op_remap_block(rules, u32(raw_id))
                }
            }
        }
    }
}

op_quants_to_blocks :: #force_inline proc "contextless" (pos: server_io.Position) -> [3]f64 {
    return {
        f64(pos.x) / QUANTS_PER_BLOCK,
        f64(pos.y) / QUANTS_PER_BLOCK,
        f64(pos.z) / QUANTS_PER_BLOCK,
    }
}

op_blocks_to_quants :: #force_inline proc "contextless" (pos_blocks: [3]f64) -> server_io.Position {
    return server_io.Position{
        i64(math.round(pos_blocks.x * QUANTS_PER_BLOCK)),
        i64(math.round(pos_blocks.y * QUANTS_PER_BLOCK)),
        i64(math.round(pos_blocks.z * QUANTS_PER_BLOCK)),
        0,
    }
}

// --- Lock-Free SPSC Ring (Operations, Zero-Alloc) ---

op_spsc_push :: proc "contextless" (r: ^SPSC_Ring($T), val: T) -> bool {
    if len(r.slots) == 0 do return false
    t := sync.atomic_load_explicit(&r.tail.val, .Relaxed)
    h := sync.atomic_load_explicit(&r.head.val, .Acquire)
    if t - h >= r.cap do return false
    r.slots[t & r.mask] = val
    sync.atomic_store_explicit(&r.tail.val, t + 1, .Release)
    return true
}

op_spsc_pop :: proc "contextless" (r: ^SPSC_Ring($T)) -> (T, bool) {
    if len(r.slots) == 0 do return {}, false
    h := sync.atomic_load_explicit(&r.head.val, .Relaxed)
    t := sync.atomic_load_explicit(&r.tail.val, .Acquire)
    if h >= t do return {}, false
    val := r.slots[h & r.mask]
    sync.atomic_store_explicit(&r.head.val, h + 1, .Release)
    return val, true
}

io_box_poll_chunk :: proc "contextless" (box: ^IO_Box) -> (Event_Chunk_Data, bool) {
    return op_spsc_pop(&box.rx_chunks)
}

io_box_phase :: proc "contextless" (box: ^IO_Box) -> Connection_Phase {
    return Connection_Phase(sync.atomic_load_explicit(&box.atomic_phase, .Acquire))
}

io_box_standard :: proc "contextless" (box: ^IO_Box) -> Standard_Kind {
    return Standard_Kind(sync.atomic_load_explicit(&box.atomic_standard, .Acquire))
}