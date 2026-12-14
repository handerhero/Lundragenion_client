package gui

import "../render"
import fs "vendor:fontstash"

DEFAULT_LAYOUT_PATH :: "resources/gui/hud.json"
DEFAULT_FONT_PATH :: "resources/fonts/Inter.ttf"

INVENTORY_HOTBAR_SLOTS :: 9
INVENTORY_TOTAL_SLOTS  :: 90

DEBUG_MAX_LINES :: 24
DEBUG_LINE_CAP  :: 192

GUI_MIN_SCALE  :: f32(0.75)
GUI_MAX_SCALE  :: f32(2.50)
GUI_SCALE_STEP :: f32(0.25)

Visibility_Mode :: enum {
    Always,
    Hud,
    Inventory_Open,
    Menu_Open,
    Settings_Open,
}

Stat_Binding :: enum {
    None,
    Hp,
    Stamina,
    Hunger,
    Oxygen,
    Xp,
    Render_Distance,
    Gui_Scale,
    Ao_Strength,
    Rt_Enabled,
    Rt_Shadows,
    Rt_Reflections,
    Rtao_Enabled,
}


Gui_Model :: struct {
    stats:               Stats_Data,
    selected_slot:       u8,
    slots:               [INVENTORY_TOTAL_SLOTS]Slot_Data,
    inventory_open:      bool,
    menu_open:           bool,
    settings_open:       bool,
    debug_open:          bool,
    render_distance:     i32,
    max_render_distance: i32,
    gui_scale:           f32,
    rt_enabled:          bool,
    rt_shadows:          bool,
    rt_reflections:      bool,
    rtao_enabled:        bool,
    ao_strength:         f32,
}

Gui_Action_Context :: struct {
    gui:       ^Gui_State,
    user_data: rawptr,
    action:    string,
}

Gui_Action_Proc :: #type proc(ctx: ^Gui_Action_Context)



Gui_State :: struct {
    layout_path:      string,
    widgets:          [dynamic]Widget,
    commands:         [dynamic]render.Gui_Command,
    events:           [dynamic]Gui_Event,
    debug_left:        [DEBUG_MAX_LINES]string,
    debug_left_count:  int,
    debug_right:       [DEBUG_MAX_LINES]string,
    debug_right_count: int,

    actions:          map[string]Gui_Action_Proc,
    action_user_data: rawptr,
    wrap_cache_size: f32,
    wrap_ascii_w:    [128]f32,

    model:            Gui_Model,

    font:        fs.FontContext,
    font_id:     int,
    font_loaded: bool,

    hovered_idx:      int,
    pressed_idx:      int,
    hovered_slot:     int,
    held_slot:        int,
    pending_vw:        f32,
    pending_vh:        f32,
    pending_inp:       Gui_Input,
    commands_rebuilt:  bool,

    last_model:        Gui_Model,
    last_vw, last_vh:  f32,
    last_hovered_idx:  int,
    last_pressed_idx:  int,
    last_hovered_slot: int,
    last_held_slot:    int,
    has_cached_cmds:   bool,


    debug_left_buf:    [DEBUG_MAX_LINES][DEBUG_LINE_CAP]u8,
    debug_left_len:    [DEBUG_MAX_LINES]int,
    debug_right_buf:   [DEBUG_MAX_LINES][DEBUG_LINE_CAP]u8,
    debug_right_len:   [DEBUG_MAX_LINES]int,
    debug_dirty:       bool,
}

Anchor :: enum {
    Top_Left,
    Top_Center,
    Top_Right,
    Center_Left,
    Center,
    Center_Right,
    Bottom_Left,
    Bottom_Center,
    Bottom_Right,
}

Widget_Kind :: enum {
    Panel,
    Bar,
    Button,
    Slot_Grid,
    Crosshair,
}


Stats_Data :: struct {
    hp, max_hp:           f32,
    stamina, max_stamina: f32,
    hunger, max_hunger:   f32,
    oxygen, max_oxygen:   f32,
    level:                u16,
    xp:                   u32,
}

Slot_Data :: struct {
    item_id:    u16,
    count:      u16,
    durability: u16,
    meta:       u16,
}

Gui_Input :: struct {
    cursor_x:       f32,
    cursor_y:       f32,
    cursor_active:  bool, // true, когда курсор разблокирован (можно кликать по GUI)
    left_down:      bool,
    left_pressed:   bool,
    right_pressed:  bool,
    scroll_y:       f32,
}

Gui_Event_Kind :: enum {
    None,
    Button_Click,
    Select_Hotbar_Slot,
    Inventory_Swap_Or_Merge,
    Inventory_Split_Half,
    Inventory_Drop,
}

Gui_Event :: struct {
    kind:     Gui_Event_Kind,
    action:   string, // не владеющая ссылка на Widget.action
    src_slot: u16,
    dst_slot: u16,
    count:    u16,
}

Widget :: struct {
    id:                  string,
    kind:                Widget_Kind,
    anchor:              Anchor,
    visible_when:        Visibility_Mode,
    bounds:              [4]f32, // x, y (смещение от anchor), w, h

    color:               [4]f32,
    bg_color:            [4]f32,
    fill_color:          [4]f32,
    border_color:        [4]f32,
    hover_color:         [4]f32,
    press_color:         [4]f32,
    slot_bg_color:       [4]f32,
    slot_hover_color:    [4]f32,
    slot_selected_color: [4]f32,
    border_width:        f32,
    label:      string,
    text_color: [4]f32,
    font_size:  f32,

    // Bar
    stat:                Stat_Binding,
    hide_when_full:      bool,

    // Button
    action:              string,

    // Slot_Grid
    start_slot:          u16,
    slot_count:          u16,
    cols:                u16,
    slot_size:           f32,
    slot_gap:            f32,
}

// Схема для загрузки из JSON
Gui_Widget_Def :: struct {
    id:                  string,
    kind:                string,
    anchor:              string,
    visible_when:        string,
    x, y, w, h:          f32,

    color:               string,
    bg_color:            string,
    fill_color:          string,
    border_color:        string,
    hover_color:         string,
    press_color:         string,
    slot_bg_color:       string,
    slot_hover_color:    string,
    slot_selected_color: string,
    border_width:        f32,

    stat:                string,
    hide_when_full:      bool,
    action:              string,
    label:      string,
    text_color: string,
    font_size:  f32,

    start_slot:          u16,
    slot_count:          u16,
    cols:                u16,
    slot_size:           f32,
    slot_gap:            f32,
}

Gui_File_Def :: struct {
    version: u32,
    widgets: []Gui_Widget_Def,
}