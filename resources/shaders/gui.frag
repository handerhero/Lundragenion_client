#version 450

layout(location = 0) in vec4 fragColor;
layout(location = 1) in vec2 fragUV;
layout(location = 2) in flat uint fragTex;

layout(set = 0, binding = 7) uniform sampler2D atlas;
layout(set = 0, binding = 9) uniform sampler2D font_atlas;

layout(location = 0) out vec4 outColor;

const float TILES_PER_ROW = 256.0;

void main() {
    if (fragTex == 0u) {
        outColor = fragColor;
        return;
    }

    if (fragTex == 0xFFFFFFFFu) {
        float alpha = texture(font_atlas, fragUV).r;
        outColor = vec4(fragColor.rgb, fragColor.a * alpha);
        return;
    }

    uint col = fragTex % 256u;
    uint row = fragTex / 256u;
    vec2 atlas_uv = (vec2(float(col), float(row)) + fragUV) / TILES_PER_ROW;
    outColor = textureLod(atlas, atlas_uv, 0.0) * fragColor;
}