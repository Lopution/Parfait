#version 460 core
#include <flutter/runtime_effect.glsl>

// Auto-supplied by Impeller ImageFilter.shader: input backdrop size in physical px (slots 0..1).
uniform vec2 u_size;
// Live capsule bounds in physical px: left, top, width, height (slots 2..5).
uniform vec4 u_bounds;
// Capsule corner radius in physical px (slot 6).
uniform float u_radius;
// Device pixel ratio for physical-scale bezel and refraction depth (slot 7).
uniform float u_dpr;
// Theme brightness flag: 0.0 = Light, 1.0 = Dark/OLED (slot 8).
uniform float u_dark;

uniform sampler2D u_texture;

out vec4 fragColor;

vec2 toUv(vec2 pos, vec2 safeSize) {
  vec2 uv = clamp(pos / safeSize, vec2(0.001), vec2(0.999));
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  return uv;
}

// Clean-room Apple WWDC25 Liquid Glass optical shader:
// - Continuous superellipse (squircle, n = 4.5) SDF matching ClipRSuperellipse
// - Convex dome profile h(t) = (1 - (1 - t)^4)^(1/4) with analytical 3D normal
// - Flat-center early-out (0 loops, 1 tap inside core)
// - Snell's law refraction with subtle bezel-only RGB dispersion (ior 1.48/1.50/1.52)
// - Grazing Fresnel + top-left primary catchlight + subtle bottom bounce
void main() {
  vec2 frag = FlutterFragCoord().xy;
  vec2 safeSize = max(u_size, vec2(1.0));
  vec2 halfSize = max(u_bounds.zw * 0.5, vec2(1.0));
  vec2 center = u_bounds.xy + halfSize;
  vec2 p = frag - center;

  float minHalf = min(halfSize.x, halfSize.y);
  float r = clamp(u_radius, 0.0, minHalf);
  vec2 inner = max(halfSize - vec2(r), vec2(0.0));
  vec2 q = abs(p) - inner;
  vec2 qPos = max(q, vec2(0.0));

  // Continuous L_4.5 superellipse SDF (zero NaN via maxQ normalization).
  float maxQ = max(qPos.x, qPos.y);
  float lp = 0.0;
  vec2 grad2d = q.x >= q.y ? vec2(1.0, 0.0) : vec2(0.0, 1.0);
  if (maxQ > 1e-5) {
    vec2 qn = max(qPos / maxQ, vec2(1e-6));
    lp = maxQ * pow(pow(qn.x, 4.5) + pow(qn.y, 4.5), 1.0 / 4.5);
    vec2 dL = pow(max(qPos / max(lp, 1e-6), vec2(1e-6)), vec2(3.5));
    grad2d = dL / max(length(dL), 1e-6);
  }
  float sd = lp + min(max(q.x, q.y), 0.0) - r;
  float edgeDist = -sd;

  float dpr = max(u_dpr, 1.0);
  float bezel = clamp(13.0 * dpr, 1.0, max(minHalf, 1.0));

  // Flat-center early-out: 0 loops, 1 texture tap, 0 dispersion behind center text.
  if (edgeDist >= bezel) {
    fragColor = texture(u_texture, toUv(frag, safeSize));
    return;
  }

  // Non-zero outward 2D unit normal along the superellipse rim.
  vec2 pSign = mix(vec2(-1.0), vec2(1.0), step(vec2(0.0), p));
  vec2 n2 = pSign * grad2d;

  // Convex dome h(t) = (1 - (1 - t)^4)^(1/4) and analytical 3D surface normal N.
  // Since dh/dt = u^3 / (1 - u^4)^(3/4) = u^3 / h^3, scaling the unnormalized
  // normal by h^3 avoids division by zero at the outer edge (t -> 0).
  float t = clamp(edgeDist / bezel, 0.0, 1.0);
  float u = 1.0 - t;
  float u2 = u * u;
  float u4 = u2 * u2;
  float h = sqrt(sqrt(max(1.0 - u4, 0.0)));
  vec3 N = normalize(vec3(n2 * (0.85 * u2 * u), max(h * h * h, 0.12)));

  // Snell's law refraction onto the backdrop plane with subtle bezel-only RGB dispersion.
  vec3 I = vec3(0.0, 0.0, -1.0);
  vec3 rR = refract(I, N, 1.0 / 1.48);
  vec3 rG = refract(I, N, 1.0 / 1.50);
  vec3 rB = refract(I, N, 1.0 / 1.52);
  float thickness = (0.45 + 0.55 * h) * (12.0 * dpr);
  vec2 offR = rR.xy * (thickness / max(-rR.z, 0.25));
  vec2 offG = rG.xy * (thickness / max(-rG.z, 0.25));
  vec2 offB = rB.xy * (thickness / max(-rB.z, 0.25));

  vec4 sR = texture(u_texture, toUv(frag + offR, safeSize));
  vec4 sG = texture(u_texture, toUv(frag + offG, safeSize));
  vec4 sB = texture(u_texture, toUv(frag + offB, safeSize));
  vec3 refractedRgb = min(vec3(sR.r, sG.g, sB.b), vec3(sG.a));

  // Grazing Fresnel + soft top-left primary catchlight + subtle bottom bounce.
  float ndotv = clamp(N.z, 0.0, 1.0);
  float oneMinusNdotV = 1.0 - ndotv;
  float fresnel = oneMinusNdotV * oneMinusNdotV * oneMinusNdotV;

  vec3 lightTL = normalize(vec3(-0.45, -0.82, 0.35));
  vec3 lightBR = normalize(vec3(0.35, 0.85, 0.38));
  float tl = max(dot(N, lightTL), 0.0);
  float br = max(dot(N, lightBR), 0.0);
  float tlSpec = tl * tl * tl * smoothstep(0.05, 0.75, oneMinusNdotV);
  float brSpec = br * br * smoothstep(0.15, 0.85, oneMinusNdotV);

  float dark = clamp(u_dark, 0.0, 1.0);
  float lightSpec = fresnel * 0.14 + tlSpec * 0.24 + brSpec * 0.08;
  float darkSpec = fresnel * 0.09 + tlSpec * 0.16 + brSpec * 0.05;
  float spec = mix(lightSpec, darkSpec, dark);

  vec3 lit = clamp(refractedRgb + vec3(spec) * sG.a, 0.0, sG.a);
  fragColor = vec4(lit, sG.a);
}
