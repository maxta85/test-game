extends SceneTree
## Derive the per-model fit transform for the imported car glb models, and write
## assets/cars/fit.gd.
##
## Run: ./run.sh --script res://Tools/fit_cars.gd
##
## The models stay exactly as downloaded - re-exporting a 1M-vertex glTF just to
## bake a scale factor in is lossy, slow, and destroys the link back to the
## source. A scale, a yaw and a ground plane is enough, and it is five numbers
## you can read and argue with.
##
## WHAT THE FIT MEANS. The physics puts the car body's origin at hub height, with
## the four suspension anchors at (+/-track/2, 0, +/-wheelbase/2) and the road at
## y = -tyre_radius. So a model is fitted by:
##
##   scale  = the model's real-world length / its measured length
##   yaw    = which way the nose points; Godot's forward is -Z
##   ground = the y of the tyre contact patch, in the model's own units
##
## and then placing the model so the contact patch lands on the road and the body
## is centred on the physics frame. The hub therefore ends up at
## (model tyre radius - spec.tyre_radius) above the anchor, which for every one
## of these models is under 2 cm, because scale is set from the published length
## rather than from the spec's collision box.
##
## length_m is the real published length of the car the model depicts, not the
## CarSpec's body_length. Keeping the fit a property of the model alone is what
## lets the same numbers work for any car the roster pairs it with.
##
## Every number here is measured, not typed: the only hand-written values are the
## published lengths and the yaw, and the yaw is checked by rendering each car.

const DIR := "res://assets/cars"
const OUT := "res://assets/cars/fit.gd"

## length_m: published real-world length of the car the model depicts.
## yaw_deg: 180 when the model is modelled nose-towards +Z.
## ground:   override for the contact-patch y, when the model's lowest point is
##           not its tyres. Left null the measured AABB bottom is used.
## usable:   false to keep the car on its procedural boxes. Default is "has an
##           albedo texture", which only the two bodyshell downloads fail.
## spec:     CarSpec id this model is the natural body for. Which car the player
##           picks is the selection task's business; this is only the default
##           pairing so a fitted model is actually on screen to be looked at.
const CARS := {
	"silvia_s13": {
		"length_m": 4.525, "yaw_deg": 180.0, "ground": null, "spec": "kairo_s13",
		"note": "S13 coupe; front-left wheel sits at +Z, so the nose needs 180",
	},
	"silvia_s15": {
		"length_m": 4.545, "yaw_deg": 180.0, "ground": null, "spec": "kaze_type_r",
		"note": "S15; nose is at -Z, confirmed against a side render",
	},
	"supra_mk4": {
		"length_m": 4.514, "yaw_deg": 180.0, "ground": 0.064, "spec": "tatsuya_gt",
		"note": "MK4 A80; a splitter reaches y=0.009 but the tyre tread is at 0.064",
	},
	"wrx_gc8": {
		"length_m": 4.345, "yaw_deg": 0.0, "ground": null, "spec": "shinobi_rs",
		"note": "GC8 blobeye; 17.27 units long, side skirt is the lowest point",
	},
	"evo_v": {
		"length_m": 4.300, "yaw_deg": 180.0, "ground": null, "spec": "akuma_gt",
		"note": "CP9A, Evo6 body; 0.0432 units long, so 1 unit is 1 cm",
	},
	"vt_commodore": {
		"length_m": 4.884, "yaw_deg": 180.0, "ground": null, "spec": "hayate_turbo",
		"usable": false,
		"note": "VT bodyshell: the arches are empty and there is no wheel mesh to show",
	},
	"au_falcon": {
		"length_m": 4.772, "yaw_deg": 0.0, "ground": null, "spec": "",
		"note": "Falcon AU III; no albedo texture on any of its 27 materials",
	},
}

## Roster car -> model, for the cars with a body that matches one. kairo_mx90
## has no partner: the shortest model in the folder is a 4.77 m Falcon and the
## beater is a 3.94 m hatch, so wearing one would leave it hanging a metre out of
## its own collision box. It keeps the procedural exterior.
const SPEC_TO_MODEL := {
	"kairo_s13": "silvia_s13",
	"kaze_type_r": "silvia_s15",
	"shinobi_rs": "wrx_gc8",
	"akuma_gt": "evo_v",
	"tatsuya_gt": "supra_mk4",
	"hayate_turbo": "vt_commodore",
}


func _initialize() -> void:
	var rows: Array = []
	for cid in CARS:
		rows.append(_fit(cid))
	_write(rows)
	quit()


func _fit(cid: String) -> Dictionary:
	var cfg: Dictionary = CARS[cid]
	var path := "%s/%s.glb" % [DIR, cid]
	if not FileAccess.file_exists(path):
		printerr("%-14s MISSING" % cid)
		return {}

	var m := _measure(path)
	if m.is_empty():
		return {}

	var size: Vector3 = m["size"]
	var lo: Vector3 = m["lo"]
	# Every one of these seven was measured with its length on Z and its roof
	# towards +Y, so no axis fixing is needed here. Asserting it beats trusting
	# it: a model authored Z-up would come out lying on its side otherwise, and
	# the check is three lines.
	if size.z < size.x or size.z < size.y:
		printerr("%-14s LENGTH NOT ON Z: size=%s - recheck by hand" % [cid, size])
	# lo + size/2, NOT (lo + size)/2 - the latter is hi/2, which put every car a
	# metre from the middle of the road.
	var centre := Vector2(lo.x + size.x * 0.5, lo.z + size.z * 0.5)

	var ground: float = lo.y if cfg["ground"] == null else float(cfg["ground"])
	var s: float = float(cfg["length_m"]) / size.z

	# What the numbers come out as in metres, so they can be checked against the
	# published width and height of the car rather than against nothing.
	var out_size := size * s
	var out_ground := ground * s
	print("%-14s %7.3f m long, %5.3f wide, %5.3f high   scale=%-12.6f ground=%+8.4f  yaw=%5.1f  %d verts %d/%d tex" % [
		cid, out_size.z, out_size.x, out_size.y, s, out_ground,
		float(cfg["yaw_deg"]), m["verts"], m["textured"], m["meshes"]])
	# A car is 3.0-4.6x as long as it is high and 2.0-2.8x as long as it is wide.
	# Anything outside that is a bad length, a bad ground, or a bad axis.
	var lr: float = out_size.z / out_size.y
	var lw: float = out_size.z / out_size.x
	if lr < 2.9 or lr > 4.7 or lw < 1.95 or lw > 2.85:
		printerr("   ^^ IMPLAUSIBLE PROPORTIONS length/height=%.2f length/width=%.2f" % [lr, lw])

	return {
		"id": cid, "note": cfg["note"], "scale": s, "yaw_deg": float(cfg["yaw_deg"]),
		"ground": ground, "centre_xz": centre, "length_m": float(cfg["length_m"]),
		"measured": m["size"], "verts": m["verts"], "meshes": m["meshes"],
		"textured": m["textured"], "spec": cfg["spec"],
		"usable": bool(cfg.get("usable", m["textured"] > 0)),
	}


## World-space AABB and mesh census of the *imported* scene, which is the thing
## the game loads. Transforms are accumulated by hand: `get_global_transform()`
## returns an identity for a node that is not in the tree yet, and an identity
## hides a 0.01 scale on the Evo's FBX root - which is the difference between a
## 4.3 m car and a 4.3 cm one.
func _measure(path: String) -> Dictionary:
	var root: Node = (load(path) as PackedScene).instantiate()
	if root == null:
		printerr("LOAD FAILED: %s" % path)
		return {}
	# An accumulator, not five by-value out-params: GDScript's Vector3 and int
	# are value types, so a callee that mutates them mutates its own copy.
	var acc := {
		"lo": Vector3.INF, "hi": -Vector3.INF,
		"verts": 0, "meshes": 0, "textured": 0,
	}
	_walk(root, Transform3D.IDENTITY, acc)
	root.free()
	if (acc["lo"] as Vector3).x > INF:
		return {}
	acc["size"] = (acc["hi"] as Vector3) - (acc["lo"] as Vector3)
	return acc


func _walk(n: Node, parent_xf: Transform3D, acc: Dictionary) -> void:
	var here: Transform3D = parent_xf
	if n is Node3D:
		here = (n as Node3D).transform if (n as Node3D).top_level \
				else parent_xf * (n as Node3D).transform
	if n is MeshInstance3D:
		var mesh: Mesh = (n as MeshInstance3D).mesh
		if mesh == null or mesh.get_surface_count() == 0:
			for c in n.get_children():
				_walk(c, here, acc)
			return
		acc["meshes"] += 1
		var mt := mesh.surface_get_material(0) as BaseMaterial3D
		if mt != null and mt.albedo_texture != null:
			acc["textured"] += 1
		# Real vertex bounds, NOT `mesh.get_aabb()`. On these Sketchfab exports a
		# single merged mesh carries a padded AABB covering the whole car, and
		# taking its 8 corners threw the length and the centring out by metres.
		# ponytail: a tight loop over every vertex, ~1M per model, once, offline.
		var lo: Vector3 = acc["lo"]
		var hi: Vector3 = acc["hi"]
		for s in mesh.get_surface_count():
			var arr := mesh.surface_get_arrays(s)
			if arr == null:
				continue
			var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			acc["verts"] += verts.size()
			for v in verts:
				var c: Vector3 = here * v
				lo = Vector3(minf(lo.x, c.x), minf(lo.y, c.y), minf(lo.z, c.z))
				hi = Vector3(maxf(hi.x, c.x), maxf(hi.y, c.y), maxf(hi.z, c.z))
		acc["lo"] = lo
		acc["hi"] = hi
	for c in n.get_children():
		_walk(c, here, acc)


func _write(rows: Array) -> void:
	var f := FileAccess.open(OUT, FileAccess.WRITE)
	if f == null:
		printerr("cannot write %s" % OUT)
		return
	f.store_line("class_name CarFit")
	f.store_line("extends RefCounted")
	f.store_line("## GENERATED by Tools/fit_cars.gd - do not hand-edit.")
	f.store_line("##")
	f.store_line("## Per-model transform data for the imported cars in this folder. The glb")
	f.store_line("## files are untouched Sketchfab downloads; this is everything needed to")
	f.store_line("## put one on the road at the right size, the right way round.")
	f.store_line("##")
	f.store_line("## All values are in the model's OWN units. `scale` turns those into metres.")
	f.store_line("## `ground` is the y of the tyre contact patch, `centre_xz` the middle of the")
	f.store_line("## body on the ground plane, and `yaw_deg` which way the nose points")
	f.store_line("## (Godot's forward is -Z). CarVisual combines them with spec.tyre_radius,")
	f.store_line("## because that is where the road is in the physics frame.")
	f.store_line("")
	f.store_line("const DIR := \"%s\"" % DIR)
	f.store_line("")
	f.store_line("## Roster car id -> model id. The default pairing; a car with no entry, or")
	f.store_line("## an entry whose model is not `usable`, keeps the procedural exterior.")
	f.store_line("const SPEC_TO_MODEL := {")
	for cid in SPEC_TO_MODEL:
		f.store_line("\t\"%s\": \"%s\"," % [cid, SPEC_TO_MODEL[cid]])
	f.store_line("}")
	f.store_line("")
	f.store_line("const ALL := {")
	for r in rows:
		if r.is_empty():
			continue
		var c: Vector2 = r["centre_xz"]
		var meas: Vector3 = r["measured"]
		f.store_line("\t\"%s\": {" % r["id"])
		f.store_line("\t\t\"scale\": %.8f," % r["scale"])
		f.store_line("\t\t\"yaw_deg\": %.1f," % r["yaw_deg"])
		f.store_line("\t\t\"ground\": %.6f," % r["ground"])
		f.store_line("\t\t\"centre_xz\": Vector2(%.6f, %.6f)," % [c.x, c.y])
		f.store_line("\t\t\"length_m\": %.3f," % r["length_m"])
		f.store_line("\t\t\"measured_size\": Vector3(%.4f, %.4f, %.4f)," % [meas.x, meas.y, meas.z])
		f.store_line("\t\t\"verts\": %d," % r["verts"])
		f.store_line("\t\t\"meshes\": %d," % r["meshes"])
		f.store_line("\t\t\"textured\": %d," % r["textured"])
		f.store_line("\t\t\"usable\": %s," % ("true" if r["usable"] else "false"))
		f.store_line("\t\t\"note\": \"%s\"," % r["note"])
		f.store_line("\t},")
	f.store_line("}")
	f.store_line("")

	f.store_line("## The model a spec should wear, or \"\" when it should keep its boxes.")
	f.store_line("static func model_for(spec_id: String) -> String:")
	f.store_line("\tvar id: String = String(SPEC_TO_MODEL.get(spec_id, \"\"))")
	f.store_line("\tif id != \"\" and ALL.has(id) and bool(ALL[id][\"usable\"]):")
	f.store_line("\t\treturn id")
	f.store_line("\treturn \"\"")
	f.store_line("")
	f.store_line("## The node transform that puts a model on the road in a body whose hub is")
	f.store_line("## at y=0 and whose road is at y=-tyre_radius.")
	f.store_line("static func transform_for(model_id: String, tyre_radius: float) -> Transform3D:")
	f.store_line("\tvar f: Dictionary = ALL[model_id]")
	f.store_line("\tvar s: float = f[\"scale\"]")
	f.store_line("\tvar basis := Basis(Vector3.UP, deg_to_rad(float(f[\"yaw_deg\"]))).scaled(Vector3.ONE * s)")
	f.store_line("\tvar c: Vector2 = f[\"centre_xz\"]")
	f.store_line("\t# Undo the yaw on the centring offset too, or a 180-degree model ends")
	f.store_line("\t# up offset the wrong way round.")
	f.store_line("\tvar shifted := basis * Vector3(c.x, 0.0, c.y)")
	f.store_line("\treturn Transform3D(basis, Vector3(-shifted.x,")
	f.store_line("\t\t-tyre_radius - float(f[\"ground\"]) * s, -shifted.z))")
	f.store_line("")
	f.close()
	print("\nwrote %s (%d cars)" % [OUT, rows.size()])
