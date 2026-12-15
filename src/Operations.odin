package main

import "core:math"
import "core:math/linalg"
import "core:time"
import glfw "vendor:glfw"

import "engine_math"
import "input"
import "physics"
import "render"
import ck "chunk"
import ct "contracts"
import "world_client"
import "registers"
import "net_adapter"


op_project_block_face :: proc(
cam: render.Camera,
aspect: f32,
vw, vh: f32,
coord: [4]i64,
face: u8,
) -> (rect: [4]f32, ok: bool) {
    vp := render.op_compute_view_proj(cam, aspect)
    cx, cy, cz := f64(coord[0]), f64(coord[1]), f64(coord[2])

    corners: [4][3]f64
    switch face {
    case 0: corners = {{cx, cy, cz}, {cx, cy+1, cz}, {cx, cy+1, cz+1}, {cx, cy, cz+1}}             // -X
    case 1: corners = {{cx+1, cy, cz}, {cx+1, cy+1, cz}, {cx+1, cy+1, cz+1}, {cx+1, cy, cz+1}}     // +X
    case 2: corners = {{cx, cy, cz}, {cx+1, cy, cz}, {cx+1, cy, cz+1}, {cx, cy, cz+1}}             // -Y
    case 3: corners = {{cx, cy+1, cz}, {cx+1, cy+1, cz}, {cx+1, cy+1, cz+1}, {cx, cy+1, cz+1}}     // +Y
    case 4: corners = {{cx, cy, cz}, {cx+1, cy, cz}, {cx+1, cy+1, cz}, {cx, cy+1, cz}}             // -Z
    case:   corners = {{cx, cy, cz+1}, {cx+1, cy, cz+1}, {cx+1, cy+1, cz+1}, {cx, cy+1, cz+1}}     // +Z
    }

    min_x, min_y := f32(1e9), f32(1e9)
    max_x, max_y := f32(-1e9), f32(-1e9)
    for c in corners {
        rel := [4]f32{
            f32(c.x - cam.position.x),
            f32(c.y - cam.position.y),
            f32(c.z - cam.position.z),
            1.0,
        }
        clip := vp * rel
        if clip.w <= 0.05 do return {}, false
        sx := ((clip.x / clip.w) * 0.5 + 0.5) * vw
        sy := ((clip.y / clip.w) * 0.5 + 0.5) * vh
        min_x = min(min_x, sx); min_y = min(min_y, sy)
        max_x = max(max_x, sx); max_y = max(max_y, sy)
    }
    return {min_x, min_y, max(f32(4), max_x - min_x), max(f32(4), max_y - min_y)}, true
}


op_32_to_hex :: proc "contextless" (pub: [32]u8, dst: []u8) -> string {
    if len(dst) < 64 do return ""
    hex_chars := "0123456789abcdef"
    for b, i in pub {
        dst[i * 2]     = hex_chars[b >> 4]
        dst[i * 2 + 1] = hex_chars[b & 0x0F]
    }
    return string(dst[:64])
}

op_hex_to_32 :: proc "contextless" (hex_str: string) -> (pub: [32]u8, ok: bool) {
    if len(hex_str) != 64 do return {}, false
    nibble :: proc "contextless" (c: u8) -> (u8, bool) {
        switch c {
        case '0'..='9': return c - '0', true
        case 'a'..='f': return c - 'a' + 10, true
        case 'A'..='F': return c - 'A' + 10, true
        }
        return 0, false
    }
    for i in 0 ..< 32 {
        hi, ok_h := nibble(hex_str[i * 2])
        lo, ok_l := nibble(hex_str[i * 2 + 1])
        if !ok_h || !ok_l do return {}, false
        pub[i] = (hi << 4) | lo
    }
    return pub, true
}

op_find_known_server :: proc "contextless" (text, key: string) -> (pub: [32]u8, found: bool) {
    cur := 0
    for cur < len(text) {
        start := cur
        for cur < len(text) && text[cur] != '\n' do cur += 1
        line := text[start:cur]
        if cur < len(text) && text[cur] == '\n' do cur += 1

        // Trim пробелы/CR
        l, r := 0, len(line)
        for l < r && (line[l] == ' ' || line[l] == '\t' || line[l] == '\r') do l += 1
        for r > l && (line[r-1] == ' ' || line[r-1] == '\t' || line[r-1] == '\r') do r -= 1
        line = line[l:r]
        if len(line) == 0 || line[0] == '#' do continue

        sp := 0
        for sp < len(line) && line[sp] != ' ' && line[sp] != '\t' do sp += 1
        if sp == 0 || sp >= len(line) do continue
        k := line[:sp]
        for sp < len(line) && (line[sp] == ' ' || line[sp] == '\t') do sp += 1
        v := line[sp:]

        if k == key {
            if p, ok := op_hex_to_32(v); ok do return p, true
        }
    }
    return {}, false
}

op_yaw_to_facing4 :: proc "contextless" (fwd: [4]f32) -> u8 {
    if abs(fwd.x) > abs(fwd.z) {
        return 1 if fwd.x >= 0 else 3 // East (+X) / West (-X)
    }
    return 2 if fwd.z >= 0 else 0     // South (+Z) / North (-Z)
}

op_held_place_block :: proc "contextless" (client: ^Client) -> u16 {
    if client == nil || len(client.inv_slots) == 0 do return 0

    flat := -1
    for e in client.inv_extensions {
        if e.id == client.inv_selected_ext && client.inv_selected_local < e.slot_count {
            flat = int(e.slot_offset) + int(client.inv_selected_local)
            break
        }
    }
    if flat < 0 {
        for e in client.inv_extensions {
            if e.kind == 0 && e.slot_count > 0 { // Hotbar
                flat = int(e.slot_offset) + int(client.inv_selected_local % e.slot_count)
                break
            }
        }
    }
    if flat < 0 || flat >= len(client.inv_slots) do return 0
    item_id := client.inv_slots[flat].item_id
    if item_id == 0 do return 0
    if def, ok := client.item_defs[item_id]; ok {
        return def.place_block
    }
    return 0
}

@(private = "file")
op_str_contains_ci :: proc "contextless" (haystack, needle: string) -> bool {
    if len(needle) == 0 || len(haystack) < len(needle) do return false
    to_lower :: #force_inline proc "contextless" (c: u8) -> u8 {
        return c + ('a' - 'A') if (c >= 'A' && c <= 'Z') else c
    }
    for i in 0 ..= len(haystack) - len(needle) {
        match := true
        for j in 0 ..< len(needle) {
            if to_lower(haystack[i + j]) != to_lower(needle[j]) {
                match = false
                break
            }
        }
        if match do return true
    }
    return false
}

op_is_interactive_block_at :: proc(wc: ^world_client.World_Client, bs: ^registers.Blocks_State, coord: [4]i64) -> bool {
    cc := ck.Chunk_Coord{
        i32(coord[0] >> ct.CHUNK_SHIFT),
        i32(coord[1] >> ct.CHUNK_SHIFT),
        i32(coord[2] >> ct.CHUNK_SHIFT),
    }
    hdr := ck.chunk_find(&wc.chunks, cc)
    if hdr == nil do return false
    blk := ck.chunk_get_block(hdr, int(coord[0] & ct.CHUNK_MASK), int(coord[1] & ct.CHUNK_MASK), int(coord[2] & ct.CHUNK_MASK))
    if blk == 0 do return false
    name := registers.id_name(&bs.blocks.ids, blk)
    return op_str_contains_ci(name, "chest") ||
    op_str_contains_ci(name, "door") ||
    op_str_contains_ci(name, "crucible")
}

op_apply_chest_open :: proc "contextless" (dst: ^Open_Chest_View, e: net_adapter.Event_Chest_Open) {
    dst.valid     = true
    dst.coord     = e.coord
    dst.kind      = e.kind
    dst.is_paired = e.is_paired
    n := min(len(e.slots), len(dst.slots))
    dst.slot_cnt = n
    for i in 0 ..< n do dst.slots[i] = e.slots[i]
}

op_remote_entity_move :: proc "contextless" (client: ^Client, id: u32, pos: [3]f64) {
    if re, ok := &client.remote_entities[id]; ok {
        re.pos_blocks = pos
    }
}


op_prof_record :: proc "contextless" (p: ^Profiler, sec: Prof_Section, d: time.Duration) {
    e := &p.entries[sec]
    e.frame_accum += d
    e.calls_in_frame += 1
}

op_prof_end_frame :: proc "contextless" (p: ^Profiler) {
    for sec in Prof_Section {
        e := &p.entries[sec]
        ms := time.duration_milliseconds(e.frame_accum)
        e.last_ms = ms
        e.last_calls = e.calls_in_frame
        e.avg_ms = ms if p.frame_count == 0 else math.lerp(e.avg_ms, ms, 0.08)
        if ms > e.max_ms {
            e.max_ms = ms
        }
        e.total_ms += ms
        e.total_calls += u64(e.calls_in_frame)
        e.frame_accum = 0
        e.calls_in_frame = 0
    }
    p.frame_count += 1
}

op_prof_reset_peaks :: proc "contextless" (p: ^Profiler) {
    for sec in Prof_Section {
        p.entries[sec].max_ms = 0
    }
}

op_scale_player_model :: proc "contextless" (verts: []render.Vertex) -> (min_v, max_v, size: [3]f32, scaled: bool, scale: f32) {
    min_v = [3]f32{ 999999,  999999,  999999}
    max_v = [3]f32{-999999, -999999, -999999}
    for v in verts {
        min_v.x = min(min_v.x, v.pos.x); min_v.y = min(min_v.y, v.pos.y); min_v.z = min(min_v.z, v.pos.z)
        max_v.x = max(max_v.x, v.pos.x); max_v.y = max(max_v.y, v.pos.y); max_v.z = max(max_v.z, v.pos.z)
    }
    size = max_v - min_v
    if size.y > 3.0 {
        scale = 1.8 / size.y
        scaled = true
        for &v in verts {
            v.pos.x = (v.pos.x - (min_v.x + max_v.x) * 0.5) * scale
            v.pos.y = (v.pos.y - min_v.y) * scale
            v.pos.z = (v.pos.z - (min_v.z + max_v.z) * 0.5) * scale
        }
    }
    return
}

op_handle_camera_mode_toggle :: proc "contextless" (client: ^Client) {
    f5_down := false
    for i in 0 ..< client.input.count {
        if client.input.keys[i] == glfw.KEY_F5 {
            f5_down = true
            break
        }
    }
    if f5_down && !client.f5_pressed_prev {
        switch client.camera_mode {
        case .First_Person:       client.camera_mode = .Third_Person_Back
        case .Third_Person_Back:  client.camera_mode = .Third_Person_Front
        case .Third_Person_Front: client.camera_mode = .First_Person
        }
    }
    client.f5_pressed_prev = f5_down
}

op_collect_wish_dir :: proc "contextless" (inp: ^input.Input_State, forward, right: [4]f32) -> (wish: [3]f64, jump, descend, sprint, quit: bool) {
    fwd := [3]f64{f64(forward.x), 0, f64(forward.z)}
    if len_sq := fwd.x * fwd.x + fwd.z * fwd.z; len_sq > 1e-6 {
        fwd /= math.sqrt(len_sq)
    }

    rgt := [3]f64{f64(right.x), 0, f64(right.z)}
    if len_sq := rgt.x * rgt.x + rgt.z * rgt.z; len_sq > 1e-6 {
        rgt /= math.sqrt(len_sq)
    }

    for i in 0 ..< inp.count {
        switch inp.keys[i] {
        case glfw.KEY_W:            wish += fwd
        case glfw.KEY_S:            wish -= fwd
        case glfw.KEY_D:            wish += rgt
        case glfw.KEY_A:            wish -= rgt
        case glfw.KEY_SPACE:        jump = true
        case glfw.KEY_LEFT_CONTROL: descend = true
        case glfw.KEY_C:            descend = true
        case glfw.KEY_LEFT_SHIFT:   sprint = true
        case glfw.KEY_ESCAPE:       quit = true
        }
    }

    if len_sq := wish.x * wish.x + wish.z * wish.z; len_sq > 1e-6 {
        wish /= math.sqrt(len_sq)
    }
    return
}

op_compute_camera_pose :: proc(
world_pos: [3]f64, eye_height: f64, player_rot: engine_math.Rot4D, forward: [4]f32, mode: render.Camera_Mode,
) -> (cam_pos: [3]f64, render_rot: engine_math.Rot4D) {
    eye_pos := world_pos
    eye_pos.y += eye_height
    cam_pos = eye_pos
    render_rot = player_rot

    switch mode {
    case .First_Person:
    case .Third_Person_Back:
        cam_pos.x -= f64(forward.x) * THIRD_PERSON_DIST
        cam_pos.y -= f64(forward.y) * THIRD_PERSON_DIST
        cam_pos.z -= f64(forward.z) * THIRD_PERSON_DIST
    case .Third_Person_Front:
        cam_pos.x += f64(forward.x) * THIRD_PERSON_DIST
        cam_pos.y += f64(forward.y) * THIRD_PERSON_DIST
        cam_pos.z += f64(forward.z) * THIRD_PERSON_DIST
        render_rot = engine_math.rot4d_mul(player_rot, engine_math.rot4d_from_axis_angle_3d({0, 1, 0}, math.PI))
    }
    return
}

op_build_player_entity_cmd :: proc(
world_pos, cam_pos: [3]f64, forward: [4]f32, mode: render.Camera_Mode, vert_count: u32,
) -> (cmd: render.Entity_Draw_Cmd, ok: bool) {
    if mode == .First_Person || vert_count == 0 do return {}, false

    rel_x := f32(world_pos.x - cam_pos.x)
    rel_y := f32(world_pos.y - cam_pos.y)
    rel_z := f32(world_pos.z - cam_pos.z)
    yaw := math.atan2(f32(forward.x), f32(forward.z))

    model_mat := linalg.matrix4_translate_f32([3]f32{rel_x, rel_y, rel_z}) *
    linalg.matrix4_rotate_f32(yaw, [3]f32{0, 1, 0})

    return render.Entity_Draw_Cmd{
        model        = model_mat,
        vertex_count = vert_count,
    }, true
}

op_apply_spawn_blocks :: proc(client: ^Client, pos_blocks: [3]f64) {
    client.player_body.origin, client.player_body.pos = physics.blocks_to_local(pos_blocks)
    client.player_body.vel   = {0, 0, 0}
    client.player_body.size  = {physics.Human_aabb.x, physics.Human_aabb.y, physics.Human_aabb.z}
    client.player_body.flags = 0
    client.has_spawned       = true

    eye_h := client.phys_rules.eye_height if client.phys_rules.eye_height > 0 else EYE_HEIGHT
    client.render_state.camera.position = {pos_blocks.x, pos_blocks.y + eye_h, pos_blocks.z, 0}
    client.last_sent_pos = pos_blocks
}

op_apply_move_blocks :: proc(client: ^Client, pos_blocks: [3]f64) {
    client.player_body.origin, client.player_body.pos = physics.blocks_to_local(pos_blocks)
    client.player_body.vel = {0, 0, 0}

    eye_h := client.phys_rules.eye_height if client.phys_rules.eye_height > 0 else EYE_HEIGHT
    client.render_state.camera.position = {pos_blocks.x, pos_blocks.y + eye_h, pos_blocks.z, 0}
    client.last_sent_pos = pos_blocks
}
