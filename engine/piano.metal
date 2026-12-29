#include <metal_stdlib>
using namespace metal;
typedef float3 V;
typedef constant float4 *Params;
constant V amber = V(1.0, .472, .104), violet = V(.639, .287, 1.0), ice = V(.49, .82, 1.0),
           gold = V(1, .762, .405);
// A violet source becomes brown under the gold palette. Use champagne
// for right-hand hits so both parts keep comparable contrast on the keys.
V treble(Params A) { return A[3].y == 1. ? V(1.06, .82, .48) : violet; }
float sq(float a) { return a * a; }
float ga(float x) { return exp(-x * x); }
float line(float2 x, float2 a, float2 b) {
  float2 d = b - a;
  return length(x - a - saturate(dot(x - a, d) / max(.00001f, dot(d, d))) * d);
}
float2 proj(V p) { return float2(p.x, .872 * p.y - .49 * p.z); }

struct Vertex {
  float4 p;
  float4 n;
};
struct Vary {
  float4 clip [[position]];
  float3 n;
  float h;
};
vertex Vary transform(uint id [[vertex_id]], device const Vertex *mesh [[buffer(0)]],
                      Params A [[buffer(1)]]) {
  Vertex vert = mesh[id];
  float3 p = vert.p.xyz;
  float2 xy = proj(p);
  float4 cam = A[0];
  float u = (xy.x - cam.w) * cam.z * (1. + .0115 * max(0.f, xy.y)) / cam.x;
  Vary o;
  o.clip = float4(2. * u, 1. - 2. * (A[3].x + (xy.y * cam.z - u * cam.x * .023) / cam.y),
                  .70 - p.z * .085, 1.);
  o.n = vert.n.xyz;
  o.h = vert.p.w * (p.z + 4.);
  return o;
}
fragment float4 surface(Vary f [[stage_in]]) { return float4(normalize(f.n), f.h); }
V contact(float2 pos, Params A, Params b, thread float &shade, thread V &shine) {
  float2 pc = b[0].xy + float2(.23, 1.24);
  shade *= 1. - .35 * exp(-dot((pos - pc) / float2(2.21, 2.17), (pos - pc) / float2(2.21, 2.17)));
  float sf = 0.;
  V clr = b[0].w < 0 ? amber : treble(A);
  for (int j = 0; j < 5; j++) {
    Params f = b + 2 + 4 * j;
    float d = line(pos, f[0].xy + float2(.18, .2), f[3].xy + float2(.085, .10));
    float z = f[3].z;
    sf = max(sf, .32 * ga(d / (.43 + .22 * z)) +
                     .32 * ga(distance(pos, f[3].xy) / (.39 + .35 * z)) * saturate(1.6 - z));
    shine += .18 * clr * b[22 + j].x * ga(distance(pos, f[3].xy) / .62);
  }
  shade *= 1. - sf;
  return clr;
}
float hash(float n) { return fract(sin(n * 12.345f + 22.19f) * 4321.84f); }
float star(float2 q, float w) {
  q /= w;
  return (.98 * ga(q.x / .46) * ga(q.y / .46) + .70 * ga(q.x / 2.35) * ga(q.y / .10) +
          .52 * ga(q.x / .095) * ga(q.y / 1.77) + .14 * ga(length(q) / 1.9));
}
float max3(V x) { return max(x.x, max(x.y, x.z)); }
float wire(float d, float w) {
  return .86 * ga(d / w) + .23 * ga(d / (w * 3.)) + .085 * ga(d / (w * 9.));
}
V board(float2 pos, Params A);
V handShade(float2 pos, Params b, V under, float gray, float4 data, Params A, float contour) {
  V dir = V(0, .49, .872);
  V p = V(pos.x, (pos.y + .49 * (abs(data.w) - 4.)) / .872, abs(data.w) - 4.);
  V n = normalize(data.xyz);
  if (dot(n, dir) < 0.)
    n = -n;
  float cosT = saturate(dot(n, dir));
  V r = reflect(-dir, n);
  float fres = pow(1. - cosT, 2.2f);
  float rim = pow(1. - cosT, .79f);
  V color = mix(V(1, .855, .69), V(.30, .83, 1), smoothstep(-.36, .55, n.x));
  if (gray > .5)
    return V(.30, .34, .405) +
           V(.45, .447, .412) * max(0.f, dot(n, normalize(V(-.55, -.54, .78)))) + ice * fres;
  V tint = b[0].w < 0 ? amber : treble(A);
  float time = A[1].x;
  V bent = board(pos + .158 * float2(n.x, n.y - .45 * n.z) * (.61 + rim), A);
  V c = mix(under, bent, .47) * V(.425, .467, .515) * (1. - .53 * rim) + V(.018, .049, .105) +
        color * (.29 * rim + .36 * fres);
  c += V(.06, .165, .24) * ga((n.x - .47) / .34) + V(.039, .038, .115) * ga((n.y + .22) / .17);
  c += V(.65, .89, 1) * (.49 * contour + .17 * ga((cosT - .12) / .068));
  // Tall soft boxes and white pin reflections on the crystal shell.
  float a = r.x + .095 * r.y + .047 * sin(p.y * 4. + p.x * .5) + .017 * sin(p.z * 6. + p.x * 8.);
  float hi = .58 * ga((a + .848) / .085) + .59 * ga((a - .869) / .125) +
             .35 * ga((a - .692) / .036) + .127 * ga((a + .64) / .052);
  c += color * hi * (.14 + .65 * rim + .33 * smoothstep(.0, .72, r.z));
  c += V(.88, .95, 1) * (.24 * ga((r.y + .824) / .088) + .16 * ga((r.y + .68) / .036)) *
       (.33 + .61 * rim);
  c += ice * .055 * ga((n.x - .46) / .37);
  c += V(.77, .9, 1) * .18 * ga((cosT - .29) / .12);
  // Ionic capillaries, animated in joint space. Gold cores, electric blue refraction.
  float sign = b[0].w;
  float2 w = proj(b[1].xyz);
  float2 wrist = w + float2(.01, -.64);
  float2 posB = pos + .037 * float2(n.x, n.y);
  float hot = 0., veins = 0., power = 0., edge = .0;
  V light = 0;
  for (int j = 0; j < 5; j++) {
    Params f = b + 2 + 4 * j;
    float4 k = b[22 + j];
    float tr = k.x;
    float2 tip = proj(f[3].xyz), a0 = proj(f[0].xyz), m = proj(f[1].xyz), q = proj(f[2].xyz);
    float off = (float(j) - 2.) * sign;
    float2 seed = wrist + float2(.085 * off, 0.);
    float2 delta = a0 - seed;
    float fwd = saturate(dot(posB - seed, delta) / max(1e-8f, dot(delta, delta)));
    float2 walk = seed + fwd * delta;
    float2 L = float2(-delta.y, delta.x) / max(1e-5f, length(delta));
    float arc = sin(fwd * M_PI_F) * (.23 * off + .085 * cos(5. * fwd + off + time));
    float2 v = posB - walk;
    float lateral = dot(v, L) - arc;
    float r = length(v - L * arc);
    float d = min(line(posB, a0, m), min(line(posB, m, q), line(posB, q, tip)));
    float strength = ga(k.z / .36) + .74 * ga(k.w / .14);
    float lightUp = ga((fwd - (.26 - k.w) * 4.35) / .22) + ga((fwd - 1. - k.z * 4.) / .38);
    float subs = min(d, r);
    float scatter = sin(18. * fwd + off * 3. + 1.7 * time);
    float wv = wire(subs, .012) * (.118 + .31 * tr + .61 * lightUp) +
               wire(lateral + .057 * sin(4.5 * fwd + off) + .043 * scatter, .009) *
                   (.115 + strength * .12) * sin(fwd * M_PI_F);
    float g = length(posB - tip);
    float veinF = wire(d, .016) * (.07 + .42 * strength);
    veins = max(veins, wv + veinF);
    hot += .72 * tr * (.48 * ga(g / .23) + .076 * ga(g / .66) + .64 * ga(g / .076));
    float2 tl = posB - tip;
    light += tr * tint * (.225 * ga(g / .64) + .16 * ga(d / .21));
    light += mix(tint, V(1, .96, .81), .68) * star(tl, .17) * ga(k.z / .154) * .77;
    float join = length(posB - a0);
    light += mix(tint, gold, .36) * ga(join / .32) * (.086 + .15 * strength);
    power += tr;
    edge = max(edge, strength * ga(g / 1.26));
  }
  float2 carpus = posB - wrist;
  float sy = carpus.y, sx = carpus.x;
  float filament = 0.;
  for (int k = 0; k < 7; k++) {
    float u = float(k) - 3.;
    float center = u * .081 + (.23 + .032 * u) * sin(sy * (1.65 + .14 * u) + time * .68 + u * .53) +
                   .08 * sy * sign;
    filament +=
        wire(sx - center, .009 + .003 * hash(u)) * (.34 + .32 * sin(sy * 3.0 + time * 4. - u));
  }
  float arc = sy + .62 - .37 * sq(sx + .09 * sign) + .28 * sx * sign;
  float ring = (wire(arc, .027) + .5 * wire(arc + .078, .011)) * ga(sx / .95);
  V fiber = mix(gold, tint, .20) * veins +
            mix(gold, ice, .49 + .42 * sin(sy * 2.)) * filament * smoothstep(-.49, .085, sy) * .76;
  c += fiber * (.90 + .35 * min(power, 2.f)) + gold * (.43 + .19 * power) * ring + light +
       V(1, .86, .65) * hot;
  c += tint * edge * (.17 + .35 * rim) + V(.16, .54, .88) * wire(a - .57, .018) * .40;
  c += color * .32 * wire(a + .73, .028) +
       V(.63, .9, 1) * .61 * wire(r.y + .74 + .03 * r.x, .018) * smoothstep(-.1, .78, r.z);
  c = mix(c, V(.98, .99, 1), fres * .35);
  return c;
}
float whiteDepth(float y, float press) { return y / (1. + .56193 * press * .34 / 6.15); }
float blackDepth(float y, float press) { return (y + .56193 * .465) / (1. + .56193 * .17 * press / 3.91); }

#if PF_TEXTURE_OUTPUT
float keyGlyph(texture2d<float> names, int tile, float2 p, float2 size) {
  float2 uv = p / size + .5;
  if (any(uv < 0.) || any(uv > 1.)) return 0.;
  constexpr sampler linearFilter(filter::linear);
  return names.sample(linearFilter, float2((tile + uv.x) / 16., uv.y)).r;
}

// Use board coordinates (including the off-center black keys), not screen columns.
// Composite after the glass and palette passes so a bright fingertip can't wipe out a label.
V keyLegend(V c, float2 pos, Params A, texture2d<float> names) {
  float y = pos.y / .872;
  if (y < 1.4 || y > 6.3) return c;
  bool black = y < 3.9;
  // Index from C0, not C4: A0 is column 5 and C8 is column 56.
  int column = int(floor(pos.x + (black ? 28. : 28.5)));
  if (column < 5 || column > 56) return c;
  float4 key = A[8 + 2 * (column - 3) + int(black)];
  if (key.x < .5) return c;
  float2 p = float2(pos.x - key.y, black ? blackDepth(y, key.z) - 2.55 : whiteDepth(y, key.z) - 5.36);
  float2 halfSize = black ? float2(.284, .69) : float2(.435, .53);
  if (any(abs(p) > halfSize + .05)) return c;
  int letter = column % 7;
  float ink;
  if (black) {
    ink = keyGlyph(names, letter, p + float2(0., .29), float2(.47, .59)) +
          keyGlyph(names, 15, p - float2(0., .31), float2(.41, .55));
  } else if (letter == 0) {
    int octave = column / 7;
    ink = keyGlyph(names, 6 + octave, p - float2(.215, .082), float2(.34, .58)) +
          keyGlyph(names, 0, p + float2(.174, 0.), float2(.43, .75));
  } else {
    ink = keyGlyph(names, letter, p, float2(.55, .75));
  }
  float2 d = abs(p) - halfSize + .115;
  float dist = length(max(d, float2(0.))) + min(max(d.x, d.y), 0.f) - .115;
  float aa = .65 / A[0].z;
  float plate = 1. - smoothstep(-aa, aa, dist);
  V dark = V(.035, .052, .103), light = V(.94, .97, 1.);
  float hit = saturate(abs(key.w));
  V accent = key.w > 0. ? V(.79, .64, 1.) : V(1., .71, .34);
  V base = mix(black ? dark : light, accent, hit);
  c = mix(c, base, plate * mix(black ? .68 : .38, 1., hit));
  return mix(c, black && hit < .45 ? light : dark, saturate(ink));
}
#endif

V board(float2 pos, Params A) {
  float x = pos.x, y = pos.y / .872;
  int k = clamp(int(floor(x + .5)), -23, 28);
  float dx = x - k;
  float4 wk = A[8 + 2 * (k + 25)];
  float whiteY = whiteDepth(y, wk.z);
  float v = whiteY;
  float shade = 1.;
  V glow = 0;
  if(A[4].x > .5) contact(float2(x, y), A, A + 120, shade, glow);
  if(A[4].x > .5) contact(float2(x, y), A, A + 152, shade, glow);
  V bg = V(.026, .029, .046) + V(.067, .072, .092) * ga((y - 6.88) / .15) +
         V(.036, .049, .079) * ga((y - 7.25) / .082) + V(.05, .063, .103) * ga((y - 7.29) / .022);
  if (x < -23.5 || x > 28.5) return bg + V(.027, .031, .048) * ga((abs(x-2.5)-26.10) / .11);
  V c = bg;
  float gx = abs(dx);
  float side = smoothstep(.469, .499, gx + .033 * ga((v - 6.15) / .043));
  V clr = wk.w > 0 ? treble(A) : amber;
  float active = abs(wk.w);
  if (v < 6.56) {
    c = mix(V(.173, .197, .297), V(.623, .676, .795), smoothstep(-.4, 5.87, v));
    c += .069 * ga((v - 5.75) / 1.74);
    c *= 1. - .34 * ga(v / 1.65);
    c += .045 * ga((dx + .434) / .031);
    c += .039 * ga((dx - .418) / .021);
    c = mix(c, clr * (.76 + .25 * saturate(v / 5.)) + V(.13, .09, .14) * ga((v - 5.) / 1.3),
            saturate(active));
    if (v > 6.15)
      c = mix(V(.297, .314, .374), clr * .87, saturate(active)) *
          (1. - .47 * smoothstep(6.12, 6.58, v));
    c += V(.137, .14, .155) * ga((v - 6.113) / .032) +
         clr * active * (.49 * ga((v - 6.15) / .095) + .38 * ga((v - 6.32) / .19));
    c *= 1. - .79 * side;
    if (v > 6.49)
      c *= 1. - .7 * smoothstep(6.49, 6.57, v);
  }
  for (int i = k - 1; i <= k; i++) {
    float4 bk = A[9 + 2 * (i + 25)];
    if (bk.x < .5)
      continue;
    float u = x - bk.y;
    float ab = abs(u) + .03 * ga((y - 3.89) / .06);
    float bv = blackDepth(y, bk.z);
    float ba = abs(bk.w);
    V bc = bk.w > 0 ? treble(A) : amber;
    c *= 1. - .48 * ga(max(0.f, abs(u - .057) - .263) / .118) * ga(max(0.f, y - 3.97) / .17);
    c += bc * ba * .245 * ga(u / .465) * ga(max(0.f, y - 3.87) / .48);
    if (ab < .297 && y < 3.92 + .035 * wk.z) {
      V dark = V(.029, .034, .068) + V(.069, .084, .144) * (.35 + ga((bv - 2.71) / .94));
      dark += .067 * ga((u + .164) / .15);
      dark += .027 * ga((u - .168) / .042);
      dark += .10 * ga((bv - 3.83) / .03);
      dark *= 1. - .5 * smoothstep(.23, .29, ab);
      dark += .139 * ga((ab - .231) / .023);
      dark *= 1. - .71 * smoothstep(3.83, 3.945, bv);
      c = mix(dark, bc * (.80 + .24 * saturate(bv / 4.)) + V(.102, .08, .132) * ga(u / .18),
              saturate(ba));
      c += ba * bc * (.42 * ga((bv - 3.89) / .08) + .34 * ga((bv - 4.01) / .23));
      c *= 1. - .56 * smoothstep(.274, .303, ab);
    }
  }
  if (y < .22)
    c = mix(V(.179, .026, .046), c, smoothstep(.06, .29, y));
  c *= .65 + .35 * smoothstep(.0, .85, y);
  // Local reflections in the piano lacquer, plus a caustic on neighboring key edges.
  for (int j = max(-23, k - 2); j <= min(28, k + 2); j++)
    for (int m = 0; m < 2; m++) {
      float4 kn = A[8 + 2 * (j + 25) + m];
      float radiance = abs(kn.w);
      if (radiance < .005)
        continue;
      V col = kn.w > 0 ? treble(A) : amber;
      float distanceX = abs(x - kn.y);
      float fr = m == 0 ? 6.20 : 3.85;
      c += col * radiance *
           (.132 * ga(distanceX / .97) * ga(max(y - fr, 0.f) / .69) +
            .27 * ga(distanceX / .63) * ga((y - fr) / .41));
      c += col * radiance * .135 * ga(distanceX / .74) * ga((y - 6.94) / .31);
    }
  return c * shade + glow * .81;
}
kernel void draw(texture2d<float, access::read> geometry [[texture(0)]],
                 uint2 gid [[thread_position_in_grid]], Params A [[buffer(0)]],
#if PF_TEXTURE_OUTPUT
                 texture2d<float, access::write> dst [[texture(1)]],
                 texture2d<float> keyNames [[texture(2)]],
#else
                 device uchar4 *dst [[buffer(1)]],
#endif
                 device const uchar *sheet [[buffer(2)]]) {
  int W = int(A[0].x), H = int(A[0].y);
  if (gid.x >= uint(W) || gid.y >= uint(H)) return;
  float2 uv = (float2(gid) + .5) / float2(W, H);
  float S = A[0].z;
  float time = A[1].x;
  float2 pos =
      float2((uv.x - .5) * W / S + A[0].w, ((uv.y - A[3].x) * H + (uv.x - .5) * W * .023) / S);
  // A slight perspective taper toward the fallboard; the score has its own projection.
  pos.x = A[0].w + (pos.x - A[0].w) / (1. + .0115 * max(0.f, pos.y));
  float edge = pos.y;
  float2 loc = float2(uv.x, .448 + (uv.y - A[3].x) * H / (W * .5625) + (uv.x - .5) * .041);
  int style = int(A[3].y); bool fxOn = A[3].z > .5; bool showScore = A[3].w > .5;
  V c =
      V(.008, .011, .031) + V(.036, .048, .105) * ga((uv.x - .47) / .55) * ga((uv.y - .34) / .285);
  if (edge >= 0) {
    c = board(pos, A);
    float4 g = geometry.read(gid);
    if (A[4].x > .5 && abs(g.w) > .01) {
      float ed = 0.;
      int r = max(1, W / 1400);
      for (int j = 0; j < 4; j++) {
        int2 off = int2(j == 0 ? 1 : j == 1 ? -1 : 0, j == 2 ? 1 : j == 3 ? -1 : 0);
        float4 nn = geometry.read(uint2(clamp(int2(gid) + off * r, int2(0), int2(W - 1, H - 1))));
        ed = max(ed, smoothstep(.15, 1.15, abs(nn.w - g.w)));
      }
      c = handShade(pos, A + (g.w > 0 ? 152 : 120), c, A[1].w, g, A, ed);
    }
  } else {
    float fx = uv.x, fy = loc.y;
    // Dark indigo sky. Subtle aurora behind notation, flowing below the bass staff.
    float veil = fy - .403 + .024 * sin(fx * 9. + time * .73) + .016 * cos(fx * 5. - .52 * time);
    c += V(.017, .061, .103) * ga(veil / .035) +
         V(.053, .010, .072) * ga((veil + .016 * sin(20. * fx + time)) / .057);
    for (int layer = 1; layer <= (fxOn ? (style==3 ? 5 : 3) : 0); layer++) {
      float2 st = loc * float2(99., 55.) / float(layer) + float2(.21, -.39) * time * float(layer);
      float2 cell = floor(st);
      float hv = hash(dot(cell, float2(41.17, 5.21)) + float(layer));
      if (hv > .858) {
        float2 dp = fract(st) - float2(.18 + .64 * hash(hv * 192.), .18 + .64 * hash(hv * 315.));
        float d = length(dp) * layer;
        float br = .36 + .29 * sin(hv * 188. + time * (.77 + hv));
        c += mix(V(.44, .64, 1), V(.94, .73, .44), hash(hv * 87.)) * br *
             (ga(d / .056) + .144 * ga(d / .153));
      }
    }
    c += V(.115, .151, .238) * ga((edge + .31) / .061) +
         V(.327, .359, .495) * ga((edge + .329) / .014);
    c += V(.016, .034, .057) * ga((edge + .37) / .21);
    c *= 1. - .74 * ga((edge + .116) / .088);
  }
  float m = smoothstep(-.016, .016, A[1].z * 1.18 - .09 - uv.x);
  float mask = 0.;
  if (showScore && loc.y >= 0 && loc.y < .422 && A[1].w < .5) {
#if PF_TEXTURE_OUTPUT
    // iOS rasterizes the score at its projected height. A full portrait-plane
    // mask would skip more than two rows per pixel and break thin staff lines.
    float sy = loc.y * (float(W) * .5625f) - .5;
#else
    float sy = loc.y * H - .5;
#endif
    int k = int(max(0.f, floor(sy))) * W + gid.x;
    float a = fract(sy);
    float val = mix(float(sheet[k]), float(sheet[k + W]), a);
    k += W * H;
    float val2 = mix(float(sheet[k]), float(sheet[k + W]), a);
    mask = mix(val, val2, m) / 255.;
    c = mix(c, V(.905, .932, 1.), pow(mask, .90f));
  }
  if (showScore && fxOn && A[1].w < .5) {
    float2 pix = loc * float2(1., .5625);
    for (int j = 0; j < int(A[1].y); j++) {
      float4 ev = A[200 + j * 2], info = A[201 + j * 2];
      float dt = ev.w;
      float side = info.y;
      V hue = info.w < 0. ? V(.13, .89, 1.) : (side > 0 ? treble(A) : amber);
      V core = mix(hue, V(1, .947, .82), .72);
      float2 a = ev.xy * float2(1., .5625);
      float2 b = float2(.5 + (ev.z - A[0].w) * S / W, .450 * .5625);
      float2 diff = b - a;
      float2 delta = pix - b;
      float d = length(pix - a);
      // Track the notehead through the page wipe. Testing the pixel being
      // shaded would cut a moving ribbon off halfway along its path.
      float atNote = smoothstep(-.016, .016, A[1].z * 1.18 - .09 - ev.x);
      float visible = info.z < 0. ? 0. : (info.z > .5 ? atNote : 1. - atNote);
      float flash = info.x;
      // The travelling ribbon may anticipate a strike, the impact must not.
      float burst = ga((dt - .014) / .068) * smoothstep(-.014, .0, dt) * saturate(flash * 2.);
      float boot = smoothstep(-.32, -.204, dt) * (1. - smoothstep(.015, .197, dt));
      // Bowed twin ribbons. The bright leading packet reaches the fallboard at the attack.
      if (boot > .0001 && loc.y < .515) {
        float2 perp = normalize(float2(-diff.y, diff.x));
        float u = saturate(dot(pix - a, diff) / dot(diff, diff));
        float phase = ev.z * .81 + side * 1.5;
        float attack = saturate((dt + .283) / .283);
        float arc = sin(M_PI_F * u) * (.016 + .046 * abs(diff.x)) * side;
        float2 q = pix - (a + diff * u + perp * arc);
        float D = length(q);
        float wave = sin((8. + 2. * side) * u - 7. * dt + phase) * sin(M_PI_F * u);
        float d2 = length(q + perp * .0062 * wave);
        float head = ga((u - attack) / .135);
        float tail = ga((u - attack + .17) / .27);
        float taper = 1. - smoothstep(attack, attack + .061, u);
        c += boot * visible * (1. - .90 * mask) * taper *
             (hue * (.34 + .57 * head + .29 * tail) * wire(D, .00084) +
              core * .45 * head * wire(D, .00038) + .43 * hue * wire(d2, .00049) * (.43 + tail));
        float2 lead = pix - a - attack * diff -
                      perp * (sin(M_PI_F * attack) * (.016 + .046 * abs(diff.x)) * side);
        c += visible * boot * (1. - mask * .81) *
             (.78 * core * star(lead, .0032) + hue * .23 * ga(length(lead) / .011));
      }
      if (abs(delta.x) < .135 && abs(delta.y) < .19) {
        // Reflected beam and an expanding wave on the polished rim.
        float atten = flash * .49 + burst * .50;
        c += hue * atten *
             (.49 * ga(delta.x / .012) * ga(delta.y / .078) +
              .37 * ga(delta.x / .53e-1) * ga(delta.y / .014));
        c += core * (flash * .76 + burst) * star(delta, .0064) +
             hue * ga(delta.x / .080) * ga(delta.y / .00075) * burst * .80;
        c += core * burst * ga(delta.x / .00082) * ga(delta.y / .033) * .77;
        float rr = length(delta * float2(.62, 2.46));
        c += hue * wire(rr - .007 - .14 * max(0.f, dt), .00062) * smoothstep(-.004, .019, dt) *
             ga(dt / .147) * .65;
        // Each spark has its own continuous ballistic trajectory, seeded only from the event.
        if (dt > .0 && dt < .63) {
          for (int z = 0; z < 19; z++) {
            float seed = ev.z * 17. + ev.x * 68. + float(z) * 7.3;
            float h = hash(seed);
            float k = hash(seed + 1.);
            float age = dt - .037 * k;
            float2 vel = float2((h - .5) * .205, -.042 - .286 * k);
            float2 offset = vel * age + float2(0, .249 * age * age);
            float2 dr = delta - offset;
            float amp = ga(age / (.155 + .19 * h)) * smoothstep(.0, .013, age) *
                        (1. - smoothstep(.47, .62, dt));
            float width = .00052 + .00071 * hash(seed + 2.);
            float sp = length(dr) / width;
            float trail = line(dr, float2(0.), -.031 * (vel + float2(0, .498 * age)));
            c +=
                (core * ga(sp) + hue * .26 * ga(sp * .28) + .36 * hue * ga(trail / (.48 * width))) *
                amp * (1. - mask * .82);
          }
        }
      }
      float glow = flash * visible;
      c = mix(c, hue * 1.04 + V(.18, .13, .115), saturate(mask * glow * ga(d / .010) * 1.40));
      c += glow * (hue * (.47 * ga(d / .008) + .09 * ga(d / .018)) + core * .41 * ga(d / .0035));
      c += core * burst * star(pix - a, .004) * visible;
    }
  }
  // On the sustained closing chord, two families of travelling waves bloom,
  // cross at the middle of the keybed and dissolve into the decay of the piano.
  float tailTime = time - A[2].x;
  if (fxOn && tailTime > 0. && tailTime < 2.18 && loc.y > .29 && loc.y < .61 && A[1].w < .5) {
    float x = loc.x;
    float y = (loc.y - .445) * .5625;
    float life = smoothstep(.0, .20, tailTime) * (1. - smoothstep(.65, 2.12, tailTime));
    float width = 1. - smoothstep(.32, .49, abs(x - .5));
    V cape = 0.;
    for (int l = 0; l < 2; l++) {
      float dir = l == 0 ? 1. : -1.;
      float u = l == 0 ? x : 1. - x;
      float head = .139 + tailTime * .83;
      float envelope = life * (1. - smoothstep(head - .05, head + .045, u)) *
                       (.49 + .51 * ga((head - u) / .315)) * width;
      float amp = (.012 + .011 * ga((tailTime - .68) / .32)) * width;
      V hue = l == 0 ? amber : violet;
      V tint = mix(hue, ice, .27 * smoothstep(.38, .8, u));
      for (int j = 0; j < 8; j++) {
        float k = float(j) / 7.;
        float phase = (10.5 + 3.5 * k) * u - 3.40 * tailTime + dir * 1.13 + k * 1.3;
        float h = amp * (.62 * sin(phase) + .32 * sin(23. * u + dir * tailTime * 2. + k * 2.)) -
                  .0095 - k * .007;
        float f = y - h;
        cape += tint * envelope *
                ((j == 0 ? .79 : .212) * wire(f, j == 0 ? .00046 : .00022) + .025 * ga(f / .0055));
        if (j == 0)
          cape += mix(tint, V(1.), .52) * envelope * star(float2(u - head, f), .004);
      }
      float id = floor(119. * u);
      float tx = (id + .13 + .74 * hash(id + dir)) / 119.;
      float age = tailTime - (tx - .139) / .83;
      float twinkle = hash(id * dir + 73.);
      float2 r = float2(u - tx, y + .005 + age * (.018 + .063 * twinkle));
      cape += mix(tint, V(1), .52) * width * life * ga((age - .27) / .36) *
              smoothstep(0., .05, age) * star(r, .00092 + .0013 * twinkle) *
              (.54 + .46 * sin(age * 18. + id));
    }
    c += cape * (1. - mask * .97) * smoothstep(.29, .35, loc.y);
  }
  // On tall canvases use the additional space for a real-time falling piano roll.
  float horizon = A[3].x - (showScore ? .262 : .001) * W/H;
  if (horizon>.10 && uv.y < horizon && fxOn) {
    float height = horizon - A[4].z;
    float yy = (horizon - uv.y) / max(.001f,height);
    float fade = smoothstep(0.,.095,yy)*(1.-smoothstep(.82,1.,yy));
    float lane = (uv.x-.5)*W/S+A[0].w;
    V beams = V(.036,.067,.126)*ga((fract(lane+.5)-.5)/.025);
    for(int j=0; j<int(A[4].y); j++) {
      float4 nt=A[1024+j];
      float dx=lane-nt.x; if(abs(dx)>1.25)continue;
      float dist = length(float2(dx,max(0.f,max(nt.y-yy, yy-nt.z))*height*H/S));
      V hue=nt.w>0.? treble(A):amber;
      beams += (hue*(.75*ga(dist/.20)+.24*ga(dist/.53)) + V(.50)*ga(dist/.074))*abs(nt.w);
    }
    c+=fade*beams;
  }
  if (H>=W) {
    float low=smoothstep(.734,.867,uv.y); c=mix(c,V(.011,.016,.042),low);
    float d=abs(uv.y-.941)*H/W;
    float u=saturate((uv.x-.105)/.79);
    if (uv.x>.105 && uv.x<.895) c+=ga(d/.0012)*(u<A[4].w?mix(amber,violet,u):V(.14,.15,.21));
    c+=mix(amber,violet,u)*.9*star(float2(uv.x-.105-.79*A[4].w,d),.003);
  }
  // Palettes operate in linear light before the shoulder, keeping key contrast.
  float l=dot(c,V(.26,.63,.11));
  if (style==1) {
    float warmth=saturate(abs(c.b-c.r)*2.+abs(c.g-c.b)+.16);
    c=mix(l*V(1.06,.98,.86),V(1.58,.91,.32)*l+V(.83,.24,.015)*max(0.f,c.r-c.b),warmth);
    c+=V(.34,.23,.09)*smoothstep(.65,1.,l);
  } else if (style==2) {
    c=V(.84*c.b+.16*c.r,.14*c.b+.85*c.r,c.g*.68+c.b*.65);
    c=mix(V(l),c,1.46f); c+=V(.016,.005,.034)*(.6+.4*sin(uv.y*H*2.7));
  } else if(style==3) {
    c=V(.66*c.r+.31*c.b,1.08*c.g+.21*c.r,.68*c.b+.46*c.g);
    if(edge<0.)c+=V(.015,.083,.092)*ga((loc.y+.15*sin(uv.x*6.+time*.31)-.16)/.13);
  } else if(style==4) {
    float paper=1.-saturate(l*1.14);
    c=edge<0.?mix(V(.045,.078,.13),V(.92,.93,.96),paper):mix(V(.014,.023,.052),V(1.07,1.09,1.13),saturate(l*1.27));
    c+=V(.08,.015,-.08)*max(0.f,c.r-c.b);
  } else if(style==5) {
    c=V(1.32*c.r+.42*c.b,c.g*.63+.34*c.r,c.b*.35+.31*c.g)+V(.31,.23,.28)*smoothstep(.58,.86,l);
    if(edge<0.)c+=V(.114,.014,.003)*ga((edge+.48)/1.7);
  }
  // Additional voices: mark the rail, not a depressed key. Keep the
  // indicator independent of the palette, sheet and decorative FX switches.
  if (A[2].y > .5 && abs(edge + .25) < .5) {
    for (int j = 0; j < int(A[1].y); ++j) {
      float4 info = A[201 + 2 * j];
      if (info.w >= 0. || info.x <= .001) continue;
      float2 offset = float2(pos.x - A[200 + 2 * j].z, edge + .25);
      float radius = length(offset);
      float dotMask = 1. - smoothstep(.085, .16, radius);
      c = mix(c, V(.12, .95, 1.), saturate(info.x) * dotMask);
      c += V(.02, .48, .62) * ga(radius / .25) * info.x;
    }
  }
  c = min(c, V(.74)) + V(.28) * (1. - exp(-max(V(0.), c - .74) / .30));
  c *= 1. - .182 * pow(length((uv - .5) * float2(1.31, 1.15)), 2.f);
  c += .004 * (fract(sin(dot(float2(gid), float2(12.9898, 78.233))) * 43758.5453) - .5);
#if PF_TEXTURE_OUTPUT
  if (!is_null_texture(keyNames)) c = keyLegend(saturate(c), pos, A, keyNames);
  dst.write(float4(saturate(c), 1.), gid);
#else
  dst[gid.y * W + gid.x] = uchar4(uchar3(saturate(c) * 255. + .5), 255);
#endif
}
