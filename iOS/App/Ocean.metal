#include <metal_stdlib>
using namespace metal;
#define V(r,g,b) float3(r##f,g##f,b##f)
#include "Ocean.h"

[[ stitchable ]] half4 blinkOcean(float2 position, half4 base, float2 size, float time, float phase, float level) {
    float2 uv = position / max(size.y,1.f);
    return half4(half3(dive::ocean(uv.x - size.x / (2.f * size.y), uv.y, time, phase, level)),half(1.0)) * base.a;
}
