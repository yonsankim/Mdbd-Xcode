#include <metal_stdlib>
using namespace metal;

[[ stitchable ]] half4 verticalColumnTransitionGradient(float2 position, float4 bounds, float yOffset) {
    float height = max(bounds.w, 1.0);
    float shiftedY = position.y + (height * yOffset);

    float repeatCount = .5;
    float repeated = fract(((shiftedY - bounds.y) / height) * repeatCount);
    float mirrored = 1.0 - abs((repeated * 2.0) - 1.0);
    float progress = smoothstep(0.0, 1.0, mirrored);

    float minimumBrightness = 0.85;
    float adjustedProgress = mix(minimumBrightness, 1.0, progress);

    half luminance = half(adjustedProgress);
    return half4(luminance, luminance, luminance, 1.0);
}
