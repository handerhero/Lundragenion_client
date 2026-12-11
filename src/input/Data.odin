package input

MAX_ACTIVE_KEYS         :: 16
DEFAULT_SENSITIVITY     :: f32(0.002)
CAMERA_MAX_PITCH_RAD    :: f32(1.55)

Camera_Mode :: enum {
Minecraft, // Привязана к Y-оси (нет заваливания горизонта)
Space,     // Свободный полёт (6DOF, космосим)
}

Mouse_State :: struct {
    last_x:           f64,
    last_y:           f64,
    dx:               f32,
    dy:               f32,
    cursor_x:         f32,
    cursor_y:         f32,
    scroll_y:         f32,
    left_down:        bool,
    left_pressed:     bool,
    right_pressed:    bool,
    cursor_unlocked:  bool,
    first_mouse:      bool,
    sensitivity:      f32,
    mode:             Camera_Mode,
    has_4d_privilege: bool,
    is_4d_active:     bool,
}
// input/Data.odin
Input_State :: struct {
    keys:           [MAX_ACTIVE_KEYS]i32,
    count:          int,
    pressed_keys:   [MAX_ACTIVE_KEYS]i32,
    pressed_count:  int,
    quit_requested: bool,
    mouse:          Mouse_State,
}