package assets

import "core:fmt"
import "core:image"
import _ "core:image/png"
import "core:os"

// ============================================================================
// [Memory :: Physical]
// ============================================================================

atlas_alloc_levels :: proc(atlas: ^Atlas) {
    if atlas == nil do return
    size := 4096
    for lvl in 0 ..< MIP_LEVELS_COUNT {
        atlas.levels[lvl] = new_rgba_image(size, size)
        size /= 2
    }
}

atlas_destroy :: proc(atlas: ^Atlas) {
    if atlas == nil do return
    for &img in atlas.levels {
        if img != nil {
            image.destroy(img)
            img = nil
        }
    }
}

new_rgba_image :: proc(w, h: int) -> ^image.Image {
    img := new(image.Image)
    img.width = w
    img.height = h
    img.channels = 4
    img.depth = 8
    img.pixels = make([dynamic]u8, w * h * 4)
    return img
}

tile_pyramid_init :: proc() -> Tile_Pyramid {
    p: Tile_Pyramid
    size := 16
    for lvl in 0 ..< MIP_LEVELS_COUNT {
        p.mips[lvl] = make([]byte, size * size * 4)
        size /= 2
    }
    return p
}

tile_pyramid_destroy :: proc(p: ^Tile_Pyramid) {
    if p == nil do return
    for lvl in 0 ..< MIP_LEVELS_COUNT {
        delete(p.mips[lvl])
        p.mips[lvl] = nil
    }
}

mem_obj_verts_init :: proc() -> [dynamic]Obj_Vertex {
    return make([dynamic]Obj_Vertex)
}

mem_obj_verts_push :: proc(verts: ^[dynamic]Obj_Vertex, v: Obj_Vertex) {
    append(verts, v)
}

mem_obj_temp_pos_init :: proc() -> [dynamic][3]f32 {
    return make([dynamic][3]f32, context.temp_allocator)
}

mem_obj_temp_pos_push :: proc(positions: ^[dynamic][3]f32, pos: [3]f32) {
    append(positions, pos)
}

// ============================================================================
// [Memory :: Resources]
// ============================================================================

load_image_from_file :: proc(path: string) -> ^image.Image {
    img, err := image.load_from_file(path, {}, context.allocator)
    if err != nil {
        fmt.println("Ошибка при загрузке изображения:", err)
        return nil
    }
    return img
}

res_image_destroy :: proc(img: ^image.Image) {
    if img != nil do image.destroy(img)
}

mem_read_file_temp :: proc(path: string) -> ([]u8, bool) {
    data, err := os.read_entire_file(path, context.temp_allocator)
    if err != {} {
        fmt.eprintfln("[OBJ Loader] Не удалось прочитать файл: %s", path)
        return nil, false
    }
    return data, true
}