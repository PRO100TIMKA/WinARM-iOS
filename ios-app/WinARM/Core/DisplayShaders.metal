#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 texCoord;
};

struct QuadUniforms {
    float4 rect;   // minX, minY, width, height in NDC [-1..1]
    float4 uvRect; // u0, v0, uW, vH in normalized texture coords [0..1]
};

vertex VertexOut winarm_vertex(uint vid [[vertex_id]],
                               constant QuadUniforms &u [[buffer(0)]]) {
    const float2 corners[4] = {
        float2(0.0, 1.0),
        float2(1.0, 1.0),
        float2(0.0, 0.0),
        float2(1.0, 0.0)
    };
    float2 local = corners[vid];
    float2 pos = float2(
        u.rect.x + local.x * u.rect.z,
        u.rect.y + (1.0 - local.y) * u.rect.w
    );
    VertexOut out;
    out.position = float4(pos, 0.0, 1.0);
    out.texCoord = float2(
        u.uvRect.x + local.x * u.uvRect.z,
        u.uvRect.y + local.y * u.uvRect.w
    );
    return out;
}

fragment float4 winarm_fragment_bgra(VertexOut in [[stage_in]],
                                     texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float4 c = tex.sample(s, in.texCoord);
    return float4(c.rgb, 1.0);
}

/* Zero-copy 3D scanout fragment shader (handles BGRA8, RGBA8, RGB10A2, BGR10A2).
 * DXGI/VirtIO scanout alpha is undefined/ignored, so output is strictly opaque. */
fragment float4 winarm_fragment_scanout_3d(VertexOut in [[stage_in]],
                                           texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float4 c = tex.sample(s, in.texCoord);
    return float4(clamp(c.rgb, 0.0, 1.0), 1.0);
}

fragment float4 winarm_fragment_cursor(VertexOut in [[stage_in]],
                                       texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(mag_filter::nearest, min_filter::linear, address::clamp_to_edge);
    return tex.sample(s, in.texCoord);
}
