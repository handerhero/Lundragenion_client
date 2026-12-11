package gui

import "core:math"
import "core:strconv"
import "core:strings"
import "core:fmt"
import "core:unicode/utf8"
import fs "vendor:fontstash"
import "../render"
import "../input"

// --- Парсинг полей JSON ---

op_parse_anchor :: proc(s: string) -> Anchor {
    switch s {
    case "top_left":      return .Top_Left
    case "top_center":    return .Top_Center
    case "top_right":     return .Top_Right
    case "center_left":   return .Center_Left
    case "center":        return .Center
    case "center_right":  return .Center_Right
    case "bottom_left":   return .Bottom_Left
    case "bottom_center": return .Bottom_Center
    case "bottom_right":  return .Bottom_Right
    }
    return .Top_Left
}

op_parse_kind :: proc(s: string) -> Widget_Kind {
    switch s {
    case "panel":     return .Panel
    case "bar":       return .Bar
    case "button":    return .Button
    case "slot_grid": return .Slot_Grid
    case "crosshair": return .Crosshair
    }
    return .Panel
}

op_parse_visibility :: proc(s: string) -> Visibility_Mode {
    switch s {
    case "always":         return .Always
    case "hud":            return .Hud
    case "inventory_open": return .Inventory_Open
    case "menu_open":      return .Menu_Open
    case "settings_open": return .Settings_Open
    }
    return .Always
}

op_parse_stat :: proc(s: string) -> Stat_Binding {
    switch s {
    case "hp":              return .Hp
    case "stamina":         return .Stamina
    case "hunger":          return .Hunger
    case "oxygen":          return .Oxygen
    case "xp":              return .Xp
    case "render_distance": return .Render_Distance
    case "gui_scale":       return .Gui_Scale
    case "ao_strength":     return .Ao_Strength
    case "rt_enabled":      return .Rt_Enabled
    case "rt_shadows":      return .Rt_Shadows
    case "rt_reflections":  return .Rt_Reflections
    case "rtao_enabled":    return .Rtao_Enabled
    }
    return .None
}

op_parse_hex_color :: proc(hex: string, fallback: [4]f32) -> [4]f32 {
    if len(hex) == 0 do return fallback
    s := hex[1:] if hex[0] == '#' else hex
    if len(s) != 6 && len(s) != 8 do return fallback

    val, ok := strconv.parse_u64(s, 16)
    if !ok do return fallback

    if len(s) == 6 {
        return {
            f32((val >> 16) & 0xFF) / 255.0,
            f32((val >> 8) & 0xFF) / 255.0,
            f32(val & 0xFF) / 255.0,
            1.0,
        }
    }
    return {
        f32((val >> 24) & 0xFF) / 255.0,
        f32((val >> 16) & 0xFF) / 255.0,
        f32((val >> 8) & 0xFF) / 255.0,
        f32(val & 0xFF) / 255.0,
    }
}

// --- Геометрия и видимость ---

op_is_widget_visible :: proc "contextless" (w: ^Widget, m: ^Gui_Model) -> bool {
    switch w.visible_when {
    case .Always:         return true
    case .Hud:            return !m.menu_open
    case .Inventory_Open: return m.inventory_open && !m.menu_open
    case .Menu_Open:      return m.menu_open && !m.settings_open
    case .Settings_Open:  return m.menu_open && m.settings_open
    }
    return true
}

op_resolve_rect :: proc "contextless" (w: ^Widget, sw, sh: f32) -> [4]f32 {
    rw := w.bounds[2]
    rh := w.bounds[3]

    if w.kind == .Slot_Grid && w.slot_count > 0 {
        cols := max(u16(1), w.cols)
        rows := (w.slot_count + cols - 1) / cols
        rw = f32(cols) * w.slot_size + f32(cols - 1) * w.slot_gap
        rh = f32(rows) * w.slot_size + f32(rows - 1) * w.slot_gap
    }

    ax, ay: f32
    switch w.anchor {
    case .Top_Left:      ax, ay = 0, 0
    case .Top_Center:    ax, ay = (sw - rw) * 0.5, 0
    case .Top_Right:     ax, ay = sw - rw, 0
    case .Center_Left:   ax, ay = 0, (sh - rh) * 0.5
    case .Center:        ax, ay = (sw - rw) * 0.5, (sh - rh) * 0.5
    case .Center_Right:  ax, ay = sw - rw, (sh - rh) * 0.5
    case .Bottom_Left:   ax, ay = 0, sh - rh
    case .Bottom_Center: ax, ay = (sw - rw) * 0.5, sh - rh
    case .Bottom_Right:  ax, ay = sw - rw, sh - rh
    }

    return {ax + w.bounds[0], ay + w.bounds[1], rw, rh}
}

op_point_in_rect :: #force_inline proc "contextless" (px, py: f32, r: [4]f32) -> bool {
    return px >= r[0] && py >= r[1] && px <= r[0] + r[2] && py <= r[1] + r[3]
}

op_stat_ratio :: proc "contextless" (m: ^Gui_Model, stat: Stat_Binding) -> f32 {
    s := &m.stats
    switch stat {
    case .None:    return 0
    case .Hp:      return s.hp / max(f32(1), s.max_hp)
    case .Stamina: return s.stamina / max(f32(1), s.max_stamina)
    case .Hunger:  return s.hunger / max(f32(1), s.max_hunger)
    case .Oxygen:  return s.oxygen / max(f32(1), s.max_oxygen)
    case .Xp:
        need := f32(max(u16(1), s.level)) * 100.0
        return f32(s.xp) / need
    case .Render_Distance:
        return f32(m.render_distance) / max(f32(1), f32(m.max_render_distance))
    case .Gui_Scale:
        return (m.gui_scale - GUI_MIN_SCALE) / max(f32(0.01), GUI_MAX_SCALE - GUI_MIN_SCALE)
    case .Ao_Strength:
        return m.ao_strength
    case .Rt_Enabled:
        return 1.0 if m.rt_enabled else 0.0
    case .Rt_Shadows:
        return 1.0 if m.rt_shadows else 0.0
    case .Rt_Reflections:
        return 1.0 if m.rt_reflections else 0.0
    case .Rtao_Enabled:
        return 1.0 if m.rtao_enabled else 0.0
    }
    return 0
}

// --- Hit-testing и обработка кликов ---

op_slot_at :: proc "contextless" (w: ^Widget, rect: [4]f32, px, py: f32) -> int {
    cols := max(u16(1), w.cols)
    for i in 0 ..< int(w.slot_count) {
        slot_idx := int(w.start_slot) + i
        if slot_idx >= INVENTORY_TOTAL_SLOTS do break
        col := f32(i % int(cols))
        row := f32(i / int(cols))
        sr := [4]f32{
            rect[0] + col * (w.slot_size + w.slot_gap),
            rect[1] + row * (w.slot_size + w.slot_gap),
            w.slot_size,
            w.slot_size,
        }
        if op_point_in_rect(px, py, sr) do return slot_idx
    }
    return -1
}

op_hit_test :: proc(state: ^Gui_State, sw, sh, px, py: f32) -> (widget_idx: int, slot_idx: int) {
    for i := len(state.widgets) - 1; i >= 0; i -= 1 {
        w := &state.widgets[i]
        if !op_is_widget_visible(w, &state.model) do continue
        rect := op_resolve_rect(w, sw, sh)
        if !op_point_in_rect(px, py, rect) do continue

        if w.kind == .Slot_Grid {
            s := op_slot_at(w, rect, px, py)
            if s >= 0 do return i, s
        } else if w.kind == .Button || w.kind == .Panel {
            return i, -1
        }
    }
    return -1, -1
}

op_process_input :: proc(state: ^Gui_State, sw, sh: f32, inp: Gui_Input) {
    clear(&state.events)

    // Скролл колеса переключает слот хотбара, когда меню не открыто
    if !state.model.menu_open && inp.scroll_y != 0 {
        dir := -1 if inp.scroll_y > 0 else 1
        next := (int(state.model.selected_slot) + dir + INVENTORY_HOTBAR_SLOTS) % INVENTORY_HOTBAR_SLOTS
        state.model.selected_slot = u8(next)
        append(&state.events, Gui_Event{
            kind     = .Select_Hotbar_Slot,
            src_slot = u16(next),
        })
    }

    if !inp.cursor_active {
        state.hovered_idx  = -1
        state.pressed_idx  = -1
        state.hovered_slot = -1
        return
    }

    hit_w, hit_s := op_hit_test(state, sw, sh, inp.cursor_x, inp.cursor_y)
    state.hovered_idx  = hit_w
    state.hovered_slot = hit_s

    if inp.left_pressed {
        state.pressed_idx = hit_w

        if hit_s >= 0 {
            if state.model.inventory_open {
                if state.held_slot < 0 {
                    if state.model.slots[hit_s].item_id != 0 {
                        state.held_slot = hit_s
                    } else if hit_s < INVENTORY_HOTBAR_SLOTS {
                        state.model.selected_slot = u8(hit_s)
                        append(&state.events, Gui_Event{kind = .Select_Hotbar_Slot, src_slot = u16(hit_s)})
                    }
                } else {
                    if state.held_slot != hit_s {
                        append(&state.events, Gui_Event{
                            kind     = .Inventory_Swap_Or_Merge,
                            src_slot = u16(state.held_slot),
                            dst_slot = u16(hit_s),
                        })
                    }
                    state.held_slot = -1
                }
            } else if hit_s < INVENTORY_HOTBAR_SLOTS {
                state.model.selected_slot = u8(hit_s)
                append(&state.events, Gui_Event{kind = .Select_Hotbar_Slot, src_slot = u16(hit_s)})
            }
        } else if hit_w >= 0 && state.widgets[hit_w].kind == .Button {
            w := &state.widgets[hit_w]
            append(&state.events, Gui_Event{
                kind   = .Button_Click,
                action = w.action,
            })
        } else if state.held_slot >= 0 && hit_w < 0 {
        // Клик мимо панели инвентаря с выбранным предметом -> выбросить
            append(&state.events, Gui_Event{
                kind     = .Inventory_Drop,
                src_slot = u16(state.held_slot),
                count    = 0,
            })
            state.held_slot = -1
        }
    }

    if inp.right_pressed && hit_s >= 0 && state.model.inventory_open {
        if state.held_slot >= 0 && state.held_slot != hit_s {
            append(&state.events, Gui_Event{
                kind     = .Inventory_Split_Half,
                src_slot = u16(state.held_slot),
                dst_slot = u16(hit_s),
            })
            state.held_slot = -1
        } else if state.held_slot < 0 && state.model.slots[hit_s].count >= 2 {
            state.held_slot = hit_s
        }
    }

    if !inp.left_down {
        state.pressed_idx = -1
    }
}

// --- Генерация render.Gui_Command ---

op_last_quad_x0 :: proc(state: ^Gui_State, phys_size: f32, text: string) -> f32 {
    fs.SetFont(&state.font, state.font_id)
    fs.SetSize(&state.font, phys_size)
    fs.SetAlignHorizontal(&state.font, .LEFT)
    fs.SetAlignVertical(&state.font, .TOP)
    last_x0 := f32(0)
    q: fs.Quad
    for iter := fs.TextIterInit(&state.font, 0, 0, text); fs.TextIterNext(&state.font, &iter, &q); {
        last_x0 = q.x0
    }
    return last_x0
}

op_ensure_wrap_cache :: proc(state: ^Gui_State, phys_size: f32) {
    if state.wrap_cache_size == phys_size do return
    state.wrap_cache_size = phys_size
    for i in 0 ..< 128 {
        state.wrap_ascii_w[i] = -1
    }
    if !state.font_loaded do return

    base_x := op_last_quad_x0(state, phys_size, "|")
    buf: [2]u8
    buf[1] = '|'
    for c in u8(32) ..= u8(126) {
        buf[0] = c
        state.wrap_ascii_w[c] = max(f32(0), op_last_quad_x0(state, phys_size, string(buf[:])) - base_x)
    }
}

op_calc_char_advance :: proc(state: ^Gui_State, phys_size: f32, r: rune) -> f32 {
    if r >= 0 && r < 128 {
        w := state.wrap_ascii_w[r]
        return w if w >= 0 else phys_size * 0.5
    }
    return phys_size * 0.65
}

op_calc_wrap_text :: proc(
state: ^Gui_State,
phys_size: f32,
text: string,
max_phys_w: f32,
out: ^[dynamic]string,
) {
    if len(text) == 0 do return
    if max_phys_w <= 0 || !state.font_loaded {
        append(out, text)
        return
    }

    op_ensure_wrap_cache(state, phys_size)

    // Быстрая O(N) проверка по массиву ширин — 0 вызовов fontstash
    total_w := f32(0)
    for r in text {
        total_w += op_calc_char_advance(state, phys_size, r)
    }
    if total_w <= max_phys_w {
        append(out, text)
        return
    }

    start := 0
    for start < len(text) {
        for start < len(text) && text[start] == ' ' do start += 1
        if start >= len(text) do break

        cur_w := f32(0)
        best_end := start
        last_sep := -1
        overflowed := false

        for r, byte_idx in text[start:] {
            cur_w += op_calc_char_advance(state, phys_size, r)
            end := start + byte_idx + utf8.rune_size(r)
            if cur_w > max_phys_w {
                overflowed = true
                break
            }
            best_end = end
            if r == ' ' || r == '|' || r == ',' || r == ';' {
                last_sep = end
            }
        }

        if !overflowed {
            append(out, text[start:])
            break
        }

        if best_end == start {
            _, sz := utf8.decode_rune_in_string(text[start:])
            best_end = start + max(1, sz)
        } else if last_sep > start {
            best_end = last_sep
        }

        append(out, strings.trim_right(text[start:best_end], " "))
        start = best_end
    }
}



op_push_rect_scaled :: proc(
state: ^Gui_State,
rect, color: [4]f32,
tex_id: u32 = 0,
uv_rect: [4]f32 = {0, 0, 1, 1},
) {
    scale := op_effective_scale(state)
    op_push_rect(&state.commands, op_calc_scale_rect(rect, scale), color, tex_id, uv_rect)
}

op_push_border_scaled :: proc(state: ^Gui_State, r, color: [4]f32, t: f32) {
    if t <= 0 || color[3] <= 0 do return
    op_push_rect_scaled(state, {r[0], r[1], r[2], t}, color)
    op_push_rect_scaled(state, {r[0], r[1] + r[3] - t, r[2], t}, color)
    op_push_rect_scaled(state, {r[0], r[1] + t, t, r[3] - 2 * t}, color)
    op_push_rect_scaled(state, {r[0] + r[2] - t, r[1] + t, t, r[3] - 2 * t}, color)
}

op_push_text :: proc(
state: ^Gui_State,
x, y, size: f32,
text: string,
color: [4]f32,
ah: fs.AlignHorizontal = .CENTER,
av: fs.AlignVertical   = .MIDDLE,
) {
    if !state.font_loaded || len(text) == 0 do return
    scale := op_effective_scale(state)
    px := math.round(x * scale)
    py := math.round(y * scale)

    fs.SetFont(&state.font, state.font_id)
    fs.SetSize(&state.font, size * scale)
    fs.SetAlignHorizontal(&state.font, ah)
    fs.SetAlignVertical(&state.font, av)

    q: fs.Quad
    for iter := fs.TextIterInit(&state.font, px, py, text); fs.TextIterNext(&state.font, &iter, &q); {
        op_push_rect(
        &state.commands,
        {q.x0, q.y0, q.x1 - q.x0, q.y1 - q.y0},
        color,
        render.FONT_TEX_ID,
        {q.s0, q.t0, q.s1, q.t1},
        )
    }
}

op_apply_default_events :: proc(state: ^Gui_State, inp: ^input.Input_State) {
    for ev in state.events {
        switch ev.kind {
        case .None, .Select_Hotbar_Slot:
        case .Button_Click:
            op_dispatch_action(state, ev.action)
        case .Inventory_Swap_Or_Merge:
            src := &state.model.slots[ev.src_slot]
            dst := &state.model.slots[ev.dst_slot]
            if dst.item_id == src.item_id && dst.item_id != 0 {
                space := u16(64) - min(u16(64), dst.count)
                moved := min(space, src.count)
                dst.count += moved
                src.count -= moved
                if src.count == 0 do src^ = {}
            } else {
                src^, dst^ = dst^, src^
            }
        case .Inventory_Split_Half:
            src := &state.model.slots[ev.src_slot]
            dst := &state.model.slots[ev.dst_slot]
            if dst.item_id == 0 && src.count >= 2 {
                half := src.count / 2
                dst^ = src^
                dst.count = half
                src.count -= half
            }
        case .Inventory_Drop:
            state.model.slots[ev.src_slot] = {}
        }
    }
}

op_emit_all_commands :: proc(state: ^Gui_State, screen_w, screen_h: f32, inp: Gui_Input) {
    clear(&state.commands)
    for i in 0 ..< len(state.widgets) {
        op_emit_widget(state, i, screen_w, screen_h)
    }

    if inp.cursor_active && state.held_slot >= 0 && state.held_slot < INVENTORY_TOTAL_SLOTS {
        item := state.model.slots[state.held_slot]
        if item.item_id != 0 && item.count > 0 {
            op_push_rect_scaled(
            state,
            {inp.cursor_x - 18, inp.cursor_y - 18, 36, 36},
            {1, 1, 1, 0.95},
            u32(item.item_id) * 6,
            )
        }
    }

    op_emit_debug_overlay(state, screen_w)
}

op_push_rect :: proc(
cmds: ^[dynamic]render.Gui_Command,
rect, color: [4]f32,
tex_id: u32 = 0,
uv_rect: [4]f32 = {0, 0, 1, 1},
) {
    if len(cmds) >= render.MAX_GUI_COMMANDS || color[3] <= 0 do return
    append(cmds, render.Gui_Command{
        bounds  = rect,
        uv_rect = uv_rect,
        color   = color,
        tex_id  = tex_id,
    })
}

op_push_border :: proc(cmds: ^[dynamic]render.Gui_Command, r, color: [4]f32, t: f32) {
    if t <= 0 || color[3] <= 0 do return
    op_push_rect(cmds, {r[0], r[1], r[2], t}, color)                   // top
    op_push_rect(cmds, {r[0], r[1] + r[3] - t, r[2], t}, color)        // bottom
    op_push_rect(cmds, {r[0], r[1] + t, t, r[3] - 2 * t}, color)       // left
    op_push_rect(cmds, {r[0] + r[2] - t, r[1] + t, t, r[3] - 2 * t}, color) // right
}

op_emit_widget :: proc(state: ^Gui_State, idx: int, sw, sh: f32) {
    w := &state.widgets[idx]
    if !op_is_widget_visible(w, &state.model) do return

    rect := op_resolve_rect(w, sw, sh)

    switch w.kind {
    case .Panel:
        op_push_rect_scaled(state, rect, w.color)
        op_push_border_scaled(state, rect, w.border_color, w.border_width)
        if len(w.label) > 0 {
            op_push_text(state, rect[0] + rect[2] * 0.5, rect[1] + 18, w.font_size, w.label, w.text_color)
        }

    case .Bar:
        ratio := math.clamp(op_stat_ratio(&state.model, w.stat), f32(0), f32(1))
        if w.hide_when_full && ratio >= 0.999 do return
        op_push_rect_scaled(state, rect, w.bg_color)
        pad := w.border_width
        inner_w := max(f32(0), rect[2] - 2 * pad) * ratio
        inner_h := max(f32(0), rect[3] - 2 * pad)
        if inner_w > 0 && inner_h > 0 {
            op_push_rect_scaled(state, {rect[0] + pad, rect[1] + pad, inner_w, inner_h}, w.fill_color)
        }
        op_push_border_scaled(state, rect, w.border_color, w.border_width)

        if w.stat == .Render_Distance {
            txt := fmt.tprintf("Прорисовка: %d", state.model.render_distance)
            op_push_text(state, rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5, w.font_size, txt, w.text_color)
        } else if w.stat == .Gui_Scale {
            txt := fmt.tprintf("Масштаб GUI: %.2fx", state.model.gui_scale)
            op_push_text(state, rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5, w.font_size, txt, w.text_color)
        } else if w.stat == .Ao_Strength {
            txt := fmt.tprintf("Сила AO: %.0f%%", state.model.ao_strength * 100.0)
            op_push_text(state, rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5, w.font_size, txt, w.text_color)
        } else if len(w.label) > 0 {
            op_push_text(state, rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5, w.font_size, w.label, w.text_color)
        }

    case .Button:
        col := w.color
        if state.pressed_idx == idx {
            col = w.press_color
        } else if state.hovered_idx == idx {
            col = w.hover_color
        }
        op_push_rect_scaled(state, rect, col)
        op_push_border_scaled(state, rect, w.border_color, w.border_width)
        btn_txt := w.label
        #partial switch w.stat {
        case .Rt_Enabled:
            btn_txt = fmt.tprintf("%s: %s", w.label, "ВКЛ" if state.model.rt_enabled else "ВЫКЛ")
        case .Rt_Shadows:
            btn_txt = fmt.tprintf("%s: %s", w.label, "ВКЛ" if state.model.rt_shadows else "ВЫКЛ")
        case .Rt_Reflections:
            btn_txt = fmt.tprintf("%s: %s", w.label, "ВКЛ" if state.model.rt_reflections else "ВЫКЛ")
        case .Rtao_Enabled:
            btn_txt = fmt.tprintf("%s: %s", w.label, "ВКЛ" if state.model.rtao_enabled else "ВЫКЛ")
        }
        if len(btn_txt) > 0 {
            op_push_text(state, rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5, w.font_size, btn_txt, w.text_color)
        }

    case .Crosshair:
        cx := sw * 0.5
        cy := sh * 0.5
        half_len := w.bounds[2] * 0.5
        thick := max(f32(1), w.bounds[3])
        op_push_rect_scaled(state, {cx - half_len, cy - thick * 0.5, w.bounds[2], thick}, w.color)
        op_push_rect_scaled(state, {cx - thick * 0.5, cy - half_len, thick, w.bounds[2]}, w.color)

    case .Slot_Grid:
        cols := max(u16(1), w.cols)
        for i in 0 ..< int(w.slot_count) {
            slot_idx := int(w.start_slot) + i
            if slot_idx >= INVENTORY_TOTAL_SLOTS do break

            col := f32(i % int(cols))
            row := f32(i / int(cols))
            sr := [4]f32{
                rect[0] + col * (w.slot_size + w.slot_gap),
                rect[1] + row * (w.slot_size + w.slot_gap),
                w.slot_size,
                w.slot_size,
            }

            bg := w.slot_bg_color
            if state.hovered_slot == slot_idx {
                bg = w.slot_hover_color
            }
            op_push_rect_scaled(state, sr, bg)

            if state.held_slot == slot_idx {
                op_push_border_scaled(state, sr, {1.0, 0.85, 0.2, 1.0}, 2.5)
            } else if slot_idx == int(state.model.selected_slot) {
                op_push_border_scaled(state, sr, w.slot_selected_color, 2.5)
            } else {
                op_push_border_scaled(state, sr, w.border_color, w.border_width)
            }

            item := state.model.slots[slot_idx]
            if item.item_id != 0 && item.count > 0 {
                pad := f32(6)
                icon_rect := [4]f32{sr[0] + pad, sr[1] + pad, sr[2] - 2 * pad, sr[3] - 2 * pad}
                op_push_rect_scaled(state, icon_rect, {1, 1, 1, 1}, u32(item.item_id) * 6)

                fill := math.clamp(f32(item.count) / 64.0, f32(0.08), f32(1.0))
                bar_rect := [4]f32{sr[0] + 4, sr[1] + sr[3] - 6, (sr[2] - 8) * fill, 3}
                op_push_rect_scaled(state, bar_rect, {0.9, 0.95, 1.0, 0.9})

                if item.count > 1 {
                    cnt := fmt.tprintf("%d", item.count)
                    op_push_text(state, sr[0] + sr[2] - 4, sr[1] + sr[3] - 4, 14, cnt, {1, 1, 1, 1}, .RIGHT, .BOTTOM)
                }
            }
        }
    }
}

gui_debug_clear :: proc(state: ^Gui_State) {
    state.debug_left_count  = 0
    state.debug_right_count = 0
}

gui_debug_left :: proc(state: ^Gui_State, line: string) {
    if state.debug_left_count < DEBUG_MAX_LINES {
        idx := state.debug_left_count
        n := min(len(line), DEBUG_LINE_CAP)
        copy(state.debug_left_buf[idx][:n], transmute([]u8)(line[:n]))
        state.debug_left_len[idx] = n
        state.debug_left_count += 1
        state.debug_dirty = true
    }
}

gui_debug_right :: proc(state: ^Gui_State, line: string) {
    if state.debug_right_count < DEBUG_MAX_LINES {
        idx := state.debug_right_count
        n := min(len(line), DEBUG_LINE_CAP)
        copy(state.debug_right_buf[idx][:n], transmute([]u8)(line[:n]))
        state.debug_right_len[idx] = n
        state.debug_right_count += 1
        state.debug_dirty = true
    }
}

op_push_text_boxed_phys :: proc(
state: ^Gui_State,
px, py, phys_size, phys_line_h: f32,
text: string,
text_col, bg_col: [4]f32,
ah: fs.AlignHorizontal = .LEFT,
) {
    if !state.font_loaded || len(text) == 0 do return
    if len(state.commands) + 1 >= render.MAX_GUI_COMMANDS do return

    fs.SetFont(&state.font, state.font_id)
    fs.SetSize(&state.font, phys_size)
    fs.SetAlignHorizontal(&state.font, ah)
    fs.SetAlignVertical(&state.font, .TOP)

    // Кладём заглушку под фон и заполняем bounds после единственного прохода по глифам
    bg_idx := len(state.commands)
    append(&state.commands, render.Gui_Command{color = bg_col})

    min_x, max_x := f32(1e9), f32(-1e9)
    drawn := false
    q: fs.Quad
    for iter := fs.TextIterInit(&state.font, math.round(px), math.round(py), text); fs.TextIterNext(&state.font, &iter, &q); {
        drawn = true
        min_x = min(min_x, q.x0)
        max_x = max(max_x, q.x1)
        op_push_rect(
        &state.commands,
        {q.x0, q.y0, q.x1 - q.x0, q.y1 - q.y0},
        text_col,
        render.FONT_TEX_ID,
        {q.s0, q.t0, q.s1, q.t1},
        )
    }

    if !drawn {
        resize(&state.commands, bg_idx)
        return
    }

    scale := op_effective_scale(state)
    pad_x := math.round(4.0 * scale)
    pad_y := math.round(2.0 * scale)
    box_h := math.ceil(phys_line_h + pad_y * 2)
    state.commands[bg_idx].bounds  = {math.floor(min_x - pad_x), math.floor(py - pad_y), math.ceil(max_x - min_x + pad_x * 2), box_h}
    state.commands[bg_idx].uv_rect = {0, 0, 1, 1}
}

op_emit_debug_overlay :: proc(state: ^Gui_State, vw: f32) {
    if !state.model.debug_open do return

    scale := op_effective_scale(state)
    phys_sw := vw * scale
    phys_font := math.round(14.0 * scale)
    _, _, phys_line_h := op_calc_line_metrics_phys(state, phys_font)
    phys_step_y := math.ceil(max(phys_line_h, phys_font * 1.2) + 6.0 * scale)

    pad_x := math.round(10.0 * scale)
    gap_x := math.round(24.0 * scale)
    max_col_w := max(f32(160), (phys_sw - 2 * pad_x - gap_x) * 0.5)

    text_col := [4]f32{0.94, 0.96, 1.0, 1.0}
    bg_col   := [4]f32{0.06, 0.07, 0.10, 0.68}
    wrapped  := make([dynamic]string, 0, 8, context.temp_allocator)

    y := math.round(10.0 * scale)
    for i in 0 ..< state.debug_left_count {
        clear(&wrapped)
        line_str := string(state.debug_left_buf[i][:state.debug_left_len[i]])
        op_calc_wrap_text(state, phys_font, line_str, max_col_w, &wrapped)
        for line in wrapped {
            op_push_text_boxed_phys(state, pad_x, y, phys_font, phys_line_h, line, text_col, bg_col, .LEFT)
            y += phys_step_y
        }
    }

    y = math.round(10.0 * scale)
    for i in 0 ..< state.debug_right_count {
        clear(&wrapped)
        line_str := string(state.debug_right_buf[i][:state.debug_right_len[i]])
        op_calc_wrap_text(state, phys_font, line_str, max_col_w, &wrapped)
        for line in wrapped {
            op_push_text_boxed_phys(state, phys_sw - pad_x, y, phys_font, phys_line_h, line, text_col, bg_col, .RIGHT)
            y += phys_step_y
        }
    }
}

// --- Регистр команд бэкенда ---

gui_set_action_context :: proc(state: ^Gui_State, user_data: rawptr) {
    state.action_user_data = user_data
}

gui_register_action :: proc(state: ^Gui_State, name: string, fn: Gui_Action_Proc) {
    if len(name) == 0 || fn == nil do return
    if name in state.actions {
        state.actions[name] = fn
        return
    }
    state.actions[strings.clone(name)] = fn
}

gui_set_render_distance :: proc(state: ^Gui_State, dist, max_dist: i32) {
    state.model.render_distance     = dist
    state.model.max_render_distance = max(i32(1), max_dist)
}

op_dispatch_action :: proc(state: ^Gui_State, action: string) -> bool {
    fn, ok := state.actions[action]
    if !ok || fn == nil do return false
    ctx := Gui_Action_Context{
        gui       = state,
        user_data = state.action_user_data,
        action    = action,
    }
    fn(&ctx)
    return true
}

op_register_builtin_actions :: proc(state: ^Gui_State) {
    gui_register_action(state, "resume", proc(ctx: ^Gui_Action_Context) {
        gui_set_menu_open(ctx.gui, false)
    })
    gui_register_action(state, "open_settings", proc(ctx: ^Gui_Action_Context) {
        ctx.gui.model.menu_open     = true
        ctx.gui.model.settings_open = true
    })
    gui_register_action(state, "close_settings", proc(ctx: ^Gui_Action_Context) {
        ctx.gui.model.settings_open = false
    })
    gui_register_action(state, "gui_scale_inc", proc(ctx: ^Gui_Action_Context) {
        gui_set_scale(ctx.gui, ctx.gui.model.gui_scale + GUI_SCALE_STEP)
    })
    gui_register_action(state, "gui_scale_dec", proc(ctx: ^Gui_Action_Context) {
        gui_set_scale(ctx.gui, ctx.gui.model.gui_scale - GUI_SCALE_STEP)
    })
}

// --- Калькулятор пикселей и раскладки ---

op_effective_scale :: #force_inline proc "contextless" (state: ^Gui_State) -> f32 {
    s := state.model.gui_scale
    return clamp(s if s > 0 else 1.0, GUI_MIN_SCALE, GUI_MAX_SCALE)
}

op_calc_virtual_screen :: #force_inline proc "contextless" (sw, sh, scale: f32) -> (vw, vh: f32) {
    return sw / scale, sh / scale
}

op_calc_cursor_virtual :: #force_inline proc "contextless" (cx, cy, scale: f32) -> (vx, vy: f32) {
    return cx / scale, cy / scale
}

op_calc_scale_rect :: #force_inline proc "contextless" (r: [4]f32, scale: f32) -> [4]f32 {
    return {
        math.round(r[0] * scale),
        math.round(r[1] * scale),
        math.round(r[2] * scale),
        math.round(r[3] * scale),
    }
}

op_calc_line_metrics_phys :: proc(state: ^Gui_State, phys_size: f32) -> (asc, desc, line_h: f32) {
    if !state.font_loaded do return phys_size * 0.8, -phys_size * 0.2, phys_size * 1.2
    fs.SetFont(&state.font, state.font_id)
    fs.SetSize(&state.font, phys_size)
    return fs.VerticalMetrics(&state.font)
}

op_calc_text_width_phys :: proc(state: ^Gui_State, phys_size: f32, text: string) -> f32 {
    if !state.font_loaded || len(text) == 0 do return 0
    fs.SetFont(&state.font, state.font_id)
    fs.SetSize(&state.font, phys_size)
    fs.SetAlignHorizontal(&state.font, .LEFT)
    fs.SetAlignVertical(&state.font, .TOP)

    max_x := f32(0)
    q: fs.Quad
    for iter := fs.TextIterInit(&state.font, 0, 0, text); fs.TextIterNext(&state.font, &iter, &q); {
        max_x = max(max_x, q.x1)
    }
    return max_x
}

// --- Публичный API для внешнего кода ---

gui_set_stats :: proc(state: ^Gui_State, s: Stats_Data) {
    state.model.stats = s
}

gui_set_inventory :: proc(state: ^Gui_State, selected: u8, slots: []Slot_Data) {
    state.model.selected_slot = selected % INVENTORY_HOTBAR_SLOTS
    state.held_slot = -1
    n := min(len(slots), INVENTORY_TOTAL_SLOTS)
    for i in 0 ..< n {
        state.model.slots[i] = slots[i]
    }
}

gui_set_inventory_open :: proc(state: ^Gui_State, open: bool) {
    state.model.inventory_open = open
    if !open do state.held_slot = -1
}

gui_set_menu_open :: proc(state: ^Gui_State, open: bool) {
    state.model.menu_open = open
    if !open do state.model.settings_open = false
    if open  do state.held_slot = -1
}

gui_set_slot :: proc(state: ^Gui_State, slot_idx: int, item: Slot_Data) {
    if slot_idx < 0 || slot_idx >= INVENTORY_TOTAL_SLOTS do return
    state.model.slots[slot_idx] = item
}

gui_commands :: proc(state: ^Gui_State) -> []render.Gui_Command {
    return state.commands[:]
}

gui_events :: proc(state: ^Gui_State) -> []Gui_Event {
    return state.events[:]
}
gui_set_scale :: proc(state: ^Gui_State, scale: f32) {
// Округляем до шага 0.25, чтобы не копилась погрешность float
    steps := math.round(clamp(scale, GUI_MIN_SCALE, GUI_MAX_SCALE) / GUI_SCALE_STEP)
    state.model.gui_scale = clamp(steps * GUI_SCALE_STEP, GUI_MIN_SCALE, GUI_MAX_SCALE)
}
