class_name CarVisual
extends Node3D
## The car you actually see. CarBody is physics with no opinion about looks, so
## this builds the exterior procedurally from a CarSpec: a box body, a glass
## greenhouse, a roof, wheels that steer and spin off the real suspension data,
## and working lights.
##
## Boxes on purpose as the fallback: a stack of well-proportioned boxes with a
## good paint material reads as a car at night far better than an untextured
## sphere ever would, and every dimension comes from the spec, so a new car in
## CarDB looks right without touching this file. Where a scanned model exists
## it is used instead - see _build_model.
##
## The wheels are the only part that has to be built, because the physics already
## computes the right answer for them: each wheel carries its own `steer_angle`
## and `spin_vis`, so the visual follows the tyre model rather than guessing.

## Paint names used by CarDB, as colours. Metallic and low roughness because a
## car in the rain at night is a mirror - the reflection probe on the player
## gives it something to reflect.
const PAINTS := {
	"primer_grey": Color(0.20, 0.20, 0.21),
	"faded_white": Color(0.62, 0.61, 0.57),
	"storm_white": Color(0.78, 0.79, 0.80),
	"pearl_white": Color(0.86, 0.87, 0.88),
	"midnight_blue": Color(0.035, 0.055, 0.115),
	"gunmetal": Color(0.13, 0.14, 0.16),
	"racing_green": Color(0.045, 0.19, 0.10),
	"taxi_yellow": Color(0.72, 0.50, 0.04),
	"burnt_orange": Color(0.42, 0.13, 0.03),
}

## Which imported model stands in for which car. The glb files are named after
## the real car they are and the CarDB ids are not, so this is the one place the
## two meet - same kind of lookup as PAINTS above.
##
## A car with no entry here keeps its procedural body on purpose. kairo_mx90 and
## kaze_type_r are a Miata and an AE86 Trueno, neither of which is in the
## downloaded set, and a correctly sized box beats the wrong car.
const MODELS := {
	"kairo_s13": "silvia_s13",      ## S13. The player car.
	"tatsuya_gt": "supra_mk4",      ## A80.
	"shinobi_rs": "wrx_gc8",        ## GC8 blobeye. The rival.
	"hayate_turbo": "evo_v",        ## CP9A.
	"akuma_gt": "silvia_s15",       ## S15.
}

const TAIL_IDLE := 1.1      ## emission energy with the brakes off
const TAIL_BRAKING := 4.0   ## ... and with them on. This is a brake light; it
                            ## has to be unmissable in a mirror at 200 km/h,
                            ## but past the glow threshold the lens turns into
                            ## a white blob and the shape of the car is lost.
const REVERSE_IDLE := 0.0
const REVERSE_ON := 4.0

## probe_nose: slices along the length, the outer band each end that counts as
## the "tip", the half-width of the roofline smoothing window, how far below the
## peak still counts as roof, and the smallest tip-height and roof offset that
## are a real difference rather than noise. All deliberately blunt: the probe
## has to give the same answer for seven different downloads, so it only calls
## a model it can call decisively and reports UNKNOWN on the rest.
const PROBE_BINS := 48
const PROBE_TIP_BAND := 0.06
const PROBE_SMOOTH := 1
const PROBE_PLATEAU := 0.01     ## fraction of the height below the peak
const PROBE_MIN_MARGIN := 0.05  ## fraction of the height / length

var spec: CarSpec

var _wheels: Array = []          ## [{ "name": String, "steer": Node3D, "spin": Node3D }]
var _tail_mat: StandardMaterial3D
var _reverse_mat: StandardMaterial3D
var _tail_lens: Array[MeshInstance3D] = []
var _reverse_lens: Array[MeshInstance3D] = []
var _lights: Node3D              ## children of this that are Light3D


func _init() -> void:
	spec = null


## Builds the exterior. `body_spec` is the same CarSpec the physics uses, so the
## visual and the collision box can never disagree about how big the car is.
func build(body_spec: CarSpec) -> void:
	spec = body_spec
	if spec == null:
		return
	_lights = Node3D.new()
	_lights.name = "CarLights"
	add_child(_lights)

	# An imported model replaces the shell *and* the wheels. Leaving the
	# procedural wheels in would double them up, because the scans have their
	# wheels baked into the same mesh. The cost is that those wheels do not
	# rotate - see _build_model.
	if _build_model():
		_build_lights()
		return

	_build_shell()
	_build_wheels()
	_build_lights()


## Instances the imported glTF for this car, if there is a usable one.
## Returns true when it did, so the caller can skip the procedural build.
##
## Nothing here knows about any particular model. Which cars have a model, how
## big it is and which way up it was exported all live in CarFit, which is
## generated from the files themselves - see Tools/fit_cars.gd. A car with no
## entry, or one marked unusable, falls back to the procedural exterior.
func _build_model() -> bool:
	if spec == null or not MODELS.has(spec.id):
		return false
	var model_id: String = MODELS[spec.id]
	if not CarFit.ALL.has(model_id):
		return false
	var fit: Dictionary = CarFit.ALL[model_id]
	if not bool(fit.get("usable", false)):
		return false
	var path := "res://assets/cars/%s.glb" % model_id
	if not ResourceLoader.exists(path):
		return false
	var packed: PackedScene = load(path)
	if packed == null:
		return false
	var scene := packed.instantiate()
	if scene == null:
		return false

	var deg: Vector3 = fit["rot_deg"]
	var s: float = float(fit["scale"])
	var basis := Basis.from_euler(Vector3(deg_to_rad(deg.x), deg_to_rad(deg.y), deg_to_rad(deg.z)))
	basis = basis.scaled(Vector3.ONE * s)

	var holder := Node3D.new()
	holder.name = "Model"
	# The car's origin sits at hub height rather than on the ground, so a model
	# fitted to stand on y=0 has to be lifted by a tyre radius or it sinks.
	holder.transform = Transform3D(
		basis,
		Vector3(fit["offset"]) + Vector3(0.0, spec.tyre_radius, 0.0)
	)
	add_child(holder)
	holder.add_child(scene)
	return true


## Which way a car's nose points, worked out from its geometry and nothing
## else. `points` are vertex positions already expressed in the frame being
## asked about - the CarVisual's own space for a model that has been placed, or
## raw glb space for one that has not.
##
## Returns {"sign": -1.0 or +1.0, ...}: -1 means the nose points along -Z of
## that frame, which is what a car in this project must do, because forward is
## -Z. sign 0.0 means the geometry would not support a call.
##
## Two independent signals, both from the shape of the body, have to agree
## before this answers:
##
##   tip    A car's tail carries the highest bodywork at its extreme end - the
##          spoiler, wing or ducktail, or at minimum a boot lid that stands
##          above the bonnet. Its nose stops at the bonnet line and is the lower
##          of the two ends. (Every one of these models has a wing or a boot
##          lip: measured 0.87-0.94 of the roof height at the tail against
##          0.47-0.62 at the nose.)
##   cabin  The greenhouse is set back, so the end FURTHER from the roof is the
##          nose. Measured as the centre of the roofline plateau, smoothed so a
##          16-vertex aerial or a bonnet-mounted engine poking through the
##          panel cannot become the "roof".
##
## Neither signal can be satisfied by reading the fit table back, which is the
## point: it is how Tools/measure_cars.gd decided the table in the first place,
## and how the regression test checks that the transform which was applied
## still leaves the car pointing the right way.
static func probe_nose(points: PackedVector3Array) -> Dictionary:
	var out := {"sign": 0.0, "tip": 0.0, "cabin": 0.0, "tip_neg": 0.0,
		"tip_pos": 0.0, "roof_z": 0.0, "len": 0.0, "height": 0.0}
	if points.size() < 64:
		return out
	var lo := points[0]
	var hi := points[0]
	for i in range(1, points.size()):
		lo = Vector3(minf(lo.x, points[i].x), minf(lo.y, points[i].y), minf(lo.z, points[i].z))
		hi = Vector3(maxf(hi.x, points[i].x), maxf(hi.y, points[i].y), maxf(hi.z, points[i].z))
	var size: Vector3 = hi - lo
	var length: float = size.z
	var height: float = size.y
	out["len"] = length
	out["height"] = height
	# Is this car-shaped at all? Ratios, not absolute sizes: one of these glbs
	# measures 4 cm long and another 17 m, and a metre threshold threw the 4 cm
	# one away before it could be classified.
	if length <= 0.0 or height <= 0.0 or size.x <= 0.0:
		return out
	var over_height: float = length / height
	var over_width: float = length / size.x
	if not (over_height > 1.9 and over_height < 6.0 \
			and over_width > 1.9 and over_width < 6.5):
		return out

	# Top-of-body profile, one sample per slice of the length.
	var top := PackedFloat32Array()
	var n := PackedInt32Array()
	for i in PROBE_BINS:
		top.append(-INF)
		n.append(0)
	for i in points.size():
		var b: int = clampi(int((points[i].z - lo.z) / length * float(PROBE_BINS)),
			0, PROBE_BINS - 1)
		top[b] = maxf(top[b], points[i].y)
		n[b] += 1

	var band: int = maxi(2, int(float(PROBE_BINS) * PROBE_TIP_BAND))
	var tip_neg := -INF
	for i in band:
		tip_neg = maxf(tip_neg, top[i])
	var tip_pos := -INF
	for i in range(PROBE_BINS - band, PROBE_BINS):
		tip_pos = maxf(tip_pos, top[i])
	out["tip_neg"] = tip_neg
	out["tip_pos"] = tip_pos

	# Smoothed roofline, then the plateau at the top of it. The window is narrow
	# on purpose: widen it and the plateau swallows the backlight, the boot lid
	# and - on the Commodore - a bonnet-mounted engine, and the roof stops being
	# the roof. Narrow is still enough to stop a 16-vertex aerial winning.
	var smooth := PackedFloat32Array()
	for i in PROBE_BINS:
		var s := 0.0
		var c := 0
		for j in range(i - PROBE_SMOOTH, i + PROBE_SMOOTH + 1):
			if j >= 0 and j < PROBE_BINS and n[j] > 0:
				s += top[j]
				c += 1
		smooth.append(s / float(maxi(c, 1)))
	var peak := -INF
	for i in PROBE_BINS:
		if n[i] > 0:
			peak = maxf(peak, smooth[i])
	var roof_z := 0.0
	var roof_n := 0.0
	for i in PROBE_BINS:
		if n[i] > 0 and smooth[i] >= peak - height * PROBE_PLATEAU:
			roof_z += (lo.z + length * (float(i) + 0.5) / float(PROBE_BINS)) * float(n[i])
			roof_n += float(n[i])
	if roof_n > 0.0:
		roof_z = roof_z / roof_n
	out["roof_z"] = roof_z

	# Signal 1: the lower end is the nose. Under 5% of the height is a tie the
	# shape cannot break (a wingless boot against a high bonnet), and guessing
	# there is how this went wrong the first time.
	var tip_v := 0.0
	if absf(tip_neg - tip_pos) > height * PROBE_MIN_MARGIN:
		tip_v = 1.0 if tip_neg > tip_pos else -1.0
	# Signal 2: the nose is the end further from the roof, so a roofline forward
	# of centre puts the nose at +Z.
	var cabin_v := 0.0
	if roof_n > 0.0 and absf(roof_z - (lo.z + length * 0.5)) > length * PROBE_MIN_MARGIN:
		cabin_v = 1.0 if roof_z < lo.z + length * 0.5 else -1.0
	out["tip"] = tip_v
	out["cabin"] = cabin_v
	# Two independent signals that disagree mean this model is not resolvable.
	# Saying so beats picking one and being wrong again.
	if tip_v != 0.0 and cabin_v != 0.0 and tip_v != cabin_v:
		return out
	out["sign"] = tip_v if tip_v != 0.0 else cabin_v
	return out


## Every mesh vertex under `node`, expressed in `node`'s own local space. For a
## CarVisual that is the car's frame, so a probe of it answers "which way does
## this car face" rather than "which way does the download face".
static func probe_points(node: Node3D) -> PackedVector3Array:
	var out := PackedVector3Array()
	var to_local := node.global_transform.affine_inverse()
	_collect_points(node, to_local, out)
	return out


static func _collect_points(node: Node, to_local: Transform3D, out: PackedVector3Array) -> void:
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		var m := mi.mesh
		if m != null:
			for s in m.get_surface_count():
				var arr := m.surface_get_arrays(s)
				if arr[Mesh.ARRAY_VERTEX] == null:
					continue
				var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
				var xf := to_local * mi.global_transform
				for i in vs.size():
					out.append(xf * vs[i])
	for c in node.get_children():
		_collect_points(c, to_local, out)


func _build_shell() -> void:
	var w: float = spec.body_width
	var h: float = spec.body_height
	var l: float = spec.body_length
	# A coupe's cabin is short and set well back; a hatch or sedan carries more
	# glass and pushes the roof forward. Two numbers of difference is all it takes
	# for the two silhouettes to read differently at a glance.
	var coupe: bool = spec.body_style == "coupe"
	var cabin_l: float = 0.42 * l if coupe else 0.52 * l
	var cabin_z: float = 0.10 * l if coupe else 0.02 * l

	# The lower body has to be narrower than the track, or it swallows the
	# wheels whole: this car is 1.66 m wide across the body but the tyres only
	# reach 1.635 m, so at full width there is no wheel visible from any angle.
	# ponytail: no wheel arches - the body is one slab, so the tyres just stand
	# proud of it. Real arches mean splitting the body into side panels.
	var body_w: float = minf(w, spec.track_width + 0.04)
	var clearance: float = 0.10 * h
	_add_box("LowerBody", Vector3(body_w, 0.56 * h, l), Vector3(0, 0.28 * h + clearance, 0), _paint_mat())
	# Greenhouse in glass, roof panel in paint. Two boxes, and the car stops
	# looking like a shipping crate.
	_add_box("Cabin", Vector3(0.88 * w, 0.40 * h, cabin_l), Vector3(0, 0.76 * h, cabin_z), _glass_mat())
	_add_box("Roof", Vector3(0.90 * w, 0.08 * h, cabin_l * 0.92), Vector3(0, 0.99 * h, cabin_z), _paint_mat())

	if coupe:
		# A ducktail. Reads as a spoiler in silhouette, costs one box.
		_add_box("Spoiler", Vector3(0.80 * w, 0.05 * h, 0.16 * l), Vector3(0, 0.66 * h, 0.46 * l), _paint_mat())
	else:
		# A boot lid / tailgate step, so a sedan and a hatch are not the same box.
		_add_box("Boot", Vector3(0.92 * w, 0.18 * h, 0.26 * l), Vector3(0, 0.60 * h, 0.40 * l), _paint_mat())


func _build_wheels() -> void:
	var r: float = spec.tyre_radius
	var half_base: float = spec.wheelbase * 0.5
	var half_track: float = spec.track_width * 0.5
	var layout := [
		{"name": "FL", "pos": Vector3(-half_track, 0.0, -half_base)},
		{"name": "FR", "pos": Vector3(half_track, 0.0, -half_base)},
		{"name": "RL", "pos": Vector3(-half_track, 0.0, half_base)},
		{"name": "RR", "pos": Vector3(half_track, 0.0, half_base)},
	]
	var rubber := StandardMaterial3D.new()
	rubber.albedo_color = Color(0.022, 0.022, 0.024)
	rubber.roughness = 0.92
	var rim_mat := StandardMaterial3D.new()
	rim_mat.albedo_color = Color(0.55, 0.57, 0.62)
	rim_mat.metallic = 0.7
	rim_mat.roughness = 0.30

	for item in layout:
		# steer -> spin -> meshes, so steering and rolling compose instead of
		# fighting over the same transform.
		var steer := Node3D.new()
		steer.name = "Steer_" + String(item["name"])
		steer.position = item["pos"]
		add_child(steer)
		var spin := Node3D.new()
		spin.name = "Spin"
		steer.add_child(spin)
		_add_cylinder(spin, r, 0.215, rubber, "Tyre")
		# Protrudes 10 mm proud of the tyre on each side, so from the chase camera
		# the wheel reads as a wheel and not a black disc.
		_add_cylinder(spin, r * 0.56, 0.235, rim_mat, "Rim")
		_wheels.append({"name": String(item["name"]), "steer": steer, "spin": spin})


func _build_lights() -> void:
	var w: float = spec.body_width
	var h: float = spec.body_height
	var l: float = spec.body_length

	var lens := MatLib.emissive(Color(1.0, 0.96, 0.86), 5.0)
	_add_box("HeadL", Vector3(0.26, 0.13, 0.05), Vector3(-0.30 * w, 0.44 * h, -0.49 * l), lens)
	_add_box("HeadR", Vector3(0.26, 0.13, 0.05), Vector3(0.30 * w, 0.44 * h, -0.49 * l), lens)

	_tail_mat = MatLib.emissive(Color(1.0, 0.09, 0.05), TAIL_IDLE)
	_reverse_mat = MatLib.emissive(Color(1.0, 0.95, 0.9), REVERSE_IDLE)
	for side in [-1.0, 1.0]:
		var tail := _add_box("Tail%s" % ("L" if side < 0.0 else "R"),
			Vector3(0.30, 0.14, 0.05), Vector3(side * 0.30 * w, 0.50 * h, 0.49 * l), _tail_mat)
		_tail_lens.append(tail)
		var rev := _add_box("Reverse%s" % ("L" if side < 0.0 else "R"),
			Vector3(0.13, 0.09, 0.05), Vector3(side * 0.11 * w, 0.50 * h, 0.49 * l), _reverse_mat)
		_reverse_lens.append(rev)

	# One beam per car, not two. The two glowing lens boxes sell the "twin
	# headlight" look; a second spot light doubles the per-car lighting cost for
	# detail nobody can see from behind the car.
	var beam := SpotLight3D.new()
	beam.name = "Headlights"
	beam.position = Vector3(0, 0.52 * h, -0.48 * l)
	beam.rotation_degrees = Vector3(-7.0, 0.0, 0.0)   # -Z is forward; tilt down
	beam.spot_range = 52.0
	beam.spot_angle = 34.0
	beam.spot_angle_attenuation = 0.7
	beam.spot_attenuation = 1.1
	beam.light_color = Color(1.0, 0.95, 0.86)
	beam.light_energy = 6.5
	beam.shadow_enabled = false          # a shadowed spot per car is not worth it here
	_lights.add_child(beam)

	# A soft fill behind and above the car, so the car reads as a shape.
	#
	# Between streetlights a real car at night is a black shape, and that is
	# correct and unplayable: the player spends the entire game looking at the
	# back of their own car. This is the standard "hero light" every racing game
	# ships - dim, cool, no shadows, short range. It sits behind and above rather
	# than straight overhead, because overhead it blows the roof out to a white
	# slab and leaves the sides, which is what the player actually sees, black.
	var fill := OmniLight3D.new()
	fill.name = "HeroFill"
	# High and only slightly behind, raking down the roof and boot. It used to
	# sit at z=+3.4, which put it between the car and the chase camera, so every
	# rear-facing shot got a blown white blob across the tail instead of a car.
	fill.position = Vector3(0, 4.2, 1.6)
	fill.omni_range = 11.0
	fill.omni_attenuation = 1.6
	fill.light_color = Color(0.72, 0.80, 1.0)
	fill.light_energy = 1.5
	fill.shadow_enabled = false
	_lights.add_child(fill)


func _paint_mat() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	var col: Color = PAINTS.get(spec.default_paint, Color(0.18, 0.18, 0.19))
	m.albedo_color = col
	# Car paint is a dielectric with a clearcoat, not a metal. Metallic 0.55 was
	# the mistake: a metal car at night reflects a black sky and is therefore
	# invisible, which is precisely the failure this file exists to fix. Low
	# metallic, moderate roughness, so a streetlight actually lands on it.
	m.metallic = 0.18
	m.metallic_specular = 0.6
	m.roughness = 0.42
	return m


func _glass_mat() -> StandardMaterial3D:
	var m := MatLib.window_glass()
	m.metallic = 0.0
	m.roughness = 0.16
	return m


func _add_box(node_name: String, size: Vector3, at: Vector3, mat: Material) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.name = node_name
	var box := BoxMesh.new()
	box.size = size
	mi.mesh = box
	mi.position = at
	mi.material_override = mat
	add_child(mi)
	return mi


func _add_cylinder(parent: Node3D, r: float, height: float, mat: Material, node_name: String) -> void:
	var mi := MeshInstance3D.new()
	mi.name = node_name
	var cyl := CylinderMesh.new()
	cyl.top_radius = r
	cyl.bottom_radius = r
	cyl.height = height
	cyl.radial_segments = 12
	cyl.rings = 1
	mi.mesh = cyl
	mi.material_override = mat
	# A cylinder's axis is +Y; lay it on its side so the axis is the axle.
	mi.rotation_degrees = Vector3(0, 0, 90)
	parent.add_child(mi)


func _process(_delta: float) -> void:
	var car := get_parent() as CarBody
	if car != null and is_instance_valid(car):
		sync(car)


## Copies the physics state onto the exterior: wheels follow their own struts,
## brake lights follow the brake pedal, reverse lights follow the gear.
func sync(car: CarBody) -> void:
	for w in _wheels:
		var src: Dictionary = car.get_wheel(String(w["name"]))
		if src.is_empty():
			continue
		(w["steer"] as Node3D).rotation.y = float(src["steer_angle"])
		(w["spin"] as Node3D).rotation.x = float(src["spin_vis"])

	if _tail_mat == null:
		return
	var braking: bool = car.brake > 0.05 or car.handbrake > 0.05
	_tail_mat.emission_energy_multiplier = TAIL_BRAKING if braking else TAIL_IDLE
	_reverse_mat.emission_energy_multiplier = REVERSE_ON if car.current_gear < 0 else REVERSE_IDLE


## Lights only, for a car the player is not looking at. Same state, no mesh work.
func set_lights_on(on: bool) -> void:
	if _lights != null:
		_lights.visible = on


func wheel_nodes() -> Array:
	return _wheels
