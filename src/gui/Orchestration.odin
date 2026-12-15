package gui

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import fs "vendor:fontstash"
import "vendor:glfw"
import "../input"
import "../render"

gui_load_layout :: proc(state: ^Gui_State, path: string) -> bool {
    raw, err := os.read_entire_file(path, context.allocator)
    if err != nil {
        fmt.eprintfln("[GUI] Не удалось прочитать описание GUI '%s': %v", path, err)
        return false
    }
    defer delete(raw)

    def: Gui_File_Def
    if uerr := json.unmarshal(raw, &def); uerr != nil {
        fmt.eprintfln("[GUI] Ошибка парсинга '%s': %v", path, uerr)
        mem_free_file_def(&def)
        return false
    }
    defer mem_free_file_def(&def)

    mem_clear_widgets(state)

    for wd in def.widgets {
        w := Widget{
            id                  = strings.clone(wd.id),
            kind                = op_parse_kind(wd.kind),
            anchor              = op_parse_anchor(wd.anchor),
            visible_when        = op_parse_visibility(wd.visible_when),
            bounds              = {wd.x, wd.y, wd.w, wd.h},

            color               = op_parse_hex_color(wd.color, {0.15, 0.15, 0.18, 0.85}),
            bg_color            = op_parse_hex_color(wd.bg_color, {0.08, 0.08, 0.10, 0.90}),
            fill_color          = op_parse_hex_color(wd.fill_color, {0.85, 0.25, 0.25, 1.0}),
            border_color        = op_parse_hex_color(wd.border_color, {0.35, 0.38, 0.45, 0.95}),
            hover_color         = op_parse_hex_color(wd.hover_color, {0.26, 0.30, 0.38, 0.95}),
            press_color         = op_parse_hex_color(wd.press_color, {0.12, 0.14, 0.18, 1.0}),
            slot_bg_color       = op_parse_hex_color(wd.slot_bg_color, {0.10, 0.11, 0.14, 0.85}),
            slot_hover_color    = op_parse_hex_color(wd.slot_hover_color, {0.25, 0.28, 0.34, 0.95}),
            slot_selected_color = op_parse_hex_color(wd.slot_selected_color, {1.0, 1.0, 1.0, 1.0}),
            border_width        = wd.border_width if wd.border_width > 0 else 1.5,

            stat                = op_parse_stat(wd.stat),
            hide_when_full      = wd.hide_when_full,
            action              = strings.clone(wd.action),

            start_slot          = wd.start_slot,
            slot_count          = wd.slot_count,
            cols                = wd.cols if wd.cols > 0 else 9,
            slot_size           = wd.slot_size if wd.slot_size > 0 else 48,
            slot_gap            = wd.slot_gap,
            label      = strings.clone(wd.label),
            text_color = op_parse_hex_color(wd.text_color, {1, 1, 1, 1}),
            font_size  = wd.font_size if wd.font_size > 0 else 18,
        }
        append(&state.widgets, w)
    }

    fmt.printfln("[GUI] Загружено виджетов из '%s': %d", path, len(state.widgets))
    return true
}

gui_update :: proc(state: ^Gui_State, screen_w, screen_h: f32, inp: Gui_Input) {
    scale := op_effective_scale(state)
    vw, vh := op_calc_virtual_screen(screen_w, screen_h, scale)

    v_inp := inp
    v_inp.cursor_x, v_inp.cursor_y = op_calc_cursor_virtual(inp.cursor_x, inp.cursor_y, scale)

    op_process_input(state, vw, vh, v_inp)
    op_emit_all_commands(state, vw, vh, v_inp)
}

// 1. Быстрая часть на Thread 0 (~0.005 ms): клавиши, GLFW-курсор, hit-test, клики
gui_step_input :: proc(state: ^Gui_State, r: ^render.State, inp: ^input.Input_State) {
    if input.op_input_key_pressed(inp, glfw.KEY_E) && !state.model.menu_open {
        gui_set_inventory_open(state, !state.model.inventory_open)
    }
    if input.op_input_key_pressed(inp, glfw.KEY_ESCAPE) {
        if state.model.inventory_open {
            gui_set_inventory_open(state, false)
        } else if state.model.menu_open && state.model.settings_open {
            state.model.settings_open = false
        } else {
            gui_set_menu_open(state, !state.model.menu_open)
        }
    }
    if input.op_input_key_pressed(inp, glfw.KEY_F3) {
        state.model.debug_open = !state.model.debug_open
    }

    hotkey_slot := -1
    if !state.model.menu_open {
        for k in 0 ..< INVENTORY_HOTBAR_SLOTS {
            if input.op_input_key_pressed(inp, glfw.KEY_1 + i32(k)) {
                hotkey_slot = k
            }
        }
    }

    win := glfw.WindowHandle(r.window.handle)
    want_unlock := state.model.inventory_open || state.model.menu_open
    if inp.mouse.cursor_unlocked != want_unlock {
        input.input_set_cursor_unlocked(win, inp, want_unlock)
    }

    win_w, win_h := glfw.GetWindowSize(win)
    sw := f32(r.vk.extent.width)
    sh := f32(r.vk.extent.height)
    cx, cy := inp.mouse.cursor_x, inp.mouse.cursor_y
    if win_w > 0 && win_h > 0 {
        cx *= sw / f32(win_w)
        cy *= sh / f32(win_h)
    }

    scale := op_effective_scale(state)
    vw, vh := op_calc_virtual_screen(sw, sh, scale)
    vx, vy := op_calc_cursor_virtual(cx, cy, scale)

    gui_inp := Gui_Input{
        cursor_x      = vx,
        cursor_y      = vy,
        cursor_active = inp.mouse.cursor_unlocked,
        left_down     = inp.mouse.left_down,
        left_pressed  = inp.mouse.left_pressed,
        right_pressed = inp.mouse.right_pressed,
        scroll_y      = inp.mouse.scroll_y,
    }

    op_process_input(state, vw, vh, gui_inp)

    if hotkey_slot >= 0 {
        hot, has_hot := op_find_ext_by_kind(&state.model, EXT_KIND_HOTBAR)
        cnt := int(hot.slot_count) if (has_hot && hot.slot_count > 0) else INVENTORY_HOTBAR_SLOTS
        if hotkey_slot < cnt && int(state.model.selected_local) != hotkey_slot {
            state.model.selected_slot  = u8(hotkey_slot)
            state.model.selected_local = u16(hotkey_slot)
            if has_hot {
                state.model.selected_ext  = hot.id
                state.model.selected_flat = i32(hot.slot_offset) + i32(hotkey_slot)
            } else {
                state.model.selected_flat = i32(hotkey_slot)
            }
            append(&state.events, Gui_Event{kind = .Select_Hotbar_Slot, src_slot = u16(hotkey_slot)})
        }
    }

    op_apply_default_events(state, inp)

    want_unlock = state.model.inventory_open || state.model.menu_open
    if inp.mouse.cursor_unlocked != want_unlock {
        input.input_set_cursor_unlocked(win, inp, want_unlock)
    }
    gui_inp.cursor_active = inp.mouse.cursor_unlocked

    scale = op_effective_scale(state)
    vw, vh = op_calc_virtual_screen(sw, sh, scale)
    gui_inp.cursor_x, gui_inp.cursor_y = op_calc_cursor_virtual(cx, cy, scale)

    state.pending_vw  = vw
    state.pending_vh  = vh
    state.pending_inp = gui_inp
}

// 2. Тяжёлая CPU-часть (выполняется НА ВОРКЕРЕ AspidTS параллельно с render_frame!):
// Во время работы не трогает ни r (render.State), ни inp, ни glfw.
gui_step_build_commands :: proc(state: ^Gui_State) {
    holding_item := state.pending_inp.cursor_active && state.held_slot >= 0
    dirty := !state.has_cached_cmds ||
    state.debug_dirty ||
    holding_item ||
    state.model        != state.last_model ||
    state.pending_vw   != state.last_vw ||
    state.pending_vh   != state.last_vh ||
    state.hovered_idx  != state.last_hovered_idx ||
    state.pressed_idx  != state.last_pressed_idx ||
    state.hovered_slot != state.last_hovered_slot ||
    state.held_slot    != state.last_held_slot

    state.commands_rebuilt = dirty
    if dirty {
        op_emit_all_commands(state, state.pending_vw, state.pending_vh, state.pending_inp)
        state.last_model        = state.model
        state.last_vw           = state.pending_vw
        state.last_vh           = state.pending_vh
        state.last_hovered_idx  = state.hovered_idx
        state.last_pressed_idx  = state.pressed_idx
        state.last_hovered_slot = state.hovered_slot
        state.last_held_slot    = state.held_slot
        state.has_cached_cmds   = true
        state.debug_dirty       = false
    }
}

// 3. Финализация на Thread 0 после sync: загрузка в Vulkan + сброс debug-строк
gui_step_upload :: proc(state: ^Gui_State, r: ^render.State) {
    dirty: [4]f32
    if state.font_loaded && fs.ValidateTexture(&state.font, &dirty) {
        render.upload_font_atlas(r, state.font.textureData, u32(state.font.width), u32(state.font.height))
    }
    // Если ваш render.upload_gui_commands просто обновляет буфер текущего swapchain-кадра, оставляем вызов всегда;
    // если у render единый persistent GPU-буфер, можно вызывать только при `if state.commands_rebuilt`.
    render.upload_gui_commands(r, state.commands[:])
}