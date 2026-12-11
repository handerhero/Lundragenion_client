package assets

import "core:fmt"

build_block_texture_atlas :: proc(textures_dir: string, block_names: []string) -> (atlas: Atlas, ok: bool) {
    atlas_alloc_levels(&atlas)

    tile_pyr := tile_pyramid_init()
    defer tile_pyramid_destroy(&tile_pyr)

    missing_pyr := tile_pyramid_init()
    defer tile_pyramid_destroy(&missing_pyr)

    fill_missing_tile_mip0(missing_pyr.mips[0])
    generate_tile_mips(&missing_pyr)

    path_buf: [512]u8
    for name, id in block_names {
        start_slot := id * FACES_PER_BLOCK
        if start_slot + FACES_PER_BLOCK > MAX_TILES {
            fmt.eprintln("[ATLAS] Лимит слотов атласа (65536) исчерпан!")
            break
        }
        if id == 0 || name == "base:air" do continue

        tex_path, path_ok := op_block_name_to_path_into(path_buf[:], textures_dir, name)
        if !path_ok {
            for f in 0 ..< FACES_PER_BLOCK do blit_pyramid_to_atlas(&atlas, &missing_pyr, start_slot + f)
            continue
        }

        src_img := load_image_from_file(tex_path)
        if src_img == nil {
            fmt.eprintf("[ATLAS] Текстура не найдена: '%s' (блок id %d '%s'). Установлена заглушка.\n", tex_path, id, name)
            for f in 0 ..< FACES_PER_BLOCK do blit_pyramid_to_atlas(&atlas, &missing_pyr, start_slot + f)
            continue
        }
        defer res_image_destroy(src_img)

        if src_img.width != SOURCE_TEX_WIDTH || src_img.height != SOURCE_TEX_HEIGHT {
            fmt.eprintf("[ATLAS] Ошибка разрешения '%s': ожидалось %dx%d, получено %dx%d. Установлена заглушка.\n",
            tex_path, SOURCE_TEX_WIDTH, SOURCE_TEX_HEIGHT, src_img.width, src_img.height)
            for f in 0 ..< FACES_PER_BLOCK do blit_pyramid_to_atlas(&atlas, &missing_pyr, start_slot + f)
            continue
        }

        for f in 0 ..< FACES_PER_BLOCK {
            extract_face_to_mip0(src_img, f, tile_pyr.mips[0])
            generate_tile_mips(&tile_pyr)
            blit_pyramid_to_atlas(&atlas, &tile_pyr, start_slot + f)
        }
    }

    return atlas, true
}

load_obj_model :: proc(filepath: string, default_color := [3]f32{1.0, 1.0, 1.0}) -> (vertices: [dynamic]Obj_Vertex, ok: bool) {
    data, read_ok := mem_read_file_temp(filepath)
    if !read_ok do return nil, false

    vertices = mem_obj_verts_init()
    temp_positions := mem_obj_temp_pos_init()

    text := string(data)
    cursor := 0
    for {
        raw_line, has_line := op_next_line(text, &cursor)
        if !has_line do break
        line := op_trim_ascii(raw_line)
        if len(line) == 0 || line[0] == '#' do continue

        if pos, v_ok := op_parse_obj_v_line(line); v_ok {
            mem_obj_temp_pos_push(&temp_positions, pos)
            continue
        }

        indices: [4]int
        if cnt, f_ok := op_parse_obj_f_line(line, &indices); f_ok {
            n_pos := len(temp_positions)
            i0, i1, i2 := indices[0], indices[1], indices[2]
            if i0 > 0 && i0 <= n_pos && i1 > 0 && i1 <= n_pos && i2 > 0 && i2 <= n_pos {
                mem_obj_verts_push(&vertices, Obj_Vertex{pos = temp_positions[i0 - 1], color = default_color})
                mem_obj_verts_push(&vertices, Obj_Vertex{pos = temp_positions[i1 - 1], color = default_color})
                mem_obj_verts_push(&vertices, Obj_Vertex{pos = temp_positions[i2 - 1], color = default_color})
            }
            if cnt == 4 {
                i3 := indices[3]
                if i0 > 0 && i0 <= n_pos && i2 > 0 && i2 <= n_pos && i3 > 0 && i3 <= n_pos {
                    mem_obj_verts_push(&vertices, Obj_Vertex{pos = temp_positions[i0 - 1], color = default_color})
                    mem_obj_verts_push(&vertices, Obj_Vertex{pos = temp_positions[i2 - 1], color = default_color})
                    mem_obj_verts_push(&vertices, Obj_Vertex{pos = temp_positions[i3 - 1], color = default_color})
                }
            }
        }
    }
    return vertices, true
}