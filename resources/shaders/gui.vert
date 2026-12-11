#version 450
layout(push_constant) uniform Push { vec2 screen_size; } push;

struct GuiCmd {
    vec4 bounds;  // x, y, w, h
    vec4 uv_rect; // u0, v0, u1, v1
    vec4 color;
    uint tex_id;
    uint _pad1, _pad2, _pad3;
};

layout(std430, set = 0, binding = 8) readonly buffer GuiBuffer { GuiCmd commands[]; };

layout(location = 0) out vec4 fragColor;
layout(location = 1) out vec2 fragUV;
layout(location = 2) out flat uint fragTex;

const vec2 UVS[6] = vec2[](
        vec2(0,0), vec2(0,1), vec2(1,1),
        vec2(1,1), vec2(1,0), vec2(0,0)
);

void main() {
    uint cmd_id = gl_VertexIndex / 6;
    uint vert_id = gl_VertexIndex % 6;

    GuiCmd cmd = commands[cmd_id];
    vec2 uv = UVS[vert_id];

    vec2 pixel_pos = cmd.bounds.xy + uv * cmd.bounds.zw;
    vec2 ndc = (pixel_pos / push.screen_size) * 2.0 - 1.0;

    gl_Position = vec4(ndc, 0.0, 1.0);

    fragColor = cmd.color;
    fragUV = mix(cmd.uv_rect.xy, cmd.uv_rect.zw, uv);
    fragTex = cmd.tex_id;
}