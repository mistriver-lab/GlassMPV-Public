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
    const float offs[4] = { -0.375f, -0.125f, 0.125f, 0.375f };
    float lumaSum = 0.0f;
    for (int sy = 0; sy < 4; ++sy) {
        for (int sx = 0; sx < 4; ++sx) {
            float2 uv = centerUV + float2(offs[sx], offs[sy]) * invDst;
            lumaSum += pyramidToUnitLuma(inY.sample(linearSampler, uv).r, u.isVideoRange);
        }
    }
    outLuma.write(float4(lumaSum * 0.0625f, 0.0f, 0.0f, 1.0f), gid);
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
            sum += half(0.50h) * diff.r + half(0.50h) * (diff.g + diff.b);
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
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float2 invSize = float2(1.0f / max(1.0f, float(u.width)), 1.0f / max(1.0f, float(u.height)));
    float2 uvRef = (float2(gid) + 0.5f) * invSize;

    // 统计局部 5×5 参考块梯度能量，平坦/低照度 PQ 暗区加重位移正则以防噪声误匹配±4离群向量
    float gradEnergy = 0.0f;
    for (int py = -2; py <= 2; ++py) {
        for (int px = -2; px <= 2; ++px) {
            float2 delta = float2(float(px), float(py)) * invSize;
            half2 g = refFeat.sample(linearSampler, uvRef + delta).gb;
            gradEnergy += float(abs(g.x) + abs(g.y));
        }
    }
    gradEnergy /= 25.0f;
    float lowTexScale = (gradEnergy < 0.04f) ? 2.4f : 1.0f;

    int r = max(1, u.searchRadius);
    float bestCost = 1e9f;
    float2 bestDeltaPx = float2(0.0f);

    for (int dy = -r; dy <= r; ++dy) {
        for (int dx = -r; dx <= r; ++dx) {
            float2 deltaPx = float2(float(dx), float(dy));
            float cost = patchMatchFeatureCost(refFeat, tgtFeat, uvRef, deltaPx * invSize, invSize, 2, 1.0f);
            if (dx != 0 || dy != 0) {
                float len = length(deltaPx);
                cost += (0.0040f + 0.0016f * len) * lowTexScale;
                if (len > 2.5f) {
                    cost += 0.0030f * (len - 2.5f) * lowTexScale;
                }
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
    constexpr sampler nearestSampler(address::clamp_to_edge, filter::nearest);
    float2 invSize = float2(1.0f / max(1.0f, float(u.width)), 1.0f / max(1.0f, float(u.height)));
    float2 invCoarse = float2(1.0f / max(1.0f, float(u.coarseWidth)), 1.0f / max(1.0f, float(u.coarseHeight)));
    float2 uvRef = (float2(gid) + 0.5f) * invSize;

    float2 scaleFromCoarse = float2(
        float(u.width) / max(1.0f, float(u.coarseWidth)),
        float(u.height) / max(1.0f, float(u.coarseHeight))
    );

    // 5 邻域离散粗层传播 + 双线性基线，防止运动人物边缘产生半速光环
    float2 rawCands[6];
    rawCands[0] = coarseFlow.sample(nearestSampler, uvRef).rg * scaleFromCoarse;
    rawCands[1] = coarseFlow.sample(linearSampler, uvRef).rg * scaleFromCoarse;
    rawCands[2] = coarseFlow.sample(nearestSampler, uvRef + float2(-invCoarse.x, 0.0f)).rg * scaleFromCoarse;
    rawCands[3] = coarseFlow.sample(nearestSampler, uvRef + float2( invCoarse.x, 0.0f)).rg * scaleFromCoarse;
    rawCands[4] = coarseFlow.sample(nearestSampler, uvRef + float2(0.0f, -invCoarse.y)).rg * scaleFromCoarse;
    rawCands[5] = coarseFlow.sample(nearestSampler, uvRef + float2(0.0f,  invCoarse.y)).rg * scaleFromCoarse;

    int r = max(1, u.searchRadius);
    int patchRadius = 1;
    float regWeight = (u.levelIndex >= 3u) ? 0.0006f : 0.0010f;

    float2 predPx = rawCands[1];
    if (!isfinite(predPx.x) || !isfinite(predPx.y)) {
        predPx = float2(0.0f);
    }
    float2 basePx = round(predPx);
    float seedBestCost = 1e9f;
    float2 testedBases[6];
    int testedCount = 0;

    for (int ci = 0; ci < 6; ++ci) {
        float2 cPred = rawCands[ci];
        if (!isfinite(cPred.x) || !isfinite(cPred.y)) {
            continue;
        }
        float2 cBase = round(cPred);
        bool dup = false;
        for (int prevIdx = 0; prevIdx < testedCount; ++prevIdx) {
            if (abs(cBase.x - testedBases[prevIdx].x) < 0.25f && abs(cBase.y - testedBases[prevIdx].y) < 0.25f) {
                dup = true;
                break;
            }
        }
        if (dup) {
            continue;
        }
        testedBases[testedCount] = cBase;
        testedCount += 1;
        float candCost = patchMatchFeatureCost(refFeat, tgtFeat, uvRef, cBase * invSize, invSize, patchRadius, u.patchStep);
        if (candCost < seedBestCost) {
            seedBestCost = candCost;
            basePx = cBase;
            predPx = cPred;
        }
    }

    half2 cGrad = abs(refFeat.sample(linearSampler, uvRef).gb);
    float gradSum = float(cGrad.x + cGrad.y);
    float anisotropy = (gradSum > 0.03f) ? (abs(float(cGrad.x) - float(cGrad.y)) / (gradSum + 1e-4f)) : 0.0f;
    float effRegWeight = regWeight * (anisotropy > 0.65f ? 2.6f : 1.0f);

    float bestCost = 1e9f;
    float secondDistinctCost = 1e9f;
    float2 bestPx = basePx;
    float predBaseCost = patchMatchFeatureCost(refFeat, tgtFeat, uvRef, basePx * invSize, invSize, patchRadius, u.patchStep)
        + effRegWeight * length(basePx - predPx);

    for (int dy = -r; dy <= r; ++dy) {
        for (int dx = -r; dx <= r; ++dx) {
            float2 candPx = basePx + float2(float(dx), float(dy));
            float cost = patchMatchFeatureCost(refFeat, tgtFeat, uvRef, candPx * invSize, invSize, patchRadius, u.patchStep);
            cost += effRegWeight * length(candPx - predPx);
            if (cost < bestCost) {
                if (length(candPx - bestPx) >= 1.5f) {
                    secondDistinctCost = min(secondDistinctCost, bestCost);
                }
                bestCost = cost;
                bestPx = candPx;
            } else if (length(candPx - bestPx) >= 1.5f && cost < secondDistinctCost) {
                secondDistinctCost = cost;
            }
        }
    }
    bool periodicAmbiguous = (anisotropy > 0.60f)
        && (length(bestPx - basePx) >= 1.0f)
        && ((secondDistinctCost - bestCost) < 0.0032f || (predBaseCost - bestCost) < 0.0045f);
    if (periodicAmbiguous) {
        bestPx = basePx;
        bestCost = predBaseCost;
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

kernel void medianFilterFlow3x3(
    texture2d<float, access::read> inFlow [[texture(0)]],
    texture2d<float, access::write> outFlow [[texture(1)]],
    constant PyramidStatsUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) {
        return;
    }
    int maxX = max(0, int(u.width) - 1);
    int maxY = max(0, int(u.height) - 1);
    float xs[9];
    float ys[9];
    int k = 0;
    for (int dy = -1; dy <= 1; ++dy) {
        int sy = clamp(int(gid.y) + dy, 0, maxY);
        for (int dx = -1; dx <= 1; ++dx) {
            int sx = clamp(int(gid.x) + dx, 0, maxX);
            float2 f = inFlow.read(uint2(uint(sx), uint(sy))).rg;
            if (!isfinite(f.x) || !isfinite(f.y)) {
                f = float2(0.0f);
            }
            xs[k] = f.x;
            ys[k] = f.y;
            k += 1;
        }
    }
    for (int i = 1; i < 9; ++i) {
        float vx = xs[i];
        float vy = ys[i];
        int jx = i - 1;
        while (jx >= 0 && xs[jx] > vx) {
            xs[jx + 1] = xs[jx];
            jx -= 1;
        }
        xs[jx + 1] = vx;
        int jy = i - 1;
        while (jy >= 0 && ys[jy] > vy) {
            ys[jy + 1] = ys[jy];
            jy -= 1;
        }
        ys[jy + 1] = vy;
    }
    outFlow.write(float4(xs[4], ys[4], 0.0f, 1.0f), gid);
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
    float yL = guideLuma.sample(linearSampler, uv - float2(invSize.x, 0.0f)).r;
    float yR = guideLuma.sample(linearSampler, uv + float2(invSize.x, 0.0f)).r;
    float yU = guideLuma.sample(linearSampler, uv - float2(0.0f, invSize.y)).r;
    float yD = guideLuma.sample(linearSampler, uv + float2(0.0f, invSize.y)).r;
    bool isStripeRidge = ((yL - centerY) * (yR - centerY) > 0.0025f) || ((yU - centerY) * (yD - centerY) > 0.0025f);
    float rangeSharpness = isStripeRidge ? 8.0f : 28.0f;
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
            float wRange = exp(-abs(qY - centerY) * rangeSharpness);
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
    texture2d<float, access::sample> backwardFlow [[texture(3)]],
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
    threadgroup float sharedSignedDelta[256];
    threadgroup float sharedFBBad[256];
    threadgroup float sharedFlashPos[256];
    threadgroup float sharedFlashNeg[256];
    threadgroup float sharedMaxMag[256];

    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    uint totalThreads = tgSize.x * tgSize.y;
    uint w = max(1u, u.width);
    uint h = max(1u, u.height);
    uint totalPixels = w * h;

    float rawAcc = 0.0f;
    float warpedAcc = 0.0f;
    float outlierAcc = 0.0f;
    float nonFiniteAcc = 0.0f;
    float signedDeltaAcc = 0.0f;
    float fbBadAcc = 0.0f;
    float flashPosAcc = 0.0f;
    float flashNegAcc = 0.0f;
    float maxMagAcc = 0.0f;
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
        } else {
            float mag = length(rawF);
            maxMagAcc = max(maxMagAcc, mag);
            if (mag > 0.12f) {
                outlierAcc += 1.0f;
            }
        }
        float2 bDest = backwardFlow.sample(linearSampler, clamp(uv + f, float2(0.0f), float2(1.0f))).rg;
        if (!isfinite(bDest.x) || !isfinite(bDest.y)) {
            nonFiniteAcc += 1.0f;
            fbBadAcc += 1.0f;
        } else if (length(f + bDest) > 0.025f) {
            fbBadAcc += 1.0f;
        }
        float y1Warp = currLumaL0.sample(linearSampler, clamp(uv + f, float2(0.0f), float2(1.0f))).r;
        float lumaDiffSigned = y1Raw - y0;
        if (lumaDiffSigned > 0.12f) {
            flashPosAcc += 1.0f;
        } else if (lumaDiffSigned < -0.12f) {
            flashNegAcc += 1.0f;
        }
        signedDeltaAcc += lumaDiffSigned;
        rawAcc += abs(lumaDiffSigned);
        warpedAcc += abs(y0 - y1Warp);
        cnt += 1.0f;
    }

    sharedRaw[tid] = rawAcc;
    sharedWarped[tid] = warpedAcc;
    sharedCount[tid] = cnt;
    sharedOutlier[tid] = outlierAcc;
    sharedNonFinite[tid] = nonFiniteAcc;
    sharedSignedDelta[tid] = signedDeltaAcc;
    sharedFBBad[tid] = fbBadAcc;
    sharedFlashPos[tid] = flashPosAcc;
    sharedFlashNeg[tid] = flashNegAcc;
    sharedMaxMag[tid] = maxMagAcc;
    threadgroup_barrier(mem_flags::mem_threadgroup);

    for (uint stride = totalThreads >> 1; stride > 0; stride >>= 1) {
        if (tid < stride) {
            sharedRaw[tid] += sharedRaw[tid + stride];
            sharedWarped[tid] += sharedWarped[tid + stride];
            sharedCount[tid] += sharedCount[tid + stride];
            sharedOutlier[tid] += sharedOutlier[tid + stride];
            sharedNonFinite[tid] += sharedNonFinite[tid + stride];
            sharedSignedDelta[tid] += sharedSignedDelta[tid + stride];
            sharedFBBad[tid] += sharedFBBad[tid + stride];
            sharedFlashPos[tid] += sharedFlashPos[tid + stride];
            sharedFlashNeg[tid] += sharedFlashNeg[tid + stride];
            sharedMaxMag[tid] = max(sharedMaxMag[tid], sharedMaxMag[tid + stride]);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    if (tid == 0) {
        float denom = max(1.0f, sharedCount[0]);
        outStats[0] = sharedRaw[0] / denom;
        outStats[1] = sharedWarped[0] / denom;
        outStats[2] = sharedOutlier[0] / denom;
        outStats[3] = sharedNonFinite[0];
        outStats[4] = abs(sharedSignedDelta[0]) / denom;
        outStats[5] = sharedFBBad[0] / denom;
        outStats[6] = abs(sharedFlashPos[0] - sharedFlashNeg[0]) / denom;
        outStats[7] = sharedMaxMag[0];
    }
}

kernel void sanitizeLocalFlowReliability(
    texture2d<float, access::sample> prevLumaL3 [[texture(0)]],
    texture2d<float, access::sample> currLumaL3 [[texture(1)]],
    texture2d<float, access::sample> inForwardFlow [[texture(2)]],
    texture2d<float, access::sample> inBackwardFlow [[texture(3)]],
    texture2d<float, access::write> outForwardFlow [[texture(4)]],
    texture2d<float, access::write> outBackwardFlow [[texture(5)]],
    constant PyramidStatsUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) {
        return;
    }
    constexpr sampler linearSampler(address::clamp_to_edge, filter::linear);
    float2 invSize = float2(1.0f / max(1.0f, float(u.width)), 1.0f / max(1.0f, float(u.height)));
    float2 uv = (float2(gid) + 0.5f) * invSize;

    float y0 = prevLumaL3.sample(linearSampler, uv).r;
    float y1Raw = currLumaL3.sample(linearSampler, uv).r;
    float y0L = prevLumaL3.sample(linearSampler, clamp(uv - float2(invSize.x, 0.0f), 0.0f, 1.0f)).r;
    float y0R = prevLumaL3.sample(linearSampler, clamp(uv + float2(invSize.x, 0.0f), 0.0f, 1.0f)).r;
    float y0U = prevLumaL3.sample(linearSampler, clamp(uv - float2(0.0f, invSize.y), 0.0f, 1.0f)).r;
    float y0D = prevLumaL3.sample(linearSampler, clamp(uv + float2(0.0f, invSize.y), 0.0f, 1.0f)).r;
    bool isRidge0 = ((y0L - y0) * (y0R - y0) > 0.003f) || ((y0U - y0) * (y0D - y0) > 0.003f);
    float localGrad0 = abs(y0L - y0R) + abs(y0U - y0D);

    float2 f = inForwardFlow.sample(linearSampler, uv).rg;
    if (!isfinite(f.x) || !isfinite(f.y)) {
        f = float2(0.0f);
    } else {
        float2 uvF = uv + f;
        bool oobF = (uvF.x < 0.0f || uvF.x > 1.0f || uvF.y < 0.0f || uvF.y > 1.0f);
        float2 cF = clamp(uvF, float2(0.0f), float2(1.0f));
        float y1Warp = currLumaL3.sample(linearSampler, cF).r;
        float2 bDest = inBackwardFlow.sample(linearSampler, cF).rg;
        float fbErrF = (isfinite(bDest.x) && isfinite(bDest.y)) ? length(f + bDest) : 1.0f;
        float magF = length(f);
        float warpDiffF = abs(y1Warp - y0);
        float rawDiff = abs(y1Raw - y0);
        float2 fL = inForwardFlow.sample(linearSampler, clamp(uv - float2(invSize.x, 0.0f), 0.0f, 1.0f)).rg;
        float2 fR = inForwardFlow.sample(linearSampler, clamp(uv + float2(invSize.x, 0.0f), 0.0f, 1.0f)).rg;
        float flowSpreadF = (isfinite(fL.x) && isfinite(fR.x)) ? (length(f - fL) + length(f - fR)) : 0.0f;

        bool localFlashF = (rawDiff > 0.14f && warpDiffF > 0.11f);
        bool brokenMotionF = (magF > 0.018f && fbErrF > 0.032f && warpDiffF > 0.070f);
        bool periodicAliasF = (isRidge0 && localGrad0 > 0.16f && magF < 0.04f && fbErrF > 0.022f && flowSpreadF > 0.045f);
        bool extremeOutlierF = (!oobF && magF > 0.14f && fbErrF > 0.020f);
        if (localFlashF || brokenMotionF || extremeOutlierF) {
            f = float2(0.0f);
        } else if (periodicAliasF) {
            float2 fU = inForwardFlow.sample(linearSampler, clamp(uv - float2(0.0f, invSize.y), float2(0.0f), float2(1.0f))).rg;
            float2 fD = inForwardFlow.sample(linearSampler, clamp(uv + float2(0.0f, invSize.y), float2(0.0f), float2(1.0f))).rg;
            float2 nAvg = float2(0.0f);
            float nCnt = 0.0f;
            if (isfinite(fL.x) && isfinite(fL.y) && length(fL) < 0.08f) { nAvg += fL; nCnt += 1.0f; }
            if (isfinite(fR.x) && isfinite(fR.y) && length(fR) < 0.08f) { nAvg += fR; nCnt += 1.0f; }
            if (isfinite(fU.x) && isfinite(fU.y) && length(fU) < 0.08f) { nAvg += fU; nCnt += 1.0f; }
            if (isfinite(fD.x) && isfinite(fD.y) && length(fD) < 0.08f) { nAvg += fD; nCnt += 1.0f; }
            f = (nCnt >= 2.0f) ? (nAvg / nCnt) : float2(0.0f);
        }
    }

    float y1L = currLumaL3.sample(linearSampler, clamp(uv - float2(invSize.x, 0.0f), 0.0f, 1.0f)).r;
    float y1R = currLumaL3.sample(linearSampler, clamp(uv + float2(invSize.x, 0.0f), 0.0f, 1.0f)).r;
    float y1U = currLumaL3.sample(linearSampler, clamp(uv - float2(0.0f, invSize.y), 0.0f, 1.0f)).r;
    float y1D = currLumaL3.sample(linearSampler, clamp(uv + float2(0.0f, invSize.y), 0.0f, 1.0f)).r;
    bool isRidge1 = ((y1L - y1Raw) * (y1R - y1Raw) > 0.003f) || ((y1U - y1Raw) * (y1D - y1Raw) > 0.003f);
    float localGrad1 = abs(y1L - y1R) + abs(y1U - y1D);

    float2 b = inBackwardFlow.sample(linearSampler, uv).rg;
    if (!isfinite(b.x) || !isfinite(b.y)) {
        b = float2(0.0f);
    } else {
        float2 uvB = uv + b;
        bool oobB = (uvB.x < 0.0f || uvB.x > 1.0f || uvB.y < 0.0f || uvB.y > 1.0f);
        float2 cB = clamp(uvB, float2(0.0f), float2(1.0f));
        float y0Warp = prevLumaL3.sample(linearSampler, cB).r;
        float2 fSrc = inForwardFlow.sample(linearSampler, cB).rg;
        float fbErrB = (isfinite(fSrc.x) && isfinite(fSrc.y)) ? length(b + fSrc) : 1.0f;
        float magB = length(b);
        float warpDiffB = abs(y0Warp - y1Raw);
        float rawDiff = abs(y0 - y1Raw);
        float2 bL = inBackwardFlow.sample(linearSampler, clamp(uv - float2(invSize.x, 0.0f), 0.0f, 1.0f)).rg;
        float2 bR = inBackwardFlow.sample(linearSampler, clamp(uv + float2(invSize.x, 0.0f), 0.0f, 1.0f)).rg;
        float flowSpreadB = (isfinite(bL.x) && isfinite(bR.x)) ? (length(b - bL) + length(b - bR)) : 0.0f;

        bool localFlashB = (rawDiff > 0.14f && warpDiffB > 0.11f);
        bool brokenMotionB = (magB > 0.018f && fbErrB > 0.032f && warpDiffB > 0.070f);
        bool periodicAliasB = (isRidge1 && localGrad1 > 0.16f && magB < 0.04f && fbErrB > 0.022f && flowSpreadB > 0.045f);
        bool extremeOutlierB = (!oobB && magB > 0.14f && fbErrB > 0.020f);
        if (localFlashB || brokenMotionB || extremeOutlierB) {
            b = float2(0.0f);
        } else if (periodicAliasB) {
            float2 bU = inBackwardFlow.sample(linearSampler, clamp(uv - float2(0.0f, invSize.y), float2(0.0f), float2(1.0f))).rg;
            float2 bD = inBackwardFlow.sample(linearSampler, clamp(uv + float2(0.0f, invSize.y), float2(0.0f), float2(1.0f))).rg;
            float2 nAvg = float2(0.0f);
            float nCnt = 0.0f;
            if (isfinite(bL.x) && isfinite(bL.y) && length(bL) < 0.08f) { nAvg += bL; nCnt += 1.0f; }
            if (isfinite(bR.x) && isfinite(bR.y) && length(bR) < 0.08f) { nAvg += bR; nCnt += 1.0f; }
            if (isfinite(bU.x) && isfinite(bU.y) && length(bU) < 0.08f) { nAvg += bU; nCnt += 1.0f; }
            if (isfinite(bD.x) && isfinite(bD.y) && length(bD) < 0.08f) { nAvg += bD; nCnt += 1.0f; }
            b = (nCnt >= 2.0f) ? (nAvg / nCnt) : float2(0.0f);
        }
    }

    outForwardFlow.write(float4(f.x, f.y, 0.0f, 1.0f), gid);
    outBackwardFlow.write(float4(b.x, b.y, 0.0f, 1.0f), gid);
}
