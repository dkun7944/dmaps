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

// A subway line: a strip along the track, a little wider than the line. Each vertex carries how
// far it is from the middle of the line (pixels, signed) and the line's half width, so the edge is
// smoothed over one pixel at whatever width and zoom.
struct LineVertex {
    float2 position;     // pixels, top-left origin
    float across;
    float halfWidth;
    float4 color;
};

struct LineOut {
    float4 position [[position]];
    float across;
    float halfWidth;
    float4 color;
};

vertex LineOut subwayLineVertex(uint vid [[vertex_id]],
                                constant LineVertex *vertices [[buffer(0)]],
                                constant float2 &viewport [[buffer(1)]]) {
    LineVertex v = vertices[vid];
    LineOut o;
    o.position = float4(v.position.x / viewport.x * 2 - 1, 1 - v.position.y / viewport.y * 2, 0, 1);
    o.across = v.across;
    o.halfWidth = v.halfWidth;
    o.color = v.color;
    return o;
}

fragment float4 subwayLineFragment(LineOut in [[stage_in]]) {
    float a = clamp(in.halfWidth + 0.5 - abs(in.across), 0.0, 1.0);
    return float4(in.color.rgb * in.color.a, in.color.a) * a;
}
