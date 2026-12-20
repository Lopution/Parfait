#version 460 core
#include <flutter/runtime_effect.glsl>

// Auto-supplied by Impeller ImageFilter.shader: bound backdrop size in physical px (0..1).
uniform vec2 u_size;
// Live transformed capsule bounds in physical screen px: left, top, width, height (2..5).
uniform vec4 u_bounds;
// Geometry & viewport: x=radiusPx, y=dpr, z=viewportWidthPx, w=viewportHeightPx (6..9).
uniform vec4 u_meta;
// Straight RGBA base glass tint (10..13).
uniform vec4 u_tint;
// Optical profile in dp: x=refractionDepth (+inward capsule, -outward raised lens),
// y=bevelWidth, z=blurRadius, w=saturation (14..17).
uniform vec4 u_optics;
// Rim & readability: x=dispersionDp, y=rimHighlight, z=contrastBoost (+light/-dark),
// w=outerHairlineAlpha (18..21).
uniform vec4 u_rim;
// Touch illumination & brightness: xy=glow center in local physical px,
// z=signedGlow (+dark bright wash, -light cool wash), w=brightness multiplier (22..25).
uniform vec4 u_glow;

uniform sampler2D u_texture;

out vec4 fragColor;

const vec3 kLuma = vec3(0.2126, 0.7152, 0.0722);

// Impeller >= 3.47 flips offscreen FBO passes in the GLES vertex shader
// (flutter/flutter#186554), so u_texture is top-down on Vulkan, Metal, and GLES.
vec2 toUv(vec2 pos, vec2 safeSize) {
  return clamp(pos / safeSize, vec2(0.001), vec2(0.999));
}

// Single-pass 13-tap dual-ring disk blur (hardware bilinear); 1 tap when blurPx <= 0.5.
vec4 sampleFrosted(vec2 pos, vec2 safeSize, float blurPx) {
  vec4 c0 = texture(u_texture, toUv(pos, safeSize));
  if (blurPx <= 0.5) return c0;

  vec4 sum = c0 * 0.16;
  float r1 = blurPx * 0.44;
  sum += texture(u_texture, toUv(pos + vec2( 0.9239,  0.3827) * r1, safeSize)) * 0.11;
  sum += texture(u_texture, toUv(pos + vec2(-0.3827,  0.9239) * r1, safeSize)) * 0.11;
  sum += texture(u_texture, toUv(pos + vec2(-0.9239, -0.3827) * r1, safeSize)) * 0.11;
  sum += texture(u_texture, toUv(pos + vec2( 0.3827, -0.9239) * r1, safeSize)) * 0.11;

  float r2 = blurPx;
  sum += texture(u_texture, toUv(pos + vec2( 1.0000,  0.0000) * r2, safeSize)) * 0.05;
  sum += texture(u_texture, toUv(pos + vec2( 0.7071,  0.7071) * r2, safeSize)) * 0.05;
  sum += texture(u_texture, toUv(pos + vec2( 0.0000,  1.0000) * r2, safeSize)) * 0.05;
  sum += texture(u_texture, toUv(pos + vec2(-0.7071,  0.7071) * r2, safeSize)) * 0.05;
  sum += texture(u_texture, toUv(pos + vec2(-1.0000,  0.0000) * r2, safeSize)) * 0.05;
  sum += texture(u_texture, toUv(pos + vec2(-0.7071, -0.7071) * r2, safeSize)) * 0.05;
  sum += texture(u_texture, toUv(pos + vec2( 0.0000, -1.0000) * r2, safeSize)) * 0.05;
  sum += texture(u_texture, toUv(pos + vec2( 0.7071, -0.7071) * r2, safeSize)) * 0.05;
  return sum;
}

// Fast 4-tap inner-ring sample for bezel chromatic split (cuts bezel fetches ~2x).
vec4 sampleBezelSplit(vec2 pos, vec2 safeSize, float blurPx) {
  if (blurPx <= 0.5) return texture(u_texture, toUv(pos, safeSize));
  float r = blurPx * 0.5;
  return (
    texture(u_texture, toUv(pos + vec2( 0.7071,  0.7071) * r, safeSize)) +
    texture(u_texture, toUv(pos + vec2(-0.7071,  0.7071) * r, safeSize)) +
    texture(u_texture, toUv(pos + vec2(-0.7071, -0.7071) * r, safeSize)) +
    texture(u_texture, toUv(pos + vec2( 0.7071, -0.7071) * r, safeSize))
  ) * 0.25;
}

void main() {
  vec2 frag = FlutterFragCoord().xy;
  vec2 safeSize = max(u_size, vec2(1.0));
  float dpr = max(u_meta.y, 1.0);
  vec2 viewportPx = max(u_meta.zw, vec2(1.0));

  // Distinguish full-framebuffer pass (u_size == viewportPx) from cropped
  // ClipRSuperellipse backdrop pass; always keep true unclipped u_bounds.zw so
  // capsules sliding past screen edges never squash or draw fake hairlines.
  bool fullPass =
      abs(safeSize.x - viewportPx.x) <= 4.0 &&
      abs(safeSize.y - viewportPx.y) <= 4.0;
  vec2 origin = fullPass ? u_bounds.xy : min(u_bounds.xy, vec2(0.0));
  vec2 boxSize = max(u_bounds.zw, vec2(1.0));
  vec2 halfSize = max(boxSize * 0.5, vec2(1.0));
  vec2 center = origin + halfSize;
  vec2 p = frag - center;

  float minHalf = min(halfSize.x, halfSize.y);
  float r = clamp(u_meta.x, 0.0, minHalf);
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

  // Symmetric radial bezel-only RGB chromatic dispersion.
  float dispPx = max(u_rim.x, 0.0) * dpr;
  if (inBezel && dispPx > 0.05) {
    vec2 split = n2 * (0.5 * dispPx * rise * rise);
    vec4 sR = sampleBezelSplit(frag + shift + split, safeSize, edgeBlurPx);
    vec4 sB = sampleBezelSplit(frag + shift - split, safeSize, edgeBlurPx);
    float widestA = max(base.a, max(sR.a, sB.a));
    base = vec4(sR.r, base.g, sB.b, widestA);
  }

  float alpha = clamp(base.a, 0.0, 1.0);
  vec3 rawRgb = base.rgb / max(alpha, 1e-4);
  float behindLuma = dot(rawRgb, kLuma);

  // Vivid optical color grading (clamped to [0, 1] so saturated art never eats tint).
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

  // Directional top/bottom Apple rim catchlight + grazing Fresnel + 0.75dp outer hairline.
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
    glass += (vec3(outA) - glass * 0.65) * shine;

    if (u_rim.w > 0.001) {
      float lineMask = clamp(linePx - edgeDist + 0.5, 0.0, 1.0);
      if (lineMask > 0.0) {
        vec3 rimDark = glass * (1.0 - u_rim.w * 0.55);
        glass = mix(glass, rimDark, lineMask);
      }
    }
  }

  // Shader-integrated finger-origin wash (+dark bright halo, -light cool shimmer).
  if (abs(u_glow.z) > 0.005) {
    vec2 toGlow = frag - (origin + u_glow.xy);
    float radiusPx = max(boxSize.y * 1.05, 48.0 * dpr);
    float falloff = exp(-dot(toGlow, toGlow) / max(radiusPx * radiusPx, 1.0));
    float weight = falloff * 0.75 + 0.25;
    if (u_glow.z > 0.0) {
      glass += vec3(outA) * (0.17 * u_glow.z * weight);
    } else {
      float cool = clamp(0.14 * (-u_glow.z) * weight, 0.0, 0.25);
      glass = mix(glass, glass * 0.84 + vec3(0.02, 0.03, 0.05) * outA, cool);
    }
  }

  fragColor = vec4(clamp(glass, vec3(0.0), vec3(outA)), outA);
}
