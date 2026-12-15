package gui

import "core:strings"
import "../render"
import fs "vendor:fontstash"
import "core:fmt"

gui_init :: proc(state: ^Gui_State, layout_path: string = DEFAULT_LAYOUT_PATH) -> bool {
    state^ = {
        layout_path  = strings.clone(layout_path),
        widgets      = make([dynamic]Widget),
        commands     = make([dynamic]render.Gui_Command),
        events       = make([dynamic]Gui_Event),
        actions      = make(map[string]Gui_Action_Proc),
        hovered_idx  = -1,
        pressed_idx  = -1,
        hovered_slot = -1,
        held_slot    = -1,
        hovered_chest_slot      = -1,
        held_chest_slot         = -1,
        last_hovered_chest_slot = -1,
        last_held_chest_slot    = -1,
    }
    fs.Init(&state.font, 512, 512, .TOPLEFT)
    font_candidates := [?]string{
        DEFAULT_FONT_PATH,
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/TTF/DejaVuSans.ttf",
        "/usr/share/fonts/noto/NotoSans-Regular.ttf",
    }
    state.font_id = -1
    for p in font_candidates {
        id := fs.AddFontPath(&state.font, "default", p)
        if id >= 0 {
            state.font_id = id
            state.font_loaded = true
            break
        }
    }
    if !state.font_loaded {
        fmt.eprintln("[GUI] Не найден .ttf шрифт — текст отключён")
    }
    state.model.render_distance     = 3
    state.model.max_render_distance = 16
    state.model.gui_scale = 1.0

    op_register_builtin_actions(state)
    return gui_load_layout(state, layout_path)
}



mem_clear_widgets :: proc(state: ^Gui_State) {
    for &w in state.widgets {
        delete(w.id)
        delete(w.action)
        delete(w.label)
    }
    clear(&state.widgets)
}

gui_destroy :: proc(state: ^Gui_State) {
    mem_clear_widgets(state)
    delete(state.widgets)
    delete(state.commands)
    delete(state.events)
    fs.Destroy(&state.font)
    for k, _ in state.actions {
        delete(k)
    }
    delete(state.actions)
    delete(state.layout_path)
    state^ = {}
}

mem_free_file_def :: proc(def: ^Gui_File_Def) {
    for &w in def.widgets {
        delete(w.id)
        delete(w.kind)
        delete(w.anchor)
        delete(w.visible_when)
        delete(w.color)
        delete(w.bg_color)
        delete(w.fill_color)
        delete(w.border_color)
        delete(w.hover_color)
        delete(w.press_color)
        delete(w.slot_bg_color)
        delete(w.slot_hover_color)
        delete(w.slot_selected_color)
        delete(w.stat)
        delete(w.action)
        delete(w.label)
        delete(w.text_color)
    }
    delete(def.widgets)
    def^ = {}
}