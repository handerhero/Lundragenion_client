package registers

import "core:encoding/json"
import "core:fmt"

// ============================================================================
// [Orchestration :: Диагностика и базовый Identity/Registry конвейер]
// ============================================================================

@(private = "file")
log_error :: proc(err: Error, prefix := "[registers]") {
    if err.kind == .None do return
    if len(err.field) > 0 {
        fmt.eprintfln("%s ошибка %v в %q (поле %q)", prefix, err.kind, err.subject, err.field)
    } else {
        fmt.eprintfln("%s ошибка %v в %q", prefix, err.kind, err.subject)
    }
}

id_ensure :: proc(r: ^Id_Registry($Id), name: string) -> (id: Id, ok: bool) {
    if existing, found := id_lookup(r, name); found {
        return existing, true
    }
    if !op_id_validate_name(name) {
        log_error(op_err(.Invalid_Name, name))
        return 0, false
    }
    id, ok = mem_id_alloc_entry(r, name)
    if !ok {
        log_error(op_err(.Capacity_Exceeded, name))
        return 0, false
    }
    return id, true
}

id_palette_load :: proc(r: ^Id_Registry($Id), path: string) -> bool {
    if !res_path_exists(path) do return true

    data, ok := res_file_read(path)
    if !ok {
        log_error(op_err(.IO_Failed, path))
        return false
    }
    defer res_file_free(data)

    cursor := 0
    index := 0
    text := string(data)
    for {
        raw_line, has_line := op_next_line(text, &cursor)
        if !has_line do break
        name := op_trim_ascii(raw_line)
        if len(name) == 0 do continue

        id, eok := id_ensure(r, name)
        if !eok || int(id) != index {
            log_error(op_err(.Palette_Corrupted, path, name))
            return false
        }
        index += 1
    }
    return true
}

id_palette_save :: proc(r: ^Id_Registry($Id), path: string) -> bool {
    if len(path) == 0 do return true
    if !res_write_palette_lines(path, r.names[:]) {
        log_error(op_err(.IO_Failed, path))
        return false
    }
    return true
}

registry_init :: proc(r: ^Registry($Id), max_count := MAX_ENTITY_DEFAULT) {
    mem_id_registry_init(&r.ids, max_count)
    mem_props_init(&r.props)
}

registry_ensure :: proc(r: ^Registry($Id), name: string) -> (id: Id, ok: bool) {
    id, ok = id_ensure(&r.ids, name)
    if !ok do return 0, false
    mem_props_sync_capacity(&r.props, id_count(&r.ids))
    return id, true
}

// Регистрация компонента (доступно как для ядра, так и для других веток/модов из Spine)
component_register :: proc(
p: ^Props_Registry($Id),
$T: typeid,
comp_name: string,
json_key := "",
patch_fn: proc "contextless" (dst: ^T, val: json.Value, tag_reg: ^Id_Registry(Tag_Id), ctx_name: string) -> Error = nil,
validate_fn: proc "contextless" (src: ^T, ctx_name: string) -> Error = nil,
) -> (Component_Id, bool) {
    ops := op_make_pool_ops(T, patch_fn, validate_fn)
    return mem_pool_register(p, T, comp_name, json_key, ops)
}

category_ensure :: proc(p: ^Props_Registry($Id), name: string) -> (Category_Id, bool) {
    return id_ensure(&p.categories, name)
}

category_inherit :: proc(p: ^Props_Registry($Id), dst, src: Category_Id) -> bool {
    for &pool in p.pools {
        src_ptr := pool.ops.find_cat(pool.impl, src)
        if src_ptr == nil do continue
        if pool.ops.find_cat(pool.impl, dst) != nil do continue

        dst_ptr, ok := pool.mem.alloc_cat(pool.impl, dst)
        if !ok do return false
        pool.ops.copy_val(dst_ptr, src_ptr)
    }
    return true
}

category_default_set :: proc(p: ^Props_Registry($Id), cat: Category_Id, val: $T) -> bool {
    cid, ok := p.pool_by_type[typeid_of(T)]
    if !ok do return false
    pool := &p.pools[cid]
    dst, aok := pool.mem.alloc_cat(pool.impl, cat)
    if !aok do return false
    v := val
    pool.ops.copy_val(dst, &v)
    return true
}

prop_set :: proc(p: ^Props_Registry($Id), id: Id, val: $T) -> bool {
    cid, ok := p.pool_by_type[typeid_of(T)]
    if !ok do return false
    pool := &p.pools[cid]
    dst, aok := pool.mem.alloc_entry(pool.impl, u32(id))
    if !aok do return false
    v := val
    pool.ops.copy_val(dst, &v)
    pool.ops.set_explicit(pool.impl, u32(id), true)
    return true
}

entry_copy_explicit :: proc(p: ^Props_Registry($Id), dst_id, src_id: Id) -> bool {
    for &pool in p.pools {
        src_ptr, is_exp := pool.ops.find_entry(pool.impl, u32(src_id))
        if src_ptr == nil || !is_exp do continue
        dst_ptr, ok := pool.mem.alloc_entry(pool.impl, u32(dst_id))
        if !ok do return false
        pool.ops.copy_val(dst_ptr, src_ptr)
        pool.ops.set_explicit(pool.impl, u32(dst_id), true)
    }
    return true
}

registry_bake :: proc(r: ^Registry($Id)) -> bool {
    mem_props_sync_capacity(&r.props, id_count(&r.ids))
    count := id_count(&r.ids)

    // 1. Детерминированное наложение категорий (только там, где нет explicit-значения)
    for i in 0..<count {
        for cat in r.props.entry_cats[i] {
            for &pool in r.props.pools {
                if _, is_exp := pool.ops.find_entry(pool.impl, u32(i)); is_exp do continue
                cat_ptr := pool.ops.find_cat(pool.impl, cat)
                if cat_ptr == nil do continue

                dst_ptr, ok := pool.mem.alloc_entry(pool.impl, u32(i))
                if !ok do return false
                pool.ops.copy_val(dst_ptr, cat_ptr)
                pool.ops.set_explicit(pool.impl, u32(i), false)
            }
        }
    }

    // 2. Чистая валидация всех пулов
    for &pool in r.props.pools {
        err := pool.ops.validate_all(pool.impl, pool.ops.user_validate, r.ids.names[:])
        if err.kind != .None {
            log_error(err, "[validate]")
            return false
        }
    }
    return true
}

// ============================================================================
// [Orchestration :: Детерминированный загрузчик .sjson]
// ============================================================================

@(private = "file")
find_pool_by_json_key :: proc(p: ^Props_Registry($Id), key: string) -> (Component_Id, bool) {
    if cid, ok := p.pool_by_key[key]; ok do return cid, true
    return p.pool_by_name[key]
}

@(private = "file")
load_category_def :: proc(
r: ^Registry($Id),
tag_reg: ^Id_Registry(Tag_Id),
cat_name: string,
obj: json.Object,
file_ctx: string,
) -> bool {
    cat_id, ok := category_ensure(&r.props, cat_name)
    if !ok do return false

    base_cat: Category_Id
    has_base := false
    if ext, has := obj["extends"].(json.String); has {
        bc, found := category_lookup(&r.props, string(ext))
        if !found {
            log_error(op_err(.Not_Found, file_ctx, string(ext)), "[sjson]")
            return false
        }
        if !category_inherit(&r.props, cat_id, bc) do return false
        base_cat = bc
        has_base = true
    }

    // Детерминированный порядок обхода ключей
    keys: Scratch_Strings
    mem_scratch_strings_init(&keys)
    defer mem_scratch_strings_destroy(&keys)
    for k, _ in obj do mem_scratch_strings_push(&keys, k)
    op_sort_strings(keys.items[:])

    for k in keys.items {
        if k == "extends" do continue
        v := obj[k]

        cid, found := find_pool_by_json_key(&r.props, k)
        if !found {
            log_error(op_err(.Unknown_Key, cat_name, k), "[sjson]")
            return false
        }
        pool := &r.props.pools[cid]

        // Инициализация слота категории базовым значением (если его ещё нет)
        existing := pool.ops.find_cat(pool.impl, cat_id)
        dst, aok := pool.mem.alloc_cat(pool.impl, cat_id)
        if !aok do return false
        if existing == nil && has_base {
            if base_ptr := pool.ops.find_cat(pool.impl, base_cat); base_ptr != nil {
                pool.ops.copy_val(dst, base_ptr)
            }
        }

        err := pool.ops.patch_json(dst, pool.ops.user_patch, v, tag_reg, cat_name)
        if err.kind != .None {
            log_error(err, "[sjson]")
            return false
        }
    }
    return true
}

@(private = "file")
load_entry_def :: proc(
r: ^Registry($Id),
tag_reg: ^Id_Registry(Tag_Id),
ns: string,
full_name: string,
obj: json.Object,
parent_id: Id,
has_parent: bool,
defined_ids: ^Id_Set,
count: ^int,
file_ctx: string,
) -> bool {
    is_patch := false
    if pv, has := obj["patch"].(json.Boolean); has do is_patch = bool(pv)

    if existing_id, exists := id_lookup(&r.ids, full_name); exists {
        if !is_patch && op_id_set_has(defined_ids, u32(existing_id)) {
            log_error(op_err(.Duplicate_Entry, file_ctx, full_name), "[sjson]")
            return false
        }
    }

    id, ok := registry_ensure(r, full_name)
    if !ok do return false
    mem_id_set_put(defined_ids, u32(id))

    resolved_parent := parent_id
    use_parent := has_parent
    if ext_str, has_ext := obj["extends"].(json.String); has_ext {
        buf: [256]u8
        ext_name, qok := op_qualify_name_into(buf[:], ns, string(ext_str))
        if !qok {
            log_error(op_err(.Invalid_Name, full_name, string(ext_str)), "[sjson]")
            return false
        }
        pid, found := id_lookup(&r.ids, ext_name)
        if !found {
            log_error(op_err(.Not_Found, full_name, ext_name), "[sjson]")
            return false
        }
        resolved_parent = pid
        use_parent = true
    }

    if use_parent {
        for pcat in r.props.entry_cats[int(resolved_parent)] {
            mem_entry_append_category(&r.props, id, pcat)
        }
        if !entry_copy_explicit(&r.props, id, resolved_parent) do return false
    }

    if cat_str, has_cat := obj["category"].(json.String); has_cat {
        cid, found := category_lookup(&r.props, string(cat_str))
        if !found {
            log_error(op_err(.Not_Found, full_name, string(cat_str)), "[sjson]")
            return false
        }
        mem_entry_append_category(&r.props, id, cid)
    }
    if cats_arr, has_cats := obj["categories"].(json.Array); has_cats {
        for cv in cats_arr {
            cs, is_str := cv.(json.String)
            if !is_str {
                log_error(op_err(.Invalid_Type, full_name, "categories"), "[sjson]")
                return false
            }
            cid, found := category_lookup(&r.props, string(cs))
            if !found {
                log_error(op_err(.Not_Found, full_name, string(cs)), "[sjson]")
                return false
            }
            mem_entry_append_category(&r.props, id, cid)
        }
    }

    // Детерминированный порядок ключей компонентов
    keys: Scratch_Strings
    mem_scratch_strings_init(&keys)
    defer mem_scratch_strings_destroy(&keys)
    for k, _ in obj do mem_scratch_strings_push(&keys, k)
    op_sort_strings(keys.items[:])

    entry_cats := r.props.entry_cats[int(id)][:]
    for k in keys.items {
        switch k {
        case "category", "categories", "extends", "variants", "patch":
            continue
        }

        cid, found := find_pool_by_json_key(&r.props, k)
        if !found {
            log_error(op_err(.Unknown_Key, full_name, k), "[sjson]")
            return false
        }
        pool := &r.props.pools[cid]

        // Если на записи ещё нет explicit-данных, инициализируем их из категории перед патчем
        existing, _ := pool.ops.find_entry(pool.impl, u32(id))
        dst, aok := pool.mem.alloc_entry(pool.impl, u32(id))
        if !aok do return false
        if existing == nil {
            for ec in entry_cats {
                if cptr := pool.ops.find_cat(pool.impl, ec); cptr != nil {
                    pool.ops.copy_val(dst, cptr)
                }
            }
        }

        err := pool.ops.patch_json(dst, pool.ops.user_patch, obj[k], tag_reg, full_name)
        if err.kind != .None {
            log_error(err, "[sjson]")
            return false
        }
        pool.ops.set_explicit(pool.impl, u32(id), true)
    }

    count^ += 1

    if vars, has_vars := obj["variants"].(json.Object); has_vars {
        vkeys: Scratch_Strings
        mem_scratch_strings_init(&vkeys)
        defer mem_scratch_strings_destroy(&vkeys)
        for vk, _ in vars do mem_scratch_strings_push(&vkeys, vk)
        op_sort_strings(vkeys.items[:])

        for vk in vkeys.items {
            vobj, is_vobj := vars[vk].(json.Object)
            if !is_vobj {
                log_error(op_err(.Invalid_Type, full_name, vk), "[sjson]")
                return false
            }
            vbuf: [256]u8
            vname, vok := op_join_underscore_into(vbuf[:], full_name, vk)
            if !vok {
                log_error(op_err(.Invalid_Name, full_name, vk), "[sjson]")
                return false
            }
            if !load_entry_def(r, tag_reg, ns, vname, vobj, id, true, defined_ids, count, file_ctx) {
                return false
            }
        }
    }

    return true
}

sjson_load_file :: proc(
r: ^Registry($Id),
tag_reg: ^Id_Registry(Tag_Id),
path: string,
defined_ids: ^Id_Set,
) -> (count: int, ok: bool) {
    data, r_ok := res_file_read(path)
    if !r_ok {
        log_error(op_err(.IO_Failed, path), "[sjson]")
        return 0, false
    }
    defer res_file_free(data)

    root, j_ok := res_json_parse_sjson(data)
    if !j_ok {
        log_error(op_err(.Invalid_Syntax, path), "[sjson]")
        return 0, false
    }
    defer res_json_free(&root)

    top, is_obj := root.(json.Object)
    if !is_obj {
        log_error(op_err(.Invalid_Type, path, "<root>"), "[sjson]")
        return 0, false
    }

    for k, _ in top {
        switch k {
        case "namespace", "categories", "entries":
        case:
            log_error(op_err(.Unknown_Key, path, k), "[sjson]")
            return 0, false
        }
    }

    ns := "base"
    if nsv, has := top["namespace"].(json.String); has do ns = string(nsv)

    // 1. Категории (в отсортированном порядке)
    if cats, has := top["categories"].(json.Object); has {
        ckeys: Scratch_Strings
        mem_scratch_strings_init(&ckeys)
        defer mem_scratch_strings_destroy(&ckeys)
        for cname, _ in cats do mem_scratch_strings_push(&ckeys, cname)
        op_sort_strings(ckeys.items[:])

        for cname in ckeys.items {
            cobj, is_cobj := cats[cname].(json.Object)
            if !is_cobj {
                log_error(op_err(.Invalid_Type, path, cname), "[sjson]")
                return 0, false
            }
            if !load_category_def(r, tag_reg, cname, cobj, path) do return 0, false
        }
    }

    // 2. Записи (в отсортированном порядке — детерминированные ID!)
    if entries, has := top["entries"].(json.Object); has {
        ekeys: Scratch_Strings
        mem_scratch_strings_init(&ekeys)
        defer mem_scratch_strings_destroy(&ekeys)
        for ename, _ in entries do mem_scratch_strings_push(&ekeys, ename)
        op_sort_strings(ekeys.items[:])

        for ename in ekeys.items {
            eobj, is_eobj := entries[ename].(json.Object)
            if !is_eobj {
                log_error(op_err(.Invalid_Type, path, ename), "[sjson]")
                return 0, false
            }
            qbuf: [256]u8
            full_name, qok := op_qualify_name_into(qbuf[:], ns, ename)
            if !qok {
                log_error(op_err(.Invalid_Name, path, ename), "[sjson]")
                return 0, false
            }
            if !load_entry_def(r, tag_reg, ns, full_name, eobj, 0, false, defined_ids, &count, path) {
                return 0, false
            }
        }
    }

    return count, true
}

sjson_load_path :: proc(
r: ^Registry($Id),
tag_reg: ^Id_Registry(Tag_Id),
path: string,
defined_ids: ^Id_Set = nil,
) -> (total: int, ok: bool) {
    local_set: Id_Set
    defer mem_id_set_destroy(&local_set)
    active_set := defined_ids != nil ? defined_ids : &local_set

    files: Scratch_Strings
    mem_scratch_strings_init(&files, owned = true)
    defer mem_scratch_strings_destroy(&files)

    if !res_collect_sjson_files(path, &files) {
        log_error(op_err(.IO_Failed, path), "[sjson]")
        return 0, false
    }
    op_sort_strings(files.items[:])

    for f in files.items {
        n, fok := sjson_load_file(r, tag_reg, f, active_set)
        if !fok do return total, false
        total += n
    }
    return total, true
}

// ============================================================================
// [Orchestration :: Жизненный цикл ветки блоков для Spine (Init / Run / Pre_Exit / Exit)]
// ============================================================================

@(private = "file")
blocks_register_core_schema :: proc(s: ^Blocks_State) -> bool {
// 1. Детерминированные базовые теги (биты 0..7)
    ensure_tag :: proc(s: ^Blocks_State, name: string, out: ^Tag_Id) -> bool {
        tid, ok := id_ensure(&s.tags, name)
        if ok do out^ = tid
        return ok
    }

    t := &s.core_tags
    if !ensure_tag(s, "base:solid",        &t.solid)        do return false
    if !ensure_tag(s, "base:opaque",       &t.opaque)       do return false
    if !ensure_tag(s, "base:liquid",       &t.liquid)       do return false
    if !ensure_tag(s, "base:falling",      &t.falling)      do return false
    if !ensure_tag(s, "base:flammable",    &t.flammable)    do return false
    if !ensure_tag(s, "base:climbable",    &t.climbable)    do return false
    if !ensure_tag(s, "base:replaceable",  &t.replaceable)  do return false
    if !ensure_tag(s, "base:light_source", &t.light_source) do return false

    // 2. Базовые компоненты
    p := &s.blocks.props
    if _, ok := component_register(p, Physics_Props, "base:physics", "physics", op_physics_patch_json, op_physics_validate); !ok do return false
    if _, ok := component_register(p, Light_Props,   "base:light",   "light",   nil, op_light_validate);   !ok do return false
    if _, ok := component_register(p, Render_Props,  "base:render",  "render",  nil, nil);                 !ok do return false

    // 3. Базовые категории
    mk_mask :: proc(tags: ..Tag_Id) -> (m: Tag_Mask) {
        for tag in tags do tag_mask_set(&m, tag)
        return m
    }

    reg_cat :: proc(
    p: ^Props_Registry(Block),
    name: string,
    phys: Physics_Props,
    light: Light_Props,
    render := Render_Props{color = {255, 255, 255}, alpha = 255},
    ) -> bool {
        c, ok := category_ensure(p, name)
        if !ok do return false
        return category_default_set(p, c, phys) &&
        category_default_set(p, c, light) &&
        category_default_set(p, c, render)
    }

    std := mk_mask(t.solid, t.opaque)
    if !reg_cat(p, "default",      {tags = std,                         hardness = 1.0, density = 2000, friction = 0.6},  {emit = 0, block = 15}) do return false
    if !reg_cat(p, "construction", {tags = std,                         hardness = 1.0, density = 2000, friction = 0.6},  {emit = 0, block = 15}) do return false
    if !reg_cat(p, "rock",         {tags = std,                         hardness = 3.0, density = 2700, friction = 0.6},  {emit = 0, block = 15}) do return false
    if !reg_cat(p, "soil",         {tags = std,                         hardness = 0.6, density = 1500, friction = 0.6},  {emit = 0, block = 15}) do return false
    if !reg_cat(p, "sand",         {tags = mk_mask(t.solid, t.opaque, t.falling),   hardness = 0.5, density = 1600, friction = 0.6},  {emit = 0, block = 15}) do return false
    if !reg_cat(p, "ice",          {tags = std,                         hardness = 0.5, density = 920,  friction = 0.05}, {emit = 0, block = 15}) do return false
    if !reg_cat(p, "liquid",       {tags = mk_mask(t.liquid),           hardness = -1,  density = 1000, friction = 0.6},  {emit = 0, block = 2},  {color = {255, 255, 255}, alpha = 180}) do return false
    if !reg_cat(p, "ore",          {tags = std,                         hardness = 3.5, density = 3000, friction = 0.6},  {emit = 0, block = 15}) do return false
    if !reg_cat(p, "metal",        {tags = std,                         hardness = 5.0, density = 7800, friction = 0.6},  {emit = 0, block = 15}) do return false
    if !reg_cat(p, "gem",          {tags = std,                         hardness = 5.0, density = 2500, friction = 0.6},  {emit = 0, block = 15}) do return false
    if !reg_cat(p, "log",          {tags = mk_mask(t.solid, t.opaque, t.flammable), hardness = 2.0, density = 700,  friction = 0.6},  {emit = 0, block = 15}) do return false
    if !reg_cat(p, "planks",       {tags = mk_mask(t.solid, t.opaque, t.flammable), hardness = 2.0, density = 600,  friction = 0.6},  {emit = 0, block = 15}) do return false
    if !reg_cat(p, "leaves",       {tags = mk_mask(t.solid, t.flammable),           hardness = 0.2, density = 300,  friction = 0.6},  {emit = 0, block = 1})  do return false
    if !reg_cat(p, "plant",        {tags = mk_mask(t.replaceable),      hardness = 0.0, density = 300,  friction = 0.6},  {emit = 0, block = 0})  do return false
    if !reg_cat(p, "plant_block",  {tags = mk_mask(t.solid, t.opaque, t.flammable), hardness = 0.5, density = 800,  friction = 0.6},  {emit = 0, block = 15}) do return false
    if !reg_cat(p, "glass",        {tags = mk_mask(t.solid),            hardness = 0.3, density = 2500, friction = 0.6},  {emit = 0, block = 0},  {color = {255, 255, 255}, alpha = 128}) do return false

    return true
}

@(private = "file")
blocks_register_core_entries :: proc(s: ^Blocks_State) -> bool {
    air_id, aok := registry_ensure(&s.blocks, "base:air")
    if !aok do return false
    s.core_ids.air = air_id

    air_tags: Tag_Mask
    tag_mask_set(&air_tags, s.core_tags.replaceable)
    prop_set(&s.blocks.props, air_id, Physics_Props{tags = air_tags, hardness = 0, density = 1.2, friction = 0.6})
    prop_set(&s.blocks.props, air_id, Light_Props{emit = 0, block = 0})
    prop_set(&s.blocks.props, air_id, Render_Props{color = {0, 0, 0}, alpha = 0})

    reg_core :: proc(s: ^Blocks_State, name, cat: string, out: ^Block) -> bool {
        id, ok := registry_ensure(&s.blocks, name)
        if !ok do return false
        if cid, found := category_lookup(&s.blocks.props, cat); found {
            mem_entry_append_category(&s.blocks.props, id, cid)
        }
        out^ = id
        return true
    }

    if !reg_core(s, "base:stone", "rock",   &s.core_ids.stone) do return false
    if !reg_core(s, "base:dirt",  "soil",   &s.core_ids.dirt)  do return false
    if !reg_core(s, "base:grass", "soil",   &s.core_ids.grass) do return false
    if !reg_core(s, "base:sand",  "sand",   &s.core_ids.sand)  do return false
    if !reg_core(s, "base:snow",  "soil",   &s.core_ids.snow)  do return false
    if !reg_core(s, "base:water", "liquid", &s.core_ids.water) do return false

    if !op_blocks_verify_core(s.core_ids) {
        log_error(op_err(.Core_Verify_Failed, "base:core_blocks"))
        return false
    }
    return true
}

// Фаза 1a (Init): поднимает память, палитры, базовую схему и базовые блоки.
// При любом сбое выполняет полный откат (LIFO-safe).
blocks_init :: proc(s: ^Blocks_State, cfg: Blocks_Init_Config) -> bool {
    if s == nil do return false
    blocks_exit(s)

    registry_init(&s.blocks, MAX_ENTITY_DEFAULT)
    mem_id_registry_init(&s.tags, MAX_TAGS)

    if !id_palette_load(&s.blocks.ids, cfg.palette_path) {
        blocks_exit(s)
        return false
    }
    if !id_palette_load(&s.tags, cfg.tags_palette_path) {
        blocks_exit(s)
        return false
    }
    mem_props_sync_capacity(&s.blocks.props, id_count(&s.blocks.ids))

    if !blocks_register_core_schema(s) || !blocks_register_core_entries(s) {
        blocks_exit(s)
        return false
    }
    return true
}

// Фаза 1b (Init): загружает .sjson и запекает данные (вызывается из Spine после регистрации модов).
blocks_load_and_bake :: proc(s: ^Blocks_State, defs_path: string) -> bool {
    if s == nil do return false

    if res_path_exists(defs_path) {
        n, ok := sjson_load_path(&s.blocks, &s.tags, defs_path)
        if !ok do return false
        fmt.printfln("[registers] загружено записей из %s: %d (всего: %d)", defs_path, n, id_count(&s.blocks.ids))
    }

    if !registry_bake(&s.blocks) do return false
    if !mem_hot_blocks_resize(s, id_count(&s.blocks.ids)) do return false
    op_hot_blocks_fill(s)
    return true
}

// Фаза 3a (Pre_Exit): сохранение палитр на диск, пока вся память жива.
blocks_pre_exit :: proc(s: ^Blocks_State, cfg: Blocks_Init_Config) -> bool {
    if s == nil do return false
    ok_blocks := id_palette_save(&s.blocks.ids, cfg.palette_path)
    ok_tags   := id_palette_save(&s.tags, cfg.tags_palette_path)
    return ok_blocks && ok_tags
}
