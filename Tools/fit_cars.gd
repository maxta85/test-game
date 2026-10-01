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

## Each entry is the car's published real-world figure in metres. The fitter
## normalises the model to `length`, then CHECKS all three axes against the spec
## and marks the car unusable if one is off:
##   w_mirrors is what the bounding box will actually read, not the body width -
##   a scan's box includes the mirrors, so body-only width never matches.
##   wheelbase is recorded for the handover but is NOT a fit concern: the scans
##   have their wheels baked in and cannot rotate, so wheelbase lives in CarSpec
##   and drives physics only.
##
## No rotation is emitted. glTF is Y-up by specification and Godot is Y-up, so a
## well-authored glb needs none; the Z-up branch that used to live here was
## papering over malformed Blender exports which have since been re-exported.
## Length is taken as the longest horizontal axis, which for a car is always
## nose-to-tail, so there is no per-model axis to get wrong.
##
## The five JDM cars that are actually in the game. au_falcon and vt_commodore
## were cut: no CarDB id referenced either, and both are off-brief for a JDM
## drift game set in Manunda. au_falcon was dead weight regardless - zero
## textures across 1,026,571 verts, the largest asset in the repo at 48 MB.
## Recover them with `git checkout <rev> -- assets/cars/<name>.glb` if the
## decision is ever revisited.
const CARS := {
	"supra_mk4":  {"length": 4.514, "w_mirrors": 2.010, "height": 1.290, "wheelbase": 2.550, "note": "MK4 A80"},
	"silvia_s13": {"length": 4.520, "w_mirrors": 1.945, "height": 1.290, "wheelbase": 2.475, "note": "S13"},
	"silvia_s15": {"length": 4.445, "w_mirrors": 1.945, "height": 1.300, "wheelbase": 2.525, "note": "S15"},
	"wrx_gc8":    {"length": 4.345, "w_mirrors": 1.930, "height": 1.400, "wheelbase": 2.520, "note": "GC8 blobeye"},
	"evo_v":      {"length": 4.295, "w_mirrors": 1.940, "height": 1.360, "wheelbase": 2.510, "note": "CP9A, Evo6 body"},
}

## How far a measured axis may sit from its published figure before the model
## is rejected. Scans carry real-world variance - ride height, a slightly
## different trim - so this is a sanity band, not a tolerance to engineer to.
const TOL_LEN := 0.30
const TOL_W := 0.25
const TOL_H := 0.25


var lo := Vector3(INF, INF, INF)
var hi := Vector3(-INF, -INF, -INF)
var verts := 0
var meshes := 0
var textured := 0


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
	var path := "res://assets/cars/%s.glb" % cid
	if not FileAccess.file_exists(path):
		print("%-14s MISSING" % cid)
		return {}

	lo = Vector3(INF, INF, INF)
	hi = Vector3(-INF, -INF, -INF)
	verts = 0
	meshes = 0
	textured = 0

	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if doc.append_from_file(path, st) != OK:
		print("%-14s LOAD FAILED" % cid)
		return {}
	var root: Node = doc.generate_scene(st)
	if root == null:
		print("%-14s NO SCENE" % cid)
		return {}
	_walk(root, Transform3D.IDENTITY)
	root.free()

	if lo.x > INF:
		print("%-14s NO MESHES" % cid)
		return {}

	var size: Vector3 = hi - lo

	# Normalise on length, and length only. Scaling to width instead would shrink
	# the body, because most of these have mirrors in the bounding box and the
	# CarSpec body widths do not. The resulting `scale` looks alarming next to the
	# others - 0.0059 for the S15, 99.5 for the Evo - and that is fine: it is
	# only ever the product `scale * measured` that matters, and the sources are
	# authored in different units (the S15 arrives in centimetres, the Evo in
	# micrometres). What is checked is the product, never the scale.
	#
	# The longest horizontal axis is the nose-to-tail one, so there is no
	# per-model axis to get wrong. Height is never longer than length for a car,
	# which is what makes this safe.
	var longest: float = maxf(size.x, size.z)
	if longest <= 0.0:
		print("%-14s BAD AXIS" % cid)
		return {}
	var s: float = float(cfg["length"]) / longest

	# Pivot: drop the car so its bounding box sits on y=0 and is
	# centred in x and z. The origin is otherwise wherever the uploader left it,
	# which for the WRX was 3.79 above ground.
	#
	# The offset is in the parent's units, so it has to be scaled along with the
	# model. Computing it in the uploader's units and handing it over unscaled put
	# the Supra 39 m underground, because its source is 448 units long.
	var t := Vector3(
		-(lo.x + hi.x) * 0.5,
		-lo.y,
		-(lo.z + hi.z) * 0.5
	) * s

	var out_size: Vector3 = size * s
	# Measured in the frame the game will use: Godot is Y-up, the car's length
	# runs along Z.
	var got := Vector3(out_size.z, out_size.x, out_size.y)
	var want := Vector3(float(cfg["length"]), float(cfg["w_mirrors"]), float(cfg["height"]))
	var deltas := got - want
	var axis_ok: bool = absf(deltas.x) <= TOL_LEN and absf(deltas.y) <= TOL_W and absf(deltas.z) <= TOL_H
	print("%-14s scale=%9.6f  L%.3f/%.3f W%.3f/%.3f H%.3f/%.3f  WB(spec)%.3f  %s" % [
		cid, s,
		got.x, want.x, got.y, want.y, got.z, want.z, float(cfg["wheelbase"]),
		"OK" if axis_ok else "OFF-SPEC L%+.3f W%+.3f H%+.3f" % [deltas.x, deltas.y, deltas.z]])

	# A model that measures off its published spec is not usable, and CarVisual
	# falling back to the procedural box is a far better failure than a car that
	# is the wrong size or 3 m underground. Texture count alone did not catch
	# this: three cars were fully textured while rendering 2 cm across.
	if textured > 0 and not axis_ok:
		printerr("%-14s OFF REAL-WORLD SPEC (L%.3f W%.3f H%.3f vs %.3f/%.3f/%.3f) - marked unusable" % [
			cid, got.x, got.y, got.z, want.x, want.y, want.z])
	return {
		"id": cid, "note": cfg["note"], "scale": s,
		"offset": t, "verts": verts, "meshes": meshes, "textured": textured,
		"ok": textured > 0 and axis_ok,
	}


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
	f.store_line("## that makes them sit on the ground at the right size.")
	f.store_line("##")
	f.store_line("## Apply as: node.transform = Transform3D(Basis(rot).scaled(Vector3.ONE * s), off)")
	f.store_line("")
	f.store_line("const ALL := {")
	for r in rows:
		f.store_line("\t\"%s\": {" % r["id"])
		f.store_line("\t\t\"scale\": %.6f," % r["scale"])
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


## `parent_xf` is this node's own transform composed with all of its ancestors'.
## It is threaded down rather than read from `global_transform`, because the
## scene GLTFDocument builds is not in the tree here and global_transform
## therefore returns IDENTITY for every mesh. Measuring with identity bounds is
## what put the Evo and the Supra at 2 cm and the WRX 3 m underground: the glTF
## node graph carries the scale and translation that the raw mesh AABB never
## sees.
func _walk(n: Node, parent_xf: Transform3D) -> void:
	var xf: Transform3D = parent_xf * (n as Node3D).transform if n is Node3D else parent_xf
	if n is MeshInstance3D:
		var mi := n as MeshInstance3D
		var m := mi.mesh
		if m == null:
			return
		meshes += 1
		if m.get_surface_count() > 0:
			var mt := m.surface_get_material(0) as BaseMaterial3D
			if mt != null and mt.albedo_texture != null:
				textured += 1
			var arr := m.surface_get_arrays(0)
			if arr[Mesh.ARRAY_VERTEX] != null:
				verts += (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
		var ab: AABB = mi.get_aabb()
		for i in 8:
			var c: Vector3 = xf * ab.get_endpoint(i)
			lo = Vector3(minf(lo.x, c.x), minf(lo.y, c.y), minf(lo.z, c.z))
			hi = Vector3(maxf(hi.x, c.x), maxf(hi.y, c.y), maxf(hi.z, c.z))
	for c in n.get_children():
		_walk(c, xf)
