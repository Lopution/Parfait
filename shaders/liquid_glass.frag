#version 320 es

precision highp float;

#include <flutter/runtime_effect.glsl>

// Local-downsampled optical liquid glass surface shader.
// Runs in a single ordinary onscreen pass (zero BackdropFilterLayer readback)
// over a pre-blurred downscaled local backdrop texture captured behind the pane.

// Float uniform layout (indices match LiquidGlassPaneLayer._writeUniforms):
//  0..1  u_size     : pane size in local logical dp (width, height)
//  2..5  u_uvMap    : (uvOffset.x, uvOffset.y, uvScale.x, uvScale.y)
//  6..9  u_geometry : (cornerRadiusDp, refractionDepthDp, bevelWidthDp, rimWidthDp)
// 10..13 u_tint     : straight RGBA translucent surface tint
// 14..17 u_rim      : straight RGBA perimeter hairline color
// 18     u_isDark   : 0.0 light theme, 1.0 dark theme
layout(location = 0) uniform vec2 u_size;
layout(location = 1) uniform vec4 u_uvMap;
layout(location = 2) uniform vec4 u_geometry;
layout(location = 3) uniform vec4 u_tint;
layout(location = 4) uniform vec4 u_rim;
layout(location = 5) uniform float u_isDark;

uniform sampler2D u_backdrop;

out vec4 frag_color;

float sdRoundedRect(vec2 p, vec2 halfSize, float radius) {
  vec2 q = abs(p) - (halfSize - vec2(radius));
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

vec2 roundedRectNormal(vec2 p, vec2 halfSize, float radius) {
  const float eps = 0.5;
  vec2 grad = vec2(
    sdRoundedRect(p + vec2(eps, 0.0), halfSize, radius) -
        sdRoundedRect(p - vec2(eps, 0.0), halfSize, radius),
    sdRoundedRect(p + vec2(0.0, eps), halfSize, radius) -
        sdRoundedRect(p - vec2(0.0, eps), halfSize, radius)
  );
  float len = length(grad);
  return len > 1e-4 ? grad / len : vec2(0.0, -1.0);
}

vec3 sampleBackdrop(vec2 localDp) {
  vec2 uv = clamp(u_uvMap.xy + localDp * u_uvMap.zw, vec2(0.002), vec2(0.998));
  return texture(u_backdrop, uv).rgb;
}

void main() {
  vec2 p = FlutterFragCoord().xy;
  vec2 halfSize = max(u_size * 0.5, vec2(0.5));
  float minDim = min(u_size.x, u_size.y);
  float radius = clamp(u_geometry.x, 0.0, minDim * 0.5);

  vec2 centered = p - halfSize;
  float dist = sdRoundedRect(centered, halfSize, radius);
  float edgeDist = max(0.0, -dist);
  vec2 normal = roundedRectNormal(centered, halfSize, radius);

  // Smooth convex meniscus bevel: steepest along the outer wall and flattening
  // with zero slope into the interior so there is never an internal seam.
  float bevelW = clamp(u_geometry.z, 2.0, minDim * 0.46);
  float t = clamp(edgeDist / bevelW, 0.0, 1.0);
  float dome = 1.0 - t;
  float refractStrength = dome * dome * (1.0 + 0.65 * dome);

  // Snell's law through a plano-convex lens bends rays inward (-normal).
  vec2 refractDp = -normal * (u_geometry.y * refractStrength);

  // Fast 1-tap lookup across the flat interior; subtle Cauchy prismatic split
  // restricted to the outer curved meniscus.
  vec3 bg;
  if (t > 0.65) {
    bg = sampleBackdrop(p + refractDp);
  } else {
    float disp = 1.0 - (t / 0.65);
    disp = disp * disp;
    float r = sampleBackdrop(p + refractDp * (1.0 - 0.14 * disp)).r;
    float g = sampleBackdrop(p + refractDp).g;
    float b = sampleBackdrop(p + refractDp * (1.0 + 0.16 * disp)).b;
    bg = vec3(r, g, b);
  }

  // Optical vibrancy lift: keeps underlying artwork rich instead of flat gray.
  float luma = dot(bg, vec3(0.2126, 0.7152, 0.0722));
  bg = clamp(mix(vec3(luma), bg, 1.18), 0.0, 1.0);
  if (u_isDark > 0.5) {
    bg = min(bg + vec3(0.025), vec3(1.0));
  } else {
    bg = mix(bg, vec3(1.0), 0.06);
  }

  // Translucent surface tint, subtly denser at grazing wall angles.
  float tintAlpha = clamp(u_tint.a + 0.08 * dome * dome, 0.0, 0.96);
  vec3 col = mix(bg, u_tint.rgb, tintAlpha);

  // Directional Fresnel specular rim catchlight (overhead primary + soft bounce).
  const vec2 lightDir = normalize(vec2(-0.30, -0.95));
  float topDot = max(dot(normal, lightDir), 0.0);
  float botDot = max(dot(normal, -lightDir), 0.0);
  float topSpec = pow(topDot, 1.5);
  float botSpec = pow(botDot, 2.2);
  float crispRim = smoothstep(1.45, 0.0, edgeDist);
  float softRim = smoothstep(3.2, 0.0, edgeDist);
  float fresnel = dome * dome * dome;

  float specLight =
      mix(0.62, 0.34, u_isDark) * topSpec * crispRim +
      mix(0.20, 0.11, u_isDark) * topSpec * softRim +
      mix(0.28, 0.14, u_isDark) * botSpec * crispRim +
      mix(0.10, 0.06, u_isDark) * fresnel;
  float verticalSheen =
      (1.0 - clamp(p.y / max(u_size.y, 1.0), 0.0, 1.0)) *
      mix(0.055, 0.03, u_isDark);
  col = mix(col, vec3(1.0), clamp(specLight + verticalSheen, 0.0, 0.85));

  // Continuous specular perimeter hairline matching ParfaitTheme tokens.
  if (u_geometry.w > 0.0 && u_rim.a > 0.0) {
    float halfFeather = 0.35;
    float hairMask = 1.0 - smoothstep(
      max(u_geometry.w - halfFeather, 0.0),
      u_geometry.w + halfFeather,
      edgeDist
    );
    col = mix(col, u_rim.rgb, u_rim.a * hairMask);
  }

  frag_color = vec4(clamp(col, 0.0, 1.0), 1.0);
}
