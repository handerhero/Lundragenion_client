#version 450

// Входные вершины из vertex_buffer
layout(location = 0) in vec3 in_pos;
layout(location = 1) in vec3 in_color;

// UBO камеры (binding = 0, как в create_descriptor_set_layout)
layout(set = 0, binding = 0) uniform CameraUBO {
    mat4 model_unused;
    mat4 projection;
    mat4 view;
} camera;

// Push Constants
layout(push_constant) uniform PushConsts {
    mat4 model;      // Матрица трансформации относительно камеры
    vec4 tint_color; // Базовый цвет/оттенок
} push;

layout(location = 0) out vec3 frag_color;

void main() {
    // 1. Позиция вершины относительно камеры
    vec4 rel_pos = push.model * vec4(in_pos, 1.0);

    // 2. Проекция на экран: Projection * View * RelPos
    gl_Position = camera.projection * camera.view * rel_pos;

    // Передаем цвет вершины с учетом тинта
    frag_color = in_color * push.tint_color.rgb;
}
