class_name MatLib
extends RefCounted
## Procedural material library.
##
## Everything is generated in-engine from FastNoiseLite, so there are no texture
## downloads and no licensing questions. The whole look hangs off two ideas:
##   - the roads are WET, which means low roughness and a strong environment
##     reflection, and that single decision is most of the "night street" feel
##   - light sources are mostly warm sodium with a cool moon fill, which is what
##     makes a tropical night look tropical rather than generic

const SODIUM := Color(1.0, 0.63, 0.24)      ## orange-vapour street lighting
const MERCURY := Color(0.72, 0.85, 1.0)     ## cooler shop / flood lights
const MOON := Color(0.42, 0.56, 0.86)       ## the only real light source here
const NEON_PINK := Color(1.0, 0.24, 0.55)
const NEON_CYAN := Color(0.2, 0.95, 0.95)


## Seamless procedural noise texture.
static func noise_tex(size: int, freq: float, octaves: int, seed_v: int,
		as_normal: bool = false) -> NoiseTexture2D:
	var n := FastNoiseLite.new()
	n.seed = seed_v
	n.frequency = freq
	n.fractal_octaves = octaves
	n.fractal_lacunarity = 2.0
	n.fractal_gain = 0.5
	var tex := NoiseTexture2D.new()
	tex.width = size
	tex.height = size
	tex.seamless = true
	tex.mipmaps = true
	tex.as_normal_map = as_normal
	tex.noise = n
	return tex


## Wet asphalt. The star of the show: low roughness, strong normal detail for
## the aggregate, and a slight sheen so sodium lights smear along it.
##
## `seed` exists because the tarmac is triplanar: the grain is sampled from world
## position, so every square metre of road shows the same 16.7 m tile of it and the
## repeat is a grid across the whole map. Per-mesh UV offsets cannot break that -
## the shader never reads them - so the only lever is a different material, and
## `seed` moves the noise without moving the mean: variants differ in grain, not
## in brightness, which is what stops the road looking blotchy instead of tiled.
static func wet_asphalt(uv_scale: float = 0.06, seed: int = 0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	# Real tarmac reflectance, and the reason this value is *low* is the mipmaps
	# in `noise_tex`. Without them the 5-octave normal map was sampled per pixel
	# with nothing to average it, so every pixel picked a different facet
	# direction: the road's diffuse `N·L` averaged low and it read as near-black,
	# with the odd stray facet catching a streetlight as gold glitter. It looked
	# like a wet road because the *aliasing* looked like water.
	#
	# A previous value of 0.105 was a deliberate lift past real tarmac to keep
	# that black road visible. With the normals fixed, the road receives the
	# lamps' light properly and that lift blew the surface to pure white -
	# measured rgb(255,255,217) against a baseline of rgb(19,5,4). Real wet
	# asphalt is very dark, so 0.05 is both the honest number and the one that
	# lets the lane paint and the lamp pools read against it.
	m.albedo_color = Color(0.05, 0.051, 0.058)
	# Wet tarmac is a mirror with a rough patch here and there, and the texture
	# drives that variation.
	#
	# Roughness is the number most easily got wrong here, in both directions. It
	# *widens* the specular lobe, so with 1280 shadowless lamps on the map every
	# increase makes every lamp contribute more: 0.34 turned a straight road into
	# one blown sheet. Low roughness is kept deliberately - the anti-aliasing job
	# belongs to the mipmaps, not to a roughness that costs brightness.
	#
	# Godot *multiplies* roughness by this texture and a raw FastNoiseLite averages
	# ~0.5, so feeding it raw would drive roughness to near zero in places and
	# leave isolated mirror patches. Re-ranged to 0.72-1.0 it breaks the
	# reflection up without ever going that low: wet patches are a floor on
	# glossiness, not the other way round.
	m.roughness = 0.11
	m.roughness_texture = noise_tex(256, 0.55, 4, 37 + seed * 7)
	var wet_ramp := Gradient.new()
	wet_ramp.set_color(0, Color(0.72, 0.72, 0.72))
	wet_ramp.set_color(1, Color(1.0, 1.0, 1.0))
	(m.roughness_texture as NoiseTexture2D).color_ramp = wet_ramp
	m.metallic = 0.0
	# Not 1.0. This scales the dielectric specular reflectance, and at 1.0 the
	# grazing-angle Fresnel that gives a wet road its long reflections also
	# reflects essentially the full sodium glow, so a camera looking along the
	# road rather than down at it lit up white.
	m.metallic_specular = 0.6
	m.uv1_scale = Vector3(uv_scale, uv_scale, uv_scale)
	m.uv1_triplanar = true
	# The aggregate noise *modulates* the albedo, it does not replace it. Fed
	# raw, FastNoiseLite averages ~0.5 and silently halves every value written
	# above. A ramp of 0.72-1.0 keeps the speckle and loses ~14%.
	m.albedo_texture = noise_tex(256, 0.9, 4, 11 + seed * 13)
	var albedo_ramp := Gradient.new()
	albedo_ramp.set_color(0, Color(0.72, 0.72, 0.72))
	albedo_ramp.set_color(1, Color(1.0, 1.0, 1.0))
	var albedo_tex := m.albedo_texture as NoiseTexture2D
	albedo_tex.color_ramp = albedo_ramp
	# 3 octaves at 0.18, not 5 at 0.28. The top two octaves of a 5-octave map are
	# well under a pixel by 20 m out, so they bought aliasing and no shape.
	m.normal_enabled = true
	m.normal_texture = noise_tex(256, 1.6, 3, 23 + seed * 17, true)
	m.normal_scale = 0.18
	# No flat emission. An emissive floor lifts the whole surface evenly and
	# kills the specular contrast that actually makes a road look wet.
	m.emission_enabled = false
	return m


## Dry-ish asphalt for shoulders and the industrial yard.
static func dry_asphalt() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.075, 0.075, 0.08)
	m.roughness = 0.72
	m.uv1_scale = Vector3(0.08, 0.08, 0.08)
	m.uv1_triplanar = true
	m.normal_enabled = true
	m.normal_texture = noise_tex(256, 1.8, 4, 51, true)
	m.normal_scale = 0.4
	return m


## Painted road markings. Emissive so they still read under sodium light and in
## the rain, which is what stops a night road looking unlit.
static func road_paint(colour: Color, wet: bool = true) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = colour
	m.roughness = 0.18 if wet else 0.75
	m.metallic_specular = 1.0
	m.emission_enabled = true
	m.emission = colour
	m.emission_energy_multiplier = 0.10
	return m


## Concrete: kerbs, gutters, driveways, footpaths.
static func concrete(tint: Color = Color(0.26, 0.25, 0.235)) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = tint
	m.roughness = 0.80
	m.uv1_scale = Vector3(0.12, 0.12, 0.12)
	m.uv1_triplanar = true
	m.normal_enabled = true
	m.normal_texture = noise_tex(256, 2.2, 3, 71, true)
	m.normal_scale = 0.25
	return m


## Ground beyond the kerb: tropical grass and bare earth.
static func ground() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.075, 0.105, 0.055)
	m.roughness = 0.95
	m.uv1_scale = Vector3(0.04, 0.04, 0.04)
	m.uv1_triplanar = true
	m.albedo_texture = noise_tex(256, 0.7, 4, 91)
	m.normal_enabled = true
	m.normal_texture = noise_tex(256, 1.2, 3, 103, true)
	m.normal_scale = 0.6
	return m


## Corrugated iron roofing - the defining Queensland surface.
static func corrugated(tint: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = tint
	m.roughness = 0.42
	m.metallic = 0.35
	m.metallic_specular = 0.6
	# Stripes in UV give the corrugation without a texture lookup.
	m.uv1_scale = Vector3(0.5, 0.5, 0.5)
	return m


## Painted / rendered house wall.
static func wall(tint: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = tint
	m.roughness = 0.85
	m.uv1_scale = Vector3(0.1, 0.1, 0.1)
	m.uv1_triplanar = true
	# Albedo speckle as well as a normal map. Flat albedo under a sodium lamp is
	# cardboard: one value across a whole wall, so the only thing giving the
	# surface any variation is the normal map, and a normal map alone reads as
	# relief on a sheet of card. Painted render is patchy - a roller leaves the
	# wall lighter where it was laid down and darker where the weather got it -
	# and that mottle is what stops the flat side of a building reading as a
	# rectangle of colour.
	#
	# Ramped like the tarmac's, for the same reason: fed raw, FastNoiseLite
	# averages ~0.5 and silently halves the tint, which reads as every wall being
	# grubby rather than mottled. 0.74-1.0 keeps the mottle and loses ~13%.
	m.albedo_texture = noise_tex(128, 1.6, 4, 907)
	var wall_ramp := Gradient.new()
	wall_ramp.set_color(0, Color(0.74, 0.74, 0.74))
	wall_ramp.set_color(1, Color(1.0, 1.0, 1.0))
	(m.albedo_texture as NoiseTexture2D).color_ramp = wall_ramp
	m.normal_enabled = true
	m.normal_texture = noise_tex(128, 2.5, 3, 131, true)
	m.normal_scale = 0.15
	return m


## Coconut bark. Its own material rather than `wall()` because the trunks were
## the worst-looking thing in the frame and `wall()` is why: a 0.30 albedo with no
## albedo texture at all is three times the tarmac's 0.105, so under a sodium lamp
## a trunk returns more light than the road it is planted in and renders as a flat
## orange slab - 1621 of them, and the "everything is orange" complaint is mostly
## this. Bark is grey-brown, not orange: the sodium in the frame is supposed to be
## the lamp's, not the material's.
static func palm_bark() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	# A palm trunk is vertical, so it takes the lamp square-on while the road
	# under the same lamp takes it at 25 degrees - and the old wall() albedo of
	# 0.30 returned more light than the tarmac it is planted in, so every trunk
	# rendered as a flat orange slab. Grey-brown and dark enough to lose to the
	# road: under sodium that still reads warm, but as a tree, not a terracotta pole.
	m.albedo_color = Color(0.13, 0.125, 0.112)
	m.roughness = 0.92
	m.uv1_scale = Vector3(0.35, 0.12, 0.35)
	m.uv1_triplanar = true
	# Fed raw, FastNoiseLite averages ~0.5 and silently halves the albedo written
	# above, so the speckle goes through a ramp that keeps the range it looks like
	# it has: 0.62-1.0 is visible fibre without dropping the trunk into the dark.
	m.albedo_texture = noise_tex(256, 2.2, 4, 53)
	var bark_ramp := Gradient.new()
	bark_ramp.set_color(0, Color(0.62, 0.62, 0.62))
	bark_ramp.set_color(1, Color(1.0, 1.0, 1.0))
	(m.albedo_texture as NoiseTexture2D).color_ramp = bark_ramp
	m.normal_enabled = true
	m.normal_texture = noise_tex(128, 3.2, 4, 59, true)
	m.normal_scale = 0.45
	return m


## Foliage. Two-sided and slightly translucent so streetlights bleed through.
static func foliage(tint: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = tint
	m.roughness = 0.88
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.emission_enabled = true
	m.emission = tint
	m.emission_energy_multiplier = 0.06
	return m


## A self-lit surface: window glass, sign, tail light, lamp.
static func emissive(colour: Color, energy: float = 1.6) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = colour
	m.roughness = 0.25
	m.emission_enabled = true
	m.emission = colour
	m.emission_energy_multiplier = energy
	return m


## Glass for lit windows at night. Mostly dark, with a warm interior hint.
static func window_glass() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.02, 0.025, 0.03)
	m.roughness = 0.08
	m.metallic = 0.1
	m.metallic_specular = 1.0
	m.emission_enabled = true
	m.emission = Color(1.0, 0.72, 0.42)
	m.emission_energy_multiplier = 0.0   # per-instance override for lit windows
	return m


## Water: the drainage channels that never dry in the Wet Tropics.
static func water() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.012, 0.03, 0.035)
	m.roughness = 0.04
	m.metallic = 0.25
	m.metallic_specular = 1.0
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_color.a = 0.86
	return m
