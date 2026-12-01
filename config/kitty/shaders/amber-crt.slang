// Amber phosphor CRT: barrel warp, rounded glass + bezel, glow, scanlines, noise, flicker, vignette.
// Tunables are `static const` so a pipeline `var` line can override them (see kitty-configurator).
import kitty_custom_shader_types;

static const float CURVATURE = 0.6f;       // barrel distortion
static const float MARGIN = 0.012f;        // black border inset, fraction of screen
static const float CORNER_RADIUS = 40.0f;  // screen corner radius, pixels
static const float SATURATION = 0.0f;      // 0 = pure amber mono, 1 = keep terminal colors
static const float GLOW_RADIUS = 6.0f;     // pixels
static const float GLOW_STRENGTH = 0.45f;
static const float AMBIENT = 0.012f;       // unlit phosphor glow (linear)
static const float SCANLINES = 0.35f;
static const float SCAN_PERIOD = 3.0f;     // pixels per scanline
static const float NOISE = 0.06f;
static const float FLICKER = 0.025f;
static const float VIGNETTE = 0.7f;
static const float CONTRAST = 1.0f;        // pivot 0.5
static const float BRIGHTNESS = 1.0f;
static const float3 TINT = float3(1.0f, 0.43f, 0.0f);  // linear RGB, about sRGB #FFB000
static const float3 BEZEL = float3(0.008f, 0.005f, 0.002f);  // frame around the glass

#define TAU 6.2831853f  // not a static const: the configurator would expose it as a slider

float2 warp(float2 uv) {
    float2 p = uv * 2.0f - 1.0f;
    p *= 1.0f + CURVATURE * 0.1f * (p.yx * p.yx);
    p /= 1.0f - 2.0f * MARGIN;
    return p * 0.5f + 0.5f;
}

// Keeps mouse selection aligned with the warped content.
public float2 pointer_map(float2 pos, KittyCustomShaderData d) {
    return warp(pos);
}

float hash(float2 p) {
    return frac(sin(dot(p, float2(12.9898f, 78.233f))) * 43758.5453f);
}

public float4
fragment_main(float4 color, KittyTextures t, KittyCustomShaderData d) {
    float2 size = float2(d.viewport_size_pixels);
    float2 uv = t.pos;
    float2 w = warp(uv);

    // Signed distance (px) to the rounded glass edge in warped space, negative inside.
    float2 q = abs((w - 0.5f) * size) - (0.5f * size - CORNER_RADIUS);
    float edge = length(max(q, 0.0f)) + min(max(q.x, q.y), 0.0f) - CORNER_RADIUS;

    // Scanline phase (cycles). Fade lines out between 0.4 and 0.5 cycles/px to kill moire
    // where the warp squeezes them. fwidth is taken before the divergent return.
    float scan_ph = w.y * size.y / SCAN_PERIOD;
    float scan_aa = 1.0f - smoothstep(0.4f, 0.5f, fwidth(scan_ph));

    // Bezel: dark frame, lit slightly by the glass near its edge.
    float3 bezel = BEZEL + TINT * 0.03f * exp(-max(edge, 0.0f) / 25.0f);
    if (edge > 2.0f) return float4(bezel, 1.0f);

    float3 col = t.backbuffer.Sample(w).rgb;

    // Glow: golden-angle spiral of 24 taps, weight falls off with radius.
    float2 px = 1.0f / size;
    float3 glow = float3(0.0f);
    float wsum = 0.0f;
    [ForceUnroll]
    for (int i = 0; i < 24; i++) {
        float r = sqrt((float(i) + 0.5f) / 24.0f);
        float a = float(i) * 2.39996323f;
        float wt = 1.0f - r * 0.8f;
        glow += t.backbuffer.Sample(w + float2(cos(a), sin(a)) * r * GLOW_RADIUS * px).rgb * wt;
        wsum += wt;
    }
    col += glow * (GLOW_STRENGTH / wsum);

    // Amber phosphor.
    float lum = dot(col, float3(0.2126f, 0.7152f, 0.0722f));
    col = lerp(lum * TINT, col, SATURATION);

    // Unlit glow, strongest in the centre of the glass.
    float2 cc = uv - 0.5f;
    col += TINT * AMBIENT * saturate(1.0f - dot(cc, cc) * 3.0f);

    // Scanlines follow the curvature. Fade toward the mean (0.5), not 0, so brightness
    // does not shift where the lines vanish.
    float sl = lerp(0.5f, 0.5f + 0.5f * cos(TAU * scan_ph), scan_aa);
    col *= 1.0f - SCANLINES * sl;

    // One-pixel noise cells, re-rolled over time.
    float tm = d.wrapped_time(1000u);
    col *= 1.0f + (hash(floor(uv * size) + frac(tm * 7.13f) * 311.0f) - 0.5f) * NOISE * 2.0f;

    // Mains flicker plus a slow rolling brightness bar (seamless over 5 s).
    float tt = d.wrapped_time(5u);
    col *= 1.0f + FLICKER * (0.5f * sin(TAU * tt * 11.0f) + 0.5f * sin(TAU * (w.y * 2.0f - tt / 5.0f)));

    float2 c = uv * 2.0f - 1.0f;
    col *= max(1.0f - VIGNETTE * 0.5f * dot(c, c), 0.0f);

    col = (col - 0.5f) * CONTRAST + 0.5f;
    col *= BRIGHTNESS;
    col = max(col, float3(0.0f));
    return float4(lerp(col, bezel, smoothstep(-2.0f, 2.0f, edge)), 1.0f);
}
