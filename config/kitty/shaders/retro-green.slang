#language slang 2026
// Green phosphor CRT, modelled on cool-retro-term's default look.
// Curvature + inset rounded screen + bezel, phosphor glow (bloom),
// monochrome green remap, scanlines, animated static noise, flicker, vignette.
// Needs background_opacity 1 (moves pixels around).
// All static consts below can be overridden from the .pipeline file with `var`.

import kitty_custom_shader_types;

static const float CURVATURE = 0.30f;      // screen bulge
static const float MARGIN = 0.012f;        // inset of the glass inside the bezel (UV)
static const float CORNER_RADIUS = 40.0f;  // px
static const float3 PHOSPHOR = float3(0.045f, 0.80f, 0.20f);   // linear RGB, ~sRGB #3ce77a
static const float3 SCREEN_BG = float3(0.0015f, 0.005f, 0.003f); // unlit glass
static const float3 BEZEL = float3(0.005f, 0.008f, 0.006f);     // frame around the glass
static const float SATURATION = 0.0f;      // 0 = pure monochrome green, 1 = keep original colors
static const float GLOW_RADIUS = 7.0f;     // px
static const float GLOW_STRENGTH = 0.45f;
static const float AMBIENT = 0.012f;       // faint glow in the middle of the glass
static const float SCANLINES = 0.22f;      // darkness between scanlines
static const float SCAN_PERIOD = 3.0f;     // px per scanline
static const float NOISE = 0.05f;          // static
static const float FLICKER = 0.025f;
static const float VIGNETTE = 0.45f;
static const float CONTRAST = 1.0f;        // pivot 0.5
static const float BRIGHTNESS = 1.0f;
static const float LEVEL_MIX = 0.0f;       // 0 = brightest channel, 1 = luminance (separates colored bg from gray text)

float2
warp(float2 uv) {
    float2 c = uv - 0.5f;
    float2 dc = c * c;
    c.x *= 1.0f + dc.y * (0.3f * CURVATURE);
    c.y *= 1.0f + dc.x * (0.4f * CURVATURE);
    return c * (1.0f + 2.0f * MARGIN) + 0.5f; // inset the content inside the bezel
}

public float2
pointer_map(float2 pos, KittyCustomShaderData d) {
    return warp(pos);
}

float
hash(float2 p) {
    return frac(sin(dot(p, float2(12.9898f, 78.233f))) * 43758.5453f);
}

float
level(float3 c) {
    // Rec.709 luma; equals max() for grays, so white text stays full brightness
    return lerp(max(c.r, max(c.g, c.b)), dot(c, float3(0.2126f, 0.7152f, 0.0722f)), LEVEL_MIX);
}

// signed distance (px) to the rounded glass edge, negative inside
float
glass_sdf(float2 uv, float2 size) {
    float2 p = abs((uv - 0.5f) * size) - (size * 0.5f - CORNER_RADIUS);
    return length(max(p, float2(0.0f))) + min(max(p.x, p.y), 0.0f) - CORNER_RADIUS;
}

public float4
fragment_main(float4 color, KittyTextures t, KittyCustomShaderData d) {
    float2 size = float2(d.viewport_size_pixels);
    float2 uv = warp(t.pos);
    float edge = glass_sdf(uv, size);

    // scanline phase (cycles) + its rate in cycles/px; derivative taken before the divergent return.
    // Fade lines out between 0.4 and 0.5 cycles/px (period 2.5 -> 2 px) to kill moire where the warp squeezes them.
    float scan_ph = uv.y * size.y / SCAN_PERIOD;
    float scan_aa = 1.0f - smoothstep(0.4f, 0.5f, fwidth(scan_ph));

    // bezel: dark frame, lit slightly by the glass near its edge
    float3 bezel = BEZEL + PHOSPHOR * 0.03f * exp(-max(edge, 0.0f) / 25.0f);
    if (edge > 2.0f)
        return float4(bezel, 1);

    float3 src = t.backbuffer.Sample(uv).rgb;
    float v = level(src);

    // phosphor glow: golden-angle spiral of samples
    float2 px = 1.0f / size;
    float glow = 0.0f, wsum = 0.0f;
    [ForceUnroll]
    for (int i = 0; i < 24; i++) {
        float r = sqrt((float(i) + 0.5f) / 24.0f);
        float a = float(i) * 2.39996323f;
        float w = 1.0f - r * 0.8f;
        glow += level(t.backbuffer.Sample(uv + float2(cos(a), sin(a)) * r * GLOW_RADIUS * px).rgb) * w;
        wsum += w;
    }
    glow /= wsum;

    float3 mono = PHOSPHOR * v;
    float3 col = SCREEN_BG + lerp(mono, src, SATURATION) + PHOSPHOR * glow * GLOW_STRENGTH;

    float2 cc = uv - 0.5f;
    col += PHOSPHOR * AMBIENT * saturate(1.0f - dot(cc, cc) * 3.0f);

    // scanlines (in content space, so they follow the curvature)
    // fade toward the sine's mean (0.5), not 0, so brightness doesn't shift where lines vanish
    float sl = lerp(0.5f, 0.5f + 0.5f * sin(scan_ph * 6.2831853f), scan_aa);
    col *= 1.0f - SCANLINES * sl;

    // animated static + flicker
    float tm = d.wrapped_time(1000u);
    float n = hash(floor(t.pos * size) + frac(tm * 7.13f) * 311.0f);
    col += PHOSPHOR * (n - 0.35f) * NOISE * 0.25f;
    col *= 1.0f - FLICKER * (0.5f + 0.5f * sin(tm * 37.0f) * sin(tm * 11.3f));

    // vignette
    col *= 1.0f - VIGNETTE * pow(saturate(length(cc) * 1.35f), 3.0f);

    col = (col - 0.5f) * CONTRAST + 0.5f;
    col *= BRIGHTNESS;

    col = max(col, float3(0.0f));
    return float4(lerp(col, bezel, smoothstep(-2.0f, 2.0f, edge)), 1);
}
