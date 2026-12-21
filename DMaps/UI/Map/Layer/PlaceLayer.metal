#include <metal_stdlib>
using namespace metal;

// One sprite: a screen rectangle (pixels, top-left origin), the matching rectangle in the atlas
// (0…1), a turn (its cosine and sine, clockwise, about a pivot in pixels), and an opacity. Drawn as
// a 4-vertex strip, one instance per sprite.
struct Sprite {
    float4 rect;
    float4 uv;
    float4 spin;
    float alpha;
    float page;      // which page of the atlas
};

struct VOut {
    float4 position [[position]];
    float2 uv;
    float alpha;
    float page;
};

vertex VOut placeLayerVertex(uint vid [[vertex_id]],
                             uint iid [[instance_id]],
                             constant Sprite *sprites [[buffer(0)]],
                             constant float2 &viewport [[buffer(1)]]) {
    Sprite s = sprites[iid];
    float2 corner = float2(vid & 1, vid >> 1);                 // (0,0) (1,0) (0,1) (1,1)
    float2 px = s.rect.xy + corner * s.rect.zw;
    float2 rel = px - s.spin.zw;
    px = s.spin.zw + float2(rel.x * s.spin.x - rel.y * s.spin.y, rel.x * s.spin.y + rel.y * s.spin.x);
    VOut o;
    o.position = float4(px.x / viewport.x * 2 - 1, 1 - px.y / viewport.y * 2, 0, 1);
    o.uv = s.uv.xy + corner * s.uv.zw;
    o.alpha = s.alpha;
    o.page = s.page;
    return o;
}

// The atlas holds premultiplied color, so fading is a plain multiply.
fragment float4 placeLayerFragment(VOut in [[stage_in]],
                                   texture2d_array<float> atlas [[texture(0)]]) {
    constexpr sampler smp(filter::linear, address::clamp_to_edge);
    return atlas.sample(smp, in.uv, uint(in.page + 0.5)) * in.alpha;
}
