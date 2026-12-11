package input

import "core:math"
import "../engine_math"
import "../render"


// В input/Ops.odin
op_input_add_pressed_key :: proc(state: ^Input_State, key: i32) {
    for i in 0 ..< state.pressed_count {
        if state.pressed_keys[i] == key do return
    }
    if state.pressed_count < MAX_ACTIVE_KEYS {
        state.pressed_keys[state.pressed_count] = key
        state.pressed_count += 1
    }
}

op_input_key_down :: proc(state: ^Input_State, key: i32) -> bool {
    for i in 0 ..< state.count {
        if state.keys[i] == key do return true
    }
    return false
}

op_input_key_pressed :: proc(state: ^Input_State, key: i32) -> bool {
    for i in 0 ..< state.pressed_count {
        if state.pressed_keys[i] == key do return true
    }
    return false
}


// --- Операции с клавиатурой ---

op_input_add_key :: proc(state: ^Input_State, key: i32) {
    for i in 0..<state.count {
        if state.keys[i] == key do return
    }
    if state.count < MAX_ACTIVE_KEYS {
        state.keys[state.count] = key
        state.count += 1
    }
}

op_input_remove_key :: proc(state: ^Input_State, key: i32) {
    for i in 0..<state.count {
        if state.keys[i] == key {
            state.keys[i] = state.keys[state.count - 1]
            state.count -= 1
            return
        }
    }
}

// --- Операции с состоянием мыши ---

op_mouse_reset :: proc(state: ^Mouse_State, mode: Camera_Mode = .Minecraft, allow_4d := false) {
    state.last_x           = 0
    state.last_y           = 0
    state.dx               = 0
    state.dy               = 0
    state.first_mouse      = true
    state.sensitivity      = DEFAULT_SENSITIVITY
    state.mode             = mode
    state.has_4d_privilege = allow_4d
    state.is_4d_active     = false
}

op_mouse_accumulate_pos :: proc(state: ^Mouse_State, xpos, ypos: f64) {
    if state.first_mouse {
        state.last_x      = xpos
        state.last_y      = ypos
        state.first_mouse = false
        return
    }

    state.dx     += f32(xpos - state.last_x)
    state.dy     += f32(ypos - state.last_y)
    state.last_x  = xpos
    state.last_y  = ypos
}

op_mouse_consume_radians :: proc(state: ^Mouse_State) -> (delta_yaw, delta_pitch: f32) {
    delta_yaw   = state.dx * state.sensitivity
    delta_pitch = state.dy * state.sensitivity
    state.dx    = 0
    state.dy    = 0
    return delta_yaw, delta_pitch
}

// --- Операции поворота камеры (не зависят от Mouse_State) ---

op_camera_rotate_4d :: proc(camera: ^render.Camera, delta_xw, delta_pitch: f32) {
    r_xw    := engine_math.rot4d_from_plane_4d({1, 0, 0}, delta_xw)
    r_pitch := engine_math.rot4d_from_axis_angle_3d({1, 0, 0}, delta_pitch)
    r_local := engine_math.rot4d_mul(r_xw, r_pitch)

    camera.transposition   = engine_math.rot4d_mul(camera.transposition, r_local)
    camera.transposition.p = engine_math.quat_normalize(camera.transposition.p)
    camera.transposition.q = engine_math.quat_normalize(camera.transposition.q)
}

op_camera_rotate_minecraft :: proc(camera: ^render.Camera, delta_yaw, delta_pitch: f32) {
    camera.yaw  += delta_yaw
    camera.pitch = math.clamp(camera.pitch + delta_pitch, -CAMERA_MAX_PITCH_RAD, CAMERA_MAX_PITCH_RAD)

    q_yaw   := engine_math.quat_from_axis_angle({0, 1, 0}, camera.yaw)
    q_pitch := engine_math.quat_from_axis_angle({1, 0, 0}, camera.pitch)
    q_final := engine_math.quat_normalize(engine_math.quat_mul(q_yaw, q_pitch))

    camera.transposition = engine_math.Rot4D{
        p = q_final,
        q = q_final,
    }
}

op_camera_rotate_space :: proc(camera: ^render.Camera, delta_yaw, delta_pitch: f32) {
    r_yaw   := engine_math.rot4d_from_axis_angle_3d({0, 1, 0}, delta_yaw)
    r_pitch := engine_math.rot4d_from_axis_angle_3d({1, 0, 0}, delta_pitch)
    r_local := engine_math.rot4d_mul(r_yaw, r_pitch)

    camera.transposition   = engine_math.rot4d_mul(camera.transposition, r_local)
    camera.transposition.p = engine_math.quat_normalize(camera.transposition.p)
    camera.transposition.q = engine_math.quat_normalize(camera.transposition.q)
}

op_mouse_button_event :: proc(state: ^Mouse_State, button, action: i32) {
    if button == 0 { // GLFW_MOUSE_BUTTON_LEFT
        if action == 1 { // GLFW_PRESS
            state.left_down    = true
            state.left_pressed = true
        } else if action == 0 { // GLFW_RELEASE
            state.left_down = false
        }
    } else if button == 1 && action == 1 { // GLFW_MOUSE_BUTTON_RIGHT + GLFW_PRESS
        state.right_pressed = true
    }
}

op_mouse_scroll_event :: proc(state: ^Mouse_State, yoffset: f64) {
    state.scroll_y += f32(yoffset)
}

op_input_end_frame :: proc(state: ^Input_State) {
    state.pressed_count       = 0
    state.mouse.left_pressed  = false
    state.mouse.right_pressed = false
    state.mouse.scroll_y      = 0
}