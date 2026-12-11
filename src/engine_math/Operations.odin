package engine_math

import "core:math"
import "core:math/linalg"

// 4D MATH

// ==========================================
// Базовые математические хелперы для Quat
// ==========================================

quat_identity :: proc() -> Quat {
    return Quat{x = 0, y = 0, z = 0, w = 1}
}

// Сопряжение кватерниона: q* = (-v, w)
quat_conjugate :: proc(q: Quat) -> Quat {
    return Quat{x = -q.x, y = -q.y, z = -q.z, w = q.w}
}

// Умножение кватернионов по правилам Грассмана
quat_mul :: proc(a, b: Quat) -> Quat {
    return Quat{
        w = a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
        x = a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
        y = a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
        z = a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
    }
}

// Нормализация кватерниона
quat_normalize :: proc(q: Quat) -> Quat {
    len := math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w)
    if len <= 0 do return quat_identity()
    inv := 1.0 / len
    return Quat{x = q.x * inv, y = q.y * inv, z = q.z * inv, w = q.w * inv}
}

// ==========================================
// Процедуры для 4D-вращения (Rot4D)
// ==========================================

// 1. Единичное вращение (нет вращения)
rot4d_identity :: proc() -> Rot4D {
    return Rot4D{
        p = quat_identity(),
        q = quat_identity(),
    }
}

// 2. Обычное 3D-вращение (4-е измерение аппаратно заблокировано: p == q)
rot4d_from_axis_angle_3d :: proc(axis: [3]f32, angle_rad: f32) -> Rot4D {
    half_angle := angle_rad * 0.5
    s := math.sin(half_angle)
    c := math.cos(half_angle)

    norm_axis := linalg.normalize(axis)
    k := Quat{
        x = norm_axis.x * s,
        y = norm_axis.y * s,
        z = norm_axis.z * s,
        w = c,
    }

    // Ключевой момент: когда p == q, ось W не затрагивается вообще!
    return Rot4D{p = k, q = k}
}

// 3. Вращение в 4-мерной плоскости (между осью 3D и осью W)
// Например, поворот в плоскости X-W или Y-W.
rot4d_from_plane_4d :: proc(axis_3d: [3]f32, angle_rad: f32) -> Rot4D {
    half_angle := angle_rad * 0.5
    s := math.sin(half_angle)
    c := math.cos(half_angle)

    norm_axis := linalg.normalize(axis_3d)
    k := Quat{
        x = norm_axis.x * s,
        y = norm_axis.y * s,
        z = norm_axis.z * s,
        w = c,
    }

    // Для чистых 4D-плоскостей q является сопряженным к p: q = p*
    return Rot4D{
        p = k,
        q = quat_conjugate(k),
    }
}

// 4. Композиция двух 4D-вращений: result = b * a
rot4d_mul :: proc(b, a: Rot4D) -> Rot4D {
    return Rot4D{
        p = quat_mul(b.p, a.p),
        q = quat_mul(b.q, a.q),
    }
}

// 5. Применение вращения к 4D-вектору: v' = p * v * q*
rot4d_apply :: proc(r: Rot4D, v: Vec4) -> Vec4 {
// Представляем вектор позиции как кватернион (x, y, z - мнимая часть, w - вещественная)
    vq := Quat{x = v.x, y = v.y, z = v.z, w = v.w}

    // Вычисляем v' = p * vq * q*
    q_inv := quat_conjugate(r.q)
    temp  := quat_mul(r.p, vq)
    res   := quat_mul(temp, q_inv)

    return Vec4{res.x, res.y, res.z, res.w}
}

// ==========================================
// Управление привилегией: блокировка 4D
// ==========================================

// Принудительно заблокировать 4-е измерение (проецирует вращение в чистое 3D)
rot4d_lock_4th_dimension :: proc(r: ^Rot4D) {
// Чтобы оставить только 3D-составляющую, мы синхронизируем p и q.
// Усредняем их ориентацию:
    avg := Quat{
        x = r.p.x + r.q.x,
        y = r.p.y + r.q.y,
        z = r.p.z + r.q.z,
        w = r.p.w + r.q.w,
    }
    k := quat_normalize(avg)
    r.p = k
    r.q = k
}

// Проверить, заблокировано ли 4-е измерение у игрока в данный момент
rot4d_is_4d_locked :: proc(r: Rot4D, eps: f32 = 1e-4) -> bool {
    dx := math.abs(r.p.x - r.q.x)
    dy := math.abs(r.p.y - r.q.y)
    dz := math.abs(r.p.z - r.q.z)
    dw := math.abs(r.p.w - r.q.w)
    return (dx < eps && dy < eps && dz < eps && dw < eps)
}

// Возвращает матрицу поворота 4x4 для 4D пространства.
// Матрица построена в column-major формате (стандарт для графики / linalg).
// В engine_math.odin:
// Возвращает матрицу VIEW (World-to-Camera) для шейдера.
// Использовать ТОЛЬКО для передачи в render_frame, не для чанков!
rot4d_to_view_mat4 :: proc(r: Rot4D) -> matrix[4, 4]f32 {
// Инвертируем поворот для View-матрицы (q^-1 = q*)
    inv_r := Rot4D{
        p = quat_conjugate(r.p),
        q = quat_conjugate(r.q),
    }

    // Применяем уже инвертированный поворот к базисным векторам
    c0 := rot4d_apply(inv_r, {1, 0, 0, 0})
    c1 := rot4d_apply(inv_r, {0, 1, 0, 0})
    c2 := rot4d_apply(inv_r, {0, 0, 1, 0})
    c3 := rot4d_apply(inv_r, {0, 0, 0, 1})

    m: matrix[4, 4]f32
    m[0, 0] = c0.x; m[0, 1] = c1.x; m[0, 2] = c2.x; m[0, 3] = c3.x
    m[1, 0] = c0.y; m[1, 1] = c1.y; m[1, 2] = c2.y; m[1, 3] = c3.y
    m[2, 0] = c0.z; m[2, 1] = c1.z; m[2, 2] = c2.z; m[2, 3] = c3.z
    m[3, 0] = c0.w; m[3, 1] = c1.w; m[3, 2] = c2.w; m[3, 3] = c3.w
    return m
}


quat_from_axis_angle :: proc(axis: [3]f32, angle_rad: f32) -> Quat {
    half := angle_rad * 0.5
    s := math.sin(half)
    return Quat{
        x = axis.x * s,
        y = axis.y * s,
        z = axis.z * s,
        w = math.cos(half),
    }
}

// Поворот вектора Vec4 через Rot4D (v' = p * v * q*)
rotate_vec4 :: proc(rot: Rot4D, v: Vec4) -> Vec4 {
// Вектор как кватернион: x*i + y*j + z*k + w
    vq := Quat{x = v.x, y = v.y, z = v.z, w = v.w}
    q_conj := quat_conjugate(rot.q)
    res := quat_mul(quat_mul(rot.p, vq), q_conj)
    return Vec4{res.x, res.y, res.z, res.w}
}

// В engine_math.odin:

// Вектор «вперёд» (куда смотрит камера) — ось +Z
camera_forward :: proc(r: Rot4D) -> Vec4 {
    return rot4d_apply(r, {0, 0, 1, 0})
}

// Вектор «вправо» (правое плечо) — ось +X
camera_right :: proc(r: Rot4D) -> Vec4 {
    return rot4d_apply(r, {1, 0, 0, 0})
}

// Вектор «вверх» (макушка) — ось +Y
camera_up :: proc(r: Rot4D) -> Vec4 {
    return rot4d_apply(r, {0, 1, 0, 0})
}
