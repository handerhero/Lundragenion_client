package assets

import "core:image"
import "core:mem"

downsample_tile_isolated :: proc "contextless" (src: []byte, src_dim: int, dst: []byte) {
    dst_dim := src_dim / 2
    for y in 0 ..< dst_dim {
        for x in 0 ..< dst_dim {
            sx, sy := x * 2, y * 2
            i0 := (sy * src_dim + sx) * 4
            i1 := (sy * src_dim + (sx + 1)) * 4
            i2 := ((sy + 1) * src_dim + sx) * 4
            i3 := ((sy + 1) * src_dim + (sx + 1)) * 4

            p0_r, p0_g, p0_b, p0_a := u32(src[i0+0]), u32(src[i0+1]), u32(src[i0+2]), u32(src[i0+3])
            p1_r, p1_g, p1_b, p1_a := u32(src[i1+0]), u32(src[i1+1]), u32(src[i1+2]), u32(src[i1+3])
            p2_r, p2_g, p2_b, p2_a := u32(src[i2+0]), u32(src[i2+1]), u32(src[i2+2]), u32(src[i2+3])
            p3_r, p3_g, p3_b, p3_a := u32(src[i3+0]), u32(src[i3+1]), u32(src[i3+2]), u32(src[i3+3])

            total_a := p0_a + p1_a + p2_a + p3_a
            out_a := u8(total_a / 4)

            out_r, out_g, out_b: u8
            if total_a > 0 {
                out_r = u8((p0_r * p0_a + p1_r * p1_a + p2_r * p2_a + p3_r * p3_a) / total_a)
                out_g = u8((p0_g * p0_a + p1_g * p1_a + p2_g * p2_a + p3_g * p3_a) / total_a)
                out_b = u8((p0_b * p0_a + p1_b * p1_a + p2_b * p2_a + p3_b * p3_a) / total_a)
            }

            dst_idx := (y * dst_dim + x) * 4
            dst[dst_idx + 0] = out_r
            dst[dst_idx + 1] = out_g
            dst[dst_idx + 2] = out_b
            dst[dst_idx + 3] = out_a
        }
    }
}

generate_tile_mips :: proc "contextless" (p: ^Tile_Pyramid) {
    dim := 16
    for lvl in 0 ..< MIP_LEVELS_COUNT - 1 {
        downsample_tile_isolated(p.mips[lvl], dim, p.mips[lvl + 1])
        dim /= 2
    }
}

extract_face_to_mip0 :: proc "contextless" (src: ^image.Image, face_idx: int, dst_mip0: []byte) {
    src_y_offset := face_idx * 16
    for y in 0 ..< 16 {
        for x in 0 ..< 16 {
            src_idx := ((src_y_offset + y) * src.width + x) * src.channels
            dst_idx := (y * 16 + x) * 4
            switch src.channels {
            case 4:
                dst_mip0[dst_idx + 0] = src.pixels[src_idx + 0]
                dst_mip0[dst_idx + 1] = src.pixels[src_idx + 1]
                dst_mip0[dst_idx + 2] = src.pixels[src_idx + 2]
                dst_mip0[dst_idx + 3] = src.pixels[src_idx + 3]
            case 3:
                dst_mip0[dst_idx + 0] = src.pixels[src_idx + 0]
                dst_mip0[dst_idx + 1] = src.pixels[src_idx + 1]
                dst_mip0[dst_idx + 2] = src.pixels[src_idx + 2]
                dst_mip0[dst_idx + 3] = 255
            case 1:
                v := src.pixels[src_idx]
                dst_mip0[dst_idx + 0] = v
                dst_mip0[dst_idx + 1] = v
                dst_mip0[dst_idx + 2] = v
                dst_mip0[dst_idx + 3] = 255
            }
        }
    }
}

fill_missing_tile_mip0 :: proc "contextless" (dst_mip0: []byte) {
    for y in 0 ..< 16 {
        for x in 0 ..< 16 {
            idx := (y * 16 + x) * 4
            if ((x / 8) + (y / 8)) % 2 == 0 {
                dst_mip0[idx + 0] = 255; dst_mip0[idx + 1] = 0; dst_mip0[idx + 2] = 255; dst_mip0[idx + 3] = 255
            } else {
                dst_mip0[idx + 0] = 0;   dst_mip0[idx + 1] = 0; dst_mip0[idx + 2] = 0;   dst_mip0[idx + 3] = 255
            }
        }
    }
}

blit_pyramid_to_atlas :: proc "contextless" (atlas: ^Atlas, pyramid: ^Tile_Pyramid, slot: int) {
    tile_col := slot % TILES_PER_ROW
    tile_row := slot / TILES_PER_ROW
    tile_size := 16
    for lvl in 0 ..< MIP_LEVELS_COUNT {
        dst_img := atlas.levels[lvl]
        src_buf := pyramid.mips[lvl]
        start_x, start_y := tile_col * tile_size, tile_row * tile_size
        for y in 0 ..< tile_size {
            src_row := y * tile_size * 4
            dst_row := ((start_y + y) * dst_img.width + start_x) * 4
            mem.copy(&dst_img.pixels[dst_row], &src_buf[src_row], tile_size * 4)
        }
        tile_size /= 2
    }
}

op_block_name_to_path_into :: proc "contextless" (buf: []u8, textures_dir, block_name: string) -> (string, bool) {
    clean_name := block_name
    for i in 0 ..< len(block_name) {
        if block_name[i] == ':' {
            clean_name = block_name[i + 1:]
            break
        }
    }
    ext := ".png"
    need := len(textures_dir) + 1 + len(clean_name) + len(ext)
    if need > len(buf) do return "", false

    off := 0
    for i in 0 ..< len(textures_dir) { buf[off] = textures_dir[i]; off += 1 }
    buf[off] = '/'; off += 1
    for i in 0 ..< len(clean_name)   { buf[off] = clean_name[i];   off += 1 }
    for i in 0 ..< len(ext)          { buf[off] = ext[i];          off += 1 }
    return string(buf[:off]), true
}

op_next_line :: proc "contextless" (text: string, cursor: ^int) -> (line: string, ok: bool) {
    if cursor^ >= len(text) do return "", false
    start := cursor^
    end := start
    for end < len(text) && text[end] != '\n' do end += 1
    cursor^ = end < len(text) ? end + 1 : end
    return text[start:end], true
}

op_trim_ascii :: proc "contextless" (s: string) -> string {
    start, end := 0, len(s)
    for start < end && (s[start] == ' ' || s[start] == '\t' || s[start] == '\r' || s[start] == '\n') do start += 1
    for end > start && (s[end-1] == ' ' || s[end-1] == '\t' || s[end-1] == '\r' || s[end-1] == '\n') do end -= 1
    return s[start:end]
}

op_next_space_token :: proc "contextless" (s: string, cursor: ^int) -> (tok: string, ok: bool) {
    n := len(s)
    i := cursor^
    for i < n && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r') do i += 1
    if i >= n { cursor^ = i; return "", false }
    start := i
    for i < n && s[i] != ' ' && s[i] != '\t' && s[i] != '\r' do i += 1
    cursor^ = i
    return s[start:i], true
}

op_parse_int_ascii :: proc "contextless" (s: string) -> (val: int, ok: bool) {
    if len(s) == 0 do return 0, false
    i := 0
    sign := 1
    if s[0] == '-' { sign = -1; i = 1 } else if s[0] == '+' { i = 1 }
    if i >= len(s) do return 0, false
    res := 0
    for i < len(s) {
        c := s[i]
        if c < '0' || c > '9' do return 0, false
        res = res * 10 + int(c - '0')
        i += 1
    }
    return sign * res, true
}

op_parse_f32_ascii :: proc "contextless" (s: string) -> (val: f32, ok: bool) {
    if len(s) == 0 do return 0, false
    i := 0
    n := len(s)
    sign := f64(1.0)
    if s[i] == '-' { sign = -1.0; i += 1 } else if s[i] == '+' { i += 1 }
    if i >= n do return 0, false

    acc := f64(0.0)
    digits := 0
    for i < n && s[i] >= '0' && s[i] <= '9' {
        acc = acc * 10.0 + f64(s[i] - '0')
        i += 1
        digits += 1
    }
    if i < n && s[i] == '.' {
        i += 1
        frac := f64(0.1)
        for i < n && s[i] >= '0' && s[i] <= '9' {
            acc += f64(s[i] - '0') * frac
            frac *= 0.1
            i += 1
            digits += 1
        }
    }
    if digits == 0 do return 0, false
    if i < n && (s[i] == 'e' || s[i] == 'E') {
        i += 1
        esign := 1
        if i < n && s[i] == '-' { esign = -1; i += 1 } else if i < n && s[i] == '+' { i += 1 }
        exp := 0
        edigits := 0
        for i < n && s[i] >= '0' && s[i] <= '9' {
            exp = exp * 10 + int(s[i] - '0')
            i += 1
            edigits += 1
        }
        if edigits == 0 do return 0, false
        pow10 := f64(1.0)
        for _ in 0 ..< exp do pow10 *= 10.0
        acc = acc / pow10 if esign < 0 else acc * pow10
    }
    if i != n do return 0, false
    return f32(sign * acc), true
}

op_parse_obj_face_index :: proc "contextless" (token: string) -> (idx: int, ok: bool) {
    head := token
    for i in 0 ..< len(token) {
        if token[i] == '/' {
            head = token[:i]
            break
        }
    }
    return op_parse_int_ascii(head)
}

op_parse_obj_v_line :: proc "contextless" (line: string) -> (pos: [3]f32, ok: bool) {
    cur := 0
    tag, tok_ok := op_next_space_token(line, &cur)
    if !tok_ok || tag != "v" do return {}, false
    sx, okx := op_next_space_token(line, &cur)
    sy, oky := op_next_space_token(line, &cur)
    sz, okz := op_next_space_token(line, &cur)
    if !okx || !oky || !okz do return {}, false
    x, px := op_parse_f32_ascii(sx)
    y, py := op_parse_f32_ascii(sy)
    z, pz := op_parse_f32_ascii(sz)
    if !px || !py || !pz do return {}, false
    return [3]f32{x, y, z}, true
}

op_parse_obj_f_line :: proc "contextless" (line: string, out_indices: ^[4]int) -> (count: int, ok: bool) {
    cur := 0
    tag, tok_ok := op_next_space_token(line, &cur)
    if !tok_ok || tag != "f" do return 0, false
    for count < 4 {
        tok, has := op_next_space_token(line, &cur)
        if !has do break
        idx, iok := op_parse_obj_face_index(tok)
        if !iok do return 0, false
        out_indices[count] = idx
        count += 1
    }
    return count, count >= 3
}