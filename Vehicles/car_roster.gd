class_name CarRoster
extends RefCounted
## Which imported glb each car in CarDB wears, and the written decision about
## the models no car wears.
##
## Nothing measurable is cached here. The glb files are uploads, and a number
## copied out of one goes stale the next time anybody re-exports it, so the
## scale, the size and the pivot are all measured from the files themselves by
## measure() and fitted(). The only numbers in this file are choices: how long
## each model is fitted to, and why.
##
## Tools/fit_cars.gd generates assets/cars/fit.gd from this table;
## Tests/test_roster.gd is what stops the table and the files drifting apart.

const ASSET_DIR := "res://assets/cars"

## model stem -> { length: metres to fit it to, car: CarDB id or "", why: string }
##
## `car == ""` is a deliberate orphan: the file is in the repo, no car spawns
## it, and `why` has to say so. That is the whole point - a glb nobody spawns is
## download weight for a player who will never see it, so leaving one here
## without a sentence is not neutral, it is rot.
const MODELS := {
	"silvia_s13": {
		"length": 4.525, "car": "kairo_s13",
		"why": "S13. The player car, and the only one whose imported length matches its CarSpec.",
	},
	"wrx_gc8": {
		"length": 4.345, "car": "shinobi_rs",
		"why": "GC8 blobeye. AWD rally sedan for the AWD rally sedan.",
	},
	"supra_mk4": {
		"length": 4.514, "car": "tatsuya_gt",
		"why": "MK4 A80. The trophy car is a front-mid-engine coupe whatever the marque says.",
	},
	"evo_v": {
		"length": 4.300, "car": "hayate_turbo",
		"why": "CP9A Evo 6 body. Livery and wheels are the only things a spec sheet does not share with an Evo V.",
	},
	"silvia_s15": {
		"length": 4.545, "car": "akuma_gt",
		"why": "S15. Second-generation Silvia for the second-generation coupe. 282k verts - the heaviest car in the game.",
	},
	"vt_commodore": {
		"length": 4.884, "car": "",
		"why": "UNUSED. A 4.9 m 1997-2000 RWD sedan. The roster has no sedan: the two cars it could plausibly wear (kairo_mx90, kaze_type_r) are a 1992 front-drive econobox and a 1997 front-drive hatch, and a 4.9 m sedan on either of them is a 300 mm lie you can see. Delete it.",
	},
	"au_falcon": {
		"length": 4.772, "car": "",
		"why": "UNUSED. Untextured: 0 of 27 meshes carry an albedo texture, so at night it is a 1,026,571-vertex grey shape - 3.6x the heaviest car that does spawn, for 50 MB and nothing to show. Delete it.",
	},
}

## Cars with no imported body. These draw the procedural box exterior, on
## purpose, and the reason has to be written down so it reads as a decision.
const BOXES := {
	"kairo_mx90": "No lightweight roadster in the downloaded set. Nearest neighbours are a 4.5 m S15 and a 4.3 m WRX, both twice the mass; a correctly sized box beats either of them.",
	"kaze_type_r": "No 1990s front-drive hatch in the downloaded set. The VT Commodore is the only hatch-adjacent file and it is 4.9 m of 1997 sedan.",
}


## The model file stem for a car, or "" when it draws a box.
static func model_for(car_id: String) -> String:
	for stem in MODELS:
		if String(MODELS[stem]["car"]) == car_id:
			return stem
	return ""


static func draws_box(car_id: String) -> bool:
	return car_id in BOXES


## Why a car has no model, or "" if it has one.
static func box_reason(car_id: String) -> String:
	return String(BOXES.get(car_id, ""))


## Model stems a car in CarDB actually spawns.
static func claimed() -> Array:
	var out: Array = []
	for stem in MODELS:
		if String(MODELS[stem]["car"]) != "":
			out.append(stem)
	out.sort()
	return out


## Model stems in the repo that no car spawns, with a written reason each.
static func unclaimed() -> Array:
	var out: Array = []
	for stem in MODELS:
		if String(MODELS[stem]["car"]) == "":
			out.append(stem)
	out.sort()
	return out


## Bytes of model files in the repo that no car spawns. Measured from the
## filesystem, not summed from a table, so it is true whatever gets deleted.
static func unclaimed_bytes() -> int:
	var total := 0
	for stem in unclaimed():
		var f := FileAccess.open(ASSET_DIR.path_join("%s.glb" % stem), FileAccess.READ)
		if f != null:
			total += int(f.get_length())
			f.close()
	return total


## Every .glb actually sitting in the asset directory.
static func files_on_disk() -> Array:
	var d := DirAccess.open(ASSET_DIR)
	if d == null:
		return []
	var out: Array = []
	for f in d.get_files():
		if f.ends_with(".glb"):
			out.append(f.get_basename())
	out.sort()
	return out


static func path_for(stem: String) -> String:
	return "%s/%s.glb" % [ASSET_DIR, stem]


## True when the engine can load this file, i.e. it has been imported. Fresh
## clones have no .import sidecars (they are gitignored) and Godot only runs the
## importer under --editor, so this is false until someone opens the project.
static func is_imported(stem: String) -> bool:
	return ResourceLoader.exists(path_for(stem))


## Measure an imported car model: world-space AABB, mesh and vertex counts, and
## how many meshes kept their textures.
##
## The transform is accumulated by hand rather than read from `global_transform`.
## Outside a running SceneTree the root is not inside the tree, and every
## get_global_transform() call then returns identity - silently, once per mesh.
## That is not a hypothetical: it is what made a 4.5 m Supra measure 448 units,
## and what put a stale 1/100 scale into assets/cars/fit.gd.
##
## Read through the runtime GLTFDocument rather than load(). It agrees with the
## imported scene to the last digit once the walk is right - Tools/measure_cars.gd
## prints both - and it works on a fresh clone that has never been imported and
## under the headless dummy rendering server, where an imported .scn mesh has no
## mesh storage at all.
##
## `want_surfaces` also reads the material and the vertex array off every mesh,
## which is what the reporting tool wants and a test does not: surface data lives
## in the rendering server, and under the dummy server the first read of each
## file prints a "Parameter is null" error. The AABB comes off the Mesh resource
## itself and is unaffected.
static func measure(stem: String, want_surfaces: bool = false) -> Dictionary:
	var path := path_for(stem)
	var out := {
		"ok": false, "stem": stem, "size": Vector3.ZERO, "min": Vector3.ZERO,
		"meshes": 0, "verts": 0, "textured": 0, "reason": "",
	}
	if not FileAccess.file_exists(path):
		out["reason"] = "no such file"
		return out

	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if doc.append_from_file(path, st) != OK:
		out["reason"] = "not a glb"
		return out
	var root: Node = doc.generate_scene(st)
	if root == null:
		out["reason"] = "no scene"
		return out

	var acc := {"meshes": 0, "verts": 0, "textured": 0, "surfaces": want_surfaces,
		"lo": Vector3(INF, INF, INF), "hi": Vector3(-INF, -INF, -INF)}
	_walk(root, Transform3D.IDENTITY, acc)
	root.free()
	if acc["lo"].x > INF:
		out["reason"] = "no meshes"
		return out

	out["ok"] = true
	out["min"] = acc["lo"]
	out["size"] = acc["hi"] - acc["lo"]
	out["meshes"] = int(acc["meshes"])
	out["verts"] = int(acc["verts"])
	out["textured"] = int(acc["textured"])
	return out


## The scene for a model, or null. Shared so the tool and the test measure the
## same node tree rather than each re-implementing the glTF read.
static func scene(stem: String) -> Node:
	var path := path_for(stem)
	if not FileAccess.file_exists(path):
		return null
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if doc.append_from_file(path, st) != OK:
		return null
	return doc.generate_scene(st)


## The transform that brings a measured model to real-world scale, sitting on
## y = 0 and centred over the origin.
##
## Two facts, both measured by measure() and asserted by Tests/test_roster.gd
## rather than assumed: the imported scene is already Y-up with its length on Z
## (every upload puts a -90 deg about X on its scene root, the Z-up to Y-up
## conversion), and a uniform scale off the length is the whole fit. Scaling to
## width instead would shrink these bodies, because most of them carry mirrors
## in the bounding box and the CarSpec widths do not.
##
## The offset is in the parent's units, so it is scaled with the model.
## Computing it in the uploader's units and handing it over unscaled is what put
## the Supra 39 m underground.
static func fitted(stem: String) -> Dictionary:
	var m: Dictionary = measure(stem)
	var out := {"ok": false, "stem": stem, "reason": String(m["reason"])}
	if not m["ok"]:
		return out
	var target: float = float(MODELS[stem]["length"])
	var size: Vector3 = m["size"]
	var lo: Vector3 = m["min"]
	var axis: int = _longest_axis(size)
	if axis < 0 or target <= 0.0:
		out["reason"] = "no length target"
		return out
	var s: float = target / size[axis]
	var lo2: Vector3 = lo
	var hi2: Vector3 = lo + size
	var off := Vector3(
		-(lo2.x + hi2.x) * 0.5,
		-lo2.y,
		-(lo2.z + hi2.z) * 0.5
	) * s
	out["ok"] = true
	out["scale"] = s
	out["length_axis"] = axis
	out["rot_deg"] = Vector3.ZERO
	out["offset"] = off
	out["min"] = lo
	out["size"] = size * s
	return out


## 0/1/2 for x/y/z, or -1 when the AABB has no extent.
static func _longest_axis(size: Vector3) -> int:
	if size.x >= size.y and size.x >= size.z:
		return 0
	if size.y >= size.z:
		return 1
	return 2


static func _walk(n: Node, xf: Transform3D, acc: Dictionary) -> void:
	if n is Node3D:
		xf = xf * (n as Node3D).transform
	if n is MeshInstance3D:
		var m: Mesh = (n as MeshInstance3D).mesh
		if m == null:
			return
		acc["meshes"] = int(acc["meshes"]) + 1
		if bool(acc["surfaces"]):
			var mt := m.surface_get_material(0) as BaseMaterial3D
			if mt != null and mt.albedo_texture != null:
				acc["textured"] = int(acc["textured"]) + 1
			var arr := m.surface_get_arrays(0)
			if arr != null and arr[Mesh.ARRAY_VERTEX] != null:
				acc["verts"] = int(acc["verts"]) + (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
		var ab: AABB = m.get_aabb()
		for i in 8:
			var c: Vector3 = xf * ab.get_endpoint(i)
			var l: Vector3 = acc["lo"]
			var h: Vector3 = acc["hi"]
			acc["lo"] = Vector3(minf(l.x, c.x), minf(l.y, c.y), minf(l.z, c.z))
			acc["hi"] = Vector3(maxf(h.x, c.x), maxf(h.y, c.y), maxf(h.z, c.z))
	for c in n.get_children():
		_walk(c, xf, acc)
