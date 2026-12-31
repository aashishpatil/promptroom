#include <metal_stdlib>
#include <CoreImage/CoreImage.h>
using namespace metal;

namespace {

inline float3 rgbToHsl(float3 c) {
    float maxC = max(c.r, max(c.g, c.b));
    float minC = min(c.r, min(c.g, c.b));
    float l = 0.5 * (maxC + minC);
    float d = maxC - minC;
    if (d < 1e-5) {
        return float3(0.0, 0.0, l);
    }
    float s = (l > 0.5) ? (d / max(2.0 - maxC - minC, 1e-5)) : (d / max(maxC + minC, 1e-5));
    float h;
    if (maxC == c.r) {
        h = (c.g - c.b) / d + (c.g < c.b ? 6.0 : 0.0);
    } else if (maxC == c.g) {
        h = (c.b - c.r) / d + 2.0;
    } else {
        h = (c.r - c.g) / d + 4.0;
    }
    h /= 6.0;
    return float3(fract(h), clamp(s, 0.0, 1.0), clamp(l, 0.0, 1.0));
}

inline float hue2rgb(float p, float q, float t) {
    t = fract(t);
    if (t < 1.0 / 6.0) return p + (q - p) * 6.0 * t;
    if (t < 0.5) return q;
    if (t < 2.0 / 3.0) return p + (q - p) * (2.0 / 3.0 - t) * 6.0;
    return p;
}

inline float3 hslToRgb(float3 hsl) {
    float h = fract(hsl.x);
    float s = clamp(hsl.y, 0.0, 1.0);
    float l = clamp(hsl.z, 0.0, 1.0);
    if (s < 1e-5) {
        return float3(l);
    }
    float q = (l < 0.5) ? (l * (1.0 + s)) : (l + s - l * s);
    float p = 2.0 * l - q;
    return float3(
        hue2rgb(p, q, h + 1.0 / 3.0),
        hue2rgb(p, q, h),
        hue2rgb(p, q, h - 1.0 / 3.0)
    );
}

inline float3 softLight(float3 base, float3 blend) {
    float3 low = 2.0 * base * blend + base * base * (1.0 - 2.0 * blend);
    float3 high = sqrt(max(base, float3(0.0))) * (2.0 * blend - 1.0) + 2.0 * base * (1.0 - blend);
    return select(low, high, blend > 0.5);
}

inline float hash21(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

inline float valueNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

} // namespace

extern "C" {

// 1. Per-Color Selective HSL Mixer (smooth per-band angular falloff)
float4 hslAdjust(
    coreimage::sample_t s,
    float targetHueDeg,
    float bandHalfWidthDeg,
    float hueShiftDeg,
    float satDelta,
    float lumDelta
) {
    float a = max(s.a, 1e-5);
    float3 rgb = clamp(s.rgb / a, 0.0, 1.0);
    float3 hsl = rgbToHsl(rgb);

    float hDeg = hsl.x * 360.0;
    float dHue = abs(hDeg - targetHueDeg);
    dHue = min(dHue, 360.0 - dHue);

    float hueWeight = smoothstep(bandHalfWidthDeg, 0.0, dHue);
    float satGate = smoothstep(0.04, 0.16, hsl.y);
    float lumaGate = smoothstep(0.03, 0.10, hsl.z) * (1.0 - smoothstep(0.92, 0.99, hsl.z));
    float w = hueWeight * satGate * lumaGate;

    if (w > 1e-4) {
        hsl.x = fract((hDeg + hueShiftDeg * w) / 360.0);
        if (satDelta >= 0.0) {
            hsl.y = clamp(hsl.y + (1.0 - hsl.y) * satDelta * 0.75 * w, 0.0, 1.0);
        } else {
            hsl.y = clamp(hsl.y * (1.0 + satDelta * w), 0.0, 1.0);
        }
        float midBell = 1.0 - abs(2.0 * hsl.z - 1.0);
        hsl.z = clamp(hsl.z + lumDelta * 0.36 * w * (0.25 + 0.75 * midBell), 0.0, 1.0);
        rgb = hslToRgb(hsl);
    }

    return float4(rgb * s.a, s.a);
}

// 2. 3-Way Split Toning (Shadow Hue/Sat + Highlight Hue/Sat + Balance)
float4 splitTone(
    coreimage::sample_t s,
    float shadowHueDeg,
    float shadowSat,
    float highlightHueDeg,
    float highlightSat,
    float balance
) {
    float a = max(s.a, 1e-5);
    float3 rgb = clamp(s.rgb / a, 0.0, 1.0);
    float luma = dot(rgb, float3(0.2126, 0.7152, 0.0722));

    float pivot = clamp(0.5 - balance * 0.25, 0.18, 0.82);
    float wShadow = pow(clamp((pivot - luma) / max(pivot, 0.05), 0.0, 1.0), 1.35);
    float wHigh = pow(clamp((luma - pivot) / max(1.0 - pivot, 0.05), 0.0, 1.0), 1.35);

    // Protect pure blacks & clipped whites slightly for clean cinema rolloff
    wShadow *= smoothstep(0.0, 0.06, luma + 0.02);
    wHigh *= (1.0 - smoothstep(0.94, 1.0, luma));

    float3 shadowTint = hslToRgb(float3(shadowHueDeg / 360.0, 0.85, 0.50));
    float3 highTint = hslToRgb(float3(highlightHueDeg / 360.0, 0.85, 0.50));

    float3 outRgb = rgb;
    if (shadowSat > 1e-4) {
        float3 blended = softLight(outRgb, shadowTint);
        outRgb = mix(outRgb, blended, clamp(wShadow * shadowSat * 0.85, 0.0, 0.85));
    }
    if (highlightSat > 1e-4) {
        float3 blended = softLight(outRgb, highTint);
        outRgb = mix(outRgb, blended, clamp(wHigh * highlightSat * 0.85, 0.0, 0.85));
    }

    return float4(clamp(outRgb, 0.0, 1.0) * s.a, s.a);
}

// 3. Organic Luminance-Weighted 35mm Film Grain
float4 filmGrain(
    coreimage::sample_t s,
    float amount,
    float grainSize,
    coreimage::destination dest
) {
    float a = max(s.a, 1e-5);
    float3 rgb = clamp(s.rgb / a, 0.0, 1.0);
    float luma = dot(rgb, float3(0.2126, 0.7152, 0.0722));

    float2 p = dest.coord() / max(grainSize, 0.5);
    float n1 = valueNoise(p) - 0.5;
    float n2 = valueNoise(p * 2.13 + float2(17.3, 41.7)) - 0.5;
    float mono = n1 * 0.65 + n2 * 0.35;

    // Subtle film dye-cloud chroma micro-variation
    float nr = (valueNoise(p * 1.37 + float2(5.1, 13.7)) - 0.5) * 0.22;
    float ng = (valueNoise(p * 1.37 + float2(29.4, 7.9)) - 0.5) * 0.16;
    float nb = (valueNoise(p * 1.37 + float2(11.8, 53.2)) - 0.5) * 0.24;

    // Midtone-peaked silver-halide envelope
    float env = 0.25 + 0.75 * (4.0 * luma * (1.0 - luma));
    float3 grain = (float3(mono) + float3(nr, ng, nb)) * (amount * 0.28 * env);

    float3 outRgb = clamp(rgb + grain, 0.0, 1.0);
    return float4(outRgb * s.a, s.a);
}

// 4. Specular Highlight Red-Halation Mask (for tungsten-style FilmGrain halation)
float4 halationExtract(coreimage::sample_t s, float threshold) {
    float a = max(s.a, 1e-5);
    float3 rgb = clamp(s.rgb / a, 0.0, 1.0);
    float luma = dot(rgb, float3(0.2126, 0.7152, 0.0722));
    float w = smoothstep(threshold, 1.0, luma);
    // Authentic red-orange anti-halation layer bleed
    float3 halo = float3(1.0, 0.28, 0.08) * w * w;
    return float4(halo * s.a, s.a);
}

// 5. Atmospheric Dehaze (Dark-Channel Prior) + Midtone Clarity
float4 dehazeClarity(
    coreimage::sample_t s,
    coreimage::sample_t darkBlur,
    coreimage::sample_t localBlur,
    float amount,
    float clarity
) {
    float a = max(s.a, 1e-5);
    float3 rgb = clamp(s.rgb / a, 0.0, 1.0);
    float3 db = clamp(darkBlur.rgb / max(darkBlur.a, 1e-5), 0.0, 1.0);
    float3 lb = clamp(localBlur.rgb / max(localBlur.a, 1e-5), 0.0, 1.0);

    float3 outRgb = rgb;
    float darkChan = min(db.r, min(db.g, db.b));

    if (amount > 1e-4) {
        float t = clamp(1.0 - amount * 0.65 * darkChan, 0.30, 1.0);
        float3 airlight = float3(0.95, 0.96, 0.98);
        float3 dehazed = clamp((outRgb - airlight * (1.0 - t)) / t, 0.0, 1.0);
        outRgb = mix(outRgb, dehazed, clamp(amount * 1.1, 0.0, 1.0));
    } else if (amount < -1e-4) {
        float mist = clamp(-amount * 0.55 * (0.30 + 0.70 * darkChan), 0.0, 0.75);
        outRgb = mix(outRgb, float3(0.92, 0.94, 0.97), mist);
    }

    if (abs(clarity) > 1e-4) {
        float luma = dot(outRgb, float3(0.2126, 0.7152, 0.0722));
        float midBell = 4.0 * luma * (1.0 - luma);
        float3 detail = outRgb - lb;
        outRgb = clamp(outRgb + detail * (clarity * 0.75 * midBell), 0.0, 1.0);
    }

    return float4(outRgb * s.a, s.a);
}

// 6. Pure-GPU Luminance Range Mask (mode >= 0.5 -> highlights, mode < 0.5 -> shadows)
float4 lumaRangeMask(coreimage::sample_t s, float isHighlights) {
    float a = max(s.a, 1e-5);
    float3 rgb = clamp(s.rgb / a, 0.0, 1.0);
    float luma = dot(rgb, float3(0.2126, 0.7152, 0.0722));
    float m = (isHighlights >= 0.5)
        ? smoothstep(0.48, 0.88, luma)
        : (1.0 - smoothstep(0.12, 0.52, luma));
    return float4(m, m, m, 1.0);
}

// 7. Pure-GPU Color Range Mask (selects a specific hue band without ML)
float4 colorRangeMask(
    coreimage::sample_t s,
    float targetHueDeg,
    float bandHalfWidthDeg,
    float minSat
) {
    float a = max(s.a, 1e-5);
    float3 rgb = clamp(s.rgb / a, 0.0, 1.0);
    float3 hsl = rgbToHsl(rgb);

    float hDeg = hsl.x * 360.0;
    float dHue = abs(hDeg - targetHueDeg);
    dHue = min(dHue, 360.0 - dHue);

    float hueW = smoothstep(bandHalfWidthDeg, bandHalfWidthDeg * 0.30, dHue);
    float satW = smoothstep(minSat, minSat + 0.14, hsl.y);
    float lumW = smoothstep(0.05, 0.14, hsl.z) * (1.0 - smoothstep(0.92, 0.99, hsl.z));
    float m = clamp(hueW * satW * lumW, 0.0, 1.0);
    return float4(m, m, m, 1.0);
}

// 8. Tilt-Shift Optical Focal-Plane Mask (0 = sharp focal band, 1 = defocused foreground/background)
float4 tiltShiftMask(
    float extentX,
    float extentY,
    float extentW,
    float extentH,
    float focusY,
    float bandWidth,
    float angleRad,
    coreimage::destination dest
) {
    float2 uv = (dest.coord() - float2(extentX, extentY)) / max(float2(extentW, extentH), float2(1.0));
    float2 p = uv - float2(0.5, focusY);
    // Perpendicular distance from tilted focal line passing through (0.5, focusY)
    float dist = abs(-sin(angleRad) * p.x + cos(angleRad) * p.y);
    float halfBand = max(bandWidth * 0.5, 0.02);
    float feather = max(bandWidth * 0.95, 0.14);
    float m = smoothstep(halfBand, halfBand + feather, dist);
    return float4(m, m, m, 1.0);
}

// 9. 3D Directional Sunbeam / Key Light with Volumetric Shafts & Micro-Relief Sculpting
float4 directionalLight(
    coreimage::sample_t s,
    coreimage::sample_t sRight,
    coreimage::sample_t sUp,
    float extentX,
    float extentY,
    float extentW,
    float extentH,
    float lightX,
    float lightY,
    float intensity,
    float warmth,
    float spread,
    float relief,
    coreimage::destination dest
) {
    float a = max(s.a, 1e-5);
    float3 rgb = clamp(s.rgb / a, 0.0, 1.0);
    float3 rgbR = clamp(sRight.rgb / max(sRight.a, 1e-5), 0.0, 1.0);
    float3 rgbU = clamp(sUp.rgb / max(sUp.a, 1e-5), 0.0, 1.0);

    float2 uv = (dest.coord() - float2(extentX, extentY)) / max(float2(extentW, extentH), float2(1.0));
    float aspect = max(extentW / max(extentH, 1.0), 0.25);

    // Aim directional beam axis from virtual sun position diagonally into the scene
    float2 lightPos = float2(lightX, lightY);
    float2 sceneTarget = float2(0.52, 0.42);
    float2 toCenter = float2((sceneTarget.x - lightPos.x) * aspect, sceneTarget.y - lightPos.y);
    float toCenterLen = length(toCenter);
    float2 beamDir = (toCenterLen > 0.02) ? (toCenter / toCenterLen) : float2(0.7071, -0.7071);

    // Anchor ray origin slightly off-frame behind lightPos so shafts sweep cleanly across the image
    float2 rayOrigin = lightPos - float2(beamDir.x / aspect, beamDir.y) * 0.16;
    float2 d = float2((uv.x - rayOrigin.x) * aspect, uv.y - rayOrigin.y);
    float dist = max(length(d), 1e-4);
    float2 rayDir = d / dist;

    // 1. Directional cone mask (spread controls beam angular width — NOT a flat full-frame wash)
    float cosAng = clamp(dot(rayDir, beamDir), -1.0, 1.0);
    float angleOff = acos(cosAng);
    float coneHalf = clamp(0.15 + spread * 0.36, 0.17, 0.72);
    float coneMask = exp(-pow(angleOff / coneHalf, 2.2));

    // Smooth forward falloff along the diagonal beam axis
    float along = max(dot(d, beamDir), 0.0);
    float lengthFalloff = exp(-along * 0.58) * smoothstep(0.0, 0.06, along);

    // 2. Multi-frequency organic volumetric sunbeam shafts (crepuscular rays)
    float theta = atan2(d.y, d.x);
    float r1 = 0.5 + 0.5 * sin(theta * 15.0 + 0.6);
    float r2 = 0.5 + 0.5 * sin(theta * 27.0 - 1.8);
    float r3 = 0.5 + 0.5 * sin(theta * 9.0 + 2.3);
    float rayMix = 0.46 * r1 + 0.34 * r2 + 0.20 * r3;
    float shafts = pow(clamp(rayMix, 0.0, 1.0), 1.75);

    float directBeam = coneMask * lengthFalloff * (0.40 + 0.60 * shafts);
    float crispShafts = pow(clamp(rayMix, 0.0, 1.0), 2.35);
    float volumetricRays = pow(coneMask, 1.35) * exp(-along * 0.62) * (0.06 + 0.94 * crispShafts);
    float cornerBloom = exp(-(dist * dist) * 14.0) * smoothstep(0.0, 0.03, dist);

    // 3. Pseudo-3D surface normal from screen-space luminance gradient for crisp directional relief
    float lC = dot(rgb, float3(0.2126, 0.7152, 0.0722));
    float lR = dot(rgbR, float3(0.2126, 0.7152, 0.0722));
    float lU = dot(rgbU, float3(0.2126, 0.7152, 0.0722));
    float3 surfNormal = normalize(float3((lC - lR) * 7.0, (lC - lU) * 7.0, 1.0));
    float3 lightDir3D = normalize(float3(-rayDir.x, -rayDir.y, 0.52));
    float ndotl = clamp(dot(surfNormal, lightDir3D), 0.0, 1.0);
    float reliefBoost = (ndotl - 0.52) * relief * 0.90;

    // Golden-hour sunlight vs crisp cool studio/moonlight color
    float3 warmCol = float3(1.0, 0.78, 0.42);
    float3 coolCol = float3(0.56, 0.80, 1.0);
    float3 neutralCol = float3(1.0, 0.99, 0.96);
    float3 lightTint = (warmth >= 0.0)
        ? mix(neutralCol, warmCol, clamp(warmth, 0.0, 1.0))
        : mix(neutralCol, coolCol, clamp(-warmth, 0.0, 1.0));

    // 4. Photographic multiplicative illumination (preserves deep blacks — zero frosted-glass washout!)
    float exposureBoost = max(intensity * directBeam * (1.35 + reliefBoost), 0.0);
    float3 directLit = rgb * (float3(1.0) + lightTint * exposureBoost);
    // Soft filmic shoulder roll-off so highlights glow golden instead of harsh clipping
    directLit = directLit / (float3(1.0) + max(directLit - float3(0.86), float3(0.0)) * 0.65);

    // 5. Crisp volumetric sunbeam shafts + localized corner source glow (zero full-frame washout!)
    float hazeAmt = intensity * (volumetricRays * 0.44 + cornerBloom * 0.26);
    float3 lit = directLit + (1.0 - directLit * 0.82) * lightTint * hazeAmt;

    // 6. Natural contrast falloff outside the beam cone so sun-vs-shade reads clearly
    float outsideCone = clamp(1.0 - coneMask * 1.15, 0.0, 1.0);
    float shadowDarken = 1.0 - outsideCone * intensity * 0.36;
    float3 outRgb = clamp(lit * shadowDarken, 0.0, 1.0);

    return float4(outRgb * s.a, s.a);
}

// 10. Nano Banana 3 Depth Map Normalizer (Outputs normalized 0.0 = near ... 1.0 = far)
// Automatically handles both clean grayscale depth maps (white = near, black = far)
// and NB3's 7-segment chromatic metric depth colormap (black 0m -> R -> Y -> G -> C -> B -> M -> white).
float4 depthDecodeNormalized(coreimage::sample_t s, float whiteIsNear) {
    float3 rgb = clamp(s.rgb, 0.0, 1.0);
    float maxC = max(rgb.r, max(rgb.g, rgb.b));
    float minC = min(rgb.r, min(rgb.g, rgb.b));
    float chroma = maxC - minC;

    float z = 0.5;
    if (chroma < 0.08) {
        // Grayscale depth map
        float gray = dot(rgb, float3(0.299, 0.587, 0.114));
        z = (whiteIsNear >= 0.5) ? (1.0 - gray) : gray;
    } else {
        // Project RGB onto the 7-segment cube path:
        // 0: (0,0,0)->(1,0,0)  1: (1,0,0)->(1,1,0)  2: (1,1,0)->(0,1,0)
        // 3: (0,1,0)->(0,1,1)  4: (0,1,1)->(0,0,1)  5: (0,0,1)->(1,0,1)  6: (1,0,1)->(1,1,1)
        float3 pts[8] = {
            float3(0.0, 0.0, 0.0),
            float3(1.0, 0.0, 0.0),
            float3(1.0, 1.0, 0.0),
            float3(0.0, 1.0, 0.0),
            float3(0.0, 1.0, 1.0),
            float3(0.0, 0.0, 1.0),
            float3(1.0, 0.0, 1.0),
            float3(1.0, 1.0, 1.0)
        };
        float bestDist2 = 1e9;
        float bestT = 0.0;
        for (int i = 0; i < 7; ++i) {
            float3 a = pts[i];
            float3 b = pts[i + 1];
            float3 ab = b - a;
            float t = clamp(dot(rgb - a, ab), 0.0, 1.0);
            float3 proj = a + ab * t;
            float3 diff = rgb - proj;
            float d2 = dot(diff, diff);
            if (d2 < bestDist2) {
                bestDist2 = d2;
                bestT = (float(i) + t) / 7.0;
            }
        }
        z = clamp(bestT, 0.0, 1.0);
    }

    z = clamp(z, 0.0, 1.0);
    return float4(z, z, z, 1.0);
}

// 11. Parametric Depth Layer Band Mask (0.0 = near ... 1.0 = far)
float4 depthRangeMask(
    coreimage::sample_t d,
    float minDepth,
    float maxDepth,
    float feather,
    float invert
) {
    float z = clamp(d.r, 0.0, 1.0);
    float f = max(feather, 0.012);
    float lo = (minDepth <= 0.005) ? 1.0 : smoothstep(minDepth - f, minDepth + f, z);
    float hi = (maxDepth >= 0.995) ? 1.0 : (1.0 - smoothstep(maxDepth - f, maxDepth + f, z));
    float m = clamp(lo * hi, 0.0, 1.0);
    if (invert >= 0.5) {
        m = 1.0 - m;
    }
    return float4(m, m, m, 1.0);
}

// 12. Darkroom Depth Heatmap Preview (warm amber/gold near -> teal mid -> deep cobalt/indigo far)
float4 depthHeatmapPreview(coreimage::sample_t d) {
    float z = clamp(d.r, 0.0, 1.0);
    float3 c0 = float3(0.98, 0.80, 0.28); // Near: warm gold
    float3 c1 = float3(0.91, 0.36, 0.22); // Close-mid: vermilion-coral
    float3 c2 = float3(0.20, 0.72, 0.62); // Mid: studio teal
    float3 c3 = float3(0.22, 0.42, 0.84); // Far: cobalt
    float3 c4 = float3(0.08, 0.09, 0.20); // Horizon/sky: deep indigo
    float3 col;
    if (z < 0.25) {
        col = mix(c0, c1, z / 0.25);
    } else if (z < 0.52) {
        col = mix(c1, c2, (z - 0.25) / 0.27);
    } else if (z < 0.78) {
        col = mix(c2, c3, (z - 0.52) / 0.26);
    } else {
        col = mix(c3, c4, (z - 0.78) / 0.22);
    }
    return float4(col, 1.0);
}

// 13. Optical Circle-of-Confusion Mask from Normalized Depth (for DepthBokeh)
float4 depthCoCMask(
    coreimage::sample_t d,
    float focusDepth,
    float aperture,
    float focusBand
) {
    float z = clamp(d.r, 0.0, 1.0);
    // Map normalized depth into physical-like inverse distance so near/far falloff feels optical
    float zMeters = 0.4 + z * z * 16.0;
    float fMeters = 0.4 + focusDepth * focusDepth * 16.0;
    float invDiff = abs(1.0 / zMeters - 1.0 / fMeters);
    float linearDiff = abs(z - focusDepth);
    float combined = max(linearDiff * 0.85, invDiff * 0.55);
    float coc = smoothstep(focusBand * 0.5, focusBand * 0.5 + max(0.08, 0.55 / max(aperture, 0.2)), combined);
    return float4(coc, coc, coc, 1.0);
}

// 14. Nano Banana 3 Palette Object Segmentation Extractor
// Isolates a specific palette RGB color from a flat NB3 segmentation PNG while rejecting black background.
float4 objectColorExtract(
    coreimage::sample_t s,
    float targetR,
    float targetG,
    float targetB,
    float tolerance
) {
    float3 rgb = clamp(s.rgb, 0.0, 1.0);
    float maxC = max(rgb.r, max(rgb.g, rgb.b));
    if (maxC < 0.16) {
        return float4(0.0, 0.0, 0.0, 1.0);
    }
    float3 target = float3(targetR, targetG, targetB);
    float dist = length(rgb - target);
    float tol = max(tolerance, 0.12);
    float m = 1.0 - smoothstep(tol * 0.52, tol, dist);
    return float4(m, m, m, 1.0);
}

// 15. Nano Banana 3 Single-Object White-on-Black Mask Extractor
float4 objectWhiteMaskExtract(coreimage::sample_t s) {
    float3 rgb = clamp(s.rgb, 0.0, 1.0);
    float luma = dot(rgb, float3(0.299, 0.587, 0.114));
    float m = smoothstep(0.28, 0.72, luma);
    return float4(m, m, m, 1.0);
}

} // extern "C"
