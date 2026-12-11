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

bool traceVoxelOcclusion(vec3 ro, vec3 rd, int maxSteps, float maxDist) {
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
        if (sampleVoxel(mapPos) != 0u) return true;
    }
    return false;
}

vec3 skyColor(vec3 dir, vec3 sunDir) {
    vec3 horizon = vec3(0.58, 0.72, 0.90);
    vec3 zenith  = vec3(0.18, 0.38, 0.72);
    vec3 sky = mix(horizon, zenith, pow(clamp(dir.y, 0.0, 1.0), 0.6));
    float sunGlow = pow(max(dot(dir, sunDir), 0.0), 32.0);
    return sky + vec3(1.0, 0.92, 0.75) * sunGlow * 0.4;
}

void main() {
    vec4 texel = sampleBlock(vLayer, uv);
    if (texel.a < 0.5) discard;

    float ao = ((pc.rtFlags & RT_FLAG_AO_ENABLED) != 0u) ? mix(1.0, vAO, pc.aoStrength) : 1.0;
    vec3 viewDir = normalize(vViewVec);
    vec3 sunDir = normalize(pc.sunDir);
    float dist = length(vViewVec);

    vec3 lit;
    if ((pc.rtFlags & RT_FLAG_ENABLED) != 0u && dist < 192.0) {
        vec3 n = faceNormals[vFace];
        vec3 worldPos = pc.camLocal + vViewVec + n * 0.002;
        float ndotl = max(dot(n, sunDir), 0.0);
        float shadow = 1.0;
        if ((pc.rtFlags & RT_FLAG_SHADOWS) != 0u && ndotl > 0.0) {
            if (traceVoxelOcclusion(worldPos, sunDir, 64, 48.0)) {
                shadow = 0.0;
            }
        }
        vec3 ambient = mix(vec3(0.26, 0.30, 0.38), vec3(0.42, 0.48, 0.58), n.y * 0.5 + 0.5) * ao;
        vec3 sun = vec3(1.05, 0.98, 0.88) * ndotl * shadow;
        lit = texel.rgb * (ambient + sun);
    } else {
        lit = texel.rgb * vLightIntensity * ao;
    }

    vec3 fogCol = ((pc.rtFlags & RT_FLAG_ENABLED) != 0u) ? skyColor(viewDir, sunDir) : vec3(0.05, 0.05, 0.08);
    vec3 col = mix(lit, fogCol, vFogFactor);
    outColor = vec4(col, 1.0);
}
