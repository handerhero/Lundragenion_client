package physics

import "core:math"

import ck "../chunk"
import ct "../contracts"

op_default_sim_params :: proc "contextless" () -> Sim_Params {
    return Sim_Params{
        gravity           = DEFAULT_GRAVITY,
        terminal_velocity = DEFAULT_TERMINAL_VELOCITY,
        ground_friction   = DEFAULT_GROUND_FRICTION,
        air_control       = DEFAULT_AIR_CONTROL,
        air_horiz_drag    = AIR_HORIZ_DRAG,
        jump_speed        = DEFAULT_JUMP_SPEED,
    }
}

// --- Локальные координаты клиента (origin 32^3 <-> абсолютные блоки f64) ---

blocks_to_local :: proc(p: [3]f64) -> (origin: [3]i32, local: [3]f64) {
    for i in 0 ..< 3 {
        c := math.floor(p[i] / CHUNK_EDGE_BLOCKS)
        origin[i] = i32(c)
        local[i]  = p[i] - c * CHUNK_EDGE_BLOCKS
    }
    return
}

local_to_blocks :: proc "contextless" (origin: [3]i32, local: [3]f64) -> (p: [3]f64) {
    for i in 0 ..< 3 do p[i] = f64(origin[i]) * CHUNK_EDGE_BLOCKS + local[i]
    return
}

local_normalize :: proc(origin: ^[3]i32, local: ^[3]f64) {
    for i in 0 ..< 3 {
        c := math.floor(local[i] / CHUNK_EDGE_BLOCKS)
        if c != 0 {
            origin[i] += i32(c)
            local[i]  -= c * CHUNK_EDGE_BLOCKS
        }
    }
}

// --- Мир и коллизии (используют реестр блоков и границы мира от сервера) ---

@(private = "file")
op_tag_mask_has :: #force_inline proc "contextless" (m: ct.Tag_Mask, tag: ct.Tag_Id) -> bool {
    idx := u32(tag)
    if idx >= ct.MAX_TAGS do return false
    return (m[idx >> 6] & (u64(1) << (idx & 63))) != 0
}

block_is_solid :: #force_inline proc "contextless" (view: ct.Blocks_Read_View, b: ck.Block) -> bool {
    if b == 0 do return false
    if int(b) >= len(view.hot) do return false
    return op_tag_mask_has(view.hot[b].tags, view.core_tags.solid)
}

solid_at :: proc(w: ^Solid_World, bx, by, bz: i64) -> bool {
    coord := ck.Chunk_Coord{i32(bx >> CHUNK_SHIFT), i32(by >> CHUNK_SHIFT), i32(bz >> CHUNK_SHIFT)}
    if w.min_chunk_y != 0 || w.max_chunk_y != 0 {
        if coord.y < w.min_chunk_y do return true
        if coord.y > w.max_chunk_y do return false
    }

    hdr: ^ck.Chunk_Header
    if w.cache_valid && w.cache_coord == coord {
        hdr = w.cache_hdr
    } else {
        hdr = ck.chunk_find(w.store, coord)
        w.cache_coord, w.cache_hdr, w.cache_valid = coord, hdr, true
    }
    if hdr == nil {
        w.touched_unloaded = true
        return true
    }
    return block_is_solid(w.blocks, ck.chunk_get_block(hdr, int(bx & 31), int(by & 31), int(bz & 31)))
}

@(private = "file")
bounds :: #force_inline proc "contextless" (b: ^Body, a: int) -> (lo, hi: f64) {
    if a == 1 do return b.pos[1], b.pos[1] + b.size[1]
    h := b.size[a] * 0.5
    return b.pos[a] - h, b.pos[a] + h
}

body_overlaps_solid :: proc(b: ^Body, w: ^Solid_World) -> bool {
    lo, hi: [3]i64
    for a in 0 ..< 3 {
        l, h := bounds(b, a)
        base := i64(b.origin[a]) * CHUNK_EDGE_BLOCKS
        lo[a] = base + i64(math.floor(l + EPS))
        hi[a] = base + i64(math.floor(h - EPS))
    }
    for z in lo.z ..= hi.z {
        for y in lo.y ..= hi.y {
            for x in lo.x ..= hi.x {
                if solid_at(w, x, y, z) do return true
            }
        }
    }
    return false
}

@(private = "file")
move_axis :: proc(b: ^Body, w: ^Solid_World, a: int, delta: f64) -> (blocked: bool) {
    remaining := delta
    for math.abs(remaining) > 1e-12 {
        step := clamp(remaining, -MAX_SUBSTEP, MAX_SUBSTEP)
        b.pos[a] += step

        if body_overlaps_solid(b, w) {
            lo, hi := bounds(b, a)
            lo_off, hi_off := b.pos[a] - lo, hi - b.pos[a]
            if step > 0 {
                b.pos[a] = (math.floor(hi - EPS) - SKIN) - hi_off
            } else {
                b.pos[a] = (math.floor(lo + EPS) + 1 + SKIN) + lo_off
            }
            return true
        }
        remaining -= step
    }
    return false
}

// --- Шаг симуляции ---

body_step :: proc(b: ^Body, w: ^Solid_World, params: Sim_Params, dt: f64) {
    if b.flags & FLAG_IS_STATIC != 0 do return
    w.cache_valid = false

    if body_overlaps_solid(b, w) {
        b.flags |= FLAG_IN_SOLID
        b.vel = {}
        return
    }
    b.flags &~= FLAG_IN_SOLID

    grounded := b.flags & FLAG_ON_GROUND != 0
    b.flags &~= FLAG_ON_GROUND

    if b.flags & FLAG_FLYING != 0 {
        f := 1.0 / (1.0 + DEFAULT_FLY_DRAG * dt)
        b.vel *= f

        if move_axis(b, w, 1, b.vel[1] * dt) do b.vel[1] = 0
        if move_axis(b, w, 0, b.vel[0] * dt) do b.vel[0] = 0
        if move_axis(b, w, 2, b.vel[2] * dt) do b.vel[2] = 0

        local_normalize(&b.origin, &b.pos)
        return
    }

    air_resist := params.gravity / (params.terminal_velocity * params.terminal_velocity)
    b.vel[1] -= params.gravity * dt
    speed := math.sqrt(b.vel[0] * b.vel[0] + b.vel[1] * b.vel[1] + b.vel[2] * b.vel[2])
    b.vel *= 1.0 / (1.0 + air_resist * speed * dt)

    if grounded {
        f := 1.0 / (1.0 + params.ground_friction * dt)
        b.vel[0] *= f
        b.vel[2] *= f
    } else {
        f := 1.0 / (1.0 + params.air_horiz_drag * dt)
        b.vel[0] *= f
        b.vel[2] *= f
    }

    if move_axis(b, w, 1, b.vel[1] * dt) {
        if b.vel[1] < 0 do b.flags |= FLAG_ON_GROUND
        b.vel[1] = 0
    }
    if move_axis(b, w, 0, b.vel[0] * dt) do b.vel[0] = 0
    if move_axis(b, w, 2, b.vel[2] * dt) do b.vel[2] = 0

    local_normalize(&b.origin, &b.pos)
}

body_accelerate :: proc "contextless" (b: ^Body, wish: [3]f64, max_speed, accel, air_control, dt: f64) {
    old_horiz := math.sqrt(b.vel[0] * b.vel[0] + b.vel[2] * b.vel[2])
    cap := max(max_speed, old_horiz)

    control := 1.0 if (b.flags & FLAG_ON_GROUND) != 0 else air_control
    cur := b.vel[0] * wish[0] + b.vel[2] * wish[2]
    add := clamp(max_speed - cur, 0, accel * control * dt)
    b.vel[0] += wish[0] * add
    b.vel[2] += wish[2] * add

    new_horiz := math.sqrt(b.vel[0] * b.vel[0] + b.vel[2] * b.vel[2])
    if new_horiz > cap && new_horiz > 1e-9 {
        scale := cap / new_horiz
        b.vel[0] *= scale
        b.vel[2] *= scale
    }
}

body_jump :: proc "contextless" (b: ^Body, jump_speed: f64) -> bool {
    if (b.flags & FLAG_ON_GROUND) == 0 || b.vel[1] > 0.0 do return false
    b.vel[1] = jump_speed
    return true
}

body_accelerate_fly :: proc "contextless" (b: ^Body, wish_3d: [3]f64, max_speed, accel, dt: f64) {
    old_speed := math.sqrt(b.vel[0] * b.vel[0] + b.vel[1] * b.vel[1] + b.vel[2] * b.vel[2])
    cap := max(max_speed, old_speed)

    cur := b.vel[0] * wish_3d[0] + b.vel[1] * wish_3d[1] + b.vel[2] * wish_3d[2]
    add := clamp(max_speed - cur, 0, accel * dt)
    b.vel += wish_3d * add

    new_speed := math.sqrt(b.vel[0] * b.vel[0] + b.vel[1] * b.vel[1] + b.vel[2] * b.vel[2])
    if new_speed > cap && new_speed > 1e-9 {
        b.vel *= cap / new_speed
    }
}

