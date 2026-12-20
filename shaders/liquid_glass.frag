#version 460 core
#include <flutter/runtime_effect.glsl>

// Auto-supplied by Impeller ImageFilter.shader: input backdrop size in physical px (slots 0..1).
uniform vec2 u_size;
// Live capsule bounds in physical screen px: left, top, width, height (slots 2..5).
uniform vec4 u_bounds;
// Capsule corner radius in physical px (slot 6).
uniform float u_radius;
// Device pixel ratio for physical-scale bezel, blur, and refraction (slot 7).
uniform float u_dpr;
// Theme brightness flag: 0.0 = Light, 1.0 = Dark/OLED (slot 8).
uniform float u_dark;
// Straight RGBA base glass tint (slots 9..12).
uniform vec4 u_tint;
// Optical profile in dp: x=refractionDepth (+inward capsule, -outward raised lens),
// y=bevelWidth, z=blurRadius, w=saturation (slots 13..16).
uniform vec4 u_optics;
// Rim & readability: x=dispersionDp, y=rimHighlight, z=contrastBoost (+light/-dark),
// w=outerHairlineAlpha (slots 17..20).
uniform vec4 u_rim;
// Touch illumination & brightness: xy=glow center in local physical px,
// z=glowStrength (0..1), w=brightness multiplier (slots 21..24).
uniform vec4 u_glow;

uniform sampler2D u_texture;

out vec4 fragColor;

const vec3 kLuma = vec3(0.2126, 0.7152, 0.0722);

vec2 toUv(vec2 pos, vec2 safeSize) {
  vec2 uv = clamp(pos / safeSize, vec2(0.001), vec2(0.999));
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  return uv;
}

// Single-pass 12-tap dual-ring golden-angle disk blur (hardware bilinear).
// Zero extra BackdropFilterLayer; skips straight to 1 tap when blurPx <= 0.5.
vec4 sampleFrosted(vec2 pos, vec2 safeSize, float blurPx) {
  vec4 c0 = texture(u_texture, toUv(pos, safeSize));
  if (blurPx <= 0.5) return c0;

  vec4 sum = c0 * 0.16;
  float wSum = 0.16;

  // Inner ring (4 taps @ 0.44 * blurPx, rotated 22.5 deg)
  float r1 = blurPx * 0.44;
  sum += texture(u_texture, toUv(pos + vec2( 0.9239,  0.3827) * r1, safeSize)) * 0.11;
  sum += texture(u_texture, toUv(pos + vec2(-0.3827,  0.9239) * r1, safeSize)) * 0.11;
  sum += texture(u_texture, toUv(pos + vec2(-0.9239, -0.3827) * r1, safeSize)) * 0.11;
  sum += texture(u_texture, toUv(pos + vec2( 0.3827, -0.9239) * r1, safeSize)) * 0.11;
  wSum += 0.44;

  // Outer ring (8 taps @ 1.0 * blurPx)
  float r2 = blurPx;
  sum += texture(u_texture, toUv(pos + vec2( 1.0000,  0.0000) * r2, safeSize)) * 0.05;
  sum += texture(u_texture, toUv(pos + vec2( 0.7071,  0.7071) * r2, safeSize)) * 0.05;
  sum += texture(u_texture, toUv(pos + vec2( 0.0000,  1.0000) * r2, safeSize)) * 0.05;
  sum += texture(u_texture, toUv(pos + vec2(-0.7071,  0.7071) * r2, safeSize)) * 0.05;
  sum += texture(u_texture, toUv(pos + vec2(-1.0000,  0.0000) * r2, safeSize)) * 0.05;
  sum += texture(u_texture, toUv(pos + vec2(-0.7071, -0.7071) * r2, safeSize)) * 0.05;
  sum += texture(u_texture, toUv(pos + vec2( 0.0000, -1.0000) * r2, safeSize)) * 0.05;
  sum += texture(u_texture, toUv(pos + vec2( 0.7071, -0.7071) * r2, safeSize)) * 0.05;
  wSum += 0.40;

  return sum / wSum;
}

void main() {
  vec2 frag = FlutterFragCoord().xy;
  vec2 safeSize = max(u_size, vec2(1.0));
  float dpr = max(u_dpr, 1.0);

  // Auto-detect cropped subpass (local 0..u_size) vs full framebuffer (screen coords).
  bool localPass =
      abs(safeSize.x - u_bounds.z) <= max(6.0, u_bounds.z * 0.18) &&
      abs(safeSize.y - u_bounds.w) <= max(6.0, u_bounds.w * 0.18);
  vec2 origin = localPass ? vec2(0.0) : u_bounds.xy;
  vec2 boxSize = localPass ? safeSize : max(u_bounds.zw, vec2(1.0));
  vec2 halfSize = max(boxSize * 0.5, vec2(1.0));
  vec2 center = origin + halfSize;
  vec2 p = frag - center;

  float minHalf = min(halfSize.x, halfSize.y);
  float r = clamp(u_radius, 0.0, minHalf);
  vec2 inner = max(halfSize - vec2(r), vec2(0.0));
  vec2 q = abs(p) - inner;
  vec2 qPos = max(q, vec2(0.0));

  // Continuous L_4.6 superellipse SDF matching Flutter ClipRSuperellipse.
  float maxQ = max(qPos.x, qPos.y);
  float lp = 0.0;
  vec2 grad2d = q.x >= q.y ? vec2(1.0, 0.0) : vec2(0.0, 1.0);
  if (maxQ > 1e-5) {
    vec2 qn = max(qPos / maxQ, vec2(1e-6));
    lp = maxQ * pow(pow(qn.x, 4.6) + pow(qn.y, 4.6), 1.0 / 4.6);
    vec2 dL = pow(max(qPos / max(lp, 1e-6), vec2(1e-6)), vec2(3.6));
    grad2d = dL / max(length(dL), 1e-6);
  }
  float sd = lp + min(max(q.x, q.y), 0.0) - r;
  float edgeDist = max(-sd, 0.0);

  vec2 pSign = mix(vec2(-1.0), vec2(1.0), step(vec2(0.0), p));
  vec2 n2 = pSign * grad2d;

  float bevelPx = clamp(u_optics.y * dpr, 1.0, max(minHalf, 1.0));
  float blurPx = max(u_optics.z, 0.0) * dpr;
  bool inBezel = edgeDist < bevelPx;
  float rise = inBezel ? clamp(1.0 - edgeDist / bevelPx, 0.0, 1.0) : 0.0;

  // Dome refraction: positive depth pulls rim inward (thick capsule border);
  // negative depth bends outward (raised convex glass lens).
  vec2 shift = vec2(0.0);
  if (inBezel && abs(u_optics.x) > 0.01) {
    float dome = 1.0 - sqrt(max(1.0 - rise * rise, 0.0));
    float depthPx = min(abs(u_optics.x) * dpr, minHalf * 0.92) * dome;
    shift = (u_optics.x > 0.0 ? -n2 : n2) * depthPx;
  }

  float edgeBlurPx = blurPx + (inBezel && blurPx <= 0.5 ? rise * 1.4 * dpr : 0.0);
  vec4 base = sampleFrosted(frag + shift, safeSize, edgeBlurPx);

  // Subtle bezel-only RGB chromatic dispersion along rim tangent/normal mirror.
  float dispPx = max(u_rim.x, 0.0) * dpr;
  if (inBezel && dispPx > 0.05) {
    float dispFade = rise * rise;
    vec2 part = vec2(n2.y, n2.x) * (0.5 * dispPx * dispFade);
    vec4 sR = sampleFrosted(frag + shift + part, safeSize, edgeBlurPx * 0.5);
    vec4 sB = sampleFrosted(frag + shift - part, safeSize, edgeBlurPx * 0.5);
    float widestA = max(base.a, max(sR.a, sB.a));
    base = vec4(sR.r, base.g, sB.b, widestA);
  }

  float alpha = clamp(base.a, 0.0, 1.0);
  vec3 rawRgb = base.rgb / max(alpha, 1e-4);
  float behindLuma = dot(rawRgb, kLuma);

  // Vivid optical color grading (boosts saturation so glass glows instead of greying).
  float sat = max(u_optics.w, 0.0);
  float bright = max(u_glow.w, 0.0);
  vec3 graded = clamp(mix(vec3(behindLuma), rawRgb, sat) * bright, vec3(0.0), vec3(1.0));

  // Adaptive contrast thickening: stays crystal-clear over calm backgrounds,
  // thickens smoothly only when background luminance clashes with glass tint.
  float clash = 0.0;
  if (abs(u_rim.z) > 0.001) {
    float tintLuma = dot(u_tint.rgb, kLuma);
    float diff = (u_rim.z > 0.0 ? (tintLuma - behindLuma) : (behindLuma - tintLuma));
    clash = clamp((diff - 0.25) / 0.55, 0.0, 1.0);
  }
  float cover = clamp(
    u_tint.a + (1.0 - u_tint.a) * clash * abs(u_rim.z),
    0.0,
    0.92
  );
  float outA = alpha * (1.0 - cover) + cover;
  vec3 glass = graded * alpha * (1.0 - cover) + u_tint.rgb * cover;

  // Directional top/bottom Apple rim catchlight + grazing Fresnel + dark outer hairline.
  if (inBezel) {
    float linePx = 0.75 * dpr;
    float within = max(edgeDist - linePx, 0.0);
    float ny2 = n2.y * n2.y;
    float topBias = n2.y < 0.0 ? 1.15 : 0.72;
    float facing = ny2 * topBias;
    float sharpBand = clamp(1.0 - within / max(1.4 * dpr, 1.0), 0.0, 1.0);
    float softTail = clamp(1.0 - within / max(7.0 * dpr, 1.0), 0.0, 1.0);
    float fresnel = rise * rise * rise;
    float shine = min(
      u_rim.y * (facing * (sharpBand * 0.78 + softTail * 0.22) + fresnel * 0.16),
      0.85
    );
    // Screen toward white so light glass gains crisp specular without clipping flat.
    glass += (vec3(outA) - glass * 0.65) * shine;

    // Ultra-fine dark outer hairline so clear light glass separates cleanly from white pages.
    if (u_rim.w > 0.001) {
      float lineMask = clamp(linePx - edgeDist + 0.5, 0.0, 1.0);
      if (lineMask > 0.0) {
        vec3 rimDark = glass * (1.0 - u_rim.w * 0.55);
        glass = mix(glass, rimDark, lineMask);
      }
    }
  }

  // Shader-integrated finger-origin luminous wash.
  if (u_glow.z > 0.005) {
    vec2 toGlow = frag - (origin + u_glow.xy);
    float radiusPx = max(boxSize.y * 1.05, 48.0 * dpr);
    float falloff = exp(-dot(toGlow, toGlow) / max(radiusPx * radiusPx, 1.0));
    float dark = clamp(u_dark, 0.0, 1.0);
    float gain = mix(0.11, 0.17, dark) * u_glow.z;
    glass += vec3(outA) * (gain * (falloff * 0.75 + 0.25));
  }

  fragColor = vec4(clamp(glass, vec3(0.0), vec3(outA)), outA);
}
