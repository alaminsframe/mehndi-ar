#include <metal_stdlib>
using namespace metal;

struct MeshVertexIn {
    float2 pos [[attribute(0)]];
    float2 mehndiUv [[attribute(1)]];
    float edgeFalloff [[attribute(2)]];
};

struct MeshVertexOut {
    float4 position [[position]];
    float2 mehndiUv;
    float2 camUv;
    float edgeFalloff;
};

struct MehndiUniforms {
    float3 stainColor;
    float opacity;
    float blendStrength;
    float isLightInk;
    float mirrorX;
};

vertex MeshVertexOut mehndiVertexShader(
    MeshVertexIn in [[stage_in]],
    constant MehndiUniforms &u [[buffer(1)]]
) {
    MeshVertexOut out;
    out.position = float4(in.pos, 0.0, 1.0);
    out.mehndiUv = in.mehndiUv;
    float2 screenUv = float2(in.pos.x * 0.5 + 0.5, 1.0 - (in.pos.y * 0.5 + 0.5));
    out.camUv = float2(u.mirrorX > 0.5 ? (1.0 - screenUv.x) : screenUv.x, screenUv.y);
    out.edgeFalloff = in.edgeFalloff;
    return out;
}

fragment float4 mehndiFragmentShader(
    MeshVertexOut in [[stage_in]],
    texture2d<float> cameraTex [[texture(0)]],
    texture2d<float> mehndiTex [[texture(1)]],
    constant MehndiUniforms &u [[buffer(1)]]
) {
    constexpr sampler linSampler(filter::linear, address::clamp_to_edge);

    if (in.mehndiUv.x < 0.0 || in.mehndiUv.x > 1.0 ||
        in.mehndiUv.y < 0.0 || in.mehndiUv.y > 1.0) {
        discard_fragment();
    }

    float4 tex = mehndiTex.sample(linSampler, in.mehndiUv);
    float mask = tex.a * smoothstep(0.05, 0.45, in.edgeFalloff) * u.opacity;
    if (mask < 0.01) {
        discard_fragment();
    }

    float3 skin = cameraTex.sample(linSampler, in.camUv).rgb;
    float skinLuma = dot(skin, float3(0.299, 0.587, 0.114));

    float3 resultColor;
    if (u.isLightInk > 0.5) {
        float lighting = clamp(skinLuma * 1.15 + 0.25, 0.55, 1.05);
        resultColor = mix(skin, u.stainColor * lighting, clamp(u.blendStrength + 0.1, 0.0, 1.0));
    } else {
        float3 multiplied = skin * mix(float3(1.0), u.stainColor * 1.45, u.blendStrength);
        resultColor = mix(u.stainColor * (0.45 + 0.75 * skinLuma), multiplied, 0.55);
    }

    return float4(resultColor, mask);
}
