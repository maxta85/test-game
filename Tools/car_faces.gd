extends SceneTree
## Render every fitted car from a fixed front camera and a fixed rear camera, so
## which way it faces can be settled by looking at it.
##
## Run: ./run.sh --script res://Tools/car_faces.gd
##
## Why this exists rather than a unit test: the cars were all mounted 180
## degrees backwards, and a green suite passed 1115 times while every car in the
## game pointed the wrong way. Facing is a claim about how a model looks, and
## the only honest check is to look at it.
##
## This renders the *fitted* model - the same glb, basis, scale and offset that
## CarVisual._build_model applies - rather than a CarVisual, so it also covers
## models no CarSpec currently points at.

const OUT_DIR := "res://shots/faces"

## Member, not a parameter: GDScript passes Vector3 by value, so a walk that
## accumulates lo/hi through arguments silently returns -inf.
var _raw := {}
var _e_lo := Vector3(INF, INF, INF)
var _e_hi := Vector3(-INF, -INF, -INF)
## A car is 4.3-4.9 m long, so +/-7 m frames the whole of it whatever its scale.
const DIST := 7.0
const EYE := Vector3(0.0, 1.15, 0.0)
const LOOK := Vector3(0.0, 0.65, 0.0)


func _initialize() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	var host := Node3D.new()
	root.add_child(host)
	_lighting(host)
	var cam := Camera3D.new()
	cam.fov = 55.0
	host.add_child(cam)
	cam.make_current()

	for model_id in CarFit.ALL:
		var fit: Dictionary = CarFit.ALL[model_id]
		if not bool(fit.get("usable", false)):
			print("[faces] %-14s SKIP (marked unusable: %s)" % [model_id, fit.get("note", "")])
			continue
		var car := _fitted(model_id, fit)
		if car == null:
			continue
		host.add_child(car)
		for i in 4:
			await process_frame
		var size := _extents(car)
		var raw: Vector3 = _raw.get(model_id, Vector3.ZERO)
		print("[faces] %-14s raw=(%.3f,%.3f,%.3f) -> fitted %.3f x %.3f x %.3f m" % [
			model_id, raw.x, raw.y, raw.z, size.x, size.y, size.z])
		for side in ["front", "rear"]:
			var sign_z := -1.0 if side == "front" else 1.0
			cam.global_position = Vector3(0.0, EYE.y, sign_z * DIST)
			cam.look_at(LOOK, Vector3.UP)
			for i in 3:
				await process_frame
			await RenderingServer.frame_post_draw
			var path := "%s/%s_%s.png" % [OUT_DIR, model_id, side]
			root.get_texture().get_image().save_png(path)
			print("[faces]   wrote %s" % path)
		host.remove_child(car)
		car.free()
	quit()


## The exact transform CarVisual._build_model applies, so what gets judged here
## is what the player sees. No tyre_radius lift: it cannot change facing, and
## leaving it out keeps every car standing on the same ground plane.
func _fitted(model_id: String, fit: Dictionary) -> Node3D:
	var path := "res://assets/cars/%s.glb" % model_id
	if not ResourceLoader.exists(path):
		print("[faces] %-14s no glb at %s" % [model_id, path])
		return null
	var packed: PackedScene = load(path)
	if packed == null:
		print("[faces] %-14s LOAD FAILED" % model_id)
		return null
	var scene := packed.instantiate()
	if scene == null:
		print("[faces] %-14s INSTANTIATE FAILED" % model_id)
		return null
	get_root().add_child(scene)
	_e_lo = Vector3(INF, INF, INF)
	_e_hi = Vector3(-INF, -INF, -INF)
	_extents_walk(scene)
	_raw[model_id] = _e_hi - _e_lo
	get_root().remove_child(scene)

	var deg: Vector3 = fit["rot_deg"]
	var basis := Basis.from_euler(Vector3(deg_to_rad(deg.x), deg_to_rad(deg.y), deg_to_rad(deg.z)))
	basis = basis.scaled(Vector3.ONE * float(fit["scale"]))
	var holder := Node3D.new()
	holder.transform = Transform3D(basis, Vector3(fit["offset"]))
	holder.add_child(scene)
	return holder


## Fitted size in metres, so the scale can be checked against the real-world
## target without trusting the number in fit.gd.
func _extents(car: Node3D) -> Vector3:
	_e_lo = Vector3(INF, INF, INF)
	_e_hi = Vector3(-INF, -INF, -INF)
	_extents_walk(car)
	if _e_lo.x > INF:
		return Vector3.ZERO
	return _e_hi - _e_lo


func _extents_walk(n: Node) -> void:
	if n is MeshInstance3D:
		var mi := n as MeshInstance3D
		var ab: AABB = mi.get_aabb()
		for i in 8:
			var c: Vector3 = mi.global_transform * ab.get_endpoint(i)
			_e_lo = Vector3(minf(_e_lo.x, c.x), minf(_e_lo.y, c.y), minf(_e_lo.z, c.z))
			_e_hi = Vector3(maxf(_e_hi.x, c.x), maxf(_e_hi.y, c.y), maxf(_e_hi.z, c.z))
	for c in n.get_children():
		_extents_walk(c)


## Deliberately bright and neutral. This tool exists to judge shape and facing,
## so it uses its own flat studio light instead of the night scene - under
## streetlight everything is a silhouette and nothing can be told apart.
func _lighting(host: Node3D) -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.18, 0.19, 0.22)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.55, 0.58, 0.65)
	env.ambient_light_energy = 1.1
	var we := WorldEnvironment.new()
	we.environment = env
	host.add_child(we)

	var key := DirectionalLight3D.new()
	key.light_energy = 2.2
	key.light_color = Color(1.0, 0.97, 0.92)
	key.rotation_degrees = Vector3(-38.0, 35.0, 0.0)
	host.add_child(key)

	var fill := DirectionalLight3D.new()
	fill.light_energy = 0.9
	fill.light_color = Color(0.80, 0.86, 1.0)
	fill.rotation_degrees = Vector3(-14.0, -140.0, 0.0)
	host.add_child(fill)

	var ground := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(60.0, 60.0)
	ground.mesh = plane
	var gm := StandardMaterial3D.new()
	gm.albedo_color = Color(0.30, 0.30, 0.32)
	gm.roughness = 0.9
	ground.material_override = gm
	host.add_child(ground)