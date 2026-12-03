#include <metal_stdlib>
using namespace metal;

struct Anime4KUniforms {
    float strength;
    float thinStrength;
    float darkenStrength;
    float noiseDeadzone;
    uint isHDR;
    float clampLimit;
    uint compareMode;
    float splitX;
};

static inline half a4kLuma(half3 rgb) {
    return dot(rgb, half3(0.2126h, 0.7152h, 0.0722h));
}

/// Pass 1: 3x3 振铃高光钳制 + Rec.709 亮度梯度 (luma, gradMag, gx, gy)
kernel void anime4KClampAndLumaGrad(
    texture2d<half, access::read> inColor [[texture(0)]],
    texture2d<half, access::write> outGrad [[texture(1)]],
    texture2d<half, access::write> outClamped [[texture(2)]],
    constant Anime4KUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outClamped.get_width();
    uint h = outClamped.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }
    int2 maxCoord = int2(max(0, int(inColor.get_width()) - 1), max(0, int(inColor.get_height()) - 1));
    int2 p = clamp(int2(gid), int2(0), maxCoord);
    int2 pL = max(p - int2(1, 0), int2(0));
    int2 pR = min(p + int2(1, 0), maxCoord);
    int2 pT = max(p - int2(0, 1), int2(0));
    int2 pB = min(p + int2(0, 1), maxCoord);

    half4 cCC = inColor.read(uint2(p));
    half3 cTL = inColor.read(uint2(pL.x, pT.y)).rgb;
    half3 cTC = inColor.read(uint2(p.x, pT.y)).rgb;
    half3 cTR = inColor.read(uint2(pR.x, pT.y)).rgb;
    half3 cML = inColor.read(uint2(pL.x, p.y)).rgb;
    half3 cMR = inColor.read(uint2(pR.x, p.y)).rgb;
    half3 cBL = inColor.read(uint2(pL.x, pB.y)).rgb;
    half3 cBC = inColor.read(uint2(p.x, pB.y)).rgb;
    half3 cBR = inColor.read(uint2(pR.x, pB.y)).rgb;

    half3 minN = min(min(cTC, cBC), min(cML, cMR));
    half3 maxN = max(max(cTC, cBC), max(cML, cMR));
    half maxBound = half(max(1.0f, u.clampLimit));
    half3 clamped = clamp(cCC.rgb, max(half3(0.0h), minN - half3(0.03h)), min(half3(maxBound), maxN + half3(0.03h)));
    if (u.isHDR == 0u) {
        clamped = clamp(clamped, half(0.0h), half(1.0h));
    }

    half lTL = a4kLuma(cTL); half lTC = a4kLuma(cTC); half lTR = a4kLuma(cTR);
    half lML = a4kLuma(cML); half lCC = a4kLuma(clamped); half lMR = a4kLuma(cMR);
    half lBL = a4kLuma(cBL); half lBC = a4kLuma(cBC); half lBR = a4kLuma(cBR);

    half gx = (lTR + half(2.0h) * lMR + lBR) - (lTL + half(2.0h) * lML + lBL);
    half gy = (lBL + half(2.0h) * lBC + lBR) - (lTL + half(2.0h) * lTC + lTR);
    half gradMag = sqrt(max(half(0.0h), gx * gx + gy * gy));

    outClamped.write(half4(clamped, cCC.a), gid);
    outGrad.write(half4(lCC, gradMag, gx, gy), gid);
}

/// Pass 2 (Full 满血档): Anime4K 梯度细线收敛 (ThinLines)，收缩粗糊描边而零扰动平涂色块
kernel void anime4KThinLines(
    texture2d<half, access::sample> inColor [[texture(0)]],
    texture2d<half, access::sample> inGrad [[texture(1)]],
    texture2d<half, access::write> outThin [[texture(2)]],
    constant Anime4KUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outThin.get_width();
    uint h = outThin.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float2 inv = float2(1.0f / max(1.0f, float(w)), 1.0f / max(1.0f, float(h)));
    float2 uv = (float2(gid) + 0.5f) * inv;

    half4 cCenter = inColor.sample(s, uv);
    half4 gCenter = inGrad.sample(s, uv);
    half gradMag = gCenter.g;
    half deadzone = half(max(0.008f, u.noiseDeadzone));
    if (gradMag <= deadzone || u.thinStrength <= 0.001f) {
        outThin.write(cCenter, gid);
        return;
    }

    float2 dir = float2(float(gCenter.b), float(gCenter.a)) / max(1e-4f, float(gradMag));
    float2 stepUV = dir * inv * 1.25f;

    half4 cPos = inColor.sample(s, uv + stepUV);
    half4 cNeg = inColor.sample(s, uv - stepUV);
    half gPos = inGrad.sample(s, uv + stepUV).g;
    half gNeg = inGrad.sample(s, uv - stepUV).g;

    half4 target = (gPos >= gNeg) ? cPos : cNeg;
    half lCenter = gCenter.r;
    half lTarget = a4kLuma(target.rgb);
    half pushWeight = clamp((gradMag - deadzone) * half(2.2h) * half(u.thinStrength), half(0.0h), half(0.68h));
    // 仅当邻域沿梯度方向更亮（描边外侧）时向亮色推进收细黑线，不把亮区拉黑
    half3 result = (lTarget > lCenter) ? mix(cCenter.rgb, target.rgb, pushWeight) : cCenter.rgb;
    if (u.isHDR == 0u) {
        result = clamp(result, half(0.0h), half(1.0h));
    }
    outThin.write(half4(result, cCenter.a), gid);
}

/// Pass 3: 切线方向反锯齿 + 真实深色描边纯亮度压实 + 轻度无光晕微锐化 + 分屏对比
kernel void anime4KRefineAndDarken(
    texture2d<half, access::sample> inColor [[texture(0)]],
    texture2d<half, access::sample> inGrad [[texture(1)]],
    texture2d<half, access::sample> inOriginal [[texture(2)]],
    texture2d<half, access::write> outFinal [[texture(3)]],
    constant Anime4KUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outFinal.get_width();
    uint h = outFinal.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float2 inv = float2(1.0f / max(1.0f, float(w)), 1.0f / max(1.0f, float(h)));
    float2 uv = (float2(gid) + 0.5f) * inv;

    if (u.compareMode == 1u) {
        int splitX = int(float(w) * clamp(u.splitX, 0.1f, 0.9f));
        if (abs(int(gid.x) - splitX) <= 1) {
            outFinal.write(half4(half(0.25h), half(0.96h), half(0.98h), half(1.0h)), gid);
            return;
        }
        if (int(gid.x) < splitX) {
            outFinal.write(inOriginal.sample(s, uv), gid);
            return;
        }
    }

    half4 cCenter = inColor.sample(s, uv);
    half4 gCenter = inGrad.sample(s, uv);
    half gradMag = gCenter.g;
    half luma = gCenter.r;
    half deadzone = half(max(0.008f, u.noiseDeadzone));

    half3 work = cCenter.rgb;
    if (gradMag > deadzone) {
        // 沿边缘切线方向温和抗锯齿
        float2 tangent = float2(-float(gCenter.a), float(gCenter.b)) / max(1e-4f, float(gradMag));
        float2 tStep = tangent * inv * 0.95f;
        half3 tPos = inColor.sample(s, uv + tStep).rgb;
        half3 tNeg = inColor.sample(s, uv - tStep).rgb;
        half3 tangentAvg = (tPos + tNeg) * half(0.5h);
        half aaMix = clamp(half(0.28h) * half(u.strength), half(0.0h), half(0.38h));
        work = mix(work, tangentAvg, aaMix);
    }

    // 轻量无光晕高通微锐化（仅高梯度边缘，抑制色块噪点）
    half3 cN = inColor.sample(s, uv + float2(0.0f, -inv.y)).rgb;
    half3 cS = inColor.sample(s, uv + float2(0.0f, inv.y)).rgb;
    half3 cW = inColor.sample(s, uv + float2(-inv.x, 0.0f)).rgb;
    half3 cE = inColor.sample(s, uv + float2(inv.x, 0.0f)).rgb;
    half3 minCross = min(work, min(min(cN, cS), min(cW, cE)));
    half3 maxCross = max(work, max(max(cN, cS), max(cW, cE)));
    half3 avgCross = (cN + cS + cW + cE) * half(0.25h);
    half edgeGate = smoothstep(deadzone, deadzone + half(0.07h), gradMag);
    half sharpGain = half(0.62h * u.strength) * edgeGate;
    work = clamp(work + (work - avgCross) * sharpGain, minCross, maxCross);

    // 真实深色描边压实（仅锁定真实低亮度边界线，不发灰不偏色）
    if (gradMag > deadzone && luma < half(0.52h) && luma > half(0.005h) && u.darkenStrength > 0.001f) {
        half darkGate = clamp((half(0.52h) - luma) * half(2.0h), half(0.0h), half(1.0h));
        half lineBoost = clamp(gradMag * half(u.darkenStrength) * darkGate * half(0.54h), half(0.0h), half(0.48h));
        half scale = max(half(0.45h), half(1.0h) - lineBoost);
        work *= scale;
    }

    if (u.isHDR == 0u) {
        work = clamp(work, half(0.0h), half(1.0h));
    } else {
        work = max(work, half3(0.0h));
    }
    outFinal.write(half4(work, cCenter.a), gid);
}
