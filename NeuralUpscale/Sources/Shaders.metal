#include <metal_stdlib>
using namespace metal;

// Anime4K 风格的线条链：DoG 去模糊 + 线条加深，一个 pass 里做完。
kernel void sr_line_enhance(texture2d<float, access::read> src [[texture(0)]],
                            texture2d<float, access::write> dst [[texture(1)]],
                            constant float &deblur [[buffer(0)]],
                            constant float &darken [[buffer(1)]],
                            uint2 gid [[thread_position_in_grid]]) {
    uint w = src.get_width();
    uint h = src.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    float4 center = src.read(gid);

    float3 acc = float3(0.0);
    float wsum = 0.0;
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            int sx = clamp(int(gid.x) + dx, 0, int(w) - 1);
            int sy = clamp(int(gid.y) + dy, 0, int(h) - 1);
            float wgt = (dx == 0 && dy == 0) ? 4.0 : ((dx == 0 || dy == 0) ? 2.0 : 1.0);
            acc += src.read(uint2(uint(sx), uint(sy))).rgb * wgt;
            wsum += wgt;
        }
    }
    float3 blur = acc / max(wsum, 1.0);

    // DoG 去模糊：原图加上与原图的高频差
    float3 sharp = clamp(center.rgb + float3(deblur) * (center.rgb - blur), 0.0, 1.0);

    // 线条加深：越暗的像素越像线稿笔画，按强度压暗
    float luma = dot(sharp, float3(0.299, 0.587, 0.114));
    float line = smoothstep(0.55, 0.05, luma);
    float3 outc = clamp(sharp * (1.0 - float3(darken * line)), 0.0, 1.0);

    dst.write(float4(outc, center.a), gid);
}
