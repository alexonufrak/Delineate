#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>

using namespace metal;

// The wave that passes over a diagram's card when Claude finishes it.
//
// A front sweeps down the card from its top edge. Where it passes, the card's contents are
// bent like a lens, their colours split slightly (red leads, blue trails), and a band of
// colour rides the front. Everything is confined to the card's rounded rectangle, and wherever
// nothing is happening the result is fully transparent, so the live canvas shows through.
// The glow the front leaves on the card's edges is not drawn here: it is part of the card in
// the canvas page (`.halo`), so it stays on the card when the canvas is moved.
//
//   card       the card's frame: x, y, width, height, in points
//   corner     its corner radius
//   front      where the front is, as a y position in points
//   width      half-thickness of the lens
//   amplitude  how far the lens pushes the picture, in points
//   aberration how far apart the colours split, as a fraction of the push
//   strength   how strong the lens and its band are, 1 falling to 0
//   time       seconds since the wave began, for the colours' drift

static half3 iridescence(float t) {
    // A cosine palette: a smooth loop through pink, amber, green, cyan and violet.
    float3 c = 0.5 + 0.5 * cos(6.28318 * (float3(1.0, 1.0, 1.0) * t + float3(0.0, 0.33, 0.67)));
    return half3(c);
}

// Distance to the edge of a rounded rectangle: negative inside, positive outside.
static float roundedBox(float2 p, float2 centre, float2 half_size, float radius) {
    float2 q = abs(p - centre) - half_size + radius;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

[[ stitchable ]] half4 completionWave(
    float2 position, SwiftUI::Layer layer,
    float4 card, float corner, float front, float width, float amplitude, float aberration,
    float strength, float time
) {
    float2 size = card.zw;
    float2 centre = card.xy + size * 0.5;
    float edge = roundedBox(position, centre, size * 0.5, corner);
    if (edge > 0.5) { return half4(0.0); }
    float inside = clamp(0.5 - edge, 0.0, 1.0); // soft one-point edge

    // The front is not a ruler line: it swells along its length, like the lip of a wave.
    float u = (position.x - card.x) / max(size.x, 1.0);
    float swell = sin(u * 4.4 + time * 2.2) * 0.5 + sin(u * 9.1 - time * 1.4) * 0.22;
    float line = front + swell * width * 0.42;

    // Signed distance to the front, in lens widths: negative above (passed), positive below.
    float x = (position.y - line) / width;
    float bump = exp(-x * x);

    // The picture is squeezed ahead of the front and stretched behind it, which reads as a
    // swell of glass passing over the card. It leans a little with the front's slope.
    float push = -x * bump * 1.65 * amplitude * strength;
    float slope = cos(u * 4.4 + time * 2.2) * 0.35;
    float2 shift = float2(slope * push * 0.5, push);

    half4 red = layer.sample(position + shift * (1.0 + aberration));
    half4 green = layer.sample(position + shift);
    half4 blue = layer.sample(position + shift * (1.0 - aberration));
    half3 colour = half3(red.r, green.g, blue.b);

    // The band of colour on the front itself, brightest at the crest.
    half3 bandTint = iridescence(u * 0.9 + time * 0.25);
    float crest = bump * bump * strength;
    colour = mix(colour, bandTint, half(0.38 * crest));
    colour += bandTint * half(0.12 * crest);
    float bandAlpha = smoothstep(0.02, 0.35, bump) * step(0.001, strength);

    half alpha = half(bandAlpha * inside);
    return half4(colour * alpha, alpha);
}
