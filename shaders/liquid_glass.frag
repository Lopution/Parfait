#version 460 core
#include <flutter/runtime_effect.glsl>

// Auto-supplied by Impeller ImageFilter.shader: input backdrop size in physical px.
uniform vec2 u_size;
// Live capsule bounds in physical px (left, top, width, height), written in paint().
uniform vec4 u_bounds;
// Capsule corner radius in physical px.
uniform float u_radius;
// Device pixel ratio for physical-scale bezel and refraction depth.
uniform float u_dpr;
// Theme brightness flag (1.0 = dark, 0.0 = light) to calibrate specular rim.
uniform float u_dark;

uniform sampler2D u_texture;

out vec4 fragColor;

// Clean-room analytical rounded-capsule SDF edge refraction + flat-center early-out.
// Budget: 0 loops, 1 texture tap per pixel.
void main() {
  vec2 frag = FlutterFragCoord().xy;
  vec2 safeSize = max(u_size, vec2(1.0));
  vec2 halfSize = max(u_bounds.zw * 0.5, vec2(1.0));
  vec2 center = u_bounds.xy + halfSize;
  vec2 p = frag - center;

  float r = min(max(u_radius, 0.0), min(halfSize.x, halfSize.y));
  vec2 q = abs(p) - (halfSize - vec2(r));
  float sd = length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;
  float edgeDist = -sd;

  float bezel = max(12.0 * max(u_dpr, 1.0), 1.0);

  // Flat-center early-out: skip refraction math inside the flat capsule core.
  if (edgeDist >= bezel) {
    vec2 uv = clamp(frag / safeSize, vec2(0.001), vec2(0.999));
#ifdef IMPELLER_TARGET_OPENGLES
    uv.y = 1.0 - uv.y;
#endif
    fragColor = texture(u_texture, uv);
    return;
  }

  // Analytical outward normal along the rounded boundary.
  vec2 grad = max(q, vec2(0.0));
  vec2 axisBias = vec2(step(q.y, q.x), step(q.x, q.y)) * 1e-4;
  vec2 normal = sign(p) * normalize(grad + axisBias);

  float rim = 1.0 - clamp(edgeDist / bezel, 0.0, 1.0);
  float displace = rim * rim * 3.8 * max(u_dpr, 1.0);
  vec2 refracted = frag - normal * displace;

  vec2 uv = clamp(refracted / safeSize, vec2(0.001), vec2(0.999));
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif

  vec4 sampled = texture(u_texture, uv);

  // Subtle top/bottom directional specular highlight along the curved edge.
  float topBias = clamp(-normal.y, 0.0, 1.0);
  float bottomBias = clamp(normal.y, 0.0, 1.0) * 0.35;
  float rimSpec = smoothstep(0.55, 1.0, rim) * (0.06 + 0.09 * (topBias + bottomBias));
  float strength = mix(1.0, 0.62, clamp(u_dark, 0.0, 1.0));
  vec3 lit = clamp(sampled.rgb + vec3(rimSpec * strength), 0.0, 1.0);

  fragColor = vec4(lit, sampled.a);
}
