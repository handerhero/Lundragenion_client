#version 460

struct ChunkHeader {
    uvec2 position;
    uint  firstOffset[3];
    uint  count[3];
};

layout(set = 0, binding = 0) uniform UBO {
    mat4 model;
    mat4 projection;
    mat4 view;
} ubo;

layout(std430, set = 0, binding = 1) readonly restrict buffer Headers  { ChunkHeader headers[]; };
layout(std430, set = 0, binding = 2) readonly restrict buffer Vertices { uvec2 quads[]; };

layout(push_constant) uniform Push {
    ivec3 playerChunk;
    float fogDist;
    vec3  camLocal;
    uint  passType; // 0 opaque, 1 transparent, 2 blend
    vec3  sunDir;
    uint  rtFlags;
    float timeSec;
    float aoStrength;
    uvec2 _pad;
} pc;

layout(location = 0)      out vec2  uv;
layout(location = 1) flat out uint  vLayer;
layout(location = 2)      out float vFogFactor;
layout(location = 3)      out float vLightIntensity;
layout(location = 4) flat out uint  vFace;
layout(location = 5)      out float vAO;
layout(location = 6)      out vec3  vViewVec;

const vec2 quadCornerUV[4] = vec2[](vec2(0,0), vec2(1,0), vec2(0,1), vec2(1,1));
const vec3 basisW[8] = vec3[](
        vec3(0,0,1), vec3(0,0,1),
        vec3(1,0,0), vec3(1,0,0),
        vec3(1,0,0), vec3(1,0,0),
        vec3(1,0,1), vec3(1,0,-1)
);
const vec3 basisH[8] = vec3[](
        vec3(0,1,0), vec3(0,1,0),
        vec3(0,0,1), vec3(0,0,1),
        vec3(0,1,0), vec3(0,1,0),
        vec3(0,1,0), vec3(0,1,0)
);
const vec3 faceOffset[8] = vec3[](
        vec3(1,0,0), vec3(0,0,0),
        vec3(0,1,0), vec3(0,0,0),
        vec3(0,0,1), vec3(0,0,0),
        vec3(0,0,0), vec3(0,0,0)
);
const uint  faceInvert[8] = uint[](1, 0, 1, 0, 0, 1, 0, 0);
const float faceLight[8]  = float[](0.6, 0.6, 1.0, 0.5, 0.8, 0.8, 0.75, 0.75);
const float aoCurve[4]    = float[](0.38, 0.58, 0.78, 1.0);

ivec3 unpack_chunk_pos(uvec2 c) {
    return ivec3(
            bitfieldExtract(int(c.x), 0, 20),
            bitfieldExtract(int(c.x), 20, 12),
            bitfieldExtract(int(c.y), 0, 20)
    );
}

void main() {
    uint headerIdx = uint(gl_BaseInstance);
    uint instance  = uint(gl_InstanceIndex) - headerIdx;

    ChunkHeader ch = headers[headerIdx];
    uvec2 data = quads[(ch.firstOffset[pc.passType] >> 1u) + instance];

    float x = float( data.x         & 255u) / 8.0;
    float y = float((data.x >>  8u) & 255u) / 8.0;
    float z = float((data.x >> 16u) & 255u) / 8.0;
    uint face = (data.x >> 24u) & 7u;

    float w = (float( data.y        & 255u) + 1.0) / 8.0;
    float h = (float((data.y >> 8u) & 255u) + 1.0) / 8.0;
    uint blockId  = (data.y >> 16u) & 8191u;
    uint aoPacked = ((data.x >> 27u) & 31u) | (((data.y >> 29u) & 7u) << 5u);

    uint vertexIdx = uint(gl_VertexIndex & 3) ^ faceInvert[face];
    vec2 corner = quadCornerUV[vertexIdx];
    uint cornerIdx = uint(corner.x) + uint(corner.y) * 2u;
    vAO = aoCurve[(aoPacked >> (cornerIdx * 2u)) & 3u];

    vec3 localPos = basisW[face] * w * corner.x + basisH[face] * h * corner.y + faceOffset[face];
    vec3 chunkRel = vec3(ivec3(unpack_chunk_pos(ch.position) - pc.playerChunk) * 32.0 - pc.camLocal);
    vec3 viewVec  = chunkRel + vec3(x, y, z) + localPos;

    gl_Position = ubo.projection * ubo.view * ubo.model * vec4(viewVec, 1.0);

    float dist = length(viewVec);
    float lightDistFactor = smoothstep(250.0, 500.0, dist);
    vLightIntensity = mix(faceLight[face], 0.85, lightDistFactor * 0.9);
    vFogFactor = smoothstep(pc.fogDist * 0.75, pc.fogDist, dist);
    vViewVec = viewVec;

    uv = corner * vec2(w, h);
    if (face != 2u) uv.y = h - uv.y;

    vLayer = blockId * 6u + min(face, 5u);
    vFace  = face;
}
