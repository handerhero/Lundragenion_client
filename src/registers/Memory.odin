package registers

import "core:encoding/json"
import "core:os"
import "core:strings"

// ============================================================================
// [Memory :: Physical] — Аллокация, рост контейнеров, освобождение памяти
// ============================================================================
// Выход уровня пакета (Фаза Exit — строго слой Memory, zero-init safe)
registry_exit :: proc(r: ^Registry($Id)) {
    if r == nil do return
    mem_props_destroy(&r.props)
    mem_id_registry_destroy(&r.ids)
}

// Фаза 3b (Exit): исключительно освобождение памяти (zero-init safe).
blocks_exit :: proc(s: ^Blocks_State) {
    mem_blocks_state_destroy(s)
}

mem_id_registry_init :: proc(r: ^Id_Registry($Id), max_count := MAX_ENTITY_DEFAULT) {
    mem_id_registry_destroy(r)
    r.max_count = max_count > 0 ? max_count : MAX_ENTITY_DEFAULT
}

mem_id_registry_destroy :: proc(r: ^Id_Registry($Id)) {
    if r == nil do return
    for n in r.names do delete(n)
    delete(r.names)
    delete(r.by_name)
    r^ = {}
}

mem_id_alloc_entry :: proc(r: ^Id_Registry($Id), name: string) -> (id: Id, ok: bool) {
    if r == nil do return 0, false
    if existing, found := r.by_name[name]; found {
        return existing, true
    }
    limit := r.max_count > 0 ? r.max_count : MAX_ENTITY_DEFAULT
    if len(r.names) >= limit {
        return 0, false
    }
    id = Id(len(r.names))
    owned := strings.clone(name)
    append(&r.names, owned)
    r.by_name[owned] = id
    return id, true
}

mem_props_init :: proc(p: ^Props_Registry($Id)) {
    mem_props_destroy(p)
    mem_id_registry_init(&p.categories, MAX_CATEGORIES)
}

mem_props_destroy :: proc(p: ^Props_Registry($Id)) {
    if p == nil do return
    mem_id_registry_destroy(&p.categories)

    for &cats in p.entry_cats do delete(cats)
    delete(p.entry_cats)

    for &pool in p.pools {
        if pool.mem.destroy != nil do pool.mem.destroy(pool.impl)
        delete(pool.name)
        delete(pool.json_key)
    }
    delete(p.pools)
    delete(p.pool_by_name)
    delete(p.pool_by_type)
    delete(p.pool_by_key)
    p^ = {}
}

mem_props_sync_capacity :: proc(p: ^Props_Registry($Id), entity_count: int) {
    if p == nil do return
    if entity_count > len(p.entry_cats) {
        resize(&p.entry_cats, entity_count)
    }
}

mem_entry_append_category :: proc(p: ^Props_Registry($Id), id: Id, cat: Category_Id) {
    if p == nil do return
    idx := int(id)
    if idx >= len(p.entry_cats) {
        resize(&p.entry_cats, idx + 1)
    }
    for existing in p.entry_cats[idx] {
        if existing == cat do return
    }
    append(&p.entry_cats[idx], cat)
}

mem_pool_alloc_entry :: proc(p: ^Sparse_Pool($T), id: u32) -> (dst: rawptr, ok: bool) {
    if p == nil do return nil, false
    if int(id) >= len(p.sparse) {
        old := len(p.sparse)
        resize(&p.sparse, int(id) + 1)
        for i in old..<len(p.sparse) do p.sparse[i] = NONE_INDEX
    }
    d := p.sparse[id]
    if d == NONE_INDEX {
        d = u32(len(p.data))
        p.sparse[id] = d
        append(&p.dense_ids, id)
        append(&p.data, T{})
        append(&p.is_explicit, false)
    }
    return &p.data[d], true
}

mem_pool_alloc_cat :: proc(p: ^Sparse_Pool($T), cat: Category_Id) -> (dst: rawptr, ok: bool) {
    if p == nil do return nil, false
    idx := int(cat)
    if idx >= len(p.cat_data) {
        resize(&p.cat_data, idx + 1)
        resize(&p.cat_has, idx + 1)
    }
    p.cat_has[idx] = true
    return &p.cat_data[idx], true
}

mem_pool_destroy :: proc(p: ^Sparse_Pool($T)) {
    if p == nil do return
    delete(p.sparse)
    delete(p.dense_ids)
    delete(p.data)
    delete(p.is_explicit)
    delete(p.cat_has)
    delete(p.cat_data)
    free(p)
}

mem_pool_register :: proc(
p: ^Props_Registry($Id),
$T: typeid,
comp_name: string,
json_key: string,
ops: Pool_Ops,
) -> (cid: Component_Id, ok: bool) {
    if p == nil do return 0, false
    if existing, found := p.pool_by_name[comp_name]; found {
        return existing, true
    }
    if len(p.pools) >= MAX_COMPONENTS {
        return 0, false
    }

    pool := new(Sparse_Pool(T))
    cid = Component_Id(len(p.pools))
    key := len(json_key) > 0 ? json_key : comp_name

    any_p := Any_Pool{
        id       = cid,
        name     = strings.clone(comp_name),
        json_key = strings.clone(key),
        type     = typeid_of(T),
        impl     = pool,
        ops      = ops,
        mem = Pool_Mem{
            alloc_entry = proc(raw: rawptr, id: u32) -> (rawptr, bool) {
                return mem_pool_alloc_entry((^Sparse_Pool(T))(raw), id)
            },
            alloc_cat = proc(raw: rawptr, cat: Category_Id) -> (rawptr, bool) {
                return mem_pool_alloc_cat((^Sparse_Pool(T))(raw), cat)
            },
            destroy = proc(raw: rawptr) {
                mem_pool_destroy((^Sparse_Pool(T))(raw))
            },
        },
    }

    append(&p.pools, any_p)
    p.pool_by_name[any_p.name]     = cid
    p.pool_by_type[typeid_of(T)]   = cid
    p.pool_by_key[any_p.json_key]  = cid
    return cid, true
}

mem_hot_blocks_resize :: proc(s: ^Blocks_State, count: int) -> bool {
    if s == nil do return false
    resize(&s.hot, count)
    return true
}

mem_blocks_state_destroy :: proc(s: ^Blocks_State) {
    if s == nil do return
    delete(s.hot)
    mem_props_destroy(&s.blocks.props)
    mem_id_registry_destroy(&s.blocks.ids)
    mem_id_registry_destroy(&s.tags)
    s^ = {}
}

// Вспомогательные скретч-контейнеры (для сортировки ключей и отслеживания дубликатов)
mem_scratch_strings_init :: proc(sc: ^Scratch_Strings, owned := false) {
    if sc == nil do return
    mem_scratch_strings_destroy(sc)
    sc.owned = owned
}

mem_scratch_strings_push :: proc(sc: ^Scratch_Strings, s: string) {
    if sc == nil do return
    val := sc.owned ? strings.clone(s) : s
    append(&sc.items, val)
}

mem_scratch_strings_clear :: proc(sc: ^Scratch_Strings) {
    if sc == nil do return
    if sc.owned {
        for s in sc.items do delete(s)
    }
    clear(&sc.items)
}

mem_scratch_strings_destroy :: proc(sc: ^Scratch_Strings) {
    if sc == nil do return
    if sc.owned {
        for s in sc.items do delete(s)
    }
    delete(sc.items)
    sc^ = {}
}

mem_id_set_put :: proc(set: ^Id_Set, id: u32) {
    if set == nil do return
    set.items[id] = {}
}

mem_id_set_destroy :: proc(set: ^Id_Set) {
    if set == nil do return
    delete(set.items)
    set^ = {}
}

// ============================================================================
// [Memory :: Resources] — Файловые дескрипторы, парсинг и сериализация буферов
// ============================================================================

res_path_exists :: proc(path: string) -> bool {
    return len(path) > 0 && os.exists(path)
}

res_file_read :: proc(path: string) -> (data: []u8, ok: bool) {
    raw, err := os.read_entire_file_from_path(path, context.allocator)
    if err != nil do return nil, false
    return raw, true
}

res_file_free :: proc(data: []u8) {
    if data != nil do delete(data)
}

res_json_parse_sjson :: proc(data: []u8) -> (root: json.Value, ok: bool) {
    val, jerr := json.parse(data, spec = .SJSON)
    if jerr != .None do return nil, false
    return val, true
}

res_json_free :: proc(root: ^json.Value) {
    if root != nil && root^ != nil {
        json.destroy_value(root^)
        root^ = nil
    }
}

res_write_palette_lines :: proc(path: string, names: []string) -> bool {
    sb: strings.Builder
    strings.builder_init(&sb)
    defer strings.builder_destroy(&sb)

    for n in names {
        strings.write_string(&sb, n)
        strings.write_byte(&sb, '\n')
    }

    fd, err := os.open(path, os.O_WRONLY | os.O_CREATE | os.O_TRUNC, transmute(os.Permissions)u32(0o644))
    if err != nil do return false
    defer os.close(fd)

    _, werr := os.write(fd, transmute([]byte)strings.to_string(sb))
    return werr == nil
}

res_collect_sjson_files :: proc(path: string, out: ^Scratch_Strings) -> bool {
    if out == nil do return false
    if os.is_file(path) {
        mem_scratch_strings_push(out, path)
        return true
    }
    if !os.is_dir(path) do return false

    w := os.walker_create(path)
    defer os.walker_destroy(&w)

    for info in os.walker_walk(&w) {
        if _, werr := os.walker_error(&w); werr != nil do continue
        if info.type != .Regular do continue
        if strings.ends_with(info.fullpath, ".sjson") ||
        strings.ends_with(info.fullpath, ".json5") ||
        strings.ends_with(info.fullpath, ".json") {
            mem_scratch_strings_push(out, info.fullpath)
        }
    }
    return true
}