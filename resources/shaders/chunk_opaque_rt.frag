#version 450
layout(early_fragment_tests) in;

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
const uint RT_FLAG_RTAO        = 1u << 4;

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
        uint b = sampleVoxel(mapPos);
        if (b != 0u && (b & 0x8000u) == 0u) return true;
    }
    return false;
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

float ign(vec2 p) {
    return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
}

vec2 hash22(vec2 p) {
    p = vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3)));
    return fract(sin(p) * 43758.5453);
}

float voronoiCaustics(vec2 p, float t) {
    vec2 n = floor(p);
    vec2 f = fract(p);
    float d1 = 8.0;
    float d2 = 8.0;
    for (int j = -1; j <= 1; ++j) {
        for (int i = -1; i <= 1; ++i) {
            vec2 g = vec2(float(i), float(j));
            vec2 o = hash22(n + g);
            o = 0.5 + 0.42 * sin(t * 1.4 + 6.2831853 * o);
            vec2 r = g + o - f;
            float d = dot(r, r);
            if (d < d1) {
                d2 = d1;
                d1 = d;
            } else if (d < d2) {
                d2 = d;
            }
        }
    }
    float edge = sqrt(d2) - sqrt(d1);
    return pow(1.0 - clamp(edge * 2.2, 0.0, 1.0), 3.0);
}

float computeRTAO(vec3 worldPos, vec3 n) {
    vec3 up = abs(n.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
    vec3 tangent = normalize(cross(up, n));
    vec3 bitangent = cross(n, tangent);

    float seed = ign(gl_FragCoord.xy) * 6.2831853;
    float occ = 0.0;
    const int SAMPLES = 4;
    for (int i = 0; i < SAMPLES; ++i) {
        float ang = seed + float(i) * 1.5707963;
        float r = 0.35 + 0.25 * float(i & 1);
        vec3 dir = normalize(n * 0.7 + (cos(ang) * tangent + sin(ang) * bitangent) * r);
        if (traceVoxelOcclusion(worldPos, dir, 6, 3.0)) {
            occ += 1.0;
        }
    }
    return 1.0 - (occ / float(SAMPLES)) * 0.65;
}

vec3 skyColor(vec3 dir, vec3 sunDir) {
    vec3 horizon = vec3(0.58, 0.72, 0.90);
    vec3 zenith  = vec3(0.18, 0.38, 0.72);
    vec3 sky = mix(horizon, zenith, pow(clamp(dir.y, 0.0, 1.0), 0.6));
    float sunGlow = pow(max(dot(dir, sunDir), 0.0), 32.0);
    return sky + vec3(1.0, 0.92, 0.75) * sunGlow * 0.45;
}

void main() {
    vec4 texel = sampleBlock(vLayer, uv);
    float ao = ((pc.rtFlags & RT_FLAG_AO_ENABLED) != 0u) ? mix(1.0, vAO, pc.aoStrength) : 1.0;

    vec3 lit;
    vec3 viewDir = normalize(vViewVec);
    vec3 sunDir = normalize(pc.sunDir);
    float dist = length(vViewVec);

    if ((pc.rtFlags & RT_FLAG_ENABLED) != 0u && dist < 192.0) {
        vec3 n = faceNormals[vFace];
        vec3 worldPos = pc.camLocal + vViewVec + n * 0.002;

        if ((pc.rtFlags & RT_FLAG_AO_ENABLED) != 0u && (pc.rtFlags & RT_FLAG_RTAO) != 0u && dist < 96.0) {
            ao *= mix(1.0, computeRTAO(worldPos, n), pc.aoStrength);
        }

        float ndotl = max(dot(n, sunDir), 0.0);
        float shadow = 1.0;
        if ((pc.rtFlags & RT_FLAG_SHADOWS) != 0u && ndotl > 0.0) {
            if (traceVoxelOcclusion(worldPos, sunDir, 64, 48.0)) {
                shadow = 0.0;
            }
        }

        vec3 ambient = mix(vec3(0.24, 0.28, 0.36), vec3(0.38, 0.44, 0.54), n.y * 0.5 + 0.5) * ao;
        vec3 sun = vec3(1.05, 0.98, 0.88) * ndotl * shadow;

        // Органическая подводная каустика (без квадратной сетки)
        bool underwater = (sampleVoxel(ivec3(floor(worldPos))) & 0x8000u) != 0u;
        if (underwater && shadow > 0.5 && dist < 64.0) {
            vec2 cUV = worldPos.xz * 0.55 + worldPos.y * 0.18;
            float c1 = voronoiCaustics(cUV, pc.timeSec);
            float c2 = voronoiCaustics(cUV * 1.45 + vec2(3.7, -2.1), -pc.timeSec * 0.8);
            float caustic = (c1 * 0.6 + c2 * 0.4) * ndotl * (1.0 - smoothstep(32.0, 64.0, dist));
            sun += vec3(0.32, 0.52, 0.65) * caustic * 0.85;
        }

        lit = texel.rgb * (ambient + sun);

        if ((pc.rtFlags & RT_FLAG_REFLECTIONS) != 0u && dist < 80.0) {
            vec3 reflDir = reflect(viewDir, n);
            float fresnel = 0.04 + 0.55 * pow(1.0 - max(dot(-viewDir, n), 0.0), 4.0);
            float smoothness = clamp(dot(texel.rgb, vec3(0.299, 0.587, 0.114)) * 0.45 + 0.12, 0.08, 0.48);

            vec3 reflCol = skyColor(reflDir, sunDir);
            uint hitBlock;
            vec3 hitNormal;
            vec2 hitUV;
            if (traceVoxelHit(worldPos, reflDir, 40, 36.0, hitBlock, hitNormal, hitUV)) {
                uint hitFace = 2u;
                if (hitNormal.x > 0.5) hitFace = 0u;
                else if (hitNormal.x < -0.5) hitFace = 1u;
                else if (hitNormal.y < -0.5) hitFace = 3u;
                else if (hitNormal.z > 0.5) hitFace = 4u;
                else if (hitNormal.z < -0.5) hitFace = 5u;
                vec4 hitTex = sampleBlockLod0((hitBlock & 8191u) * 6u + hitFace, hitUV);
                float hitLit = 0.32 + 0.68 * max(dot(hitNormal, sunDir), 0.0);
                reflCol = hitTex.rgb * hitLit;
            }
            float spec = pow(max(dot(reflDir, sunDir), 0.0), 48.0) * shadow * 0.28;
            lit = mix(lit, reflCol, fresnel * smoothness) + vec3(1.0, 0.95, 0.85) * spec;
        }
    } else {
        lit = texel.rgb * vLightIntensity * ao;
    }

    vec3 fogCol = ((pc.rtFlags & RT_FLAG_ENABLED) != 0u) ? skyColor(viewDir, sunDir) : vec3(0.05, 0.05, 0.08);
    vec3 col = mix(lit, fogCol, vFogFactor);
    outColor = vec4(col, 1.0);
}
