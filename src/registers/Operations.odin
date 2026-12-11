package registers

import "base:runtime"
import "core:encoding/json"
import ct "../contracts"

// ============================================================================
// [Operations :: Pure Helpers] — Строки, сортировка, буферы на стеке
// ============================================================================

op_err_none :: #force_inline proc "contextless" () -> Error {
    return Error{kind = .None}
}

op_err :: #force_inline proc "contextless" (kind: Error_Kind, subject := "", field := "") -> Error {
    return Error{kind = kind, subject = subject, field = field}
}

op_id_validate_name :: proc "contextless" (name: string) -> bool {
    if len(name) == 0 do return false
    for i in 0..<len(name) {
        c := name[i]
        if c == ' ' || c == '\t' || c == '\n' || c == '\r' do return false
    }
    return true
}

op_str_has_byte :: proc "contextless" (s: string, b: u8) -> bool {
    for i in 0..<len(s) {
        if s[i] == b do return true
    }
    return false
}

op_str_eq_fold :: proc "contextless" (a, b: string) -> bool {
    if len(a) != len(b) do return false
    for i in 0..<len(a) {
        ca := a[i]
        cb := b[i]
        if ca >= 'A' && ca <= 'Z' do ca += 'a' - 'A'
        if cb >= 'A' && cb <= 'Z' do cb += 'a' - 'A'
        if ca != cb do return false
    }
    return true
}

op_str_less :: proc "contextless" (a, b: string) -> bool {
    n := min(len(a), len(b))
    for i in 0..<n {
        if a[i] != b[i] do return a[i] < b[i]
    }
    return len(a) < len(b)
}

op_sort_strings :: proc "contextless" (items: []string) {
// Детерминированная сортировка вставками (0 аллокаций, быстрая на файлах и ключах)
    for i in 1..<len(items) {
        key := items[i]
        j := i - 1
        for j >= 0 && op_str_less(key, items[j]) {
            items[j + 1] = items[j]
            j -= 1
        }
        items[j + 1] = key
    }
}

op_trim_ascii :: proc "contextless" (s: string) -> string {
    start := 0
    end := len(s)
    for start < end {
        c := s[start]
        if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
            start += 1
        } else {
            break
        }
    }
    for end > start {
        c := s[end - 1]
        if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
            end -= 1
        } else {
            break
        }
    }
    return s[start:end]
}

op_next_line :: proc "contextless" (text: string, cursor: ^int) -> (line: string, ok: bool) {
    if cursor^ >= len(text) do return "", false
    start := cursor^
    end := start
    for end < len(text) && text[end] != '\n' {
        end += 1
    }
    cursor^ = end < len(text) ? end + 1 : end
    return text[start:end], true
}

op_qualify_name_into :: proc "contextless" (buf: []u8, ns, raw: string) -> (res: string, ok: bool) {
    if op_str_has_byte(raw, ':') do return raw, true
    total := len(ns) + 1 + len(raw)
    if total > len(buf) do return "", false
    for i in 0..<len(ns) do buf[i] = ns[i]
    buf[len(ns)] = ':'
    for i in 0..<len(raw) do buf[len(ns) + 1 + i] = raw[i]
    return string(buf[:total]), true
}

op_join_underscore_into :: proc "contextless" (buf: []u8, a, b: string) -> (res: string, ok: bool) {
    total := len(a) + 1 + len(b)
    if total > len(buf) do return "", false
    for i in 0..<len(a) do buf[i] = a[i]
    buf[len(a)] = '_'
    for i in 0..<len(b) do buf[len(a) + 1 + i] = b[i]
    return string(buf[:total]), true
}


// ============================================================================
// [Operations :: Lookups & Tags]
// ============================================================================

id_lookup :: #force_inline proc "contextless" (r: ^Id_Registry($Id), name: string) -> (Id, bool) {
    if r == nil do return 0, false
    return r.by_name[name]
}

id_count :: #force_inline proc "contextless" (r: ^Id_Registry($Id)) -> int {
    if r == nil do return 0
    return len(r.names)
}

id_name :: #force_inline proc "contextless" (r: ^Id_Registry($Id), id: Id) -> string {
    if r == nil || int(id) >= len(r.names) do return "unknown"
    return r.names[int(id)]
}

op_id_set_has :: #force_inline proc "contextless" (set: ^Id_Set, id: u32) -> bool {
    if set == nil do return false
    return id in set.items
}

tag_mask_set :: #force_inline proc "contextless" (m: ^Tag_Mask, tag: Tag_Id) {
    idx := u32(tag)
    if idx >= MAX_TAGS do return
    m[idx >> 6] |= u64(1) << (idx & 63)
}

tag_mask_clear :: #force_inline proc "contextless" (m: ^Tag_Mask, tag: Tag_Id) {
    idx := u32(tag)
    if idx >= MAX_TAGS do return
    m[idx >> 6] &~= u64(1) << (idx & 63)
}

tag_mask_has :: #force_inline proc "contextless" (m: Tag_Mask, tag: Tag_Id) -> bool {
    idx := u32(tag)
    if idx >= MAX_TAGS do return false
    return (m[idx >> 6] & (u64(1) << (idx & 63))) != 0
}

category_lookup :: #force_inline proc "contextless" (p: ^Props_Registry($Id), name: string) -> (Category_Id, bool) {
    if p == nil do return 0, false
    return id_lookup(&p.categories, name)
}

op_pool_find_entry :: proc "contextless" (p: ^Sparse_Pool($T), id: u32) -> (ptr: ^T, is_explicit: bool, ok: bool) {
    if p == nil || int(id) >= len(p.sparse) do return nil, false, false
    d := p.sparse[id]
    if d == NONE_INDEX do return nil, false, false
    return &p.data[d], p.is_explicit[d], true
}

op_pool_find_cat :: proc "contextless" (p: ^Sparse_Pool($T), cat: Category_Id) -> (ptr: ^T, ok: bool) {
    if p == nil || int(cat) >= len(p.cat_has) || !p.cat_has[cat] do return nil, false
    return &p.cat_data[cat], true
}

prop_get :: #force_inline proc "contextless" (p: ^Props_Registry($Id), id: Id, $T: typeid) -> (^T, bool) {
    if p == nil do return nil, false
    cid, ok := p.pool_by_type[typeid_of(T)]
    if !ok do return nil, false
    sp := (^Sparse_Pool(T))(p.pools[cid].impl)
    ptr, _, found := op_pool_find_entry(sp, u32(id))
    return ptr, found
}

prop_has :: #force_inline proc "contextless" (p: ^Props_Registry($Id), id: Id, $T: typeid) -> bool {
    _, ok := prop_get(p, id, T)
    return ok
}

// ============================================================================
// [Operations :: Pure Reflection Patcher & Pool_Ops Factory]
// ============================================================================

@(private = "file")
op_type_info_base :: proc "contextless" (ti: ^runtime.Type_Info) -> ^runtime.Type_Info {
    cur := ti
    for cur != nil {
        if named, ok := cur.variant.(^runtime.Type_Info_Named); ok {
            cur = named.base
        } else {
            break
        }
    }
    return cur
}

@(private = "file")
op_json_num :: proc "contextless" (v: json.Value) -> (f64, bool) {
    #partial switch n in v {
    case json.Float:   return f64(n), true
    case json.Integer: return f64(n), true
    }
    return 0, false
}

@(private = "file")
op_patch_value_raw :: proc "contextless" (dst: rawptr, ti: ^runtime.Type_Info, v: json.Value, ctx_name, field_name: string) -> Error {
    base := op_type_info_base(ti)
    #partial switch info in base.variant {
    case ^runtime.Type_Info_Boolean:
        b, ok := v.(json.Boolean)
        if !ok do return op_err(.Invalid_Type, ctx_name, field_name)
        (^bool)(dst)^ = bool(b)
        return op_err_none()

    case ^runtime.Type_Info_Float:
        num, ok := op_json_num(v)
        if !ok do return op_err(.Invalid_Type, ctx_name, field_name)
        switch base.size {
        case 4: (^f32)(dst)^ = f32(num)
        case 8: (^f64)(dst)^ = num
        case:   return op_err(.Invalid_Type, ctx_name, field_name)
        }
        return op_err_none()

    case ^runtime.Type_Info_Integer:
        num, ok := op_json_num(v)
        if !ok do return op_err(.Invalid_Type, ctx_name, field_name)
        if info.signed {
            iv := i64(num)
            switch base.size {
            case 1: (^i8)(dst)^  = i8(iv)
            case 2: (^i16)(dst)^ = i16(iv)
            case 4: (^i32)(dst)^ = i32(iv)
            case 8: (^i64)(dst)^ = iv
            case:   return op_err(.Invalid_Type, ctx_name, field_name)
            }
        } else {
            uv := u64(max(num, 0))
            switch base.size {
            case 1: (^u8)(dst)^  = u8(uv)
            case 2: (^u16)(dst)^ = u16(uv)
            case 4: (^u32)(dst)^ = u32(uv)
            case 8: (^u64)(dst)^ = uv
            case:   return op_err(.Invalid_Type, ctx_name, field_name)
            }
        }
        return op_err_none()

    case ^runtime.Type_Info_Array:
        arr, ok := v.(json.Array)
        if !ok || len(arr) != info.count {
            return op_err(.Invalid_Type, ctx_name, field_name)
        }
        for i in 0..<info.count {
            elem_ptr := rawptr(uintptr(dst) + uintptr(i * info.elem_size))
            err := op_patch_value_raw(elem_ptr, info.elem, arr[i], ctx_name, field_name)
            if err.kind != .None do return err
        }
        return op_err_none()

    case ^runtime.Type_Info_Enum:
        s, ok := v.(json.String)
        if !ok do return op_err(.Invalid_Type, ctx_name, field_name)
        for i in 0..<len(info.names) {
            if op_str_eq_fold(info.names[i], string(s)) {
                ev := i64(info.values[i])
                switch base.size {
                case 1: (^i8)(dst)^  = i8(ev)
                case 2: (^i16)(dst)^ = i16(ev)
                case 4: (^i32)(dst)^ = i32(ev)
                case 8: (^i64)(dst)^ = ev
                case:   return op_err(.Invalid_Type, ctx_name, field_name)
                }
                return op_err_none()
            }
        }
        return op_err(.Invalid_Type, ctx_name, field_name)

    case ^runtime.Type_Info_Struct:
        return op_patch_struct_raw(dst, ti, v, ctx_name)
    }

    return op_err(.Invalid_Type, ctx_name, field_name)
}

op_patch_struct_raw :: proc "contextless" (dst: rawptr, ti: ^runtime.Type_Info, val: json.Value, ctx_name: string) -> Error {
    obj, is_obj := val.(json.Object)
    if !is_obj do return op_err(.Invalid_Type, ctx_name)

    base := op_type_info_base(ti)
    info, is_struct := base.variant.(^runtime.Type_Info_Struct)
    if !is_struct do return op_err(.Invalid_Type, ctx_name)

    for k, v in obj {
        matched := false
        for i in 0..<int(info.field_count) {
            if info.names[i] == k {
                fptr := rawptr(uintptr(dst) + info.offsets[i])
                err := op_patch_value_raw(fptr, info.types[i], v, ctx_name, k)
                if err.kind != .None do return err
                matched = true
                break
            }
        }
        if !matched {
            return op_err(.Unknown_Key, ctx_name, k)
        }
    }
    return op_err_none()
}

op_make_pool_ops :: proc "contextless" (
$T: typeid,
patch_fn: proc "contextless" (dst: ^T, val: json.Value, tag_reg: ^Id_Registry(Tag_Id), ctx_name: string) -> Error = nil,
validate_fn: proc "contextless" (src: ^T, ctx_name: string) -> Error = nil,
) -> Pool_Ops {
    return Pool_Ops{
        user_patch    = rawptr(patch_fn),
        user_validate = rawptr(validate_fn),

        find_entry = proc "contextless" (raw: rawptr, id: u32) -> (rawptr, bool) {
            ptr, is_exp, ok := op_pool_find_entry((^Sparse_Pool(T))(raw), id)
            if !ok do return nil, false
            return ptr, is_exp
        },

        find_cat = proc "contextless" (raw: rawptr, cat: Category_Id) -> rawptr {
            ptr, ok := op_pool_find_cat((^Sparse_Pool(T))(raw), cat)
            if !ok do return nil
            return ptr
        },

        set_explicit = proc "contextless" (raw: rawptr, id: u32, explicit: bool) {
            sp := (^Sparse_Pool(T))(raw)
            if int(id) >= len(sp.sparse) do return
            d := sp.sparse[id]
            if d != NONE_INDEX {
                sp.is_explicit[d] = explicit
            }
        },

        copy_val = proc "contextless" (dst, src: rawptr) {
            (^T)(dst)^ = (^T)(src)^
        },

        patch_json = proc "contextless" (dst, fn_raw: rawptr, val: json.Value, tag_reg: ^Id_Registry(Tag_Id), ctx_name: string) -> Error {
            if fn_raw != nil {
                fn := cast(proc "contextless" (dst: ^T, val: json.Value, tag_reg: ^Id_Registry(Tag_Id), ctx_name: string) -> Error)fn_raw
                return fn((^T)(dst), val, tag_reg, ctx_name)
            }
            return op_patch_struct_raw(dst, type_info_of(T), val, ctx_name)
        },

        validate_all = proc "contextless" (raw, fn_raw: rawptr, names: []string) -> Error {
            if fn_raw == nil do return op_err_none()
            sp := (^Sparse_Pool(T))(raw)
            fn := cast(proc "contextless" (src: ^T, ctx_name: string) -> Error)fn_raw
            for i in 0..<len(sp.data) {
                eid := sp.dense_ids[i]
                ename := int(eid) < len(names) ? names[eid] : "unknown"
                err := fn(&sp.data[i], ename)
                if err.kind != .None do return err
            }
            return op_err_none()
        },
    }
}

// ============================================================================
// [Operations :: Доменные правила блоков (Pure, Zero-Alloc)]
// ============================================================================

@(private = "file")
op_parse_tag_array :: proc "contextless" (
val: json.Value,
tag_reg: ^Id_Registry(Tag_Id),
ctx_name: string,
field_name: string,
) -> (mask: Tag_Mask, err: Error) {
    arr, is_arr := val.(json.Array)
    if !is_arr do return {}, op_err(.Invalid_Type, ctx_name, field_name)

    for fv in arr {
        fs, is_str := fv.(json.String)
        if !is_str do return {}, op_err(.Invalid_Type, ctx_name, field_name)
        raw_tag := string(fs)

        // Поддержка как полного имени "base:solid", так и короткого "solid"
        tid, found := id_lookup(tag_reg, raw_tag)
        if !found && !op_str_has_byte(raw_tag, ':') {
            buf: [128]u8
            if q, qok := op_qualify_name_into(buf[:], "base", raw_tag); qok {
                tid, found = id_lookup(tag_reg, q)
            }
        }
        if !found {
            return {}, op_err(.Not_Found, ctx_name, raw_tag)
        }
        tag_mask_set(&mask, tid)
    }
    return mask, op_err_none()
}

op_physics_patch_json :: proc "contextless" (
dst: ^Physics_Props,
val: json.Value,
tag_reg: ^Id_Registry(Tag_Id),
ctx_name: string,
) -> Error {
    obj, is_obj := val.(json.Object)
    if !is_obj do return op_err(.Invalid_Type, ctx_name, "physics")

    for k, v in obj {
        switch k {
        case "tags", "flags":
            m, err := op_parse_tag_array(v, tag_reg, ctx_name, k)
            if err.kind != .None do return err
            dst.tags = m
        case "tags_add", "flags_add":
            m, err := op_parse_tag_array(v, tag_reg, ctx_name, k)
            if err.kind != .None do return err
            dst.tags[0] |= m[0]
            dst.tags[1] |= m[1]
        case "tags_remove", "flags_remove":
            m, err := op_parse_tag_array(v, tag_reg, ctx_name, k)
            if err.kind != .None do return err
            dst.tags[0] &~= m[0]
            dst.tags[1] &~= m[1]
        case "hardness":
            num, ok := op_json_num(v)
            if !ok do return op_err(.Invalid_Type, ctx_name, "hardness")
            dst.hardness = f32(num)
        case "density":
            num, ok := op_json_num(v)
            if !ok do return op_err(.Invalid_Type, ctx_name, "density")
            dst.density = f32(num)
        case "friction":
            num, ok := op_json_num(v)
            if !ok do return op_err(.Invalid_Type, ctx_name, "friction")
            dst.friction = f32(num)
        case:
            return op_err(.Unknown_Key, ctx_name, k)
        }
    }
    return op_err_none()
}

op_physics_validate :: proc "contextless" (p: ^Physics_Props, ctx_name: string) -> Error {
    if p.hardness < 0 && p.hardness != -1 {
        return op_err(.Validation_Failed, ctx_name, "physics.hardness")
    }
    if p.density <= 0 {
        return op_err(.Validation_Failed, ctx_name, "physics.density")
    }
    if p.friction < 0 {
        return op_err(.Validation_Failed, ctx_name, "physics.friction")
    }
    return op_err_none()
}

op_light_validate :: proc "contextless" (l: ^Light_Props, ctx_name: string) -> Error {
    if l.emit > 15  do return op_err(.Validation_Failed, ctx_name, "light.emit")
    if l.block > 15 do return op_err(.Validation_Failed, ctx_name, "light.block")
    return op_err_none()
}

op_blocks_verify_core :: proc "contextless" (ids: Block_Core_Ids) -> bool {
    return ids.air == 0 && ids.stone == 1 && ids.dirt == 2 && ids.grass == 3
}

op_hot_blocks_fill :: proc "contextless" (s: ^Blocks_State) {
    if s == nil do return
    n := id_count(&s.blocks.ids)
    if len(s.hot) < n do return

    missing_phys   := Physics_Props{hardness = 1, density = 2000, friction = 0.6}
    tag_mask_set(&missing_phys.tags, s.core_tags.solid)
    tag_mask_set(&missing_phys.tags, s.core_tags.opaque)
    missing_light  := Light_Props{emit = 0, block = 15}
    missing_render := Render_Props{color = {255, 255, 255}, alpha = 255}

    if missing_id, has_missing := id_lookup(&s.blocks.ids, "base:missing"); has_missing {
        if mp, ok := prop_get(&s.blocks.props, missing_id, Physics_Props); ok do missing_phys   = mp^
        if ml, ok := prop_get(&s.blocks.props, missing_id, Light_Props);   ok do missing_light  = ml^
        if mr, ok := prop_get(&s.blocks.props, missing_id, Render_Props);  ok do missing_render = mr^
    }

    phys_cid,   has_phys_pool   := s.blocks.props.pool_by_type[typeid_of(Physics_Props)]
    light_cid,  has_light_pool  := s.blocks.props.pool_by_type[typeid_of(Light_Props)]
    render_cid, has_render_pool := s.blocks.props.pool_by_type[typeid_of(Render_Props)]
    phys_pool   := has_phys_pool   ? (^Sparse_Pool(Physics_Props))(s.blocks.props.pools[phys_cid].impl)   : nil
    light_pool  := has_light_pool  ? (^Sparse_Pool(Light_Props))(s.blocks.props.pools[light_cid].impl)    : nil
    render_pool := has_render_pool ? (^Sparse_Pool(Render_Props))(s.blocks.props.pools[render_cid].impl) : nil

    for i in 0 ..< n {
        hp := Hot_Block_Props{
            tags        = missing_phys.tags,
            light_emit  = missing_light.emit,
            light_block = missing_light.block,
        }
        alpha := missing_render.alpha
        if phys_pool != nil {
            if pp, _, ok := op_pool_find_entry(phys_pool, u32(i)); ok {
                hp.tags = pp.tags
            }
        }
        if light_pool != nil {
            if lp, _, ok := op_pool_find_entry(light_pool, u32(i)); ok {
                hp.light_emit  = lp.emit
                hp.light_block = lp.block
            }
        }
        if render_pool != nil {
            if rp, _, ok := op_pool_find_entry(render_pool, u32(i)); ok {
                alpha = rp.alpha
            }
        }
        if alpha > 0 && alpha < 255 {
            hp.mesh_pass = .Blend
        } else if !tag_mask_has(hp.tags, s.core_tags.opaque) {
            hp.mesh_pass = .Transp
        } else {
            hp.mesh_pass = .Opaque
        }
        s.hot[i] = hp
    }
}

// ============================================================================
// [Operations :: Публичные read-only запросы для фазы Run]
// ============================================================================

blocks_read_view :: #force_inline proc "contextless" (s: ^Blocks_State) -> Blocks_Read_View {
    if s == nil do return {}
    return Blocks_Read_View{
        hot       = s.hot[:],
        core_ids  = s.core_ids,
        core_tags = s.core_tags,
    }
}

block_has_tag :: #force_inline proc "contextless" (view: Blocks_Read_View, id: Block, tag: Tag_Id) -> bool {
    if int(id) >= len(view.hot) do return false
    return tag_mask_has(view.hot[id].tags, tag)
}

block_is_solid :: #force_inline proc "contextless" (view: Blocks_Read_View, id: Block) -> bool {
    return block_has_tag(view, id, view.core_tags.solid)
}

block_light_emit :: #force_inline proc "contextless" (view: Blocks_Read_View, id: Block) -> u8 {
    if int(id) >= len(view.hot) do return 0
    return view.hot[id].light_emit
}

block_light_block :: #force_inline proc "contextless" (view: Blocks_Read_View, id: Block) -> u8 {
    if int(id) >= len(view.hot) do return 15
    return view.hot[id].light_block
}

blocks_names_view :: #force_inline proc "contextless" (s: ^Blocks_State) -> []string {
    if s == nil do return nil
    return s.blocks.ids.names[:]
}

blocks_lookup_view :: #force_inline proc "contextless" (s: ^Blocks_State) -> ct.Block_Lookup_View {
    if s == nil do return {}
    return ct.Block_Lookup_View{
        names   = s.blocks.ids.names[:],
        by_name = s.blocks.ids.by_name,
    }
}