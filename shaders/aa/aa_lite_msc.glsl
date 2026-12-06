// aa_lite_msc4.glsl v4.3 - for MPV-SW-Capture - By TyRaS-SW
// Stronger anti-aliasing for STAIR STEPS OF SEVERAL PIXELS (3-4 px, typical of
// a console image scaled up to the capture size). 17 reads on the luma plane
// for most pixels (flat areas and protected text exit after 8), 21 on edges.
//
// v4.3 - fixes the dotted "dirt" around text and HUD:
//   * MAXEDGE protection now uses the contrast (max - min) of the 9 samples
//     instead of the gradient at the pixel. The gradient flickered from pixel
//     to pixel along curved contours, so the protection had holes (the dots).
//   * Pixels with no edge within 2 px are skipped (the Sobel reads SCALE px
//     away, so it used to fire on a ring around every strong edge).
//   * The result is limited to the min/max of the pixels within 2 px, so the
//     blend can never create a value darker/brighter than its surroundings.
//
// Tuning guide (change one value at a time):
//   Steps still visible, long ..... raise SPAN (up to 12)
//   Steps still visible, 4+ px .... raise SCALE (3.0, 3.5)
//   Low contrast edges jagged ..... lower THRESHOLD (0.01)
//   Image looks soft / waxy ....... raise THRESHOLD (0.05), lower SPAN (5) or STRENGTH (0.7)
//   Corners / thin details round .. lower SPAN (4-5) or lower SCALE (2.0)
//   Text / HUD still distorted .... lower MAXEDGE (0.10)
//   Strong game edges not smoothed  raise MAXEDGE (0.20; 1.0 = no protection,
//   text gets distorted)

//!PARAM STRENGTH
//!DESC Blend amount along the edge (0 = off, 1 = full)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
1.0

//!PARAM THRESHOLD
//!DESC Minimum edge gradient to act on, full effect at twice this value (0.02 is about 5 levels of 255)
//!TYPE float
//!MINIMUM 0.005
//!MAXIMUM 0.5
0.02

//!PARAM SPAN
//!DESC Reach of the blend along the edge on each side, in pixels
//!TYPE float
//!MINIMUM 1.0
//!MAXIMUM 12.0
8.0

//!PARAM SCALE
//!DESC Distance in pixels at which the edge direction is measured; about the length of one stair step
//!TYPE float
//!MINIMUM 1.0
//!MAXIMUM 6.0
2.5

//!PARAM MAXEDGE
//!DESC Edges with a contrast (brightest minus darkest sample around the pixel) above this are left alone (protects text / HUD); fades out at 1.7x this value
//!TYPE float
//!MINIMUM 0.1
//!MAXIMUM 1.0
0.15

//!HOOK LUMA
//!BIND HOOKED
//!DESC msc aa lite v4.3
//!WHEN STRENGTH

vec4 hook() {
	float c = HOOKED_texOff(vec2(0.0)).x;

	// Sobel gradient at SCALE pixels (8 reads), averaged to luma per pixel
	float R = SCALE;
	float nw = HOOKED_texOff(vec2(-R, -R)).x;
	float nn = HOOKED_texOff(vec2( 0.0, -R)).x;
	float ne = HOOKED_texOff(vec2( R, -R)).x;
	float ww = HOOKED_texOff(vec2(-R,  0.0)).x;
	float ee = HOOKED_texOff(vec2( R,  0.0)).x;
	float sw = HOOKED_texOff(vec2(-R,  R)).x;
	float ss = HOOKED_texOff(vec2( 0.0,  R)).x;
	float se = HOOKED_texOff(vec2( R,  R)).x;

	float gx = ((ne + 2.0 * ee + se) - (nw + 2.0 * ww + sw)) * 0.25;
	float gy = ((sw + 2.0 * ss + se) - (nw + 2.0 * nn + ne)) * 0.25;
	float mag = length(vec2(gx, gy));

	// Contrast of the whole neighbourhood: stable from pixel to pixel, unlike
	// the gradient. For a clean edge it equals the step height.
	float hi9 = max(max(max(c, nw), max(nn, ne)), max(max(ww, ee), max(sw, max(ss, se))));
	float lo9 = min(min(min(c, nw), min(nn, ne)), min(min(ww, ee), min(sw, min(ss, se))));
	float contrast = hi9 - lo9;

	float gate = smoothstep(THRESHOLD, 2.0 * THRESHOLD, mag)
	           * (1.0 - smoothstep(MAXEDGE, 1.7 * MAXEDGE, contrast));
	if (gate <= 0.0)
		return vec4(c, 0.0, 0.0, 1.0);

	// Is there really an edge within 2 px of this pixel? (4 reads). The range
	// found here also limits the result below.
	float a = HOOKED_texOff(vec2( 0.0, -2.0)).x;
	float b = HOOKED_texOff(vec2( 0.0,  2.0)).x;
	float l = HOOKED_texOff(vec2(-2.0,  0.0)).x;
	float r = HOOKED_texOff(vec2( 2.0,  0.0)).x;
	float lmax = max(max(c, a), max(b, max(l, r)));
	float lmin = min(min(c, a), min(b, min(l, r)));

	gate *= smoothstep(THRESHOLD, 2.0 * THRESHOLD, lmax - lmin);
	if (gate <= 0.0)
		return vec4(c, 0.0, 0.0, 1.0);

	// Edge tangent = perpendicular to the gradient
	vec2 t = vec2(-gy, gx) / max(mag, 1e-6);

	// Gaussian average along the tangent: centre + 4 samples on each side
	float acc = c;
	float wsum = 1.0;
	for (int i = 1; i <= 4; i++) {
		float w = exp(-float(i * i) * 0.125);   // sigma = 2 samples
		vec2 d = t * (SPAN * float(i) * 0.25);
		acc  += w * (HOOKED_texOff( d).x + HOOKED_texOff(-d).x);
		wsum += 2.0 * w;
	}
	float o = acc / wsum;

	// Never darker/brighter than the pixels within 2 px
	o = clamp(o, lmin, lmax);

	return vec4(c + (o - c) * STRENGTH * gate, 0.0, 0.0, 1.0);
}
