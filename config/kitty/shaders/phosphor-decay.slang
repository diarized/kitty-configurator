#language slang 2026
// Phosphor persistence: lit pixels light up instantly and fade out over PERSISTENCE ms.
// Used in two groups (see retro-green.pipeline), needs `textures persist`:
//   group 0 (output default): max(now, previous frame decayed) -> new backbuffer for the CRT shader
//   group 1 (output persist): copy that result into t.persist for the next frame
// Kept out of retro-green.slang on purpose: its pointer_map would run once per always-on group
// and warp mouse coordinates twice.

import kitty_custom_shader_types;

static const float PERSISTENCE = 250.0f; // ms until the afterglow drops to ~5%; 0 = off

public float4
fragment_main(float4 color, KittyTextures t, KittyCustomShaderData d) {
    float3 now = t.backbuffer.Sample(t.pos).rgb;
    if (t.group == 1 || PERSISTENCE <= 0.0f || d.frame_counter == 0u)
        return float4(now, 1);
    float k = exp(-3000.0f * d.time_since_last_render / PERSISTENCE); // e^-3 ~ 5% after PERSISTENCE ms
    // -1/255 so an 8-bit persist texture can't round back up and leave a permanent faint ghost
    float3 prev = max(t.persist.Sample(t.pos).rgb * k - 1.0f / 255.0f, float3(0.0f));
    return float4(max(now, prev), 1);
}
