#version 450

layout(set = 0, binding = 7) uniform sampler2D uAtlas;

layout(push_constant) uniform Push {
    ivec3 playerChunk;
    float fogDist;
    vec3  camLocal;
    uint  passType;
    vec3  sunDir;
    uint  rtFlags;
    float timeSec;
    float aoStrength;
    uvec2 _pad;
} pc;

layout(location = 0)      in vec2  uv;
layout(location = 1) flat in uint  vLayer;
layout(location = 2)      in float vFogFactor;
layout(location = 3)      in float vLightIntensity;
layout(location = 4) flat in uint  vFace;
layout(location = 5)      in float vAO;
layout(location = 6)      in vec3  vViewVec;

layout(location = 0) out vec4 outColor;

const uint TILES_PER_ROW = 256u;
const uint MAX_TILES     = TILES_PER_ROW * TILES_PER_ROW;
const uint RT_FLAG_AO_ENABLED = 1u << 1;

vec4 sampleBlock(uint layer, vec2 faceUV) {
    if (layer >= MAX_TILES) {
        float c = float((int(floor(faceUV.x * 2.0)) + int(floor(faceUV.y * 2.0))) & 1);
        return vec4(c, 0.0, c, 1.0);
    }
    vec2 tile = vec2(float(layer % TILES_PER_ROW), float(layer / TILES_PER_ROW));
    vec2 f = clamp(fract(faceUV), 0.0, 0.9999);
    vec2 atlasUV = (tile + f) / float(TILES_PER_ROW);
    return textureGrad(uAtlas, atlasUV, dFdx(faceUV) / float(TILES_PER_ROW), dFdy(faceUV) / float(TILES_PER_ROW));
}

vec3 skyFogColor(vec3 dir, vec3 sunDir) {
    vec3 horizon = vec3(0.58, 0.72, 0.90);
    vec3 zenith  = vec3(0.18, 0.38, 0.72);
    vec3 sky = mix(horizon, zenith, pow(clamp(dir.y, 0.0, 1.0), 0.6));
    float sunGlow = pow(max(dot(dir, sunDir), 0.0), 64.0);
    return sky + vec3(1.0, 0.94, 0.80) * sunGlow * 0.85;
}

void main() {
    if (!gl_FrontFacing && vFace != 2u) discard;

    vec4 texel = sampleBlock(vLayer, uv);
    if (texel.a <= 0.001) discard;

    float ao = ((pc.rtFlags & RT_FLAG_AO_ENABLED) != 0u) ? mix(1.0, vAO, pc.aoStrength) : 1.0;
    vec3 lit = texel.rgb * (vLightIntensity * ao);
    float alpha = (texel.a < 0.99) ? texel.a : 0.72;

    vec3 fogCol = skyFogColor(normalize(vViewVec), normalize(pc.sunDir));
    outColor = vec4(mix(lit, fogCol, vFogFactor), mix(alpha, 1.0, vFogFactor));
}
