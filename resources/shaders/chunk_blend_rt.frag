#version 450

layout(set = 0, binding = 7) uniform sampler2D uAtlas;
layout(std430, set = 0, binding = 10) readonly restrict buffer RtGrid   { int  rtGrid[]; };
layout(std430, set = 0, binding = 11) readonly restrict buffer RtVoxels { uint rtVoxels[]; };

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

const uint RT_FLAG_ENABLED     = 1u << 0;
const uint RT_FLAG_AO_ENABLED  = 1u << 1;
const uint RT_FLAG_SHADOWS     = 1u << 2;
const uint RT_FLAG_REFLECTIONS = 1u << 3;

const vec3 faceNormals[8] = vec3[](
    vec3( 1, 0, 0), vec3(-1, 0, 0),
    vec3( 0, 1, 0), vec3( 0,-1, 0),
    vec3( 0, 0, 1), vec3( 0, 0,-1),
    vec3( 0, 1, 0), vec3( 0, 1, 0)
);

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

vec4 sampleBlockLod0(uint layer, vec2 faceUV) {
    if (layer >= MAX_TILES) return vec4(0.5, 0.0, 0.5, 1.0);
    vec2 tile = vec2(float(layer % TILES_PER_ROW), float(layer / TILES_PER_ROW));
    vec2 f = clamp(fract(faceUV), 0.0, 0.9999);
    vec2 atlasUV = (tile + f) / float(TILES_PER_ROW);
    return textureLod(uAtlas, atlasUV, 0.0);
}

uint sampleVoxel(ivec3 p) {
    ivec3 c = p >> 5;
    if (abs(c.x) > 16 || abs(c.y) > 8 || abs(c.z) > 16) return 0u;
    int gridIdx = (c.x + 16) + (c.y + 8) * 33 + (c.z + 16) * 33 * 17;
    int slot = rtGrid[gridIdx];
    if (slot < 0) return 0u;
    ivec3 l = p & 31;
    int voxIdx = l.x + (l.y << 5) + (l.z << 10);
    uint word = rtVoxels[uint(slot) * 16384u + uint(voxIdx >> 1)];
    return ((voxIdx & 1) == 0) ? (word & 0xFFFFu) : (word >> 16u);
}

bool traceVoxelHit(vec3 ro, vec3 rd, int maxSteps, float maxDist, out uint hitBlock, out vec3 hitNormal, out vec2 hitUV) {
    ivec3 mapPos = ivec3(floor(ro));
    vec3 deltaDist = abs(vec3(1.0) / (rd + vec3(1e-7)));
    ivec3 rayStep = ivec3(sign(rd));
    vec3 sideDist = (sign(rd) * (vec3(mapPos) - ro) + (sign(rd) * 0.5) + 0.5) * deltaDist;

    for (int i = 0; i < maxSteps; ++i) {
        vec3 mask = step(sideDist.xyz, sideDist.yzx) * step(sideDist.xyz, sideDist.zxy);
        float t = dot(mask, sideDist);
        if (t > maxDist) return false;
        sideDist += mask * deltaDist;
        mapPos += ivec3(mask) * rayStep;
        uint b = sampleVoxel(mapPos);
        if (b != 0u && (b & 0x8000u) == 0u) {
            hitBlock = b;
            hitNormal = -mask * vec3(rayStep);
            vec3 p = ro + rd * t;
            vec3 f = fract(p);
            if (abs(hitNormal.x) > 0.5) hitUV = f.zy;
            else if (abs(hitNormal.y) > 0.5) hitUV = f.xz;
            else hitUV = f.xy;
            return true;
        }
    }
    return false;
}

vec3 skyColor(vec3 dir, vec3 sunDir) {
    vec3 horizon = vec3(0.58, 0.72, 0.90);
    vec3 zenith  = vec3(0.18, 0.38, 0.72);
    vec3 sky = mix(horizon, zenith, pow(clamp(dir.y, 0.0, 1.0), 0.6));
    float sunGlow = pow(max(dot(dir, sunDir), 0.0), 64.0);
    return sky + vec3(1.0, 0.94, 0.80) * sunGlow * 0.85;
}

vec2 waveGrad(vec2 p, float t) {
    vec2 g = vec2(0.0);
    vec2 d0 = vec2(0.86, 0.51);
    vec2 d1 = vec2(-0.42, 0.91);
    vec2 d2 = vec2(0.65, -0.76);
    vec2 d3 = vec2(-0.93, -0.37);
    g += d0 * cos(dot(p, d0) * 2.1 + t * 2.2) * 0.028;
    g += d1 * cos(dot(p, d1) * 3.4 - t * 2.7) * 0.020;
    g += d2 * cos(dot(p, d2) * 5.3 + t * 3.3) * 0.014;
    g += d3 * cos(dot(p, d3) * 7.9 - t * 4.1) * 0.009;
    return g;
}

void main() {
    if (!gl_FrontFacing && vFace != 2u) discard;

    vec4 texel = sampleBlock(vLayer, uv);
    if (texel.a <= 0.001) discard;

    float ao = ((pc.rtFlags & RT_FLAG_AO_ENABLED) != 0u) ? mix(1.0, vAO, pc.aoStrength) : 1.0;
    vec3 viewDir = normalize(vViewVec);
    vec3 sunDir = normalize(pc.sunDir);
    float dist = length(vViewVec);

    vec3 baseCol = texel.rgb * vLightIntensity * ao;
    float alpha = (texel.a < 0.99) ? texel.a : 0.72;

    if ((pc.rtFlags & RT_FLAG_ENABLED) != 0u && dist < 192.0) {
        vec3 n = faceNormals[vFace];
        vec3 worldPos = pc.camLocal + vViewVec;

        vec2 wg = waveGrad(worldPos.xz, pc.timeSec);
        vec3 waterN = normalize(n + vec3(-wg.x, 0.0, -wg.y));

        float ndotl = max(dot(waterN, sunDir), 0.0);
        baseCol = texel.rgb * (vec3(0.32, 0.38, 0.48) * ao + vec3(1.0, 0.95, 0.86) * ndotl * 0.85);

        if ((pc.rtFlags & RT_FLAG_REFLECTIONS) != 0u) {
            vec3 reflDir = reflect(viewDir, waterN);
            vec3 reflCol = skyColor(reflDir, sunDir);
            uint hitBlock;
            vec3 hitNormal;
            vec2 hitUV;
            if (traceVoxelHit(worldPos + n * 0.02, reflDir, 64, 56.0, hitBlock, hitNormal, hitUV)) {
                uint hitFace = 2u;
                if (hitNormal.x > 0.5) hitFace = 0u;
                else if (hitNormal.x < -0.5) hitFace = 1u;
                else if (hitNormal.y < -0.5) hitFace = 3u;
                else if (hitNormal.z > 0.5) hitFace = 4u;
                else if (hitNormal.z < -0.5) hitFace = 5u;
                vec4 hitTex = sampleBlockLod0((hitBlock & 8191u) * 6u + hitFace, hitUV);
                float hitLit = 0.35 + 0.65 * max(dot(hitNormal, sunDir), 0.0);
                reflCol = hitTex.rgb * hitLit;
            }
            float fresnel = 0.06 + 0.94 * pow(1.0 - max(dot(-viewDir, waterN), 0.0), 5.0);
            float sunGlint = pow(max(dot(reflDir, sunDir), 0.0), 128.0) * 1.4;
            baseCol = mix(baseCol, reflCol, clamp(fresnel, 0.16, 0.92)) + vec3(1.0, 0.95, 0.85) * sunGlint;
            alpha = mix(alpha, 0.94, fresnel * 0.65);
        }
    }

    vec3 fogCol = ((pc.rtFlags & RT_FLAG_ENABLED) != 0u) ? skyColor(viewDir, sunDir) : vec3(0.05, 0.05, 0.08);
    vec3 col = mix(baseCol, fogCol, vFogFactor);
    alpha = mix(alpha, 1.0, vFogFactor);

    outColor = vec4(col, alpha);
}
