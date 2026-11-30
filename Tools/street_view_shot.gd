extends SceneTree
## STREET VIEW SHOT - one lane-level frame at a named world coordinate.
##
##     source /tmp/w9-t61/vkenv.sh
##     godot --path . --rendering-driver vulkan --audio-driver Dummy --resolution 1280x720 \
##           --fixed-fps 60 --script res://Tools/street_view_shot.gd -- \
##           --at 417.9,286.7 --look 469.2,264.9 --out /tmp/sv.png
##
## The coordinate is the OSM local-metre frame (+X east, +Z south, origin at the
## bbox centre). Convert back with: lat = -16.9319 - z/110574,
## lon = 145.7513 + x/(111320*cos(-16.9319deg)) - the inverse of
## Tools/osm_cairns.py project(). Used for game-vs-Street-View comparisons.
## Capture pattern is lifted from Tools/map_flight_shots.gd (t71) - see that file
## for why the SubViewport and the freeze are needed.

const LANE_H := 1.7

var _cam: Camera3D
var _stage: Node
var _vp: SubViewport
var _scam: Camera3D


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var at := Vector2.ZERO
	var look := Vector2.ZERO
	var out := "/tmp/sv.png"
	var fov := 62.0
	var settle := 6
	var eye_y := 0.0
	var i := 0
	while i < args.size():
		match String(args[i]):
			"--at":   at = _v2(String(args[i + 1])); i += 2
			"--look": look = _v2(String(args[i + 1])); i += 2
			"--out":  out = String(args[i + 1]); i += 2
			"--fov":  fov = float(args[i + 1]); i += 2
			"--settle": settle = int(args[i + 1]); i += 2
			"--y":    eye_y = float(args[i + 1]); i += 2
			_:        i += 1

	var main: Node = load("res://Game/main.tscn").instantiate()
	root.add_child(main)
	for f in 12:
		await process_frame
	await _prepare(main)

	var eye := Vector3(at.x, 0.0, at.y)
	eye.y = eye_y if eye_y != 0.0 else _terrain_y(at) + LANE_H
	var tgt := Vector3(look.x, eye.y, look.y)
	var basis := _basis_towards((tgt - eye).normalized())

	for f in settle:
		_cam.global_position = eye
		_cam.basis = basis
		_cam.fov = fov
		_cam.far = 4000.0
		_scam.global_position = eye
		_scam.basis = basis
		_scam.fov = fov
		await process_frame

	var img := _grab()
	if img != null:
		img.save_png(out)
		print("[sv] wrote %s eye=%s look=%s" % [out, str(eye), str(tgt)])
	quit(0)


func _v2(s: String) -> Vector2:
	var p := s.split(",")
	return Vector2(float(p[0]), float(p[1]))


func _prepare(main: Node) -> void:
	_stage = main.get_node_or_null("World")
	_hide_ui(_stage)
	var flow := _menu_flow(main)
	if flow != null:
		flow.call("close")
	_hide_ui(main)
	_cam = _find_camera(main)
	if _cam == null:
		push_error("[sv] no Camera3D in main.tscn")
		quit(2)
		return
	var cur: Node = _cam
	while cur != null:
		if "tracking" in cur:
			cur.set("tracking", false)
		cur = cur.get_parent()
	_cam.current = true
	_freeze(main)
	_vp = SubViewport.new()
	_vp.name = "SVCapture"
	_vp.size = Vector2i(1280, 720)
	_vp.transparent_bg = false
	_vp.own_world_3d = false
	_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(_vp)
	_scam = Camera3D.new()
	_vp.add_child(_scam)
	_scam.current = true
	Engine.time_scale = 0.0


func _grab() -> Image:
	var vp_img: Image = _vp.get_texture().get_image()
	if vp_img == null or vp_img.is_empty():
		return null
	return vp_img


func _menu_flow(n: Node) -> Node:
	var stack: Array = [n]
	while stack.size() > 0:
		var cur: Node = stack.pop_back()
		if cur.has_method("close") and cur.has_method("races"):
			return cur
		for c in cur.get_children():
			stack.append(c)
	return null


func _all(n: Node) -> Array:
	var out: Array = []
	var stack: Array = [n]
	while stack.size() > 0:
		var cur: Node = stack.pop_back()
		out.append(cur)
		for c in cur.get_children():
			stack.append(c)
	return out


func _hide_ui(n: Node) -> void:
	if n == null:
		return
	for c in n.get_children():
		if c == null:
			continue
		if c is CanvasLayer or c is Control:
			(c as CanvasItem).visible = false
		else:
			_hide_ui(c)


func _find_camera(n: Node) -> Camera3D:
	var first: Camera3D = null
	var stack: Array = [n]
	while stack.size() > 0:
		var cur: Node = stack.pop_back()
		if cur is Camera3D:
			if (cur as Camera3D).current:
				return cur as Camera3D
			if first == null:
				first = cur as Camera3D
		for c in cur.get_children():
			stack.append(c)
	return first


func _freeze(main: Node) -> void:
	for n in _all(main):
		n.set_process(false)
		n.set_process_input(false)
		n.set_process_unhandled_input(false)
		n.set_physics_process(false)


func _terrain_y(p: Vector2) -> float:
	if _stage == null:
		return 0.0
	var t := _stage.find_child("Terrain", true, false)
	if t is Node3D:
		return _height_at(t as Node3D, p)
	return 0.0


func _height_at(t: Node3D, p: Vector2) -> float:
	var m: MeshInstance3D = null
	var stack: Array = [t]
	while stack.size() > 0:
		var cur: Node = stack.pop_back()
		if cur is MeshInstance3D:
			m = cur as MeshInstance3D
			break
		for c in cur.get_children():
			stack.append(c)
	if m == null or m.mesh == null:
		return 0.0
	return m.mesh.get_height_at(p.x, p.y) + m.global_position.y


func _basis_towards(f: Vector3) -> Basis:
	var up := Vector3.UP
	if absf(f.dot(up)) > 0.999:
		up = Vector3.FORWARD
	var z := -f.normalized()
	var x := up.cross(z).normalized()
	var y := z.cross(x).normalized()
	return Basis(x, y, z)
