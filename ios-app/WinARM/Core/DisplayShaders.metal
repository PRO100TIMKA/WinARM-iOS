#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 texCoord;
};

struct QuadUniforms {
    float4 rect; // minX, minY, width, height in NDC [-1..1]
};

vertex VertexOut winarm_vertex(uint vid [[vertex_id]],
                               constant QuadUniforms &u [[buffer(0)]]) {
    const float2 corners[4] = {
        float2(0.0, 1.0),
        float2(1.0, 1.0),
        float2(0.0, 0.0),
        float2(1.0, 0.0)
    };
    float2 uv = corners[vid];
    float2 pos = float2(
        u.rect.x + uv.x * u.rect.z,
        u.rect.y + (1.0 - uv.y) * u.rect.w
    );
    VertexOut out;
    out.position = float4(pos, 0.0, 1.0);
    out.texCoord = uv;
    return out;
}

fragment float4 winarm_fragment_bgra(VertexOut in [[stage_in]],
                                     texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float4 c = tex.sample(s, in.texCoord);
    return float4(c.rgb, 1.0);
}

fragment float4 winarm_fragment_cursor(VertexOut in [[stage_in]],
                                       texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(mag_filter::nearest, min_filter::linear, address::clamp_to_edge);
    return tex.sample(s, in.texCoord);
}
