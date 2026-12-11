package world_client

import "base:intrinsics"
import "core:math"
import "core:mem"

import ck "../chunk"
import ct "../contracts"

// ============================================================================
// [Operations :: Базовые хелперы и теги]
// ============================================================================

neighbor_flag :: #force_inline proc "contextless" (d: int) -> u32 {
    return u32(1) << u32(CHUNK_FLAG_NEIGHBOR_SHIFT + d)
}

pack_quad :: #force_inline proc "contextless" (x, y, z, face, w, h: int, block: ck.Block, ao_packed: u32 = 0xFF) -> u64 {
    lo := u32(x * 8) | u32(y * 8) << 8 | u32(z * 8) << 16 | u32(face) << 24 | ((ao_packed & 0x1F) << 27)
    hi := u32(w * 8 - 1) | u32(h * 8 - 1) << 8 | ((u32(block) & 0x1FFF) << 16) | (((ao_packed >> 5) & 0x7) << 29)
    return u64(lo) | (u64(hi) << 32)
}

op_chunk_of_position :: proc "contextless" (p: [3]f64) -> ck.Chunk_Coord {
    return {
        i32(math.floor(p.x / f64(ck.CHUNK_EDGE))),
        i32(math.floor(p.y / f64(ck.CHUNK_EDGE))),
        i32(math.floor(p.z / f64(ck.CHUNK_EDGE))),
    }
}

op_tag_mask_has :: #force_inline proc "contextless" (m: ct.Tag_Mask, tag: ct.Tag_Id) -> bool {
    idx := u32(tag)
    if idx >= ct.MAX_TAGS do return false
    return (m[idx >> 6] & (u64(1) << (idx & 63))) != 0
}

// ============================================================================
// [Operations :: LUT и Summary тайлов (Zero-Alloc)]
// ============================================================================

op_init_tile_nb_lut :: proc "contextless" (lut: ^[ck.TILES_PER_CHUNK][27]Tile_Ref) {
    for slot in 0 ..< ck.TILES_PER_CHUNK {
        tx, ty, tz := ck.morton_decode_3d(u32(slot))
        for dz in -1 ..= 1 {
            for dy in -1 ..= 1 {
                for dx in -1 ..= 1 {
                    nx, ny, nz := int(tx) + dx, int(ty) + dy, int(tz) + dz
                    cx := 0 if nx < 0 else (2 if nx >= 8 else 1)
                    cy := 0 if ny < 0 else (2 if ny >= 8 else 1)
                    cz := 0 if nz < 0 else (2 if nz >= 8 else 1)
                    c_idx := cx + cy * 3 + cz * 9
                    d_idx := (dx + 1) + (dy + 1) * 3 + (dz + 1) * 9
                    nb_slot := ck.morton_encode_3d(u32(nx & 7), u32(ny & 7), u32(nz & 7))
                    lut[slot][d_idx] = Tile_Ref{chunk_idx = u8(c_idx), slot = u16(nb_slot)}
                }
            }
        }
    }
}

op_build_block_lut :: proc "contextless" (view: ct.Blocks_Read_View, block_lut: ^[8192]u8) {
    n := min(len(view.hot), len(block_lut^))
    block_lut[0] = 0
    for i in 1 ..< n {
        hp := view.hot[i]
        v := u8(hp.mesh_pass) & LUT_PASS_MASK
        if op_tag_mask_has(hp.tags, view.core_tags.opaque) do v |= LUT_OPAQUE
        if op_tag_mask_has(hp.tags, view.core_tags.solid)  do v |= LUT_SOLID
        if op_tag_mask_has(hp.tags, view.core_tags.liquid) do v |= LUT_LIQUID
        block_lut[i] = v
    }
    for i in n ..< len(block_lut^) {
        block_lut[i] = LUT_OPAQUE | LUT_SOLID
    }
}

@(private = "file")
mask_test_bit :: #force_inline proc "contextless" (arr: ^[8]u64, slot: u32) -> bool {
    return (arr[slot >> 6] & (u64(1) << (slot & 63))) != 0
}

@(private = "file")
mask_set_bit :: #force_inline proc "contextless" (arr: ^[8]u64, slot: u32, cond: bool) {
    w := slot >> 6
    m := u64(1) << (slot & 63)
    if cond { arr[w] |= m } else { arr[w] &~= m }
}

@(private = "file")
is_opaque_block_lut :: #force_inline proc "contextless" (block_lut: ^[8192]u8, b: ck.Block) -> bool {
    return b != BLOCK_AIR && (block_lut[b & 8191] & LUT_OPAQUE) != 0
}

op_rebuild_tile_summary_slot :: proc "contextless" (sum: ^Tile_Summary, hdr: ^ck.Chunk_Header, slot: u32, block_lut: ^[8192]u8) {
    tile := &hdr.tiles[slot]
    any_non_air := false
    all_opaque  := true
    any_transp  := false

    for b in tile.blocks {
        if b == BLOCK_AIR {
            all_opaque = false
            continue
        }
        any_non_air = true
        info := block_lut[b & 8191]
        if (info & LUT_OPAQUE) == 0 {
            all_opaque = false
            any_transp = true
        }
    }
    mask_set_bit(&sum.non_empty,   slot, any_non_air)
    mask_set_bit(&sum.full_opaque, slot, all_opaque)
    mask_set_bit(&sum.has_transp,  slot, any_transp)
}

op_rebuild_tile_summary :: proc "contextless" (sum: ^Tile_Summary, hdr: ^ck.Chunk_Header, block_lut: ^[8192]u8) {
    sum^ = {}
    for slot in 0 ..< u32(ck.TILES_PER_CHUNK) {
        op_rebuild_tile_summary_slot(sum, hdr, slot, block_lut)
    }
}

// ============================================================================
// [Operations :: Space_Map (Zero-Alloc)]
// ============================================================================

@(private = "file")
wrap :: #force_inline proc "contextless" (v, n: i32) -> int {
    m := v % n
    return int(m + n if m < 0 else m)
}

@(private = "file")
cell_slot :: #force_inline proc "contextless" (sm: ^Space_Map, c: ck.Chunk_Coord) -> ^Space_Cell {
    side := int(sm.side)
    return &sm.cells[wrap(c.x, sm.side) + wrap(c.y, sm.side) * side + wrap(c.z, sm.side) * side * side]
}

@(private = "file")
in_window :: proc "contextless" (sm: ^Space_Map, c: ck.Chunk_Coord) -> bool {
    d := c - sm.center
    r := sm.radius
    return abs(d.x) <= r && abs(d.y) <= r && abs(d.z) <= r
}

op_space_cell :: proc "contextless" (sm: ^Space_Map, c: ck.Chunk_Coord) -> ^Space_Cell {
    cell := cell_slot(sm, c)
    if cell.coord != c do cell^ = Space_Cell{coord = c}
    return cell
}

op_space_chunk_loaded :: proc "contextless" (sm: ^Space_Map, c: ck.Chunk_Coord) {
    if sm.cells == nil do return
    if in_window(sm, c) {
        cell := op_space_cell(sm, c)
        cell.state = .Loaded
    } else if cell := cell_slot(sm, c); cell.coord == c {
        cell.state = .Loaded
    }
}

op_space_chunk_unloaded :: proc "contextless" (sm: ^Space_Map, c: ck.Chunk_Coord) {
    if sm.cells == nil do return
    cell := cell_slot(sm, c)
    if cell.coord == c {
        cell.state = .Unknown
        cell.tries = 0
    }
}

op_is_far_chunk :: #force_inline proc "contextless" (sm: ^Space_Map, coord: ck.Chunk_Coord) -> bool {
    limit := sm.radius + CHUNK_UNLOAD_MARGIN
    d := coord - sm.center
    return d.x * d.x + d.y * d.y + d.z * d.z > limit * limit
}

op_chunk_copy_blocks :: proc "contextless" (hdr: ^ck.Chunk_Header, blocks: []u16) {
    mem.copy(hdr.tiles, raw_data(blocks), ck.CHUNK_BYTES)
    hdr.version += 1
}

op_space_stats :: proc "contextless" (wc: ^World_Client) -> (s: Space_Stats) {
    s.total_store = len(wc.chunks.lookup)
    sm := &wc.space_map
    if !sm.center_valid || sm.cells == nil do return s

    for off in sm.sphere {
        coord := sm.center + off
        cell := cell_slot(sm, coord)
        if cell.coord != coord {
            s.unknown += 1
            continue
        }
        switch cell.state {
        case .Loaded:      s.loaded += 1
        case .Requested:   s.requested += 1
        case .Unavailable: s.unavailable += 1
        case .Unknown:     s.unknown += 1
        }
    }
    return s
}

// ============================================================================
// [Operations :: Тайловый мешинг, Cave Culling и RT-воксели]
// ============================================================================

@(private = "file")
build_micro_opaque :: proc "contextless" (
slot: u32,
nb_hdrs: ^[27]^ck.Chunk_Header,
nb_sums: ^[27]^Tile_Summary,
center_full_opaque: bool,
tile_nb_lut: ^[ck.TILES_PER_CHUNK][27]Tile_Ref,
block_lut: ^[8192]u8,
micro: ^[6]u64,
) {
    micro^ = {}
    if center_full_opaque {
        for pz in 1 ..= 4 do micro[pz] = INTERIOR_6X6
    } else {
        tile := &nb_hdrs[13].tiles[slot]
        for lz in 0 ..< 4 {
            m: u64 = 0
            base := lz * 16
            for ly in 0 ..< 4 {
                row := base + ly * 4
                py := u64(ly + 1) * 6
                for lx in 0 ..< 4 {
                    if is_opaque_block_lut(block_lut, tile.blocks[row + lx]) {
                        m |= u64(1) << (u64(lx + 1) + py)
                    }
                }
            }
            micro[lz + 1] = m
        }
    }

    for dz in -1 ..= 1 {
        pz0 := 0 if dz == -1 else (5 if dz == 1 else 1)
        pz1 := 1 if dz == -1 else (6 if dz == 1 else 5)
        lz0 := 3 if dz == -1 else 0
        for dy in -1 ..= 1 {
            py0 := 0 if dy == -1 else (5 if dy == 1 else 1)
            py1 := 1 if dy == -1 else (6 if dy == 1 else 5)
            ly0 := 3 if dy == -1 else 0
            for dx in -1 ..= 1 {
                if dx == 0 && dy == 0 && dz == 0 do continue
                d_idx := (dx + 1) + (dy + 1) * 3 + (dz + 1) * 9
                ref := tile_nb_lut[slot][d_idx]
                nh := nb_hdrs[ref.chunk_idx]
                if nh == nil do continue
                ns := nb_sums[ref.chunk_idx]
                nb_slot := u32(ref.slot)
                if !mask_test_bit(&ns.non_empty, nb_slot) do continue

                px0 := 0 if dx == -1 else (5 if dx == 1 else 1)
                px1 := 1 if dx == -1 else (6 if dx == 1 else 5)
                lx0 := 3 if dx == -1 else 0

                if mask_test_bit(&ns.full_opaque, nb_slot) {
                    slice_mask: u64 = 0
                    for py in py0 ..< py1 {
                        for px in px0 ..< px1 do slice_mask |= u64(1) << u64(px + py * 6)
                    }
                    for pz in pz0 ..< pz1 do micro[pz] |= slice_mask
                    continue
                }

                nt := &nh.tiles[nb_slot]
                for pz in pz0 ..< pz1 {
                    lz := lz0 if dz != 0 else (pz - 1)
                    slice_mask: u64 = 0
                    for py in py0 ..< py1 {
                        ly := ly0 if dy != 0 else (py - 1)
                        row := ly * 4 + lz * 16
                        for px in px0 ..< px1 {
                            lx := lx0 if dx != 0 else (px - 1)
                            if is_opaque_block_lut(block_lut, nt.blocks[row + lx]) {
                                slice_mask |= u64(1) << u64(px + py * 6)
                            }
                        }
                    }
                    micro[pz] |= slice_mask
                }
            }
        }
    }
}

@(private = "file")
compute_face_ao_micro :: #force_inline proc "contextless" (micro: ^[6]u64, lx, ly, lz, face: int) -> u32 {
    n := FACE_NORMALS[face]
    w := FACE_BASIS_W[face]
    h := FACE_BASIS_H[face]
    bx, by, bz := lx + 1 + n[0], ly + 1 + n[1], lz + 1 + n[2]

    bit_at :: #force_inline proc "contextless" (micro: ^[6]u64, x, y, z: int) -> int {
        return int((micro[z] >> u64(x + y * 6)) & 1)
    }

    ao_packed: u32 = 0
    for cv in 0 ..< 2 {
        dv := -1 if cv == 0 else 1
        for cu in 0 ..< 2 {
            du := -1 if cu == 0 else 1
            s1 := bit_at(micro, bx + du * w[0], by + du * w[1], bz + du * w[2])
            s2 := bit_at(micro, bx + dv * h[0], by + dv * h[1], bz + dv * h[2])
            cn := bit_at(micro, bx + du * w[0] + dv * h[0], by + du * w[1] + dv * h[1], bz + du * w[2] + dv * h[2])
            ao := u32(0) if (s1 != 0 && s2 != 0) else u32(3 - (s1 + s2 + cn))
            ao_packed |= ao << u32((cu + cv * 2) * 2)
        }
    }
    return ao_packed
}

@(private = "file")
get_face_nb_block :: #force_inline proc "contextless" (
nb_hdrs: ^[27]^ck.Chunk_Header,
tile_nb_lut: ^[ck.TILES_PER_CHUNK][27]Tile_Ref,
slot: u32,
lx, ly, lz, face: int,
) -> ck.Block {
    n := FACE_NORMALS[face]
    nx, ny, nz := lx + n[0], ly + n[1], lz + n[2]
    if uint(nx) < 4 && uint(ny) < 4 && uint(nz) < 4 {
        return nb_hdrs[13].tiles[slot].blocks[nx + ny * 4 + nz * 16]
    }
    ref := tile_nb_lut[slot][FACE_DIR_IDX[face]]
    nh := nb_hdrs[ref.chunk_idx]
    if nh == nil do return BLOCK_AIR
    return nh.tiles[ref.slot].blocks[(nx & 3) + (ny & 3) * 4 + (nz & 3) * 16]
}

@(private = "file")
emit_tile_greedy :: proc "contextless" (
tile: ^ck.Tile,
micro: ^[6]u64,
bx, by, bz: int,
block_lut: ^[8192]u8,
scratch: ^Worker_Mesh_Scratch,
counts: ^[PASS_COUNT]int,
) {
    for face in 0 ..< 6 {
        axis := face >> 1
        w_dir := FACE_BASIS_W[face]
        h_dir := FACE_BASIS_H[face]
        n := FACE_NORMALS[face]

        for s in 0 ..< 4 {
            keys: [4][4]u32
            any := false

            for v in 0 ..< 4 {
                for u in 0 ..< 4 {
                    lx := s if axis == 0 else (u if w_dir[0] != 0 else v)
                    ly := s if axis == 1 else (u if w_dir[1] != 0 else v)
                    lz := s if axis == 2 else (u if w_dir[2] != 0 else v)

                    px, py, pz := lx + 1, ly + 1, lz + 1
                    bit := (micro[pz] >> u64(px + py * 6)) & 1
                    if bit == 0 do continue

                    nb_bit := (micro[pz + n[2]] >> u64((px + n[0]) + (py + n[1]) * 6)) & 1
                    if nb_bit != 0 do continue

                    blk := tile.blocks[lx + ly * 4 + lz * 16]
                    p_idx := u32(block_lut[blk & 8191] & LUT_PASS_MASK)
                    ao := compute_face_ao_micro(micro, lx, ly, lz, face)
                    keys[v][u] = u32(blk) | (ao << 16) | (p_idx << 24)
                    any = true
                }
            }
            if !any do continue

            for v in 0 ..< 4 {
                u := 0
                for u < 4 {
                    k := keys[v][u]
                    if k == 0 {
                        u += 1
                        continue
                    }
                    ao := (k >> 16) & 0xFF
                    can_w := (ao & 0x03) == ((ao >> 2) & 0x03) && ((ao >> 4) & 0x03) == ((ao >> 6) & 0x03)
                    can_h := (ao & 0x03) == ((ao >> 4) & 0x03) && ((ao >> 2) & 0x03) == ((ao >> 6) & 0x03)

                    w := 1
                    if can_w {
                        for u + w < 4 && keys[v][u + w] == k do w += 1
                    }

                    h := 1
                    if can_h {
                        row_loop: for v + h < 4 {
                            for du in 0 ..< w {
                                if keys[v + h][u + du] != k do break row_loop
                            }
                            h += 1
                        }
                    }

                    for dv in 0 ..< h do for du in 0 ..< w do keys[v + dv][u + du] = 0

                    lx := s if axis == 0 else (u if w_dir[0] != 0 else v)
                    ly := s if axis == 1 else (u if w_dir[1] != 0 else v)
                    lz := s if axis == 2 else (u if w_dir[2] != 0 else v)
                    blk := ck.Block(k & 0xFFFF)
                    p_idx := int((k >> 24) & 0x03)
                    if counts[p_idx] < len(scratch.quads[p_idx]) {
                        scratch.quads[p_idx][counts[p_idx]] = pack_quad(bx + lx, by + ly, bz + lz, face, w, h, blk, ao)
                        counts[p_idx] += 1
                    }
                    u += w
                }
            }
        }
    }
}

op_compute_cave_vis_graph :: proc "contextless" (hdr: ^ck.Chunk_Header, sum: ^Tile_Summary, queue: ^[32768]u16, block_lut: ^[8192]u8) -> u16 {
    visited: [32][32]u32
    any_non_empty := u64(0)
    all_full      := u64(0xFFFF_FFFF_FFFF_FFFF)

    for w in 0 ..< 8 {
        any_non_empty |= sum.non_empty[w]
        all_full      &= sum.full_opaque[w]
    }
    if any_non_empty == 0 do return 0x7FFF
    if all_full == 0xFFFF_FFFF_FFFF_FFFF do return 0

    for word_idx in 0 ..< 8 {
        mask := sum.non_empty[word_idx]
        for mask != 0 {
            bit := intrinsics.count_trailing_zeros(mask)
            mask &= mask - 1
            slot := u32(word_idx * 64 + int(bit))
            tx, ty, tz := ck.morton_decode_3d(slot)
            bx, by, bz := int(tx) * 4, int(ty) * 4, int(tz) * 4

            if mask_test_bit(&sum.full_opaque, slot) {
                fill := u32(0xF) << u32(bx)
                for lz in 0 ..< 4 do for ly in 0 ..< 4 do visited[bz + lz][by + ly] |= fill
            } else {
                tile := &hdr.tiles[slot]
                for lz in 0 ..< 4 {
                    for ly in 0 ..< 4 {
                        m: u32 = 0
                        row := ly * 4 + lz * 16
                        for lx in 0 ..< 4 {
                            if is_opaque_block_lut(block_lut, tile.blocks[row + lx]) do m |= u32(1) << u32(lx)
                        }
                        visited[bz + lz][by + ly] |= m << u32(bx)
                    }
                }
            }
        }
    }

    vis_bits: u16 = 0
    dx := [6]int{1, -1, 0, 0, 0, 0}
    dy := [6]int{0, 0, 1, -1, 0, 0}
    dz := [6]int{0, 0, 0, 0, 1, -1}

    for z in 0 ..< 32 {
        for y in 0 ..< 32 {
            x_mask := ~visited[z][y]
            if z != 0 && z != 31 && y != 0 && y != 31 do x_mask &= u32(0x8000_0001)
            for x_mask != 0 {
                x := int(intrinsics.count_trailing_zeros(x_mask))
                x_mask &= x_mask - 1
                if (visited[z][y] & (u32(1) << u32(x))) != 0 do continue

                visited[z][y] |= u32(1) << u32(x)
                head, tail := 0, 0
                queue[tail] = u16(x | (y << 5) | (z << 10))
                tail += 1

                face_mask: u8 = 0
                for head < tail {
                    v := int(queue[head])
                    head += 1
                    vx, vy, vz := v & 31, (v >> 5) & 31, (v >> 10) & 31

                    if vx == 31 do face_mask |= 1 << 0
                    if vx == 0  do face_mask |= 1 << 1
                    if vy == 31 do face_mask |= 1 << 2
                    if vy == 0  do face_mask |= 1 << 3
                    if vz == 31 do face_mask |= 1 << 4
                    if vz == 0  do face_mask |= 1 << 5

                    for d in 0 ..< 6 {
                        nx, ny, nz := vx + dx[d], vy + dy[d], vz + dz[d]
                        if uint(nx) >= 32 || uint(ny) >= 32 || uint(nz) >= 32 do continue
                        nb_bit := u32(1) << u32(nx)
                        if (visited[nz][ny] & nb_bit) == 0 {
                            visited[nz][ny] |= nb_bit
                            queue[tail] = u16(nx | (ny << 5) | (nz << 10))
                            tail += 1
                        }
                    }
                }

                for a in 0 ..< 6 {
                    if (face_mask & (1 << u8(a))) == 0 do continue
                    for b in a + 1 ..< 6 {
                        if (face_mask & (1 << u8(b))) != 0 do vis_bits |= PAIR_BIT[a][b]
                    }
                }
                if vis_bits == 0x7FFF do return 0x7FFF
            }
        }
    }
    return vis_bits
}

op_meshing_tiled :: proc "contextless" (
input: ^Chunk_Mesh_Input,
scratch: ^Worker_Mesh_Scratch,
tile_nb_lut: ^[ck.TILES_PER_CHUNK][27]Tile_Ref,
block_lut: ^[8192]u8,
) -> (passes: [PASS_COUNT][]u64, neighbor_mask: u32, vis_graph: u16) {
    counts: [PASS_COUNT]int

    for d in 0 ..< 6 {
        if input.nb_hdrs[FACE_DIR_IDX[d]] != nil do neighbor_mask |= u32(1) << u32(d)
    }

    sum := input.nb_sums[13]
    hdr := input.hdr

    has_any := u64(0)
    for w in sum.non_empty do has_any |= w
    if has_any == 0 {
        for p in 0 ..< PASS_COUNT do passes[p] = scratch.quads[p][:0]
        return passes, neighbor_mask, 0x7FFF
    }

    micro: [6]u64
    for word_idx in 0 ..< 8 {
        mask := sum.non_empty[word_idx]
        for mask != 0 {
            bit := intrinsics.count_trailing_zeros(mask)
            mask &= mask - 1
            slot := u32(word_idx * 64 + int(bit))

            is_full_opaque := mask_test_bit(&sum.full_opaque, slot)
            has_transp     := mask_test_bit(&sum.has_transp, slot)

            if is_full_opaque && !has_transp {
                buried := true
                for d in 0 ..< 6 {
                    ref := tile_nb_lut[slot][FACE_DIR_IDX[d]]
                    ns := input.nb_sums[ref.chunk_idx]
                    if ns == nil || !mask_test_bit(&ns.full_opaque, u32(ref.slot)) {
                        buried = false
                        break
                    }
                }
                if buried do continue
            }

            build_micro_opaque(slot, &input.nb_hdrs, &input.nb_sums, is_full_opaque, tile_nb_lut, block_lut, &micro)
            tx, ty, tz := ck.morton_decode_3d(slot)
            bx, by, bz := int(tx) * 4, int(ty) * 4, int(tz) * 4
            tile := &hdr.tiles[slot]

            emit_tile_greedy(tile, &micro, bx, by, bz, block_lut, scratch, &counts)

            if has_transp {
                for lz in 0 ..< 4 {
                    for ly in 0 ..< 4 {
                        for lx in 0 ..< 4 {
                            blk := tile.blocks[lx + ly * 4 + lz * 16]
                            if blk == BLOCK_AIR do continue
                            info := block_lut[blk & 8191]
                            if (info & LUT_OPAQUE) != 0 do continue

                            p_idx := int(info & LUT_PASS_MASK)
                            for face in 0 ..< 6 {
                                nb := get_face_nb_block(&input.nb_hdrs, tile_nb_lut, slot, lx, ly, lz, face)
                                if nb != BLOCK_AIR {
                                    if (block_lut[nb & 8191] & LUT_OPAQUE) != 0 || nb == blk do continue
                                }
                                ao := compute_face_ao_micro(&micro, lx, ly, lz, face)
                                if counts[p_idx] < len(scratch.quads[p_idx]) {
                                    scratch.quads[p_idx][counts[p_idx]] = pack_quad(bx + lx, by + ly, bz + lz, face, 1, 1, blk, ao)
                                    counts[p_idx] += 1
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    vis_graph = op_compute_cave_vis_graph(hdr, sum, &scratch.bfs_queue, block_lut)
    for p in 0 ..< PASS_COUNT do passes[p] = scratch.quads[p][:counts[p]]
    return passes, neighbor_mask, vis_graph
}

op_pack_rt_voxels_tiled :: proc "contextless" (hdr: ^ck.Chunk_Header, sum: ^Tile_Summary, block_lut: ^[8192]u8, dst: []u32) {
    pack_one :: #force_inline proc "contextless" (block_lut: ^[8192]u8, b: ck.Block) -> u32 {
        if b == 0 do return 0
        info := block_lut[b & 8191]
        if (info & LUT_LIQUID) != 0 do return u32(b) | 0x8000
        if (info & LUT_SOLID)  == 0 do return 0
        return u32(b)
    }

    mem.zero(raw_data(dst), len(dst) * size_of(u32))
    for word_idx in 0 ..< 8 {
        mask := sum.non_empty[word_idx]
        for mask != 0 {
            bit := intrinsics.count_trailing_zeros(mask)
            mask &= mask - 1
            slot := u32(word_idx * 64 + int(bit))
            tx, ty, tz := ck.morton_decode_3d(slot)
            bx, by, bz := int(tx) * 4, int(ty) * 4, int(tz) * 4
            tile := &hdr.tiles[slot]

            for lz in 0 ..< 4 {
                for ly in 0 ..< 4 {
                    row := ly * 4 + lz * 16
                    out := (bx >> 1) + (by + ly) * 16 + (bz + lz) * 512
                    b0 := pack_one(block_lut, tile.blocks[row + 0])
                    b1 := pack_one(block_lut, tile.blocks[row + 1])
                    b2 := pack_one(block_lut, tile.blocks[row + 2])
                    b3 := pack_one(block_lut, tile.blocks[row + 3])
                    dst[out + 0] = b0 | (b1 << 16)
                    dst[out + 1] = b2 | (b3 << 16)
                }
            }
        }
    }
}

op_aabb_in_dist_and_frustum :: #force_inline proc "contextless" (
center: [3]f32, extent: f32, max_dist_sq: f32, planes: [6][4]f32,
) -> bool {
    dx := max(abs(center.x) - extent, 0.0)
    dy := max(abs(center.y) - extent, 0.0)
    dz := max(abs(center.z) - extent, 0.0)
    if dx * dx + dy * dy + dz * dz > max_dist_sq do return false

    for i in 0 ..< 6 {
        p := planes[i]
        d := p[0] * center.x + p[1] * center.y + p[2] * center.z + p[3]
        r := (abs(p[0]) + abs(p[1]) + abs(p[2])) * extent
        if d + r < 0.0 do return false
    }
    return true
}

op_voxel_in_frustum :: #force_inline proc "contextless" (
vx, vy, vz: int, cam_local: [3]f32, planes: [6][4]f32,
) -> bool {
    cx := f32(vx) + 0.5 - cam_local.x
    cy := f32(vy) + 0.5 - cam_local.y
    cz := f32(vz) + 0.5 - cam_local.z
    ext :: f32(0.9)

    for i in 0 ..< 6 {
        if i == 4 do continue
        p := planes[i]
        d := p[0] * cx + p[1] * cy + p[2] * cz + p[3]
        r := (abs(p[0]) + abs(p[1]) + abs(p[2])) * ext
        if d + r < 0.0 do return false
    }
    return true
}

op_compute_start_exit_mask :: proc "contextless" (
hdr: ^ck.Chunk_Header,
sum: ^Tile_Summary,
cam_local: [3]f32,
planes: [6][4]f32,
queue: ^[32768]u16,
block_lut: ^[8192]u8,
) -> u8 {
    if hdr == nil || sum == nil do return 0x3F

    any_non_empty := u64(0)
    for w in sum.non_empty do any_non_empty |= w
    if any_non_empty == 0 do return 0x3F

    visited: [32][32]u32
    for word_idx in 0 ..< 8 {
        mask := sum.non_empty[word_idx]
        for mask != 0 {
            bit := intrinsics.count_trailing_zeros(mask)
            mask &= mask - 1
            slot := u32(word_idx * 64 + int(bit))
            tx, ty, tz := ck.morton_decode_3d(slot)
            bx, by, bz := int(tx) * 4, int(ty) * 4, int(tz) * 4

            if mask_test_bit(&sum.full_opaque, slot) {
                fill := u32(0xF) << u32(bx)
                for lz in 0 ..< 4 do for ly in 0 ..< 4 do visited[bz + lz][by + ly] |= fill
            } else {
                tile := &hdr.tiles[slot]
                for lz in 0 ..< 4 {
                    for ly in 0 ..< 4 {
                        m: u32 = 0
                        row := ly * 4 + lz * 16
                        for lx in 0 ..< 4 {
                            if is_opaque_block_lut(block_lut, tile.blocks[row + lx]) do m |= u32(1) << u32(lx)
                        }
                        visited[bz + lz][by + ly] |= m << u32(bx)
                    }
                }
            }
        }
    }

    cx := clamp(int(cam_local.x), 0, 31)
    cy := clamp(int(cam_local.y), 0, 31)
    cz := clamp(int(cam_local.z), 0, 31)

    head, tail := 0, 0
    for dz in -1 ..= 1 {
        nz := cz + dz
        if uint(nz) >= 32 do continue
        for dy in -1 ..= 1 {
            ny := cy + dy
            if uint(ny) >= 32 do continue
            for dx in -1 ..= 1 {
                nx := cx + dx
                if uint(nx) >= 32 do continue
                bit := u32(1) << u32(nx)
                if (visited[nz][ny] & bit) == 0 {
                    visited[nz][ny] |= bit
                    queue[tail] = u16(nx | (ny << 5) | (nz << 10))
                    tail += 1
                }
            }
        }
    }

    dx := [6]int{1, -1, 0, 0, 0, 0}
    dy := [6]int{0, 0, 1, -1, 0, 0}
    dz := [6]int{0, 0, 0, 0, 1, -1}
    exit_mask: u8 = 0

    for head < tail {
        v := int(queue[head])
        head += 1
        vx, vy, vz := v & 31, (v >> 5) & 31, (v >> 10) & 31

        if vx == 31 do exit_mask |= 1 << 0
        if vx == 0  do exit_mask |= 1 << 1
        if vy == 31 do exit_mask |= 1 << 2
        if vy == 0  do exit_mask |= 1 << 3
        if vz == 31 do exit_mask |= 1 << 4
        if vz == 0  do exit_mask |= 1 << 5
        if exit_mask == 0x3F do return 0x3F

        for d in 0 ..< 6 {
            nx, ny, nz := vx + dx[d], vy + dy[d], vz + dz[d]
            if uint(nx) >= 32 || uint(ny) >= 32 || uint(nz) >= 32 do continue
            nb_bit := u32(1) << u32(nx)
            if (visited[nz][ny] & nb_bit) != 0 do continue
            visited[nz][ny] |= nb_bit
            if !op_voxel_in_frustum(nx, ny, nz, cam_local, planes) do continue
            queue[tail] = u16(nx | (ny << 5) | (nz << 10))
            tail += 1
        }
    }
    return exit_mask
}

// ============================================================================
// [Operations :: Классический мешинг (совместимость)]
// ============================================================================

@(private = "file")
pad_idx :: #force_inline proc "contextless" (x, y, z: int) -> int {
    return (x + 1) + (y + 1) * MESH_PAD + (z + 1) * MESH_PAD2
}

@(private = "file")
fill_interior :: proc "contextless" (dst: ^[MESH_PAD3]ck.Block, hdr: ^ck.Chunk_Header) {
    for slot in 0 ..< ck.TILES_PER_CHUNK {
        tx, ty, tz := ck.morton_decode_3d(u32(slot))
        tile := &hdr.tiles[slot]
        bx, by, bz := int(tx) * ck.TILE_EDGE, int(ty) * ck.TILE_EDGE, int(tz) * ck.TILE_EDGE
        for iz in 0 ..< ck.TILE_EDGE {
            for iy in 0 ..< ck.TILE_EDGE {
                row := pad_idx(bx, by + iy, bz + iz)
                src := iy * ck.TILE_EDGE + iz * ck.TILE_EDGE * ck.TILE_EDGE
                for ix in 0 ..< ck.TILE_EDGE {
                    dst[row + ix] = tile.blocks[src + ix]
                }
            }
        }
    }
}

@(private = "file")
fill_border :: proc(dst: ^[MESH_PAD3]ck.Block, store: ^ck.Chunk_Store, hdr: ^ck.Chunk_Header) -> (mask: u32) {
    dirs := NEIGHBOR_DIRS
    for d in 0 ..< 6 {
        nb := ck.chunk_find(store, hdr.coord + dirs[d])
        if nb != nil do mask |= u32(1) << u32(d)

        axis := d >> 1
        u, v := (axis + 1) % 3, (axis + 2) % 3
        plus := (d & 1) == 0
        pad_layer := ck.CHUNK_EDGE if plus else -1
        src_layer := 0 if plus else ck.CHUNK_EDGE - 1

        for b in 0 ..< ck.CHUNK_EDGE {
            for a in 0 ..< ck.CHUNK_EDGE {
                p, s: [3]int
                p[axis], p[u], p[v] = pad_layer, a, b
                s[axis], s[u], s[v] = src_layer, a, b

                val := MISSING_FILL
                if nb != nil do val = ck.chunk_get_block(nb, s.x, s.y, s.z)
                dst[pad_idx(p.x, p.y, p.z)] = val
            }
        }
    }
    return
}

@(private = "file")
block_render_props :: #force_inline proc "contextless" (view: ct.Blocks_Read_View, b: ck.Block) -> (pass: ct.Mesh_Pass, is_opaque: bool) {
    if b == BLOCK_AIR do return .Opaque, false
    if int(b) >= len(view.hot) do return .Opaque, true
    hp := view.hot[b]
    return hp.mesh_pass, op_tag_mask_has(hp.tags, view.core_tags.opaque)
}

@(private = "file")
is_ao_occluder :: #force_inline proc "contextless" (view: ct.Blocks_Read_View, b: ck.Block) -> bool {
    if b == BLOCK_AIR do return false
    _, is_opaque := block_render_props(view, b)
    return is_opaque
}

@(private = "file")
compute_face_ao :: #force_inline proc "contextless" (view: ct.Blocks_Read_View, pad: ^[MESH_PAD3]ck.Block, x, y, z, face: int) -> u32 {
    n := FACE_NORMALS[face]
    w := FACE_BASIS_W[face]
    h := FACE_BASIS_H[face]

    bx, by, bz := x + n[0], y + n[1], z + n[2]
    ao_packed: u32 = 0

    for cv in 0 ..< 2 {
        dv := -1 if cv == 0 else 1
        for cu in 0 ..< 2 {
            du := -1 if cu == 0 else 1
            s1 := is_ao_occluder(view, pad[pad_idx(bx + du * w[0], by + du * w[1], bz + du * w[2])])
            s2 := is_ao_occluder(view, pad[pad_idx(bx + dv * h[0], by + dv * h[1], bz + dv * h[2])])
            cn := is_ao_occluder(view, pad[pad_idx(bx + du * w[0] + dv * h[0], by + du * w[1] + dv * h[1], bz + du * w[2] + dv * h[2])])

            ao := u32(0) if (s1 && s2) else u32(3 - (int(s1) + int(s2) + int(cn)))
            corner_idx := u32(cu + cv * 2)
            ao_packed |= ao << (corner_idx * 2)
        }
    }
    return ao_packed
}

@(private = "file")
should_draw_face :: #force_inline proc "contextless" (view: ct.Blocks_Read_View, b, nb: ck.Block, b_opaque: bool) -> bool {
    if nb == BLOCK_AIR do return true
    _, nb_opaque := block_render_props(view, nb)
    if nb_opaque do return false
    if !b_opaque && nb == b do return false
    return true
}

op_meshing :: proc(view: ct.Blocks_Read_View, store: ^ck.Chunk_Store, scratch: ^Mesh_Scratch, input: ^ck.Chunk_Header) -> (passes: [PASS_COUNT][]u64, neighbor_mask: u32) {
    pad := &scratch.padded
    fill_interior(pad, input)
    neighbor_mask = fill_border(pad, store, input)

    counts: [PASS_COUNT]int
    for z in 0 ..< ck.CHUNK_EDGE {
        for y in 0 ..< ck.CHUNK_EDGE {
            for x in 0 ..< ck.CHUNK_EDGE {
                i := pad_idx(x, y, z)
                b := pad[i]
                if b == BLOCK_AIR do continue

                pass, b_opaque := block_render_props(view, b)
                p_idx := int(pass)
                out := &scratch.quads[p_idx]

                if should_draw_face(view, b, pad[i + 1],         b_opaque) { out[counts[p_idx]] = pack_quad(x, y, z, FACE_XP, 1, 1, b, compute_face_ao(view, pad, x, y, z, FACE_XP)); counts[p_idx] += 1 }
                if should_draw_face(view, b, pad[i - 1],         b_opaque) { out[counts[p_idx]] = pack_quad(x, y, z, FACE_XM, 1, 1, b, compute_face_ao(view, pad, x, y, z, FACE_XM)); counts[p_idx] += 1 }
                if should_draw_face(view, b, pad[i + MESH_PAD],  b_opaque) { out[counts[p_idx]] = pack_quad(x, y, z, FACE_YP, 1, 1, b, compute_face_ao(view, pad, x, y, z, FACE_YP)); counts[p_idx] += 1 }
                if should_draw_face(view, b, pad[i - MESH_PAD],  b_opaque) { out[counts[p_idx]] = pack_quad(x, y, z, FACE_YM, 1, 1, b, compute_face_ao(view, pad, x, y, z, FACE_YM)); counts[p_idx] += 1 }
                if should_draw_face(view, b, pad[i + MESH_PAD2], b_opaque) { out[counts[p_idx]] = pack_quad(x, y, z, FACE_ZP, 1, 1, b, compute_face_ao(view, pad, x, y, z, FACE_ZP)); counts[p_idx] += 1 }
                if should_draw_face(view, b, pad[i - MESH_PAD2], b_opaque) { out[counts[p_idx]] = pack_quad(x, y, z, FACE_ZM, 1, 1, b, compute_face_ao(view, pad, x, y, z, FACE_ZM)); counts[p_idx] += 1 }
            }
        }
    }

    for p in 0 ..< PASS_COUNT {
        passes[p] = scratch.quads[p][:counts[p]]
    }
    return passes, neighbor_mask
}

op_pack_rt_voxels :: proc "contextless" (view: ct.Blocks_Read_View, pad: ^[MESH_PAD3]ck.Block, dst: []u32) {
    pack_one :: #force_inline proc "contextless" (view: ct.Blocks_Read_View, b: ck.Block) -> u32 {
        if b == 0 do return 0
        if int(b) < len(view.hot) {
            tags := view.hot[b].tags
            if op_tag_mask_has(tags, view.core_tags.liquid) do return u32(b) | 0x8000
            if !op_tag_mask_has(tags, view.core_tags.solid) do return 0
        }
        return u32(b)
    }

    out_idx := 0
    for z in 0 ..< ck.CHUNK_EDGE {
        for y in 0 ..< ck.CHUNK_EDGE {
            row := pad_idx(0, y, z)
            for x := 0; x < ck.CHUNK_EDGE; x += 2 {
                b0 := pack_one(view, pad[row + x])
                b1 := pack_one(view, pad[row + x + 1])
                dst[out_idx] = b0 | (b1 << 16)
                out_idx += 1
            }
        }
    }
}