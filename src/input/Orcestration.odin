package input

import "base:runtime"
import "vendor:glfw"
import "../engine_math"
import "../render"

input_init :: proc(window: glfw.WindowHandle, state: ^Input_State) {
    state.count = 0
    op_mouse_reset(&state.mouse, mode = .Minecraft, allow_4d = false)

    glfw.SetWindowUserPointer(window, state)
    glfw.SetInputMode(window, glfw.CURSOR, glfw.CURSOR_DISABLED)
    glfw.SetCursorPosCallback(window, cursor_pos_callback)
    glfw.SetKeyCallback(window, key_callback)
    glfw.SetMouseButtonCallback(window, mouse_button_callback)
    glfw.SetScrollCallback(window, scroll_callback)
}

cursor_pos_callback :: proc "c" (window: glfw.WindowHandle, xpos, ypos: f64) {
    context = runtime.default_context()
    state := cast(^Input_State)glfw.GetWindowUserPointer(window)
    if state == nil do return

    state.mouse.cursor_x = f32(xpos)
    state.mouse.cursor_y = f32(ypos)
    if !state.mouse.cursor_unlocked {
        op_mouse_accumulate_pos(&state.mouse, xpos, ypos)
    }
}

mouse_button_callback :: proc "c" (window: glfw.WindowHandle, button, action, mods: i32) {
    context = runtime.default_context()
    state := cast(^Input_State)glfw.GetWindowUserPointer(window)
    if state == nil do return

    op_mouse_button_event(&state.mouse, button, action)
}

scroll_callback :: proc "c" (window: glfw.WindowHandle, xoffset, yoffset: f64) {
    context = runtime.default_context()
    state := cast(^Input_State)glfw.GetWindowUserPointer(window)
    if state == nil do return

    op_mouse_scroll_event(&state.mouse, yoffset)
}

input_set_cursor_unlocked :: proc(window: glfw.WindowHandle, state: ^Input_State, unlocked: bool) {
    if state.mouse.cursor_unlocked == unlocked do return
    state.mouse.cursor_unlocked = unlocked
    state.mouse.first_mouse     = true
    state.mouse.dx              = 0
    state.mouse.dy              = 0
    mode := glfw.CURSOR_NORMAL if unlocked else glfw.CURSOR_DISABLED
    glfw.SetInputMode(window, glfw.CURSOR, i32(mode))
}

// В key_callback (убираем принудительный выход на ESC, отдаём его клиенту)
key_callback :: proc "c" (window: glfw.WindowHandle, key, scancode, action, mods: i32) {
    context = runtime.default_context()
    state := cast(^Input_State)glfw.GetWindowUserPointer(window)
    if state == nil do return

    if action == glfw.PRESS {
        op_input_add_key(state, key)
        op_input_add_pressed_key(state, key)
    } else if action == glfw.RELEASE {
        op_input_remove_key(state, key)
    }
}
update_camera_rotation :: proc(camera: ^render.Camera, mouse: ^Mouse_State) {
    if mouse.dx == 0 && mouse.dy == 0 do return
    if mouse.cursor_unlocked do return

    delta_yaw, delta_pitch := op_mouse_consume_radians(mouse)

    if mouse.has_4d_privilege && mouse.is_4d_active {
        op_camera_rotate_4d(camera, delta_yaw, delta_pitch)
        return
    }

    if !engine_math.rot4d_is_4d_locked(camera.transposition) {
        engine_math.rot4d_lock_4th_dimension(&camera.transposition)
    }

    switch mouse.mode {
    case .Minecraft:
        op_camera_rotate_minecraft(camera, delta_yaw, delta_pitch)
    case .Space:
        op_camera_rotate_space(camera, delta_yaw, delta_pitch)
    }
}