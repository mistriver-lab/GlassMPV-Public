#include <metal_stdlib>
using namespace metal;

// colorMatrix: 0 = BT.709, 1 = BT.601, 2 = BT.2020 NCL
// transferMode: 0 = SDR, 1 = SMPTE ST 2084 PQ, 2 = HLG (ARIB STD-B67)
struct EnhanceUniforms {
    float deblurStrength;
    float casStrength;
    float lineDarken;
    float clarityStrength;
    float noiseDeadzone;
    uint isVideoRange;
    uint colorMatrix;
    uint compareMode;
    float splitX;
    uint transferMode;
    uint outputEDR;
    float edrHeadroom;
    float detailInjectStrength;
    float detailPhase;
    uint rawIsVideoRange;
    uint rawTransferMode;
    uint colorPrimaries;
};

struct DisplayVertexUniforms {
    float scaleX;
    float scaleY;
};

struct FlowWarpUniforms {
    float phase;
    float flowScaleX;
    float flowScaleY;
    float flowTexelX;
    float flowTexelY;
    float deblurStrength;
    float casStrength;
    float lineDarken;
    float clarityStrength;
    float noiseDeadzone;
    uint isVideoRange;
    uint colorMatrix;
    uint compareMode;
    float splitX;
    uint isSceneCut;
    uint transferMode;
    uint outputEDR;
    float edrHeadroom;
    uint colorPrimaries;
};

struct FlowSplatUniforms {
    uint flowWidth;
    uint flowHeight;
    float phase;
    float flowScaleX;
    float flowScaleY;
};

struct QuadVaryings {
    float4 position [[position]];
    float2 uv;
};

static inline half toUnitLumaH(half raw, uint isVideoRange) {
    if (isVideoRange == 0u) {
        return clamp(raw, half(0.0h), half(1.0h));
    }
    return clamp((raw - half(0.0627451h)) * half(1.1643836h), half(0.0h), half(1.0h));
}

static inline half fromUnitLumaH(half unitVal, uint isVideoRange) {
    half clamped = clamp(unitVal, half(0.0h), half(1.0h));
    if (isVideoRange == 0u) {
        return clamped;
    }
    return clamp(clamped * half(0.8588235h) + half(0.0627451h), half(0.004h), half(0.996h));
}

static inline half rgbLumaH(half3 c) {
    return dot(c, half3(0.2126h, 0.7152h, 0.0722h));
}

static inline half3 yuvSampleToRGBH(half yUnit, half2 uvRaw, uint isVideoRange, uint colorMatrix) {
    half cb = uvRaw.x - half(0.5019608h);
    half cr = uvRaw.y - half(0.5019608h);
    if (isVideoRange != 0u) {
        cb *= half(1.1383929h);
        cr *= half(1.1383929h);
    }
    half3 rgb;
    if (colorMatrix == 2u) {
        // ITU-R BT.2020 Non-Constant Luminance
        rgb.r = yUnit + half(1.4746h) * cr;
        rgb.g = yUnit - half(0.164553h) * cb - half(0.571353h) * cr;
        rgb.b = yUnit + half(1.8814h) * cb;
    } else if (colorMatrix == 1u) {
        // ITU-R BT.601
        rgb.r = yUnit + half(1.402h) * cr;
        rgb.g = yUnit - half(0.344136h) * cb - half(0.714136h) * cr;
        rgb.b = yUnit + half(1.772h) * cb;
    } else {
        // ITU-R BT.709
        rgb.r = yUnit + half(1.5748h) * cr;
        rgb.g = yUnit - half(0.187324h) * cb - half(0.468124h) * cr;
        rgb.b = yUnit + half(1.8556h) * cb;
    }
    half3 clampedRGB = clamp(rgb, half(0.0h), half(1.0h));
    return select(half3(0.0h), clampedRGB, isfinite(clampedRGB));
}

static inline float3 pqToLinearNitsF(float3 rgbPQ) {
    float3 n = clamp(rgbPQ, 0.0f, 1.0f);
    float3 np = select(float3(0.0f), pow(max(n, float3(1e-6f)), 1.0f / 78.84375f), n > float3(1e-6f));
    float3 num = max(np - 0.8359375f, 0.0f);
    float3 den = max(18.8515625f - 18.6875f * np, 1e-4f);
    float3 ratio = num / den;
    float3 lin = select(float3(0.0f), pow(max(ratio, float3(1e-6f)), 1.0f / 0.1593017578125f), ratio > float3(1e-6f));
    float3 nits = lin * 10000.0f;
    return select(float3(0.0f), clamp(nits, 0.0f, 10000.0f), isfinite(nits));
}

static inline float3 hlgToLinearEDRF(float3 rgbHLG, float headroom) {
    float3 e = clamp(rgbHLG, 0.0f, 1.0f);
    float a = 0.17883277f;
    float b = 0.28466892f;
    float c = 0.55991073f;
    float3 lo = (e * e) / 3.0f;
    float3 hi = (exp(clamp((e - c) / a, -12.0f, 12.0f)) + b) / 12.0f;
    float3 scene = select(hi, lo, e <= float3(0.5f));
    float peak = clamp(headroom, 1.0f, 8.0f);
    float3 scaled = scene * peak;
    return select(float3(0.0f), clamp(scaled, 0.0f, peak), isfinite(scaled));
}

static inline float3 hlgInverseOETF12F(float3 rgbHLG) {
    float3 e = clamp(rgbHLG, 0.0f, 1.0f);
    float a = 0.17883277f;
    float b = 0.28466892f;
    float c = 0.55991073f;
    float3 lo = (e * e) / 3.0f;
    float3 hi = (exp(clamp((e - c) / a, -12.0f, 12.0f)) + b) / 12.0f;
    float3 scene = select(hi, lo, e <= float3(0.5f));
    float3 scaled = scene * 12.0f;
    return select(float3(0.0f), clamp(scaled, 0.0f, 12.0f), isfinite(scaled));
}

static inline float3 srgbToLinearF(float3 c) {
    float3 x = clamp(c, 0.0f, 1.0f);
    float3 lo = x / 12.92f;
    float3 base = max((x + 0.055f) / 1.055f, float3(1e-6f));
    float3 hi = select(float3(0.0f), pow(base, 2.4f), x > float3(0.04045f));
    float3 out = select(hi, lo, x <= float3(0.04045f));
    return select(float3(0.0f), clamp(out, 0.0f, 1.0f), isfinite(out));
}

static inline float3 bt709ToBT2020LinearF(float3 c) {
    float3 out;
    out.r = 0.6274039f * c.r + 0.3292830f * c.g + 0.0433131f * c.b;
    out.g = 0.0690973f * c.r + 0.9195404f * c.g + 0.0113623f * c.b;
    out.b = 0.0163914f * c.r + 0.0880133f * c.g + 0.8955953f * c.b;
    return select(float3(0.0f), max(out, 0.0f), isfinite(out));
}

static inline float3 p3ToBT2020LinearF(float3 c) {
    float3 out;
    out.r =  0.7538330f * c.r + 0.1985974f * c.g + 0.0475696f * c.b;
    out.g =  0.0457438f * c.r + 0.9417772f * c.g + 0.0124790f * c.b;
    out.b = -0.0012103f * c.r + 0.0176017f * c.g + 0.9836086f * c.b;
    return select(float3(0.0f), max(out, 0.0f), isfinite(out));
}

static inline float3 toBT2020LinearF(float3 c, uint colorPrimaries) {
    if (colorPrimaries == 2u) {
        return select(float3(0.0f), max(c, 0.0f), isfinite(c));
    }
    if (colorPrimaries == 1u) {
        return p3ToBT2020LinearF(c);
    }
    return bt709ToBT2020LinearF(c);
}

static inline float3 bt2020ToBT709LinearF(float3 c) {
    float3 out;
    out.r =  1.6604910f * c.r - 0.5876411f * c.g - 0.0728499f * c.b;
    out.g = -0.1245505f * c.r + 1.1328999f * c.g - 0.0083494f * c.b;
    out.b = -0.0181508f * c.r - 0.1005789f * c.g + 1.1187297f * c.b;
    return select(float3(0.0f), max(out, 0.0f), isfinite(out));
}

static inline float3 edrSoftKneeF(float3 lin, float headroom) {
    float maxPeak = clamp(headroom, 1.0f, 8.0f);
    float kneeStart = 0.75f * maxPeak;
    float3 safeLin = select(float3(0.0f), max(lin, 0.0f), isfinite(lin));
    float lum = dot(safeLin, float3(0.2627f, 0.6780f, 0.0593f));
    if (lum <= kneeStart || lum <= 1e-6f) {
        return clamp(safeLin, 0.0f, maxPeak);
    }
    float scaleRange = max(0.05f, maxPeak - kneeStart);
    float over = lum - kneeStart;
    float compressedLum = kneeStart + scaleRange * (over / (over + scaleRange));
    float3 rolled = safeLin * (compressedLum / lum);
    return select(float3(0.0f), clamp(rolled, 0.0f, maxPeak), isfinite(rolled));
}

static inline half3 toneMapPQToSDR709H(half3 rgbPQ, uint colorMatrix) {
    float3 nits = pqToLinearNitsF(float3(rgbPQ));
    float3 linScaled = (nits / 10000.0f) * 50.0f;
    if (colorMatrix == 2u) {
        linScaled = bt2020ToBT709LinearF(linScaled);
    }
    float3 tm = clamp((linScaled / (1.0f + 0.8f * linScaled)) * 1.25f, 0.0f, 1.0f);
    float3 sdr = select(float3(0.0f), pow(max(tm, float3(1e-6f)), 1.0f / 2.2f), tm > float3(1e-6f));
    sdr = select(float3(0.0f), clamp(sdr, 0.0f, 1.0f), isfinite(sdr));
    return half3(sdr);
}

static inline half4 finalizeColorOutputH(
    half3 rgb,
    uint colorMatrix,
    uint colorPrimaries,
    uint transferMode,
    uint outputEDR,
    float edrHeadroom
) {
    if (outputEDR != 0u) {
        float3 lin2020;
        if (transferMode == 1u) {
            if (outputEDR == 2u) {
                float3 lin = pqToLinearNitsF(float3(rgb)) / 100.0f;
                lin2020 = toBT2020LinearF(lin, colorPrimaries);
                lin2020 = select(float3(0.0f), clamp(lin2020, 0.0f, 100.0f), isfinite(lin2020));
            } else {
                float3 lin = pqToLinearNitsF(float3(rgb)) / 125.0f;
                lin2020 = toBT2020LinearF(lin, colorPrimaries);
                lin2020 = edrSoftKneeF(lin2020, edrHeadroom);
            }
        } else if (transferMode == 2u) {
            if (outputEDR == 2u) {
                float3 lin = hlgInverseOETF12F(float3(rgb));
                lin2020 = toBT2020LinearF(lin, colorPrimaries);
                lin2020 = select(float3(0.0f), clamp(lin2020, 0.0f, 12.0f), isfinite(lin2020));
            } else {
                float3 lin = hlgToLinearEDRF(float3(rgb), edrHeadroom);
                lin2020 = toBT2020LinearF(lin, colorPrimaries);
                lin2020 = edrSoftKneeF(lin2020, edrHeadroom);
            }
        } else {
            float3 lin = srgbToLinearF(float3(rgb));
            lin2020 = toBT2020LinearF(lin, colorPrimaries);
            lin2020 = select(float3(0.0f), clamp(lin2020, 0.0f, 1.0f), isfinite(lin2020));
        }
        return half4(half3(lin2020), half(1.0h));
    }

    if (transferMode == 1u) {
        return half4(toneMapPQToSDR709H(rgb, colorMatrix), half(1.0h));
    }
    if (transferMode == 2u) {
        float3 lin = hlgToLinearEDRF(float3(rgb), 1.0f);
        if (colorMatrix == 2u) {
            lin = bt2020ToBT709LinearF(lin);
        }
        float3 tm = clamp(lin, 0.0f, 1.0f);
        float3 sdr = select(float3(0.0f), pow(max(tm, float3(1e-6f)), 1.0f / 2.2f), tm > float3(1e-6f));
        sdr = select(float3(0.0f), clamp(sdr, 0.0f, 1.0f), isfinite(sdr));
        return half4(half3(sdr), half(1.0h));
    }
    return half4(rgb, half(1.0h));
}

static inline half4 finalizeEnhanceRGBH(half3 rgb, constant EnhanceUniforms& u) {
    return finalizeColorOutputH(rgb, u.colorMatrix, u.colorPrimaries, u.transferMode, u.outputEDR, u.edrHeadroom);
}

static inline float linearToPerceptualLumaF(float lin) {
    float s = sqrt(max(lin, 0.0f));
    return s / (s + 0.60f);
}

static inline float perceptualToLinearLumaF(float p) {
    float c = clamp(p, 0.0f, 0.96f);
    float r = (0.60f * c) / max(1.0f - c, 1e-4f);
    return r * r;
}

static inline float sampleHDRPerceptualLumaF(
    texture2d<half, access::sample> tex,
    sampler s,
    float2 uv,
    float3 weights
) {
    float3 rgb = float3(tex.sample(s, uv).rgb);
    float3 safeRGB = select(float3(0.0f), max(rgb, 0.0f), isfinite(rgb));
    return linearToPerceptualLumaF(dot(safeRGB, weights));
}

static inline float3 restoreHDRLinearPerceptualF(
    texture2d<half, access::sample> inColor,
    sampler linearSampler,
    float2 uv,
    float3 centerLin,
    constant EnhanceUniforms& u,
    float extraPerceptualDelta
) {
    float3 safeCenter = select(float3(0.0f), max(centerLin, 0.0f), isfinite(centerLin));
    float3 weights = float3(0.2627f, 0.6780f, 0.0593f);
    float lumC = dot(safeCenter, weights);
    if ((u.deblurStrength > 0.001f || u.casStrength > 0.001f || u.clarityStrength > 0.001f || fabs(extraPerceptualDelta) > 1e-5f) && lumC > 1e-5f) {
        float pC = linearToPerceptualLumaF(lumC);
        float pWork = pC;

        if (u.deblurStrength > 0.001f || u.casStrength > 0.001f) {
            float invW = 1.0f / max(1.0f, float(inColor.get_width()));
            float invH = 1.0f / max(1.0f, float(inColor.get_height()));
            float2 dx = float2(invW, 0.0f);
            float2 dy = float2(0.0f, invH);

            // 超轻 5-tap 感知域去模糊 + AMD FSR1 RCAS（告别 27-tap 4K 带宽过载）
            float pN = sampleHDRPerceptualLumaF(inColor, linearSampler, uv - dy, weights);
            float pS = sampleHDRPerceptualLumaF(inColor, linearSampler, uv + dy, weights);
            float pW = sampleHDRPerceptualLumaF(inColor, linearSampler, uv - dx, weights);
            float pE = sampleHDRPerceptualLumaF(inColor, linearSampler, uv + dx, weights);

            float mn4 = min(min(pN, pS), min(pW, pE));
            float mx4 = max(max(pN, pS), max(pW, pE));
            float mn5 = min(pC, mn4);
            float mx5 = max(pC, mx4);

            if (u.deblurStrength > 0.001f) {
                float blurFine = 0.25f * (pN + pS + pW + pE);
                float detailFine = pC - blurFine;
                float dz = max(0.0f, u.noiseDeadzone);
                float gatedFine = sign(detailFine) * max(0.0f, fabs(detailFine) - dz * 0.55f);
                float rawUnsharp = pWork + u.deblurStrength * (1.15f * gatedFine);
                pWork = clamp(rawUnsharp, max(0.0f, mn5 - 0.022f), min(0.95f, mx5 + 0.022f));
            }

            if (u.casStrength > 0.001f) {
                float mn5r = min(pWork, mn4);
                float mx5r = max(pWork, mx4);
                float hitMin = mn5r / max(4.0f * mx4, 1e-4f);
                float hitMax = (1.0f - mx5r) / max(4.0f - 4.0f * mn4, 1e-4f);
                float lobe = max(-hitMin, -hitMax);
                float w = clamp(lobe, -0.1875f, 0.0f) * clamp(u.casStrength, 0.0f, 1.0f);
                pWork = (pWork + w * (pN + pS + pW + pE)) / max(1.0f + 4.0f * w, 0.20f);
                pWork = clamp(pWork, max(0.0f, mn5 - 0.018f), min(0.95f, mx5 + 0.018f));
            }
        }

        if (u.clarityStrength > 0.001f) {
            pWork = clamp(
                pWork + u.clarityStrength * (pWork * (1.0f - pWork) * (pWork - 0.45f) * 1.45f),
                0.0f,
                0.95f
            );
        }

        pWork = clamp(pWork + extraPerceptualDelta, 0.0f, 0.96f);
        float targetLum = perceptualToLinearLumaF(pWork);
        float darkFade = smoothstep(0.004f, 0.045f, lumC);
        float ratio = mix(1.0f, clamp(targetLum / max(lumC, 1e-5f), 0.86f, 1.55f), darkFade);
        safeCenter *= ratio;
    }
    if (u.outputEDR == 2u) {
        return select(float3(0.0f), clamp(safeCenter, 0.0f, 100.0f), isfinite(safeCenter));
    }
    return edrSoftKneeF(safeCenter, u.edrHeadroom);
}

static inline float computeStatic4KHighFreqDeltaF(
    texture2d<half, access::sample> prevRawY,
    texture2d<half, access::sample> currRawY,
    sampler linearSampler,
    float2 uv,
    constant EnhanceUniforms& u
) {
    if (u.detailInjectStrength <= 0.001f) {
        return 0.0f;
    }
    float rawW = max(1.0f, float(prevRawY.get_width()));
    float rawH = max(1.0f, float(prevRawY.get_height()));
    float2 stepRaw = float2(1.0f / rawW, 1.0f / rawH);
    float2 mStep = stepRaw * 2.5f;
    float2 lowStep = stepRaw * 2.2f;

    float yPrevC = float(toUnitLumaH(prevRawY.sample(linearSampler, uv).r, u.rawIsVideoRange));
    float yCurrC = float(toUnitLumaH(currRawY.sample(linearSampler, uv).r, u.rawIsVideoRange));
    float yPrevN = float(toUnitLumaH(prevRawY.sample(linearSampler, uv - float2(0.0f, mStep.y)).r, u.rawIsVideoRange));
    float yCurrN = float(toUnitLumaH(currRawY.sample(linearSampler, uv - float2(0.0f, mStep.y)).r, u.rawIsVideoRange));
    float yPrevS = float(toUnitLumaH(prevRawY.sample(linearSampler, uv + float2(0.0f, mStep.y)).r, u.rawIsVideoRange));
    float yCurrS = float(toUnitLumaH(currRawY.sample(linearSampler, uv + float2(0.0f, mStep.y)).r, u.rawIsVideoRange));
    float yPrevW = float(toUnitLumaH(prevRawY.sample(linearSampler, uv - float2(mStep.x, 0.0f)).r, u.rawIsVideoRange));
    float yCurrW = float(toUnitLumaH(currRawY.sample(linearSampler, uv - float2(mStep.x, 0.0f)).r, u.rawIsVideoRange));
    float yPrevE = float(toUnitLumaH(prevRawY.sample(linearSampler, uv + float2(mStep.x, 0.0f)).r, u.rawIsVideoRange));
    float yCurrE = float(toUnitLumaH(currRawY.sample(linearSampler, uv + float2(mStep.x, 0.0f)).r, u.rawIsVideoRange));

    float maxDiff = max(
        fabs(yCurrC - yPrevC),
        max(
            max(fabs(yCurrN - yPrevN), fabs(yCurrS - yPrevS)),
            max(fabs(yCurrW - yPrevW), fabs(yCurrE - yPrevE))
        )
    );
    float wStatic = smoothstep(0.038f, 0.012f, maxDiff);
    if (wStatic <= 0.001f) {
        return 0.0f;
    }

    float yPrevLN = float(toUnitLumaH(prevRawY.sample(linearSampler, uv - float2(0.0f, lowStep.y)).r, u.rawIsVideoRange));
    float yPrevLS = float(toUnitLumaH(prevRawY.sample(linearSampler, uv + float2(0.0f, lowStep.y)).r, u.rawIsVideoRange));
    float yPrevLW = float(toUnitLumaH(prevRawY.sample(linearSampler, uv - float2(lowStep.x, 0.0f)).r, u.rawIsVideoRange));
    float yPrevLE = float(toUnitLumaH(prevRawY.sample(linearSampler, uv + float2(lowStep.x, 0.0f)).r, u.rawIsVideoRange));
    float yCurrLN = float(toUnitLumaH(currRawY.sample(linearSampler, uv - float2(0.0f, lowStep.y)).r, u.rawIsVideoRange));
    float yCurrLS = float(toUnitLumaH(currRawY.sample(linearSampler, uv + float2(0.0f, lowStep.y)).r, u.rawIsVideoRange));
    float yCurrLW = float(toUnitLumaH(currRawY.sample(linearSampler, uv - float2(lowStep.x, 0.0f)).r, u.rawIsVideoRange));
    float yCurrLE = float(toUnitLumaH(currRawY.sample(linearSampler, uv + float2(lowStep.x, 0.0f)).r, u.rawIsVideoRange));

    float yPrevLow = 0.25f * (yPrevLN + yPrevLS + yPrevLW + yPrevLE);
    float yCurrLow = 0.25f * (yCurrLN + yCurrLS + yCurrLW + yCurrLE);
    float hfPrev = yPrevC - yPrevLow;
    float hfCurr = yCurrC - yCurrLow;
    float hf = mix(hfPrev, hfCurr, clamp(u.detailPhase, 0.0f, 1.0f));
    float dz = max(0.008f, u.noiseDeadzone * 0.65f);
    hf = clamp(sign(hf) * max(0.0f, fabs(hf) - dz), -0.14f, 0.14f);
    return wStatic * clamp(u.detailInjectStrength, 0.0f, 1.0f) * hf;
}

static inline half4 finalizeFlowWarpRGBH(half3 rgb, constant FlowWarpUniforms& u) {
    return finalizeColorOutputH(rgb, u.colorMatrix, u.colorPrimaries, u.transferMode, u.outputEDR, u.edrHeadroom);
}

static inline float sampleMitchellWeightH(float x) {
    float ax = fabs(x);
    if (ax < 1.0f) {
        return ((7.0f * ax * ax * ax) - (12.0f * ax * ax) + 5.3333333f) / 6.0f;
    }
    if (ax < 2.0f) {
        return ((-2.3333333f * ax * ax * ax) + (12.0f * ax * ax) - (20.0f * ax) + 10.6666667f) / 6.0f;
    }
    return 0.0f;
}

static inline half sampleLumaNeutralCubicH(
    texture2d<half, access::sample> inY,
    float2 uv,
    uint isVideoRange
) {
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float texW = max(1.0f, float(inY.get_width()));
    float texH = max(1.0f, float(inY.get_height()));
    float2 texPos = uv * float2(texW, texH) - 0.5f;
    float2 center = floor(texPos);
    float2 frac = texPos - center;
    half accum = half(0.0h);
    half weightSum = half(0.0h);
    for (int dy = -1; dy <= 1; ++dy) {
        float wy = sampleMitchellWeightH(float(dy) - frac.y);
        for (int dx = -1; dx <= 1; ++dx) {
            float w = wy * sampleMitchellWeightH(float(dx) - frac.x);
            half hw = half(w);
            float2 sampleUV = (center + float2(float(dx), float(dy)) + 0.5f) / float2(texW, texH);
            accum += toUnitLumaH(inY.sample(linearSampler, sampleUV).r, isVideoRange) * hw;
            weightSum += hw;
        }
    }
    return clamp(accum / max(weightSum, half(0.0001h)), half(0.0h), half(1.0h));
}

static inline half3 sampleRGBNeutralCubicH(
    texture2d<half, access::sample> inColor,
    float2 uv
) {
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float texW = max(1.0f, float(inColor.get_width()));
    float texH = max(1.0f, float(inColor.get_height()));
    float2 texPos = uv * float2(texW, texH) - 0.5f;
    float2 center = floor(texPos);
    float2 frac = texPos - center;
    half3 accum = half3(0.0h);
    half weightSum = half(0.0h);
    for (int dy = -1; dy <= 1; ++dy) {
        float wy = sampleMitchellWeightH(float(dy) - frac.y);
        for (int dx = -1; dx <= 1; ++dx) {
            float w = wy * sampleMitchellWeightH(float(dx) - frac.x);
            half hw = half(w);
            float2 sampleUV = (center + float2(float(dx), float(dy)) + 0.5f) / float2(texW, texH);
            accum += inColor.sample(linearSampler, sampleUV).rgb * hw;
            weightSum += hw;
        }
    }
    return clamp(accum / max(weightSum, half(0.0001h)), half(0.0h), half(1.0h));
}

static inline half applyClarityFastH(half working, float clarityStrength) {
    if (clarityStrength > 0.001f) {
        half midOffset = working - half(0.5h);
        working = clamp(working + half(clarityStrength) * (working * (half(1.0h) - working) * (midOffset * half(1.85h))), half(0.0h), half(1.0h));
    }
    return clamp(working, half(0.0h), half(1.0h));
}

// FP16 5-tap + 4-diagonal bilinear multi-scale luma restoration (halo-clamped, zero exp)
static inline half computeEnhancedLumaParamsH(
    half c,
    half n,
    half s,
    half w,
    half e,
    half d0,
    half d1,
    half d2,
    half d3,
    float deblurStrength,
    float casStrength,
    float lineDarken,
    float clarityStrength,
    float noiseDeadzone
) {
    half mn1 = min(min(c, n), min(s, min(w, e)));
    half mx1 = max(max(c, n), max(s, max(w, e)));
    half working = c;
    half deadzone = half(noiseDeadzone);

    if (deblurStrength > 0.001f) {
        half blurFine = half(0.25h) * (n + s + w + e);
        half blurWide = half(0.25h) * (d0 + d1 + d2 + d3);
        half detailFine = c - blurFine;
        half detailWide = c - blurWide;
        half signF = detailFine >= half(0.0h) ? half(1.0h) : half(-1.0h);
        half signW = detailWide >= half(0.0h) ? half(1.0h) : half(-1.0h);
        half gatedFine = signF * max(half(0.0h), abs(detailFine) - deadzone * half(0.65h));
        half gatedWide = signW * max(half(0.0h), abs(detailWide) - deadzone);
        half rawUnsharp = working + half(deblurStrength) * (half(0.55h) * gatedFine + half(0.70h) * gatedWide);
        working = clamp(rawUnsharp, mn1 - half(0.025h), mx1 + half(0.025h));
    }

    if (casStrength > 0.001f) {
        half peakAmp = sqrt(clamp(min(mn1, half(1.0h) - mx1) / max(mx1, half(0.001h)), half(0.0h), half(1.0h)));
        half sharpenWeight = peakAmp * half(-0.125f - 0.075f * clamp(casStrength, 0.0f, 1.0f));
        half sharpened = (working + (n + s + w + e) * sharpenWeight) / (half(1.0h) + half(4.0h) * sharpenWeight);
        working = clamp(sharpened, max(half(0.0h), mn1 - half(0.02h)), min(half(1.0h), mx1 + half(0.02h)));
    }

    if (lineDarken > 0.001f) {
        half avgLocal = half(0.25h) * (n + s + w + e);
        half darkDelta = max(half(0.0h), avgLocal - working);
        half gatedDark = max(half(0.0h), darkDelta - deadzone * half(0.5h));
        working = max(half(0.0h), working - gatedDark * half(lineDarken * 1.55f));
    }

    return applyClarityFastH(working, clarityStrength);
}

static inline half computeEnhancedLumaFastH(
    half c,
    half n,
    half s,
    half w,
    half e,
    half d0,
    half d1,
    half d2,
    half d3,
    constant EnhanceUniforms& u
) {
    return computeEnhancedLumaParamsH(
        c, n, s, w, e, d0, d1, d2, d3,
        u.deblurStrength, u.casStrength, u.lineDarken, u.clarityStrength, u.noiseDeadzone
    );
}

vertex QuadVaryings fullscreenQuadVertex(
    uint vid [[vertex_id]],
    constant DisplayVertexUniforms& v [[buffer(0)]]
) {
    float2 positions[4] = {
        float2(-1.0f, -1.0f),
        float2( 1.0f, -1.0f),
        float2(-1.0f,  1.0f),
        float2( 1.0f,  1.0f)
    };
    float2 uvs[4] = {
        float2(0.0f, 1.0f),
        float2(1.0f, 1.0f),
        float2(0.0f, 0.0f),
        float2(1.0f, 0.0f)
    };
    QuadVaryings out;
    float2 pos = positions[vid];
    out.position = float4(pos.x * v.scaleX, pos.y * v.scaleY, 0.0f, 1.0f);
    out.uv = uvs[vid];
    return out;
}

fragment half4 displayEnhanceYUVFragment(
    QuadVaryings in [[stage_in]],
    texture2d<half, access::sample> inY [[texture(0)]],
    texture2d<half, access::sample> inUV [[texture(1)]],
    constant EnhanceUniforms& u [[buffer(0)]]
) {
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float2 uv = in.uv;
    half2 chroma = inUV.sample(linearSampler, uv).rg;
    half yCenter = toUnitLumaH(inY.sample(linearSampler, uv).r, u.isVideoRange);

    if (u.compareMode == 2u) {
        return finalizeEnhanceRGBH(yuvSampleToRGBH(yCenter, chroma, u.isVideoRange, u.colorMatrix), u);
    }
    if (u.compareMode == 3u) {
        half yCubic = sampleLumaNeutralCubicH(inY, uv, u.isVideoRange);
        return finalizeEnhanceRGBH(yuvSampleToRGBH(yCubic, chroma, u.isVideoRange, u.colorMatrix), u);
    }
    float splitRatio = clamp(u.splitX, 0.1f, 0.9f);
    float invWidth = 1.0f / max(1.0f, float(inY.get_width()));
    float invHeight = 1.0f / max(1.0f, float(inY.get_height()));
    if (u.compareMode == 1u) {
        if (abs(uv.x - splitRatio) <= max(0.0022f, invWidth * 1.5f)) {
            return half4(half(0.25h), half(0.96h), half(0.98h), half(1.0h));
        }
        if (uv.x < splitRatio) {
            return finalizeEnhanceRGBH(yuvSampleToRGBH(yCenter, chroma, u.isVideoRange, u.colorMatrix), u);
        }
    }

    if (u.deblurStrength <= 0.001f && u.casStrength <= 0.001f && u.lineDarken <= 0.001f) {
        half yOut = applyClarityFastH(yCenter, u.clarityStrength);
        return finalizeEnhanceRGBH(yuvSampleToRGBH(yOut, chroma, u.isVideoRange, u.colorMatrix), u);
    }

    float2 dx = float2(invWidth, 0.0f);
    float2 dy = float2(0.0f, invHeight);
    float2 dDiagA = float2(invWidth * 1.35f, invHeight * 1.35f);
    float2 dDiagB = float2(invWidth * 1.35f, -invHeight * 1.35f);

    half yN = toUnitLumaH(inY.sample(linearSampler, uv - dy).r, u.isVideoRange);
    half yS = toUnitLumaH(inY.sample(linearSampler, uv + dy).r, u.isVideoRange);
    half yW = toUnitLumaH(inY.sample(linearSampler, uv - dx).r, u.isVideoRange);
    half yE = toUnitLumaH(inY.sample(linearSampler, uv + dx).r, u.isVideoRange);
    half d0 = toUnitLumaH(inY.sample(linearSampler, uv - dDiagA).r, u.isVideoRange);
    half d1 = toUnitLumaH(inY.sample(linearSampler, uv + dDiagA).r, u.isVideoRange);
    half d2 = toUnitLumaH(inY.sample(linearSampler, uv - dDiagB).r, u.isVideoRange);
    half d3 = toUnitLumaH(inY.sample(linearSampler, uv + dDiagB).r, u.isVideoRange);

    half yOut = computeEnhancedLumaFastH(yCenter, yN, yS, yW, yE, d0, d1, d2, d3, u);
    return finalizeEnhanceRGBH(yuvSampleToRGBH(yOut, chroma, u.isVideoRange, u.colorMatrix), u);
}

static inline half stabilizeDownsampledLumaWith4KRefH(
    texture2d<half, access::sample> inY,
    texture2d<half, access::sample> prevRawY,
    texture2d<half, access::sample> currRawY,
    sampler linearSampler,
    float2 uv,
    half yBase,
    constant EnhanceUniforms& u
) {
    if (u.detailInjectStrength <= 0.001f) {
        return yBase;
    }
    float rawW = max(1.0f, float(prevRawY.get_width()));
    float rawH = max(1.0f, float(prevRawY.get_height()));
    float2 stepRaw = float2(1.0f / rawW, 1.0f / rawH);
    float2 mStep = stepRaw * 2.0f;
    float2 aaStep = stepRaw * 0.45f;

    float yPrevC = float(toUnitLumaH(prevRawY.sample(linearSampler, uv).r, u.rawIsVideoRange));
    float yCurrC = float(toUnitLumaH(currRawY.sample(linearSampler, uv).r, u.rawIsVideoRange));
    float yPrevN = float(toUnitLumaH(prevRawY.sample(linearSampler, uv - float2(0.0f, mStep.y)).r, u.rawIsVideoRange));
    float yCurrN = float(toUnitLumaH(currRawY.sample(linearSampler, uv - float2(0.0f, mStep.y)).r, u.rawIsVideoRange));
    float yPrevS = float(toUnitLumaH(prevRawY.sample(linearSampler, uv + float2(0.0f, mStep.y)).r, u.rawIsVideoRange));
    float yCurrS = float(toUnitLumaH(currRawY.sample(linearSampler, uv + float2(0.0f, mStep.y)).r, u.rawIsVideoRange));
    float yPrevW = float(toUnitLumaH(prevRawY.sample(linearSampler, uv - float2(mStep.x, 0.0f)).r, u.rawIsVideoRange));
    float yCurrW = float(toUnitLumaH(currRawY.sample(linearSampler, uv - float2(mStep.x, 0.0f)).r, u.rawIsVideoRange));
    float yPrevE = float(toUnitLumaH(prevRawY.sample(linearSampler, uv + float2(mStep.x, 0.0f)).r, u.rawIsVideoRange));
    float yCurrE = float(toUnitLumaH(currRawY.sample(linearSampler, uv + float2(mStep.x, 0.0f)).r, u.rawIsVideoRange));

    float maxDiff = max(
        fabs(yCurrC - yPrevC),
        max(
            max(fabs(yCurrN - yPrevN), fabs(yCurrS - yPrevS)),
            max(fabs(yCurrW - yPrevW), fabs(yCurrE - yPrevE))
        )
    );
    float phase = clamp(u.detailPhase, 0.0f, 1.0f);
    float yPrevLow = 0.20f * (yPrevC + yPrevN + yPrevS + yPrevW + yPrevE);
    float yCurrLow = 0.20f * (yCurrC + yCurrN + yCurrS + yCurrW + yCurrE);
    float yRefLow = mix(yPrevLow, yCurrLow, phase);
    float yBaseF = float(yBase);
    float wMotionStatic = smoothstep(0.042f, 0.016f, maxDiff);
    float wAnchorMatch = smoothstep(0.14f, 0.045f, fabs(yRefLow - yBaseF));
    float wStatic = clamp(u.detailInjectStrength, 0.0f, 1.0f) * wMotionStatic * wAnchorMatch;

    float yOutF = yBaseF;
    if (wStatic > 0.001f) {
        // 静止/微动区直接锁定至 4K 原片抗混叠采样亮度，消除原帧<->ANE插值帧 25Hz 格子闪烁并恢复 4K 锐度
        float yPrevAA = 0.60f * yPrevC + 0.10f * (
            float(toUnitLumaH(prevRawY.sample(linearSampler, uv - float2(aaStep.x, 0.0f)).r, u.rawIsVideoRange))
            + float(toUnitLumaH(prevRawY.sample(linearSampler, uv + float2(aaStep.x, 0.0f)).r, u.rawIsVideoRange))
            + float(toUnitLumaH(prevRawY.sample(linearSampler, uv - float2(0.0f, aaStep.y)).r, u.rawIsVideoRange))
            + float(toUnitLumaH(prevRawY.sample(linearSampler, uv + float2(0.0f, aaStep.y)).r, u.rawIsVideoRange))
        );
        float yCurrAA = 0.60f * yCurrC + 0.10f * (
            float(toUnitLumaH(currRawY.sample(linearSampler, uv - float2(aaStep.x, 0.0f)).r, u.rawIsVideoRange))
            + float(toUnitLumaH(currRawY.sample(linearSampler, uv + float2(aaStep.x, 0.0f)).r, u.rawIsVideoRange))
            + float(toUnitLumaH(currRawY.sample(linearSampler, uv - float2(0.0f, aaStep.y)).r, u.rawIsVideoRange))
            + float(toUnitLumaH(currRawY.sample(linearSampler, uv + float2(0.0f, aaStep.y)).r, u.rawIsVideoRange))
        );
        float yRef4K = mix(yPrevAA, yCurrAA, phase);
        yOutF = mix(yBaseF, yRef4K, wStatic);
    }

    // 动态高频周期网格防闪烁：仅对原帧 (phase>=0.98) 4K Box 降采产生的奈奎斯特单像素同号极值尖峰做轻阻尼，正常阶跃边缘严格为 0
    float wDynamic = 1.0f - wStatic;
    if (phase >= 0.98f && wDynamic > 0.05f) {
        float invW = 1.0f / max(1.0f, float(inY.get_width()));
        float invH = 1.0f / max(1.0f, float(inY.get_height()));
        float yN = float(toUnitLumaH(inY.sample(linearSampler, uv - float2(0.0f, invH)).r, u.isVideoRange));
        float yS = float(toUnitLumaH(inY.sample(linearSampler, uv + float2(0.0f, invH)).r, u.isVideoRange));
        float yW = float(toUnitLumaH(inY.sample(linearSampler, uv - float2(invW, 0.0f)).r, u.isVideoRange));
        float yE = float(toUnitLumaH(inY.sample(linearSampler, uv + float2(invW, 0.0f)).r, u.isVideoRange));
        float oscH = max(0.0f, (yBaseF - yW) * (yBaseF - yE));
        float oscV = max(0.0f, (yBaseF - yN) * (yBaseF - yS));
        float wGrid = smoothstep(0.020f, 0.085f, sqrt(oscH + oscV));
        float yAvg4 = 0.25f * (yN + yS + yW + yE);
        yOutF = mix(yOutF, yAvg4, 0.24f * wDynamic * wGrid);
    }
    return half(clamp(yOutF, 0.0f, 1.0f));
}

fragment half4 displayEnhanceYUVWithDetailFragment(
    QuadVaryings in [[stage_in]],
    texture2d<half, access::sample> inY [[texture(0)]],
    texture2d<half, access::sample> inUV [[texture(1)]],
    texture2d<half, access::sample> prevRawY [[texture(2)]],
    texture2d<half, access::sample> currRawY [[texture(3)]],
    constant EnhanceUniforms& u [[buffer(0)]]
) {
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float2 uv = in.uv;
    half2 chroma = inUV.sample(linearSampler, uv).rg;
    half yCenter = toUnitLumaH(inY.sample(linearSampler, uv).r, u.isVideoRange);

    if (u.compareMode == 2u) {
        half yStable = stabilizeDownsampledLumaWith4KRefH(inY, prevRawY, currRawY, linearSampler, uv, yCenter, u);
        return finalizeEnhanceRGBH(yuvSampleToRGBH(yStable, chroma, u.isVideoRange, u.colorMatrix), u);
    }
    if (u.compareMode == 3u) {
        half yCubic = sampleLumaNeutralCubicH(inY, uv, u.isVideoRange);
        half yStable = stabilizeDownsampledLumaWith4KRefH(inY, prevRawY, currRawY, linearSampler, uv, yCubic, u);
        return finalizeEnhanceRGBH(yuvSampleToRGBH(yStable, chroma, u.isVideoRange, u.colorMatrix), u);
    }
    float splitRatio = clamp(u.splitX, 0.1f, 0.9f);
    float invWidth = 1.0f / max(1.0f, float(inY.get_width()));
    float invHeight = 1.0f / max(1.0f, float(inY.get_height()));
    if (u.compareMode == 1u) {
        if (abs(uv.x - splitRatio) <= max(0.0022f, invWidth * 1.5f)) {
            return half4(half(0.25h), half(0.96h), half(0.98h), half(1.0h));
        }
        if (uv.x < splitRatio) {
            return finalizeEnhanceRGBH(yuvSampleToRGBH(yCenter, chroma, u.isVideoRange, u.colorMatrix), u);
        }
    }

    if (u.deblurStrength <= 0.001f && u.casStrength <= 0.001f && u.lineDarken <= 0.001f) {
        half yStable = stabilizeDownsampledLumaWith4KRefH(inY, prevRawY, currRawY, linearSampler, uv, yCenter, u);
        half yOut = applyClarityFastH(yStable, u.clarityStrength);
        return finalizeEnhanceRGBH(yuvSampleToRGBH(yOut, chroma, u.isVideoRange, u.colorMatrix), u);
    }

    float2 dx = float2(invWidth, 0.0f);
    float2 dy = float2(0.0f, invHeight);
    float2 dDiagA = float2(invWidth * 1.35f, invHeight * 1.35f);
    float2 dDiagB = float2(invWidth * 1.35f, -invHeight * 1.35f);

    half yN = toUnitLumaH(inY.sample(linearSampler, uv - dy).r, u.isVideoRange);
    half yS = toUnitLumaH(inY.sample(linearSampler, uv + dy).r, u.isVideoRange);
    half yW = toUnitLumaH(inY.sample(linearSampler, uv - dx).r, u.isVideoRange);
    half yE = toUnitLumaH(inY.sample(linearSampler, uv + dx).r, u.isVideoRange);
    half d0 = toUnitLumaH(inY.sample(linearSampler, uv - dDiagA).r, u.isVideoRange);
    half d1 = toUnitLumaH(inY.sample(linearSampler, uv + dDiagA).r, u.isVideoRange);
    half d2 = toUnitLumaH(inY.sample(linearSampler, uv - dDiagB).r, u.isVideoRange);
    half d3 = toUnitLumaH(inY.sample(linearSampler, uv + dDiagB).r, u.isVideoRange);

    half yEnhanced = computeEnhancedLumaFastH(yCenter, yN, yS, yW, yE, d0, d1, d2, d3, u);
    half yOut = stabilizeDownsampledLumaWith4KRefH(inY, prevRawY, currRawY, linearSampler, uv, yEnhanced, u);
    return finalizeEnhanceRGBH(yuvSampleToRGBH(yOut, chroma, u.isVideoRange, u.colorMatrix), u);
}

fragment half4 displayEnhanceBGRAFragment(
    QuadVaryings in [[stage_in]],
    texture2d<half, access::sample> inColor [[texture(0)]],
    constant EnhanceUniforms& u [[buffer(0)]]
) {
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float2 uv = in.uv;
    half4 centerRGBA = inColor.sample(linearSampler, uv);
    if (u.compareMode == 2u) {
        return half4(finalizeEnhanceRGBH(centerRGBA.rgb, u).rgb, centerRGBA.a);
    }
    if (u.compareMode == 3u) {
        return half4(finalizeEnhanceRGBH(sampleRGBNeutralCubicH(inColor, uv), u).rgb, centerRGBA.a);
    }
    if (u.compareMode == 4u) {
        // 感知域双尺度去模糊 + AMD FSR1 RCAS 抗振铃线性 HDR 输出（消除 720p→1260p 线性域柔焦）
        float3 c = select(float3(0.0f), max(float3(centerRGBA.rgb), 0.0f), isfinite(float3(centerRGBA.rgb)));
        float3 restored = restoreHDRLinearPerceptualF(inColor, linearSampler, uv, c, u, 0.0f);
        return half4(half3(restored), half(1.0h));
    }
    float splitRatio = clamp(u.splitX, 0.1f, 0.9f);
    float invWidth = 1.0f / max(1.0f, float(inColor.get_width()));
    float invHeight = 1.0f / max(1.0f, float(inColor.get_height()));
    if (u.compareMode == 1u) {
        if (abs(uv.x - splitRatio) <= max(0.0022f, invWidth * 1.5f)) {
            return half4(half(0.25h), half(0.96h), half(0.98h), half(1.0h));
        }
        if (uv.x < splitRatio) {
            return half4(finalizeEnhanceRGBH(centerRGBA.rgb, u).rgb, centerRGBA.a);
        }
    }

    half yC = rgbLumaH(centerRGBA.rgb);
    if (u.deblurStrength <= 0.001f && u.casStrength <= 0.001f && u.lineDarken <= 0.001f) {
        half yOut = applyClarityFastH(yC, u.clarityStrength);
        half3 finalRGB = clamp(centerRGBA.rgb + half3(yOut - yC), half(0.0h), half(1.0h));
        return half4(finalizeEnhanceRGBH(finalRGB, u).rgb, centerRGBA.a);
    }

    float2 dx = float2(invWidth, 0.0f);
    float2 dy = float2(0.0f, invHeight);
    float2 dDiagA = float2(invWidth * 1.35f, invHeight * 1.35f);
    float2 dDiagB = float2(invWidth * 1.35f, -invHeight * 1.35f);

    half yN = rgbLumaH(inColor.sample(linearSampler, uv - dy).rgb);
    half yS = rgbLumaH(inColor.sample(linearSampler, uv + dy).rgb);
    half yW = rgbLumaH(inColor.sample(linearSampler, uv - dx).rgb);
    half yE = rgbLumaH(inColor.sample(linearSampler, uv + dx).rgb);
    half d0 = rgbLumaH(inColor.sample(linearSampler, uv - dDiagA).rgb);
    half d1 = rgbLumaH(inColor.sample(linearSampler, uv + dDiagA).rgb);
    half d2 = rgbLumaH(inColor.sample(linearSampler, uv - dDiagB).rgb);
    half d3 = rgbLumaH(inColor.sample(linearSampler, uv + dDiagB).rgb);

    half yOut = computeEnhancedLumaFastH(yC, yN, yS, yW, yE, d0, d1, d2, d3, u);
    half3 finalRGB = clamp(centerRGBA.rgb + half3(yOut - yC), half(0.0h), half(1.0h));
    return half4(finalizeEnhanceRGBH(finalRGB, u).rgb, centerRGBA.a);
}

fragment half4 displayEnhanceBGRAWithDetailFragment(
    QuadVaryings in [[stage_in]],
    texture2d<half, access::sample> inColor [[texture(0)]],
    texture2d<half, access::sample> prevRawY [[texture(1)]],
    texture2d<half, access::sample> currRawY [[texture(2)]],
    constant EnhanceUniforms& u [[buffer(0)]]
) {
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float2 uv = in.uv;
    half4 centerRGBA = inColor.sample(linearSampler, uv);
    if (u.compareMode == 2u) {
        return half4(finalizeEnhanceRGBH(centerRGBA.rgb, u).rgb, centerRGBA.a);
    }
    if (u.compareMode == 3u) {
        return half4(finalizeEnhanceRGBH(sampleRGBNeutralCubicH(inColor, uv), u).rgb, centerRGBA.a);
    }
    if (u.compareMode == 4u) {
        float3 c = select(float3(0.0f), max(float3(centerRGBA.rgb), 0.0f), isfinite(float3(centerRGBA.rgb)));
        float deltaP = computeStatic4KHighFreqDeltaF(prevRawY, currRawY, linearSampler, uv, u) * 0.85f;
        float3 restored = restoreHDRLinearPerceptualF(inColor, linearSampler, uv, c, u, deltaP);
        return half4(half3(restored), half(1.0h));
    }
    float splitRatio = clamp(u.splitX, 0.1f, 0.9f);
    float invWidth = 1.0f / max(1.0f, float(inColor.get_width()));
    float invHeight = 1.0f / max(1.0f, float(inColor.get_height()));
    if (u.compareMode == 1u) {
        if (abs(uv.x - splitRatio) <= max(0.0022f, invWidth * 1.5f)) {
            return half4(half(0.25h), half(0.96h), half(0.98h), half(1.0h));
        }
        if (uv.x < splitRatio) {
            return half4(finalizeEnhanceRGBH(centerRGBA.rgb, u).rgb, centerRGBA.a);
        }
    }

    float2 dx = float2(invWidth, 0.0f);
    float2 dy = float2(0.0f, invHeight);
    float2 dDiagA = float2(invWidth * 1.35f, invHeight * 1.35f);
    float2 dDiagB = float2(invWidth * 1.35f, -invHeight * 1.35f);

    half yC = rgbLumaH(centerRGBA.rgb);
    half yN = rgbLumaH(inColor.sample(linearSampler, uv - dy).rgb);
    half yS = rgbLumaH(inColor.sample(linearSampler, uv + dy).rgb);
    half yW = rgbLumaH(inColor.sample(linearSampler, uv - dx).rgb);
    half yE = rgbLumaH(inColor.sample(linearSampler, uv + dx).rgb);
    half d0 = rgbLumaH(inColor.sample(linearSampler, uv - dDiagA).rgb);
    half d1 = rgbLumaH(inColor.sample(linearSampler, uv + dDiagA).rgb);
    half d2 = rgbLumaH(inColor.sample(linearSampler, uv - dDiagB).rgb);
    half d3 = rgbLumaH(inColor.sample(linearSampler, uv + dDiagB).rgb);

    half yOut = computeEnhancedLumaFastH(yC, yN, yS, yW, yE, d0, d1, d2, d3, u);
    float deltaP = computeStatic4KHighFreqDeltaF(prevRawY, currRawY, linearSampler, uv, u);
    half3 finalRGB = clamp(centerRGBA.rgb + half3(yOut - yC) + half3(half(deltaP)), half(0.0h), half(1.0h));
    return half4(finalizeEnhanceRGBH(finalRGB, u).rgb, centerRGBA.a);
}

kernel void clearSplatBuffers(
    device uint* splatZ0 [[buffer(0)]],
    device uint* splatZ1 [[buffer(1)]],
    constant FlowSplatUniforms& u [[buffer(2)]],
    uint gid [[thread_position_in_grid]]
) {
    uint total = u.flowWidth * u.flowHeight;
    if (gid >= total) {
        return;
    }
    splatZ0[gid] = 0u;
    splatZ1[gid] = 0u;
}

kernel void splatFlowToMidpoint(
    texture2d<float, access::sample> inForwardFlow [[texture(0)]],
    texture2d<float, access::sample> inBackwardFlow [[texture(1)]],
    device atomic_uint* splatZ0 [[buffer(0)]],
    device atomic_uint* splatZ1 [[buffer(1)]],
    constant FlowSplatUniforms& u [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.flowWidth || gid.y >= u.flowHeight) {
        return;
    }
    uint flatSrc = gid.y * u.flowWidth + gid.x;
    if (flatSrc > 65535u) {
        return;
    }

    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float2 dims = float2(max(1u, u.flowWidth), max(1u, u.flowHeight));
    float2 uv = (float2(gid) + 0.5f) / dims;
    float2 flowScale = float2(u.flowScaleX, u.flowScaleY);
    float t = clamp(u.phase, 0.0f, 1.0f);

    // 1. Frame 0 -> Frame t 前向泼溅（一致性主导权重：高速错配离群向量降为最低非零优先级 prio=1，绝不覆盖干净像素同时保留露出区可见性）
    float2 f = inForwardFlow.sample(linearSampler, uv).rg * flowScale;
    if (!isfinite(f.x) || !isfinite(f.y)) { f = float2(0.0f); }
    float mag0 = length(f);
    if (mag0 <= 0.18f) {
        float2 pNext = uv + f;
        bool oob0 = (pNext.x < 0.0f || pNext.x > 1.0f || pNext.y < 0.0f || pNext.y > 1.0f);
        float2 bDest = inBackwardFlow.sample(linearSampler, clamp(pNext, float2(0.0f), float2(1.0f))).rg * flowScale;
        if (!isfinite(bDest.x) || !isfinite(bDest.y)) { bDest = -f; }
        float fbErr0 = length(f + bDest);
        float occ0 = oob0 ? 1.0f : smoothstep(0.0035f, 0.014f, fbErr0);

        uint prio0;
        if (fbErr0 > 0.035f && mag0 > 0.025f) {
            prio0 = 1u;
        } else {
            float visBoost0 = (1.0f - occ0) * 0.50f;
            float speed0 = (1.0f - occ0 * 0.60f) * clamp(mag0 * 5.0f, 0.0f, 0.50f);
            prio0 = uint(clamp(speed0 + visBoost0, 0.0f, 1.0f) * 65533.0f) + 2u;
        }

        int2 dst0 = int2(round(float2(gid) + t * f * dims));
        if (dst0.x >= 0 && dst0.x < int(u.flowWidth) && dst0.y >= 0 && dst0.y < int(u.flowHeight)) {
            uint dstIdx0 = uint(dst0.y) * u.flowWidth + uint(dst0.x);
            atomic_fetch_max_explicit(&splatZ0[dstIdx0], (prio0 << 16u) | flatSrc, memory_order_relaxed);
        }
    }

    // 2. Frame 1 -> Frame t 反向泼溅
    float2 b = inBackwardFlow.sample(linearSampler, uv).rg * flowScale;
    if (!isfinite(b.x) || !isfinite(b.y)) { b = float2(0.0f); }
    float mag1 = length(b);
    if (mag1 <= 0.18f) {
        float2 qPrev = uv + b;
        bool oob1 = (qPrev.x < 0.0f || qPrev.x > 1.0f || qPrev.y < 0.0f || qPrev.y > 1.0f);
        float2 fSrc = inForwardFlow.sample(linearSampler, clamp(qPrev, float2(0.0f), float2(1.0f))).rg * flowScale;
        if (!isfinite(fSrc.x) || !isfinite(fSrc.y)) { fSrc = -b; }
        float fbErr1 = length(b + fSrc);
        float occ1 = oob1 ? 1.0f : smoothstep(0.0035f, 0.014f, fbErr1);

        uint prio1;
        if (fbErr1 > 0.035f && mag1 > 0.025f) {
            prio1 = 1u;
        } else {
            float visBoost1 = (1.0f - occ1) * 0.50f;
            float speed1 = (1.0f - occ1 * 0.60f) * clamp(mag1 * 5.0f, 0.0f, 0.50f);
            prio1 = uint(clamp(speed1 + visBoost1, 0.0f, 1.0f) * 65533.0f) + 2u;
        }

        int2 dst1 = int2(round(float2(gid) + (1.0f - t) * b * dims));
        if (dst1.x >= 0 && dst1.x < int(u.flowWidth) && dst1.y >= 0 && dst1.y < int(u.flowHeight)) {
            uint dstIdx1 = uint(dst1.y) * u.flowWidth + uint(dst1.x);
            atomic_fetch_max_explicit(&splatZ1[dstIdx1], (prio1 << 16u) | flatSrc, memory_order_relaxed);
        }
    }
}

static inline void decodeSplatVelocity0(
    uint packed,
    texture2d<float, access::sample> inForwardFlow,
    texture2d<float, access::sample> inBackwardFlow,
    float2 dims,
    float2 flowScale,
    thread float2& outV,
    thread float& outOcc
) {
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    uint flatSrc = packed & 0xFFFFu;
    uint sx = flatSrc % uint(dims.x);
    uint sy = flatSrc / uint(dims.x);
    float2 uv = (float2(sx, sy) + 0.5f) / dims;
    float2 f = inForwardFlow.sample(linearSampler, uv).rg * flowScale;
    if (!isfinite(f.x) || !isfinite(f.y)) { f = float2(0.0f); }
    float2 pNext = uv + f;
    bool oob = (pNext.x < 0.0f || pNext.x > 1.0f || pNext.y < 0.0f || pNext.y > 1.0f);
    float2 bDest = inBackwardFlow.sample(linearSampler, clamp(pNext, float2(0.0f), float2(1.0f))).rg * flowScale;
    if (!isfinite(bDest.x) || !isfinite(bDest.y)) { bDest = -f; }
    outV = f;
    outOcc = oob ? 1.0f : smoothstep(0.0035f, 0.014f, length(f + bDest));
}

static inline void decodeSplatVelocity1(
    uint packed,
    texture2d<float, access::sample> inForwardFlow,
    texture2d<float, access::sample> inBackwardFlow,
    float2 dims,
    float2 flowScale,
    thread float2& outV,
    thread float& outOcc
) {
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    uint flatSrc = packed & 0xFFFFu;
    uint sx = flatSrc % uint(dims.x);
    uint sy = flatSrc / uint(dims.x);
    float2 uv = (float2(sx, sy) + 0.5f) / dims;
    float2 b = inBackwardFlow.sample(linearSampler, uv).rg * flowScale;
    if (!isfinite(b.x) || !isfinite(b.y)) { b = float2(0.0f); }
    float2 qPrev = uv + b;
    bool oob = (qPrev.x < 0.0f || qPrev.x > 1.0f || qPrev.y < 0.0f || qPrev.y > 1.0f);
    float2 fSrc = inForwardFlow.sample(linearSampler, clamp(qPrev, float2(0.0f), float2(1.0f))).rg * flowScale;
    if (!isfinite(fSrc.x) || !isfinite(fSrc.y)) { fSrc = -b; }
    outV = -b;
    outOcc = oob ? 1.0f : smoothstep(0.0035f, 0.014f, length(b + fSrc));
}

kernel void resolveMidpointFlowAndVisibility(
    texture2d<float, access::sample> inForwardFlow [[texture(0)]],
    texture2d<float, access::sample> inBackwardFlow [[texture(1)]],
    device const uint* splatZ0 [[buffer(0)]],
    device const uint* splatZ1 [[buffer(1)]],
    texture2d<half, access::write> outMidFlowVis [[texture(2)]],
    constant FlowSplatUniforms& u [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.flowWidth || gid.y >= u.flowHeight) {
        return;
    }
    float2 dims = float2(max(1u, u.flowWidth), max(1u, u.flowHeight));
    float2 flowScale = float2(u.flowScaleX, u.flowScaleY);
    uint idx = gid.y * u.flowWidth + gid.x;
    uint p0 = splatZ0[idx];
    uint p1 = splatZ1[idx];

    float2 outV = float2(0.0f);
    float vis0 = 0.0f;
    float vis1 = 0.0f;
    float midOcc = 0.0f;

    if (p0 != 0u && p1 != 0u) {
        float2 v0, v1;
        float occ0, occ1;
        decodeSplatVelocity0(p0, inForwardFlow, inBackwardFlow, dims, flowScale, v0, occ0);
        decodeSplatVelocity1(p1, inForwardFlow, inBackwardFlow, dims, flowScale, v1, occ1);

        if (length(v0 - v1) <= 0.012f && occ0 < 0.65f && occ1 < 0.65f) {
            outV = 0.5f * (v0 + v1);
            vis0 = 1.0f;
            vis1 = 1.0f;
            midOcc = max(occ0, occ1);
        } else if (occ0 + 0.18f < occ1) {
            outV = v0;
            vis0 = 1.0f;
            vis1 = 0.0f;
            midOcc = occ0;
        } else if (occ1 + 0.18f < occ0) {
            outV = v1;
            vis0 = 0.0f;
            vis1 = 1.0f;
            midOcc = occ1;
        } else if (length(v0) >= length(v1)) {
            outV = v0;
            vis0 = 1.0f;
            vis1 = (occ1 < 0.45f && length(v0 - v1) <= 0.018f) ? 1.0f : 0.0f;
            midOcc = occ0;
        } else {
            outV = v1;
            vis0 = (occ0 < 0.45f && length(v0 - v1) <= 0.018f) ? 1.0f : 0.0f;
            vis1 = 1.0f;
            midOcc = occ1;
        }
    } else if (p0 != 0u) {
        float occ0;
        decodeSplatVelocity0(p0, inForwardFlow, inBackwardFlow, dims, flowScale, outV, occ0);
        vis0 = 1.0f;
        vis1 = 0.0f;
        midOcc = occ0;
    } else if (p1 != 0u) {
        float occ1;
        decodeSplatVelocity1(p1, inForwardFlow, inBackwardFlow, dims, flowScale, outV, occ1);
        vis0 = 0.0f;
        vis1 = 1.0f;
        midOcc = occ1;
    } else {
        // 空洞背景填充：5×5 搜索最慢（偏静态背景）的有效泼溅速度并记录真实单向可见性
        float bestBgSpeed = 1e9f;
        bool foundAny = false;
        bool hasV0 = false;
        bool hasV1 = false;
        float2 bgV0 = float2(0.0f);
        float2 bgV1 = float2(0.0f);

        for (int dy = -2; dy <= 2; ++dy) {
            int ny = clamp(int(gid.y) + dy, 0, int(u.flowHeight) - 1);
            for (int dx = -2; dx <= 2; ++dx) {
                int nx = clamp(int(gid.x) + dx, 0, int(u.flowWidth) - 1);
                uint nIdx = uint(ny) * u.flowWidth + uint(nx);
                uint np0 = splatZ0[nIdx];
                uint np1 = splatZ1[nIdx];
                if (np0 != 0u) {
                    float2 cv0;
                    float cocc0;
                    decodeSplatVelocity0(np0, inForwardFlow, inBackwardFlow, dims, flowScale, cv0, cocc0);
                    float sp = length(cv0) + float(abs(dx) + abs(dy)) * 0.0005f;
                    if (sp < bestBgSpeed) {
                        bestBgSpeed = sp;
                        outV = cv0;
                        foundAny = true;
                    }
                    if (!hasV0 || length(cv0) < length(bgV0)) {
                        bgV0 = cv0;
                        hasV0 = true;
                    }
                }
                if (np1 != 0u) {
                    float2 cv1;
                    float cocc1;
                    decodeSplatVelocity1(np1, inForwardFlow, inBackwardFlow, dims, flowScale, cv1, cocc1);
                    float sp = length(cv1) + float(abs(dx) + abs(dy)) * 0.0005f;
                    if (sp < bestBgSpeed) {
                        bestBgSpeed = sp;
                        outV = cv1;
                        foundAny = true;
                    }
                    if (!hasV1 || length(cv1) < length(bgV1)) {
                        bgV1 = cv1;
                        hasV1 = true;
                    }
                }
            }
        }

        if (foundAny) {
            vis0 = (hasV0 && length(bgV0 - outV) <= 0.008f) ? 1.0f : 0.0f;
            vis1 = (hasV1 && length(bgV1 - outV) <= 0.008f) ? 1.0f : 0.0f;
            if (vis0 < 0.5f && vis1 < 0.5f) {
                vis0 = (u.phase < 0.5f) ? 1.0f : 0.0f;
                vis1 = 1.0f - vis0;
            }
        } else {
            outV = float2(0.0f);
            vis0 = (u.phase < 0.5f) ? 1.0f : 0.0f;
            vis1 = 1.0f - vis0;
        }
    }

    if (!isfinite(outV.x) || !isfinite(outV.y)) {
        outV = float2(0.0f);
    }
    if (vis0 > 0.5f && vis1 > 0.5f && length(outV) > 0.025f && midOcc > 0.45f) {
        float maxNeighborFlowJump = 0.0f;
        int2 nOff[4] = { int2(-1, 0), int2(1, 0), int2(0, -1), int2(0, 1) };
        for (int k = 0; k < 4; ++k) {
            int nx = clamp(int(gid.x) + nOff[k].x, 0, int(u.flowWidth) - 1);
            int ny = clamp(int(gid.y) + nOff[k].y, 0, int(u.flowHeight) - 1);
            uint nIdx = uint(ny) * u.flowWidth + uint(nx);
            uint np0 = splatZ0[nIdx];
            uint np1 = splatZ1[nIdx];
            float2 nV = outV;
            float dummyOcc = 0.0f;
            if (np0 != 0u) {
                decodeSplatVelocity0(np0, inForwardFlow, inBackwardFlow, dims, flowScale, nV, dummyOcc);
            } else if (np1 != 0u) {
                decodeSplatVelocity1(np1, inForwardFlow, inBackwardFlow, dims, flowScale, nV, dummyOcc);
            }
            maxNeighborFlowJump = max(maxNeighborFlowJump, length(outV - nV));
        }
        if (maxNeighborFlowJump > 0.065f) {
            outV = float2(0.0f);
            vis0 = (u.phase < 0.5f) ? 1.0f : 0.0f;
            vis1 = 1.0f - vis0;
        }
    }
    outV = clamp(outV, float2(-0.18f), float2(0.18f));
    outMidFlowVis.write(half4(half(outV.x), half(outV.y), half(vis0), half(vis1)), gid);
}

fragment half4 displayFlowWarpYUVFragment(
    QuadVaryings in [[stage_in]],
    texture2d<half, access::sample> inPrevY [[texture(0)]],
    texture2d<half, access::sample> inPrevUV [[texture(1)]],
    texture2d<half, access::sample> inCurrY [[texture(2)]],
    texture2d<half, access::sample> inCurrUV [[texture(3)]],
    texture2d<half, access::sample> inMidFlowVis [[texture(4)]],
    constant FlowWarpUniforms& u [[buffer(0)]]
) {
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    constexpr sampler nearestSampler(address::clamp_to_edge, filter::nearest);
    float2 uv = in.uv;
    float t = clamp(u.phase, 0.0f, 1.0f);

    float invWidth = 1.0f / max(1.0f, float(inCurrY.get_width()));
    float invHeight = 1.0f / max(1.0f, float(inCurrY.get_height()));

    if (u.compareMode == 2u || u.isSceneCut != 0u) {
        half refY = (t < 0.5f)
            ? toUnitLumaH(inPrevY.sample(linearSampler, uv).r, u.isVideoRange)
            : toUnitLumaH(inCurrY.sample(linearSampler, uv).r, u.isVideoRange);
        half2 refUV = (t < 0.5f)
            ? inPrevUV.sample(linearSampler, uv).rg
            : inCurrUV.sample(linearSampler, uv).rg;
        return finalizeFlowWarpRGBH(yuvSampleToRGBH(refY, refUV, u.isVideoRange, u.colorMatrix), u);
    }

    float splitRatio = clamp(u.splitX, 0.1f, 0.9f);
    if (u.compareMode == 1u) {
        if (abs(uv.x - splitRatio) <= max(0.0022f, invWidth * 1.5f)) {
            return half4(half(0.25h), half(0.96h), half(0.98h), half(1.0h));
        }
        if (uv.x < splitRatio) {
            half refY = (t < 0.5f)
                ? toUnitLumaH(inPrevY.sample(linearSampler, uv).r, u.isVideoRange)
                : toUnitLumaH(inCurrY.sample(linearSampler, uv).r, u.isVideoRange);
            half2 refUV = (t < 0.5f)
                ? inPrevUV.sample(linearSampler, uv).rg
                : inCurrUV.sample(linearSampler, uv).rg;
            return finalizeFlowWarpRGBH(yuvSampleToRGBH(refY, refUV, u.isVideoRange, u.colorMatrix), u);
        }
    }

    float2 flowStep = float2(u.flowTexelX, u.flowTexelY);
    float4 midNear = float4(inMidFlowVis.sample(nearestSampler, uv));
    float4 midLin = float4(inMidFlowVis.sample(linearSampler, uv));
    if (!isfinite(midNear.x) || !isfinite(midNear.y)) { midNear = float4(0.0f, 0.0f, (t < 0.5f ? 1.0f : 0.0f), (t < 0.5f ? 0.0f : 1.0f)); }
    if (!isfinite(midLin.x) || !isfinite(midLin.y)) { midLin = midNear; }

    bool isBoundary = (length(midNear.rg - midLin.rg) > 0.0015f)
        || (abs(midNear.b - midLin.b) > 0.15f)
        || (abs(midNear.a - midLin.a) > 0.15f);

    float2 bestFlow = isBoundary ? midNear.rg : midLin.rg;
    float vis0 = isBoundary ? midNear.b : midLin.b;
    float vis1 = isBoundary ? midNear.a : midLin.a;

    // 零运动静止区 4 次采样直出原生 4K 像素
    if (dot(bestFlow, bestFlow) < 1.6e-7f && vis0 > 0.5f && vis1 > 0.5f) {
        half refY = (t < 0.5f)
            ? toUnitLumaH(inPrevY.sample(linearSampler, uv).r, u.isVideoRange)
            : toUnitLumaH(inCurrY.sample(linearSampler, uv).r, u.isVideoRange);
        half2 refUV = (t < 0.5f)
            ? inPrevUV.sample(linearSampler, uv).rg
            : inCurrUV.sample(linearSampler, uv).rg;
        return finalizeFlowWarpRGBH(yuvSampleToRGBH(refY, refUV, u.isVideoRange, u.colorMatrix), u);
    }

    float2 bestUV0Raw = uv - t * bestFlow;
    float2 bestUV1Raw = uv + (1.0f - t) * bestFlow;
    float2 bestUV0 = clamp(bestUV0Raw, float2(0.0f), float2(1.0f));
    float2 bestUV1 = clamp(bestUV1Raw, float2(0.0f), float2(1.0f));
    half bestY0 = toUnitLumaH(inPrevY.sample(linearSampler, bestUV0).r, u.isVideoRange);
    half bestY1 = toUnitLumaH(inCurrY.sample(linearSampler, bestUV1).r, u.isVideoRange);
    float bestDiff = abs(float(bestY0) - float(bestY1));

    // 边缘像素级离散吸附：在 Frame-t 边界区用 4K 自身亮度从 4 邻域与静态零矢量择优对齐，消除低分网格轮廓虚影
    if (isBoundary || (vis0 > 0.5f && vis1 > 0.5f && bestDiff > 0.028f)) {
        half rawPrevCenter = toUnitLumaH(inPrevY.sample(linearSampler, uv).r, u.isVideoRange);
        half rawCurrCenter = toUnitLumaH(inCurrY.sample(linearSampler, uv).r, u.isVideoRange);
        float staticDiff = abs(float(rawPrevCenter) - float(rawCurrCenter));
        if (staticDiff < 0.022f && staticDiff + 0.004f < bestDiff) {
            bestDiff = staticDiff;
            bestFlow = float2(0.0f);
            vis0 = 1.0f;
            vis1 = 1.0f;
            bestUV0Raw = uv;
            bestUV1Raw = uv;
            bestUV0 = uv;
            bestUV1 = uv;
            bestY0 = rawPrevCenter;
            bestY1 = rawCurrCenter;
        }

        if (bestDiff > 0.028f) {
            float2 offsets[4] = {
                float2(-flowStep.x, 0.0f),
                float2( flowStep.x, 0.0f),
                float2(0.0f, -flowStep.y),
                float2(0.0f,  flowStep.y)
            };
            for (int k = 0; k < 4; ++k) {
                float2 nUV = clamp(uv + offsets[k], float2(0.0f), float2(1.0f));
                float4 candMid = float4(inMidFlowVis.sample(nearestSampler, nUV));
                if (!isfinite(candMid.x) || !isfinite(candMid.y)) { continue; }
                if (candMid.b <= 0.5f || candMid.a <= 0.5f) { continue; }
                float2 candFlow = candMid.rg;
                if (dot(candFlow, candFlow) > 0.0324f) { continue; }
                float2 cuv0Raw = uv - t * candFlow;
                float2 cuv1Raw = uv + (1.0f - t) * candFlow;
                float2 cuv0 = clamp(cuv0Raw, float2(0.0f), float2(1.0f));
                float2 cuv1 = clamp(cuv1Raw, float2(0.0f), float2(1.0f));
                half cy0 = toUnitLumaH(inPrevY.sample(linearSampler, cuv0).r, u.isVideoRange);
                half cy1 = toUnitLumaH(inCurrY.sample(linearSampler, cuv1).r, u.isVideoRange);
                float candDiff = abs(float(cy0) - float(cy1));
                if (candDiff + 0.004f < bestDiff) {
                    bestDiff = candDiff;
                    bestFlow = candFlow;
                    vis0 = candMid.b;
                    vis1 = candMid.a;
                    bestUV0Raw = cuv0Raw;
                    bestUV1Raw = cuv1Raw;
                    bestUV0 = cuv0;
                    bestUV1 = cuv1;
                    bestY0 = cy0;
                    bestY1 = cy1;
                }
            }
        }
    }

    // O(1) 光度崩溃硬止损（替代 4K 片元 4 邻域采样循环，恢复 ~5ms 高速渲染并防止局部闪光灯/撕裂双影）
    if (vis0 > 0.5f && vis1 > 0.5f && bestDiff > 0.16f) {
        half rawPrevC = toUnitLumaH(inPrevY.sample(linearSampler, uv).r, u.isVideoRange);
        half rawCurrC = toUnitLumaH(inCurrY.sample(linearSampler, uv).r, u.isVideoRange);
        float staticDiff = abs(float(rawPrevC) - float(rawCurrC));
        if (bestDiff > staticDiff * 0.95f) {
            half refY = (t < 0.5f) ? rawPrevC : rawCurrC;
            half2 refUV = (t < 0.5f)
                ? inPrevUV.sample(linearSampler, uv).rg
                : inCurrUV.sample(linearSampler, uv).rg;
            return finalizeFlowWarpRGBH(yuvSampleToRGBH(refY, refUV, u.isVideoRange, u.colorMatrix), u);
        }
    }

    float flowMag = length(bestFlow);
    if (flowMag > 0.18f) {
        half refY = (t < 0.5f)
            ? toUnitLumaH(inPrevY.sample(linearSampler, uv).r, u.isVideoRange)
            : toUnitLumaH(inCurrY.sample(linearSampler, uv).r, u.isVideoRange);
        half2 refUV = (t < 0.5f)
            ? inPrevUV.sample(linearSampler, uv).rg
            : inCurrUV.sample(linearSampler, uv).rg;
        return finalizeFlowWarpRGBH(yuvSampleToRGBH(refY, refUV, u.isVideoRange, u.colorMatrix), u);
    }

    bool oob0 = (bestUV0Raw.x < 0.0f || bestUV0Raw.x > 1.0f || bestUV0Raw.y < 0.0f || bestUV0Raw.y > 1.0f);
    bool oob1 = (bestUV1Raw.x < 0.0f || bestUV1Raw.x > 1.0f || bestUV1Raw.y < 0.0f || bestUV1Raw.y > 1.0f);

    // 物理方向性可见性混合：前遮挡区全相位锁定 Frame 0，后露出区全相位锁定 Frame 1，彻底根除高刷 t<0.5 反转重影
    float2 uv0 = bestUV0;
    float2 uv1 = bestUV1;
    half y0 = bestY0;
    half y1 = bestY1;
    float localStripeSpan = 0.0f;
    if (flowMag > 0.0004f) {
        float2 stepX = float2(invWidth, 0.0f);
        float2 stepY = float2(0.0f, invHeight);
        if (t <= 0.65f || (vis0 > 0.5f && vis1 <= 0.5f)) {
            half n0 = toUnitLumaH(inPrevY.sample(linearSampler, clamp(uv0 - stepY, float2(0.0f), float2(1.0f))).r, u.isVideoRange);
            half s0 = toUnitLumaH(inPrevY.sample(linearSampler, clamp(uv0 + stepY, float2(0.0f), float2(1.0f))).r, u.isVideoRange);
            half w0 = toUnitLumaH(inPrevY.sample(linearSampler, clamp(uv0 - stepX, float2(0.0f), float2(1.0f))).r, u.isVideoRange);
            half e0 = toUnitLumaH(inPrevY.sample(linearSampler, clamp(uv0 + stepX, float2(0.0f), float2(1.0f))).r, u.isVideoRange);
            half mn0 = min(y0, min(min(n0, s0), min(w0, e0)));
            half mx0 = max(y0, max(max(n0, s0), max(w0, e0)));
            localStripeSpan = max(localStripeSpan, float(mx0 - mn0));
            half avg0 = half(0.25h) * (n0 + s0 + w0 + e0);
            y0 = clamp(y0 + (y0 - avg0) * half(0.32h), mn0, mx0);
        }
        if (t >= 0.35f || (vis1 > 0.5f && vis0 <= 0.5f)) {
            half n1 = toUnitLumaH(inCurrY.sample(linearSampler, clamp(uv1 - stepY, float2(0.0f), float2(1.0f))).r, u.isVideoRange);
            half s1 = toUnitLumaH(inCurrY.sample(linearSampler, clamp(uv1 + stepY, float2(0.0f), float2(1.0f))).r, u.isVideoRange);
            half w1s = toUnitLumaH(inCurrY.sample(linearSampler, clamp(uv1 - stepX, float2(0.0f), float2(1.0f))).r, u.isVideoRange);
            half e1 = toUnitLumaH(inCurrY.sample(linearSampler, clamp(uv1 + stepX, float2(0.0f), float2(1.0f))).r, u.isVideoRange);
            half mn1 = min(y1, min(min(n1, s1), min(w1s, e1)));
            half mx1 = max(y1, max(max(n1, s1), max(w1s, e1)));
            localStripeSpan = max(localStripeSpan, float(mx1 - mn1));
            half avg1 = half(0.25h) * (n1 + s1 + w1s + e1);
            y1 = clamp(y1 + (y1 - avg1) * half(0.32h), mn1, mx1);
        }
    }

    float w1 = t;
    if ((vis0 > 0.5f && vis1 <= 0.5f) || (oob1 && !oob0)) {
        w1 = 0.0f;
    } else if ((vis1 > 0.5f && vis0 <= 0.5f) || (oob0 && !oob1)) {
        w1 = 1.0f;
    } else {
        bool isHighFreqTexture = (localStripeSpan > 0.06f);
        float loThresh = isHighFreqTexture ? 0.014f : 0.032f;
        float hiThresh = isHighFreqTexture ? 0.036f : 0.065f;
        float occConf = smoothstep(loThresh, hiThresh, bestDiff);
        if (bestDiff > hiThresh) {
            occConf = 1.0f;
        }
        float hardPick = (vis1 > vis0 + 0.05f) ? 1.0f : ((vis0 > vis1 + 0.05f) ? 0.0f : ((t < 0.5f) ? 0.0f : 1.0f));
        w1 = mix(t, hardPick, occConf);
    }

    half2 c0 = (w1 < 0.999f) ? inPrevUV.sample(linearSampler, uv0).rg : half2(0.0h);
    half2 c1 = (w1 > 0.001f) ? inCurrUV.sample(linearSampler, uv1).rg : half2(0.0h);

    half hw1 = half(w1);
    half hw0 = half(1.0h) - hw1;
    half yWarp = y0 * hw0 + y1 * hw1;
    half2 cWarp = (w1 >= 0.999f) ? c1 : ((w1 <= 0.001f) ? c0 : (c0 * hw0 + c1 * hw1));

    if (u.deblurStrength > 0.001f || u.casStrength > 0.001f || u.lineDarken > 0.001f || u.clarityStrength > 0.001f) {
        float2 dx = float2(invWidth, 0.0f);
        float2 dy = float2(0.0f, invHeight);
        half yN = toUnitLumaH(inPrevY.sample(linearSampler, clamp(uv0 - dy, float2(0.0f), float2(1.0f))).r, u.isVideoRange) * hw0
            + toUnitLumaH(inCurrY.sample(linearSampler, clamp(uv1 - dy, float2(0.0f), float2(1.0f))).r, u.isVideoRange) * hw1;
        half yS = toUnitLumaH(inPrevY.sample(linearSampler, clamp(uv0 + dy, float2(0.0f), float2(1.0f))).r, u.isVideoRange) * hw0
            + toUnitLumaH(inCurrY.sample(linearSampler, clamp(uv1 + dy, float2(0.0f), float2(1.0f))).r, u.isVideoRange) * hw1;
        half yW = toUnitLumaH(inPrevY.sample(linearSampler, clamp(uv0 - dx, float2(0.0f), float2(1.0f))).r, u.isVideoRange) * hw0
            + toUnitLumaH(inCurrY.sample(linearSampler, clamp(uv1 - dx, float2(0.0f), float2(1.0f))).r, u.isVideoRange) * hw1;
        half yE = toUnitLumaH(inPrevY.sample(linearSampler, clamp(uv0 + dx, float2(0.0f), float2(1.0f))).r, u.isVideoRange) * hw0
            + toUnitLumaH(inCurrY.sample(linearSampler, clamp(uv1 + dx, float2(0.0f), float2(1.0f))).r, u.isVideoRange) * hw1;

        yWarp = computeEnhancedLumaParamsH(
            yWarp, yN, yS, yW, yE, yN, yS, yW, yE,
            u.deblurStrength, u.casStrength, u.lineDarken, u.clarityStrength, u.noiseDeadzone
        );
    }

    return finalizeFlowWarpRGBH(yuvSampleToRGBH(yWarp, cWarp, u.isVideoRange, u.colorMatrix), u);
}

kernel void enhanceLuma(
    texture2d<half, access::sample> inY [[texture(0)]],
    texture2d<half, access::write> outY [[texture(1)]],
    constant EnhanceUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint width = outY.get_width();
    uint height = outY.get_height();
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float invW = 1.0f / max(1.0f, float(inY.get_width()));
    float invH = 1.0f / max(1.0f, float(inY.get_height()));
    float2 uv = (float2(gid) + 0.5f) * float2(invW, invH);
    half rawCenter = inY.sample(linearSampler, uv).r;

    if (u.compareMode == 2u) {
        outY.write(half4(rawCenter, 0.0h, 0.0h, 1.0h), gid);
        return;
    }
    if (u.compareMode == 1u) {
        int splitPixelX = int(float(width) * clamp(u.splitX, 0.1f, 0.9f));
        if (abs(int(gid.x) - splitPixelX) <= 1) {
            outY.write(half4(fromUnitLumaH(0.96h, u.isVideoRange), 0.0h, 0.0h, 1.0h), gid);
            return;
        }
        if (int(gid.x) < splitPixelX) {
            outY.write(half4(rawCenter, 0.0h, 0.0h, 1.0h), gid);
            return;
        }
    }

    float2 dx = float2(invW, 0.0f);
    float2 dy = float2(0.0f, invH);
    float2 dDiagA = float2(invW * 1.35f, invH * 1.35f);
    float2 dDiagB = float2(invW * 1.35f, -invH * 1.35f);

    half yOut = computeEnhancedLumaFastH(
        toUnitLumaH(rawCenter, u.isVideoRange),
        toUnitLumaH(inY.sample(linearSampler, uv - dy).r, u.isVideoRange),
        toUnitLumaH(inY.sample(linearSampler, uv + dy).r, u.isVideoRange),
        toUnitLumaH(inY.sample(linearSampler, uv - dx).r, u.isVideoRange),
        toUnitLumaH(inY.sample(linearSampler, uv + dx).r, u.isVideoRange),
        toUnitLumaH(inY.sample(linearSampler, uv - dDiagA).r, u.isVideoRange),
        toUnitLumaH(inY.sample(linearSampler, uv + dDiagA).r, u.isVideoRange),
        toUnitLumaH(inY.sample(linearSampler, uv - dDiagB).r, u.isVideoRange),
        toUnitLumaH(inY.sample(linearSampler, uv + dDiagB).r, u.isVideoRange),
        u
    );
    outY.write(half4(fromUnitLumaH(yOut, u.isVideoRange), 0.0h, 0.0h, 1.0h), gid);
}

kernel void copyChroma(
    texture2d<half, access::read> inUV [[texture(0)]],
    texture2d<half, access::write> outUV [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outUV.get_width() || gid.y >= outUV.get_height()) {
        return;
    }
    outUV.write(inUV.read(gid), gid);
}

kernel void enhanceBGRA(
    texture2d<half, access::sample> inColor [[texture(0)]],
    texture2d<half, access::write> outColor [[texture(1)]],
    constant EnhanceUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint width = outColor.get_width();
    uint height = outColor.get_height();
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float invW = 1.0f / max(1.0f, float(inColor.get_width()));
    float invH = 1.0f / max(1.0f, float(inColor.get_height()));
    float2 uv = (float2(gid) + 0.5f) * float2(invW, invH);
    half4 centerRGBA = inColor.sample(linearSampler, uv);

    if (u.compareMode == 2u) {
        outColor.write(centerRGBA, gid);
        return;
    }
    if (u.compareMode == 1u) {
        int splitPixelX = int(float(width) * clamp(u.splitX, 0.1f, 0.9f));
        if (abs(int(gid.x) - splitPixelX) <= 1) {
            outColor.write(half4(0.95h, 0.96h, 0.25h, 1.0h), gid);
            return;
        }
        if (int(gid.x) < splitPixelX) {
            outColor.write(centerRGBA, gid);
            return;
        }
    }

    float2 dx = float2(invW, 0.0f);
    float2 dy = float2(0.0f, invH);
    float2 dDiagA = float2(invW * 1.35f, invH * 1.35f);
    float2 dDiagB = float2(invW * 1.35f, -invH * 1.35f);

    half yC = rgbLumaH(centerRGBA.rgb);
    half yOut = computeEnhancedLumaFastH(
        yC,
        rgbLumaH(inColor.sample(linearSampler, uv - dy).rgb),
        rgbLumaH(inColor.sample(linearSampler, uv + dy).rgb),
        rgbLumaH(inColor.sample(linearSampler, uv - dx).rgb),
        rgbLumaH(inColor.sample(linearSampler, uv + dx).rgb),
        rgbLumaH(inColor.sample(linearSampler, uv - dDiagA).rgb),
        rgbLumaH(inColor.sample(linearSampler, uv + dDiagA).rgb),
        rgbLumaH(inColor.sample(linearSampler, uv - dDiagB).rgb),
        rgbLumaH(inColor.sample(linearSampler, uv + dDiagB).rgb),
        u
    );
    half3 finalRGB = clamp(centerRGBA.rgb + half3(yOut - yC), half(0.0h), half(1.0h));
    outColor.write(half4(finalRGB, centerRGBA.a), gid);
}

kernel void yuvToBGRAClean(
    texture2d<half, access::read> inY [[texture(0)]],
    texture2d<half, access::sample> inUV [[texture(1)]],
    texture2d<half, access::write> outColor [[texture(2)]],
    constant EnhanceUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outColor.get_width() || gid.y >= outColor.get_height()) {
        return;
    }
    constexpr sampler chromaSampler(address::clamp_to_edge, filter::linear);
    half yUnit = toUnitLumaH(inY.read(gid).r, u.isVideoRange);
    float2 normCoord = (float2(gid) + 0.5f) / float2(float(outColor.get_width()), float(outColor.get_height()));
    half2 uvRaw = inUV.sample(chromaSampler, normCoord).rg;
    half3 rgb = yuvSampleToRGBH(yUnit, uvRaw, u.isVideoRange, u.colorMatrix);
    outColor.write(finalizeColorOutputH(rgb, u.colorMatrix, u.colorPrimaries, u.transferMode, 0u, 1.0f), gid);
}

kernel void yuvToLinearEDRClean(
    texture2d<half, access::read> inY [[texture(0)]],
    texture2d<half, access::sample> inUV [[texture(1)]],
    texture2d<half, access::write> outColor [[texture(2)]],
    constant EnhanceUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outColor.get_width() || gid.y >= outColor.get_height()) {
        return;
    }
    constexpr sampler chromaSampler(address::clamp_to_edge, filter::linear);
    half yUnit = toUnitLumaH(inY.read(gid).r, u.isVideoRange);
    float2 normCoord = (float2(gid) + 0.5f) / float2(float(outColor.get_width()), float(outColor.get_height()));
    half2 uvRaw = inUV.sample(chromaSampler, normCoord).rg;
    half3 rgb = yuvSampleToRGBH(yUnit, uvRaw, u.isVideoRange, u.colorMatrix);
    // 消除 MetalFX HDR 前置 edrSoftKneeF 二次压暗：前序仅做线性 BT.2020 转换，唯一的柔和护顶保留在末级输出 Pass
    float3 lin2020;
    if (u.transferMode == 1u) {
        if (u.outputEDR == 2u) {
            float3 lin = pqToLinearNitsF(float3(rgb)) / 100.0f;
            lin2020 = toBT2020LinearF(lin, u.colorPrimaries);
            lin2020 = select(float3(0.0f), clamp(lin2020, 0.0f, 100.0f), isfinite(lin2020));
        } else {
            float3 lin = pqToLinearNitsF(float3(rgb)) / 125.0f;
            lin2020 = toBT2020LinearF(lin, u.colorPrimaries);
            lin2020 = select(float3(0.0f), clamp(lin2020, 0.0f, 16.0f), isfinite(lin2020));
        }
    } else if (u.transferMode == 2u) {
        float3 lin = (u.outputEDR == 2u) ? hlgInverseOETF12F(float3(rgb)) : hlgToLinearEDRF(float3(rgb), u.edrHeadroom);
        lin2020 = toBT2020LinearF(lin, u.colorPrimaries);
        lin2020 = select(float3(0.0f), clamp(lin2020, 0.0f, 16.0f), isfinite(lin2020));
    } else {
        float3 lin = srgbToLinearF(float3(rgb));
        lin2020 = toBT2020LinearF(lin, u.colorPrimaries);
        lin2020 = select(float3(0.0f), clamp(lin2020, 0.0f, 1.0f), isfinite(lin2020));
    }
    outColor.write(half4(half3(lin2020), half(1.0h)), gid);
}

static inline float catmullRomWeight(float x) {
    float ax = abs(x);
    if (ax <= 1.0f) {
        return (1.5f * ax - 2.5f) * ax * ax + 1.0f;
    }
    if (ax < 2.0f) {
        return ((-0.5f * ax + 2.5f) * ax - 4.0f) * ax + 2.0f;
    }
    return 0.0f;
}

kernel void bicubicUpscaleBGRA(
    texture2d<float, access::read> inColor [[texture(0)]],
    texture2d<float, access::write> outColor [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint outW = outColor.get_width();
    uint outH = outColor.get_height();
    if (gid.x >= outW || gid.y >= outH) {
        return;
    }
    int inW = int(inColor.get_width());
    int inH = int(inColor.get_height());
    float srcX = (float(gid.x) + 0.5f) * (float(inW) / float(outW)) - 0.5f;
    float srcY = (float(gid.y) + 0.5f) * (float(inH) / float(outH)) - 0.5f;
    int ix = int(floor(srcX));
    int iy = int(floor(srcY));
    float fx = srcX - float(ix);
    float fy = srcY - float(iy);

    float3 accum = float3(0.0f);
    float weightSum = 0.0f;
    for (int dy = -1; dy <= 2; dy++) {
        float wy = catmullRomWeight(float(dy) - fy);
        int sy = clamp(iy + dy, 0, inH - 1);
        for (int dx = -1; dx <= 2; dx++) {
            float wx = catmullRomWeight(float(dx) - fx);
            float w = wx * wy;
            int sx = clamp(ix + dx, 0, inW - 1);
            accum += inColor.read(uint2(sx, sy)).rgb * w;
            weightSum += w;
        }
    }
    float3 outRGB = clamp(accum / max(weightSum, 0.0001f), 0.0f, 1.0f);
    outColor.write(float4(outRGB, 1.0f), gid);
}

kernel void bicubicUpscaleHDR(
    texture2d<float, access::read> inColor [[texture(0)]],
    texture2d<float, access::write> outColor [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint outW = outColor.get_width();
    uint outH = outColor.get_height();
    if (gid.x >= outW || gid.y >= outH) {
        return;
    }
    int inW = int(inColor.get_width());
    int inH = int(inColor.get_height());
    float srcX = (float(gid.x) + 0.5f) * (float(inW) / float(outW)) - 0.5f;
    float srcY = (float(gid.y) + 0.5f) * (float(inH) / float(outH)) - 0.5f;
    int ix = int(floor(srcX));
    int iy = int(floor(srcY));
    float fx = srcX - float(ix);
    float fy = srcY - float(iy);

    float3 accum = float3(0.0f);
    float weightSum = 0.0f;
    for (int dy = -1; dy <= 2; dy++) {
        float wy = catmullRomWeight(float(dy) - fy);
        int sy = clamp(iy + dy, 0, inH - 1);
        for (int dx = -1; dx <= 2; dx++) {
            float wx = catmullRomWeight(float(dx) - fx);
            float w = wx * wy;
            int sx = clamp(ix + dx, 0, inW - 1);
            float3 tap = inColor.read(uint2(sx, sy)).rgb;
            tap = select(float3(0.0f), max(tap, 0.0f), isfinite(tap));
            accum += tap * w;
            weightSum += w;
        }
    }
    float3 outRGB = max(accum / max(weightSum, 0.0001f), 0.0f);
    outRGB = select(float3(0.0f), min(outRGB, float3(100.0f)), isfinite(outRGB));
    outColor.write(float4(outRGB, 1.0f), gid);
}
