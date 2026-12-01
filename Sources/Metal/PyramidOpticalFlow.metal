#include <metal_stdlib>
using namespace metal;

struct PyramidBuildUniforms {
    uint srcWidth;
    uint srcHeight;
    uint dstWidth;
    uint dstHeight;
    uint isVideoRange;
};

struct PyramidMatchUniforms {
    uint width;
    uint height;
    uint coarseWidth;
    uint coarseHeight;
    int searchRadius;
    uint levelIndex;
    uint outputNormalizedUV;
    float patchStep;
};

struct PyramidStatsUniforms {
    uint width;
    uint height;
};

static inline float pyramidToUnitLuma(half raw, uint isVideoRange) {
    if (isVideoRange == 0u) {
        return clamp(float(raw), 0.0f, 1.0f);
    }
    return clamp((float(raw) - 0.0627451f) * 1.1643836f, 0.0f, 1.0f);
}

kernel void buildLumaLevel3(
    texture2d<half, access::sample> inY [[texture(0)]],
    texture2d<float, access::write> outLuma [[texture(1)]],
    constant PyramidBuildUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.dstWidth || gid.y >= u.dstHeight) {
        return;
    }
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float2 invDst = float2(1.0f / max(1.0f, float(u.dstWidth)), 1.0f / max(1.0f, float(u.dstHeight)));
    float2 centerUV = (float2(gid) + 0.5f) * invDst;
    float2 sub = invDst * 0.25f;

    float y00 = pyramidToUnitLuma(inY.sample(linearSampler, centerUV + float2(-sub.x, -sub.y)).r, u.isVideoRange);
    float y10 = pyramidToUnitLuma(inY.sample(linearSampler, centerUV + float2( sub.x, -sub.y)).r, u.isVideoRange);
    float y01 = pyramidToUnitLuma(inY.sample(linearSampler, centerUV + float2(-sub.x,  sub.y)).r, u.isVideoRange);
    float y11 = pyramidToUnitLuma(inY.sample(linearSampler, centerUV + float2( sub.x,  sub.y)).r, u.isVideoRange);
    float luma = 0.25f * (y00 + y10 + y01 + y11);
    outLuma.write(float4(luma, 0.0f, 0.0f, 1.0f), gid);
}

kernel void downsampleLuma2x(
    texture2d<float, access::sample> inLuma [[texture(0)]],
    texture2d<float, access::write> outLuma [[texture(1)]],
    constant PyramidBuildUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.dstWidth || gid.y >= u.dstHeight) {
        return;
    }
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float2 invDst = float2(1.0f / max(1.0f, float(u.dstWidth)), 1.0f / max(1.0f, float(u.dstHeight)));
    float2 uv = (float2(gid) + 0.5f) * invDst;
    float2 off = float2(0.5f / max(1.0f, float(u.srcWidth)), 0.5f / max(1.0f, float(u.srcHeight)));
    float y0 = inLuma.sample(linearSampler, uv + float2(-off.x, -off.y)).r;
    float y1 = inLuma.sample(linearSampler, uv + float2( off.x, -off.y)).r;
    float y2 = inLuma.sample(linearSampler, uv + float2(-off.x,  off.y)).r;
    float y3 = inLuma.sample(linearSampler, uv + float2( off.x,  off.y)).r;
    outLuma.write(float4(0.25f * (y0 + y1 + y2 + y3), 0.0f, 0.0f, 1.0f), gid);
}

kernel void buildFeatureFromLuma(
    texture2d<half, access::sample> inLuma [[texture(0)]],
    texture2d<half, access::write> outFeature [[texture(1)]],
    constant PyramidStatsUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) {
        return;
    }
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float2 invSize = float2(1.0f / max(1.0f, float(u.width)), 1.0f / max(1.0f, float(u.height)));
    float2 uv = (float2(gid) + 0.5f) * invSize;
    half yC = inLuma.sample(linearSampler, uv).r;
    half yL = inLuma.sample(linearSampler, uv - float2(invSize.x, 0.0f)).r;
    half yR = inLuma.sample(linearSampler, uv + float2(invSize.x, 0.0f)).r;
    half yU = inLuma.sample(linearSampler, uv - float2(0.0f, invSize.y)).r;
    half yD = inLuma.sample(linearSampler, uv + float2(0.0f, invSize.y)).r;
    outFeature.write(half4(yC, yR - yL, yD - yU, half(1.0h)), gid);
}

static inline float patchMatchFeatureCost(
    texture2d<half, access::sample> refFeat,
    texture2d<half, access::sample> tgtFeat,
    float2 uvRef,
    float2 flowUV,
    float2 invSize,
    int patchRadius,
    float patchStep
) {
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float2 uvTgt = uvRef + flowUV;
    if (uvTgt.x < -0.02f || uvTgt.x > 1.02f || uvTgt.y < -0.02f || uvTgt.y > 1.02f) {
        return 1.5f;
    }
    half sum = half(0.0h);
    float count = 0.0f;
    for (int py = -patchRadius; py <= patchRadius; ++py) {
        for (int px = -patchRadius; px <= patchRadius; ++px) {
            float2 delta = float2(float(px) * patchStep, float(py) * patchStep) * invSize;
            half3 fA = refFeat.sample(linearSampler, uvRef + delta).rgb;
            half3 fB = tgtFeat.sample(linearSampler, uvTgt + delta).rgb;
            half3 diff = abs(fA - fB);
            sum += half(0.65h) * diff.r + half(0.35h) * (diff.g + diff.b);
            count += 1.0f;
        }
    }
    return float(sum) / max(1.0f, count);
}

kernel void estimateFlowCoarse(
    texture2d<half, access::sample> refFeat [[texture(0)]],
    texture2d<half, access::sample> tgtFeat [[texture(1)]],
    texture2d<float, access::write> outFlow [[texture(2)]],
    constant PyramidMatchUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) {
        return;
    }
    float2 invSize = float2(1.0f / max(1.0f, float(u.width)), 1.0f / max(1.0f, float(u.height)));
    float2 uvRef = (float2(gid) + 0.5f) * invSize;

    int r = max(1, u.searchRadius);
    float bestCost = 1e9f;
    float2 bestDeltaPx = float2(0.0f);

    for (int dy = -r; dy <= r; ++dy) {
        for (int dx = -r; dx <= r; ++dx) {
            float2 deltaPx = float2(float(dx), float(dy));
            float cost = patchMatchFeatureCost(refFeat, tgtFeat, uvRef, deltaPx * invSize, invSize, 2, 1.0f);
            if (dx != 0 || dy != 0) {
                cost += 0.0025f + 0.0003f * length(deltaPx);
            }
            if (cost < bestCost) {
                bestCost = cost;
                bestDeltaPx = deltaPx;
            }
        }
    }

    outFlow.write(float4(bestDeltaPx.x, bestDeltaPx.y, 0.0f, 1.0f), gid);
}

kernel void refineFlowLevel(
    texture2d<half, access::sample> refFeat [[texture(0)]],
    texture2d<half, access::sample> tgtFeat [[texture(1)]],
    texture2d<float, access::sample> coarseFlow [[texture(2)]],
    texture2d<float, access::write> outFlow [[texture(3)]],
    constant PyramidMatchUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) {
        return;
    }
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float2 invSize = float2(1.0f / max(1.0f, float(u.width)), 1.0f / max(1.0f, float(u.height)));
    float2 uvRef = (float2(gid) + 0.5f) * invSize;

    float2 scaleFromCoarse = float2(
        float(u.width) / max(1.0f, float(u.coarseWidth)),
        float(u.height) / max(1.0f, float(u.coarseHeight))
    );
    float2 predPx = coarseFlow.sample(linearSampler, uvRef).rg * scaleFromCoarse;
    float2 basePx = round(predPx);

    int r = max(1, u.searchRadius);
    int patchRadius = 1;
    float regWeight = (u.levelIndex >= 3u) ? 0.0006f : 0.0010f;

    float bestCost = 1e9f;
    float2 bestPx = basePx;

    for (int dy = -r; dy <= r; ++dy) {
        for (int dx = -r; dx <= r; ++dx) {
            float2 candPx = basePx + float2(float(dx), float(dy));
            float cost = patchMatchFeatureCost(refFeat, tgtFeat, uvRef, candPx * invSize, invSize, patchRadius, u.patchStep);
            cost += regWeight * length(candPx - predPx);
            if (cost < bestCost) {
                bestCost = cost;
                bestPx = candPx;
            }
        }
    }

    if (length(bestPx) > 0.5f) {
        float zeroCost = patchMatchFeatureCost(refFeat, tgtFeat, uvRef, float2(0.0f), invSize, patchRadius, u.patchStep);
        if (zeroCost + 0.004f < bestCost) {
            bestCost = zeroCost;
            bestPx = float2(0.0f);
        }
    }

    float2 finalPx = bestPx;
    if (u.outputNormalizedUV != 0u && length(bestPx) > 0.25f) {
        float cC = patchMatchFeatureCost(refFeat, tgtFeat, uvRef, bestPx * invSize, invSize, 1, 1.0f);
        float cL = patchMatchFeatureCost(refFeat, tgtFeat, uvRef, (bestPx + float2(-1.0f,  0.0f)) * invSize, invSize, 1, 1.0f);
        float cR = patchMatchFeatureCost(refFeat, tgtFeat, uvRef, (bestPx + float2( 1.0f,  0.0f)) * invSize, invSize, 1, 1.0f);
        float cU = patchMatchFeatureCost(refFeat, tgtFeat, uvRef, (bestPx + float2( 0.0f, -1.0f)) * invSize, invSize, 1, 1.0f);
        float cD = patchMatchFeatureCost(refFeat, tgtFeat, uvRef, (bestPx + float2( 0.0f,  1.0f)) * invSize, invSize, 1, 1.0f);

        float denomX = 2.0f * (cL + cR - 2.0f * cC);
        if (denomX > 0.002f) {
            finalPx.x += clamp((cL - cR) / denomX, -0.45f, 0.45f);
        }
        float denomY = 2.0f * (cU + cD - 2.0f * cC);
        if (denomY > 0.002f) {
            finalPx.y += clamp((cU - cD) / denomY, -0.45f, 0.45f);
        }
    }

    if (u.outputNormalizedUV != 0u) {
        float2 uvFlow = finalPx * invSize;
        outFlow.write(float4(uvFlow.x, uvFlow.y, 0.0f, 1.0f), gid);
    } else {
        outFlow.write(float4(finalPx.x, finalPx.y, 0.0f, 1.0f), gid);
    }
}

kernel void bilateralSmoothFlow(
    texture2d<float, access::sample> inFlow [[texture(0)]],
    texture2d<float, access::sample> guideLuma [[texture(1)]],
    texture2d<float, access::write> outFlow [[texture(2)]],
    constant PyramidStatsUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) {
        return;
    }
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float2 invSize = float2(1.0f / max(1.0f, float(u.width)), 1.0f / max(1.0f, float(u.height)));
    float2 uv = (float2(gid) + 0.5f) * invSize;

    float centerY = guideLuma.sample(linearSampler, uv).r;
    float2 centerFlow = inFlow.sample(linearSampler, uv).rg;
    if (!isfinite(centerFlow.x) || !isfinite(centerFlow.y)) {
        centerFlow = float2(0.0f);
    }

    float2 accum = float2(0.0f);
    float wSum = 0.0f;
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            float2 qUV = uv + float2(float(dx), float(dy)) * invSize;
            float qY = guideLuma.sample(linearSampler, qUV).r;
            float2 qF = inFlow.sample(linearSampler, qUV).rg;
            if (!isfinite(qF.x) || !isfinite(qF.y)) {
                continue;
            }
            float wSpatial = (dx == 0 && dy == 0) ? 1.5f : ((dx == 0 || dy == 0) ? 1.0f : 0.7f);
            float wRange = exp(-abs(qY - centerY) * 28.0f);
            float w = wSpatial * wRange;
            accum += qF * w;
            wSum += w;
        }
    }
    float2 smoothed = (wSum > 0.0001f) ? (accum / wSum) : centerFlow;
    if (length(smoothed) < 0.0002f) {
        smoothed = float2(0.0f);
    }
    outFlow.write(float4(smoothed.x, smoothed.y, 0.0f, 1.0f), gid);
}

kernel void computeSceneCutStats(
    texture2d<float, access::sample> prevLumaL0 [[texture(0)]],
    texture2d<float, access::sample> currLumaL0 [[texture(1)]],
    texture2d<float, access::sample> forwardFlow [[texture(2)]],
    device float* outStats [[buffer(0)]],
    constant PyramidStatsUniforms& u [[buffer(1)]],
    uint tid [[thread_index_in_threadgroup]],
    uint2 tgSize [[threads_per_threadgroup]]
) {
    threadgroup float sharedRaw[256];
    threadgroup float sharedWarped[256];
    threadgroup float sharedCount[256];
    threadgroup float sharedOutlier[256];
    threadgroup float sharedNonFinite[256];

    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    uint totalThreads = tgSize.x * tgSize.y;
    uint w = max(1u, u.width);
    uint h = max(1u, u.height);
    uint totalPixels = w * h;

    float rawAcc = 0.0f;
    float warpedAcc = 0.0f;
    float outlierAcc = 0.0f;
    float nonFiniteAcc = 0.0f;
    float cnt = 0.0f;

    for (uint idx = tid; idx < totalPixels; idx += totalThreads) {
        uint x = idx % w;
        uint y = idx / w;
        float2 uv = float2((float(x) + 0.5f) / float(w), (float(y) + 0.5f) / float(h));
        float y0 = prevLumaL0.sample(linearSampler, uv).r;
        float y1Raw = currLumaL0.sample(linearSampler, uv).r;
        float2 rawF = forwardFlow.sample(linearSampler, uv).rg;
        float2 f = rawF;
        if (!isfinite(rawF.x) || !isfinite(rawF.y)) {
            nonFiniteAcc += 1.0f;
            f = float2(0.0f);
        } else if (length(rawF) > 0.12f) {
            outlierAcc += 1.0f;
        }
        float y1Warp = currLumaL0.sample(linearSampler, clamp(uv + f, float2(0.0f), float2(1.0f))).r;
        rawAcc += abs(y0 - y1Raw);
        warpedAcc += abs(y0 - y1Warp);
        cnt += 1.0f;
    }

    sharedRaw[tid] = rawAcc;
    sharedWarped[tid] = warpedAcc;
    sharedCount[tid] = cnt;
    sharedOutlier[tid] = outlierAcc;
    sharedNonFinite[tid] = nonFiniteAcc;
    threadgroup_barrier(mem_flags::mem_threadgroup);

    for (uint stride = totalThreads >> 1; stride > 0; stride >>= 1) {
        if (tid < stride) {
            sharedRaw[tid] += sharedRaw[tid + stride];
            sharedWarped[tid] += sharedWarped[tid + stride];
            sharedCount[tid] += sharedCount[tid + stride];
            sharedOutlier[tid] += sharedOutlier[tid + stride];
            sharedNonFinite[tid] += sharedNonFinite[tid + stride];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    if (tid == 0) {
        float denom = max(1.0f, sharedCount[0]);
        outStats[0] = sharedRaw[0] / denom;
        outStats[1] = sharedWarped[0] / denom;
        outStats[2] = sharedOutlier[0] / denom;
        outStats[3] = sharedNonFinite[0];
    }
}
