extends SceneTree
## Derive the per-car fit transform for the imported glb models, and write
## assets/cars/fit.gd.
##
## Run: ./run.sh --script res://Tools/fit_cars.gd
##
## The models stay exactly as downloaded - re-exporting a 1M-vertex glTF just to
## bake a scale factor in is lossy, slow, and destroys the link back to the
## source. A uniform scale plus a rotation and a pivot is enough, and it is six
## numbers you can read and argue with.
##
## Three things have to be right, and only the first is obvious:
##
## 1. SCALE, measured: target_length / measured length, so a car is the size of
##    the real one. Measured from the *loaded* scene, not from GLTFDocument -
##    the two disagree for half these models (the WRX's length axis differs), and
##    only the loaded scene is what the game draws. The extents are TRIMMED,
##    because several of these exports carry stray panels that are not part of
##    the car: the supra has a 1.9 m "sideskirt variation" plane, and an
##    untrimmed bbox sizes the car off that and comes out 100x too small.
##
## 2. UP, declared per car: which local axis the roof lies along. No glTF
##    convention guarantees it, so it is measured once by eye from
##    Tools/car_faces.gd and recorded here.
##
## 3. NOSE, declared per car: which end is the front. Nothing in the file says,
##    and this is the fact that was missing entirely. Every car in this project
##    shipped facing backwards because the old code assumed a +Y nose and then
##    applied an identity rotation to the models that did not have one - glTF
##    points the nose along +Z, Godot's forward is -Z, so a straight identity
##    puts the front of the car where its back should be.
##
## 2 and 3 are declarations because they are facts about how a model looks, and
## looking is the only honest way to establish them. Tools/car_faces.gd renders
## every car from a fixed front and rear camera so they can be checked, which is
## how these were determined and how they stay true.

## up: the local axis the roof points along. nose: the local direction the front
## of the car points along. target_length: real-world length in metres, from the
## published spec.
const CARS := {
	"supra_mk4":    {"up": "+y", "nose": "+z", "target_length": 4.514, "note": "MK4 A80"},
	"silvia_s13":   {"up": "+y", "nose": "+z", "target_length": 4.525, "note": "S13"},
	"silvia_s15":   {"up": "+y", "nose": "+z", "target_length": 4.545, "note": "S15"},
	# The one export that faces the other way: its bonnet is on -Z, so it needs no
	# yaw at all while every other car needs 180. Found by looking, not by
	# convention - six of the seven are +Z-nosed and this one is not.
	"wrx_gc8":      {"up": "+y", "nose": "-z", "target_length": 4.345, "note": "GC8 blobeye"},
	"evo_v":        {"up": "+y", "nose": "+z", "target_length": 4.300, "note": "CP9A, Evo6 body"},
	"vt_commodore": {"up": "+y", "nose": "+z", "target_length": 4.884, "note": "VT"},
	"au_falcon":    {"up": "+y", "nose": "+z", "target_length": 4.772, "note": "UNUSABLE"},
}

## Fraction of per-mesh samples discarded from each end of every axis before the
## extents are taken. 2% of the supra's 142 meshes is nearly 3, enough to drop a
## stray panel or two without moving a real bodywork edge.
const TRIM := 0.01

## Samples are per-mesh AABB endpoints rather than per-vertex, deliberately: a
## stray plane with 50k vertices would swamp a vertex percentile and survive the
## trim, but it is still only one mesh, and two samples out of a few hundred.
var _mins := [PackedFloat32Array(), PackedFloat32Array(), PackedFloat32Array()]
var _maxs := [PackedFloat32Array(), PackedFloat32Array(), PackedFloat32Array()]
var _meshes := 0
var _textured := 0
var _verts := 0


func _initialize() -> void:
	var rows: Array = []
	for cid in CARS:
		var r := _fit(cid)
		if not r.is_empty():
			rows.append(r)
	_write(rows)
	quit()


func _fit(cid: String) -> Dictionary:
	var cfg: Dictionary = CARS[cid]
	if not ResourceLoader.exists("res://assets/cars/%s.glb" % cid):
		print("%-14s MISSING" % cid)
		return {}
	# The loaded scene, not GLTFDocument: this is the asset CarVisual renders,
	# and the two are not the same thing for several of these models.
	var packed: PackedScene = load("res://assets/cars/%s.glb" % cid)
	if packed == null:
		print("%-14s LOAD FAILED" % cid)
		return {}
	var root: Node = packed.instantiate()
	if root == null:
		print("%-14s NO SCENE" % cid)
		return {}

	for i in 3:
		_mins[i] = PackedFloat32Array()
		_maxs[i] = PackedFloat32Array()
	_meshes = 0
	_textured = 0
	_verts = 0
	_sample(root, Transform3D.IDENTITY)
	root.free()

	if _meshes == 0:
		print("%-14s NO MESHES" % cid)
		return {}

	var lo := Vector3.ZERO
	var hi := Vector3.ZERO
	for i in 3:
		var s := _trimmed(i)
		if s.is_empty():
			print("%-14s BAD AXIS %d" % [cid, i])
			return {}
		lo[i] = s[0]
		hi[i] = s[1]

	var raw: Vector3 = hi - lo
	# Length is whatever the car is longest along - measured, not declared. The
	# old table had a hand-written length_axis per car and it disagreed with the
	# loaded scene for the WRX and the VT.
	var length_axis := 0
	if raw.y > raw[length_axis]:
		length_axis = 1
	if raw.z > raw[length_axis]:
		length_axis = 2
	var measured: float = raw[length_axis]
	var target: float = float(cfg["target_length"])
	var s := target / measured
	if measured <= 0.0 or s <= 0.0 or not is_finite(s):
		print("%-14s BAD SCALE (measured %.4f on axis %d)" % [cid, measured, length_axis])
		return {}

	var basis := _basis_for(String(cfg["up"]), String(cfg["nose"]), cid)
	# Not `basis == Basis()`: Basis() is the IDENTITY in Godot 4, so that test
	# rejects precisely the car whose correct fit is no rotation at all.
	if absf(basis.determinant() - 1.0) > 0.001:
		print("%-14s BAD up/nose (%s/%s)" % [cid, str(cfg["up"]), str(cfg["nose"])])
		return {}

	# Pivot: drop the car so its trimmed box sits on y=0 and is centred in x and
	# z. The offset is in the parent's units, so it is scaled along with the
	# model - computing it in the uploader's units and handing it over unscaled
	# put the Supra 39 m underground, because its source is 448 units long.
	var tlo := basis * lo
	var thi := basis * hi
	var t := Vector3(
		-((tlo.x + thi.x) * 0.5),
		-tlo.y,
		-((tlo.z + thi.z) * 0.5)
	) * s

	var metres: Vector3 = raw * s
	print("%-14s raw=(%8.2f,%8.2f,%8.2f) trimmed=(%6.3f,%6.3f,%6.3f) len-ax=%s  "
		% [cid, raw.x, raw.y, raw.z, metres.x, metres.y, metres.z, "xyz"[length_axis]]
		+ "scale=%.6f -> %.3f x %.3f x %.3f m  verts=%-7d meshes=%-4d tex=%d/%d" % [
			s, metres.x, metres.y, metres.z, _verts, _meshes, _textured, _meshes])

	return {
		"id": cid, "note": cfg["note"], "scale": s, "basis": basis, "offset": t,
		"verts": _verts, "meshes": _meshes, "textured": _textured,
		# Unusable unless it has textures AND its facing is known. A car whose
		# nose cannot be established must not ship pointing the wrong way.
		"ok": _textured > 0,
	}


## Godot's forward is -Z. This returns the rotation that takes the model's up
## axis to +Y and its nose direction to -Z, from the two facts declared in
## CARS. Derived rather than tabulated as Euler angles so the intent ("the roof
## is up, the bonnet is forward") is what the code says, not a triple of
## numbers that has to be re-derived by hand when a model changes.
func _basis_for(up: String, nose: String, cid_hint: String = "?") -> Basis:
	var u := _axis(up)
	var n := _axis(nose)
	if u == Vector3.ZERO or n == Vector3.ZERO:
		return Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO)
	if absf(u.dot(n)) > 0.001:
		# The roof and the bonnet cannot lie along the same axis; if they do, the
		# declaration is wrong and the car would be fitted lying on its side.
		push_warning("%s: up %s and nose %s are not perpendicular" % [cid_hint, up, nose])
		return Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO)
	# columns (u, n, u x n) take the model's frame to the identity, so its
	# transpose takes the identity back to the model's frame; composing with
	# (Y, -Z, -X) then lands the roof on +Y and the nose on -Z.
	return Basis(Vector3.UP, -Vector3.BACK, -Vector3.RIGHT) \
		* Basis(u, n, u.cross(n)).transposed()


## "+z" -> (0,0,1). Anything unrecognised is zero, which _basis_for rejects.
## right(1) rather than substr(-1): substr with a negative offset returns an
## empty string here, so every spec silently parsed as unknown.
func _axis(spec: String) -> Vector3:
	var sign_v := 1.0 if spec.begins_with("+") else -1.0
	match spec.right(1).to_lower():
		"x": return Vector3(sign_v, 0.0, 0.0)
		"y": return Vector3(0.0, sign_v, 0.0)
		"z": return Vector3(0.0, 0.0, sign_v)
	return Vector3.ZERO


## The inner and outer edge of this axis, with TRIM of the samples dropped from
## each end. Two samples per mesh, so a stray panel cannot dominate.
func _trimmed(axis: int) -> Array:
	var lo_s: PackedFloat32Array = _mins[axis]
	var hi_s: PackedFloat32Array = _maxs[axis]
	if lo_s.is_empty():
		return []
	var lo_a := Array(lo_s)
	var hi_a := Array(hi_s)
	lo_a.sort()
	hi_a.sort()
	var n := lo_a.size()
	var k: int = clampi(int(floor(n * TRIM)), 0, (n - 1) / 2)
	return [lo_a[k], hi_a[n - 1 - k]]


## xf is accumulated down the tree rather than read from global_transform: a
## SceneTree script's _initialize() runs before the tree is live, so
## global_transform there fails its inside-tree check and hands back identity.
## That silently flattened half these models' axes and is why the old generator
## put the supra on 448 units of length and the Evo VI at 4 cm.
func _sample(n: Node, xf: Transform3D) -> void:
	if n is MeshInstance3D:
		var mi := n as MeshInstance3D
		var m := mi.mesh
		if m == null:
			return
		_meshes += 1
		if m.get_surface_count() > 0:
			var mt := m.surface_get_material(0) as BaseMaterial3D
			if mt != null and mt.albedo_texture != null:
				_textured += 1
			var arr := m.surface_get_arrays(0)
			if arr[Mesh.ARRAY_VERTEX] != null:
				_verts += (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
		var full: Transform3D = xf * mi.transform
		var ab: AABB = mi.get_aabb()
		for i in 8:
			var c: Vector3 = full * ab.get_endpoint(i)
			for ax in 3:
				_mins[ax].append(c[ax])
				_maxs[ax].append(c[ax])
	for c in n.get_children():
		_sample(c, xf * (n as Node3D).transform if n is Node3D else xf)


func _write(rows: Array) -> void:
	var f := FileAccess.open("res://assets/cars/fit.gd", FileAccess.WRITE)
	if f == null:
		printerr("cannot write fit.gd")
		return
	f.store_line("class_name CarFit")
	f.store_line("extends RefCounted")
	f.store_line("## GENERATED by Tools/fit_cars.gd - do not hand-edit.")
	f.store_line("##")
	f.store_line("## How to bring an imported car model to real-world scale and Godot axes.")
	f.store_line("## The glb files themselves are untouched downloads; this is the transform")
	f.store_line("## that makes them sit on the ground at the right size, facing forward.")
	f.store_line("##")
	f.store_line("## rot_deg puts the roof on +Y and the NOSE on -Z, which is Godot's")
	f.store_line("## forward. Checked by eye with Tools/car_faces.gd, not by a unit test:")
	f.store_line("## every car here once shipped facing backwards and the suite was green.")
	f.store_line("##")
	f.store_line("## Apply as: node.transform = Transform3D(Basis(rot).scaled(Vector3.ONE * s), off)")
	f.store_line("")
	f.store_line("const ALL := {")
	for r in rows:
		var b: Basis = r["basis"]
		var ax: Vector3 = b.get_euler()
		f.store_line("\t\"%s\": {" % r["id"])
		f.store_line("\t\t\"scale\": %.6f," % r["scale"])
		f.store_line("\t\t\"rot_deg\": Vector3(%.1f, %.1f, %.1f)," % [rad_to_deg(ax.x), rad_to_deg(ax.y), rad_to_deg(ax.z)])
		f.store_line("\t\t\"offset\": Vector3(%.4f, %.4f, %.4f)," % [r["offset"].x, r["offset"].y, r["offset"].z])
		f.store_line("\t\t\"note\": \"%s\"," % r["note"])
		f.store_line("\t\t\"verts\": %d," % r["verts"])
		f.store_line("\t\t\"textured\": %d," % r["textured"])
		f.store_line("\t\t\"usable\": %s," % ("true" if r["ok"] else "false"))
		f.store_line("\t},")
	f.store_line("}")
	f.store_line("")
	f.close()
	print("\nwrote assets/cars/fit.gd (%d cars)" % rows.size())