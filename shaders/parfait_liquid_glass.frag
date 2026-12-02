#version 460 core

#include <flutter/runtime_effect.glsl>

precision highp float;

// Automatically supplied by Flutter's ImageFilter.shader with the texture size.
uniform vec2 uSize;
// Base glass tint (straight RGBA).
uniform vec4 uTint;
// x = bevelPx, y = refractionPx, z = rimIntensity, w = saturation.
uniform vec4 uOptics;
// x = edgeDarken (0..1), y = dispersionPx, z = docked (1.0 = full-width bar, 0.0 = pill), w = reserved.
uniform vec4 uEdge;
// Automatically supplied by Flutter's ImageFilter.shader with the hardware-blurred backdrop.
uniform sampler2D uTexture;

out vec4 fragColor;

const vec3 kLuma = vec3(0.2126, 0.7152, 0.0722);

float sdRoundedBox(vec2 p, vec2 halfSize, float radius) {
  vec2 q = abs(p) - (halfSize - vec2(radius));
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

// Analytic outward normal of a rounded rectangle / capsule (zero finite-difference overhead).
vec2 roundedBoxNormal(vec2 p, vec2 halfSize, float radius) {
  vec2 q = abs(p) - (halfSize - vec2(radius));
  vec2 n = (q.x > 0.0 && q.y > 0.0)
      ? normalize(q)
      : (q.x > q.y ? vec2(1.0, 0.0) : vec2(0.0, 1.0));
  return n * vec2(p.x < 0.0 ? -1.0 : 1.0, p.y < 0.0 ? -1.0 : 1.0);
}

vec3 sampleBackdrop(vec2 px) {
  vec2 safeSize = max(uSize, vec2(1.0));
  vec2 uv = clamp(px, vec2(0.5), max(safeSize - vec2(0.5), vec2(0.5))) / safeSize;
  return texture(uTexture, uv).rgb;
}

void main() {
  vec2 coord = FlutterFragCoord().xy;
  vec2 halfSize = uSize * 0.5;
  float saturation = uOptics.w;

  // Docked full-width bar fast path: 1 texture read + crisp top hairline.
  if (uEdge.z > 0.5) {
    vec3 backdrop = sampleBackdrop(coord);
    float luma = dot(backdrop, kLuma);
    vec3 vivid = clamp(mix(vec3(luma), backdrop, saturation), 0.0, 1.0);
    vec3 glass = mix(vivid, uTint.rgb, uTint.a);
    float topLine = smoothstep(1.2, 0.0, coord.y);
    glass = mix(glass, glass * (1.0 - uEdge.x * 0.35) + vec3(uOptics.z * 0.25), topLine);
    fragColor = vec4(clamp(glass, 0.0, 1.0), 1.0);
    return;
  }

  float radius = min(halfSize.x, halfSize.y);
  vec2 local = coord - halfSize;
  float bevelPx = clamp(uOptics.x, 1.0, radius * 0.6);
  float dist = sdRoundedBox(local, halfSize, radius);
  float depth = max(0.0, -dist);

  // Fast interior path (~85%+ of pixels): 1 single texture fetch on the
  // hardware-blurred backdrop, zero SDF normal or dispersion math.
  if (depth >= bevelPx) {
    vec3 backdrop = sampleBackdrop(coord);
    float luma = dot(backdrop, kLuma);
    vec3 vivid = clamp(mix(vec3(luma), backdrop, saturation), 0.0, 1.0);
    vec3 glass = mix(vivid, uTint.rgb, uTint.a);
    fragColor = vec4(glass, 1.0);
    return;
  }

  // Thin outer bevel band: circular-profile optical refraction + 3-tap micro-dispersion.
  vec2 normal = roundedBoxNormal(local, halfSize, radius);
  float rise = 1.0 - clamp(depth / bevelPx, 0.0, 1.0);
  float refractPx = min(uOptics.y, radius * 0.5);
  float bend = refractPx * (1.0 - sqrt(max(0.0, 1.0 - rise * rise)));
  vec2 sampleCoord = coord - normal * bend;

  vec3 backdrop;
  float dispPx = uEdge.y * rise;
  if (dispPx > 0.25) {
    vec2 tangentShift = normal.yx * dispPx * 0.5;
    float r = sampleBackdrop(sampleCoord + tangentShift).r;
    float g = sampleBackdrop(sampleCoord).g;
    float b = sampleBackdrop(sampleCoord - tangentShift).b;
    backdrop = vec3(r, g, b);
  } else {
    backdrop = sampleBackdrop(sampleCoord);
  }

  // Lift saturation so gallery artwork hues glow through the glass rim.
  float luma = dot(backdrop, kLuma);
  vec3 vivid = clamp(mix(vec3(luma), backdrop, saturation), 0.0, 1.0);
  vec3 glass = mix(vivid, uTint.rgb, uTint.a);

  // Razor-thin directional specular rim along top & bottom perimeter (symmetric
  // on normal.y so Vulkan, Metal, and GLES render identically).
  float rimBand = clamp(1.0 - max(depth - 0.8, 0.0) / max(bevelPx * 0.14, 1.5), 0.0, 1.0);
  float facing = normal.y * normal.y;
  float shine = min(rimBand * facing * uOptics.z, 1.0);
  glass += (vec3(1.0) - glass * 0.62) * shine;

  // Faint 0.75px outer definition line so glass reads cleanly on white paper.
  float line = smoothstep(1.1, 0.0, depth) * uEdge.x;
  glass = clamp(glass * (1.0 - line * 0.22), 0.0, 1.0);

  fragColor = vec4(glass, 1.0);
}
