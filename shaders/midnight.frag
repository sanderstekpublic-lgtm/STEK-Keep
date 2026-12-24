#include <flutter/runtime_effect.glsl>

uniform vec2 size;
uniform float pixelRatio;
// The color scheme's glow at the chosen brightness (litGlow), 0 to 255.
uniform vec3 glow;
// A strip of the page over scrolling text: where it is solid and where it is
// clear. Equal for the page itself.
uniform vec2 thin;
out vec4 fragColor;

// A round pool of light with no visible rim. Distances are in points, so a
// wide window does not stretch it across the page.
float pool(vec2 p, vec2 centre, float radius) {
  float k = clamp(1.0 - length(p - centre) / radius, 0.0, 1.0);
  return k * k * (3.0 - 2.0 * k);
}

void main() {
  vec2 p = FlutterFragCoord().xy;
  vec3 colour = vec3(13, 13, 14);
  // The light comes from the edges: strongest at the upper left, softer at
  // the lower right and bottom left. What is read sits on plain near-black.
  // Two fixed sizes in points. The wide one ends before the reply column,
  // also when a portrait beside it pushes that column to the right.
  // On a phone text fills the width, so the light keeps to the portrait's row
  // and the composer's.
  bool narrow = size.x < 600.0;
  float radius = narrow ? 150.0 : 240.0;
  float light = max(pool(p, size * vec2(.0, narrow ? .19 : .24), radius),
                max(.62 * pool(p, size * vec2(1.0, narrow ? .97 : .64), radius),
                    .5 * pool(p, size * vec2(.06, .97), radius * .8)));
  colour = mix(colour, glow, light);
  // Two decorrelated samples give a centred, triangular distribution.
  vec2 pixel = floor(p * pixelRatio);
  vec2 h = fract(pixel * vec2(.1031, .1030));
  h += dot(h, h.yx + 33.33);
  vec2 grain = fract((h.x + h.y) * h);
  // Text leaves at the top over a long tail and arrives at the bottom quickly.
  // FadingEdges draws the same two curves on a plain colour.
  float cover = 1.0;
  if (thin.x != thin.y) {
    float t = clamp((p.y - thin.x) / (thin.y - thin.x), 0.0, 1.0);
    cover = thin.y > thin.x ? (1.0 - t) * (1.0 - t)
                            : 1.0 - t * t * (3.0 - 2.0 * t);
  }
  fragColor = vec4((colour + (grain.x + grain.y - 1.0)) / 255.0, 1.0) * cover;
}
