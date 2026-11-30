extends SceneTree
## Measure every car glb: true world-space AABB, mesh count, vertex count,
## whether textures survived the export - and which way its NOSE points.
## Run: ./run.sh --script res://Tools/measure_cars.gd
##
## Heading is the reason this tool exists. Every model here is a different
## download out of a different pipeline, so "which way does it face" is
## per-model data. It was being guessed - once from "glTF is Y-up per spec",
## once from an uploader's apparent habit - and six of the seven models were
## wrong, which is why the cars drove backwards.
##
## The answer comes from the geometry and nothing else, via CarVisual.probe_nose
## so the tool and the regression test cannot drift apart: two independent
## signals, the height of each end's tip (a tail carries the wing/spoiler, a
## nose stops at the bonnet) and how far the roofline sits from each end (the
## greenhouse is set back, so the nose is the end further from it). Both are
## printed as raw numbers below, along with the margins, because a heading
## nobody can audit is how this went wrong twice already.
##
## The AABB, mesh count and texture count are what CarVisual's fallback depends
## on; the heading is what CarFit's rot_deg depends on.

const IDS := [
	"au_falcon", "evo_v", "silvia_s13", "silvia_s15", "supra_mk4",
	"vt_commodore", "wrx_gc8",
]

var lo := Vector3(INF, INF, INF)
var hi := Vector3(-INF, -INF, -INF)
var pts := PackedVector3Array()
var meshes := 0
var verts := 0
var textured := 0


func _initialize() -> void:
	for cid in IDS:
		_measure_car(cid)
	quit()


func _measure_car(cid: String) -> void:
	var path := "res://assets/cars/%s.glb" % cid
	if not FileAccess.file_exists(path):
		print("%-14s MISSING" % cid)
		return
	lo = Vector3(INF, INF, INF)
	hi = Vector3(-INF, -INF, -INF)
	pts = PackedVector3Array()
	meshes = 0
	verts = 0
	textured = 0

	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if doc.append_from_file(path, st) != OK:
		print("%-14s LOAD FAILED" % cid)
		return
	var root: Node = doc.generate_scene(st)
	if root == null:
		print("%-14s NO SCENE" % cid)
		return
	# The node graph carries the scale and translation the raw mesh AABB never
	# sees, so the transforms have to be threaded down by hand: this scene is
	# never in the tree and global_transform is IDENTITY for all of it.
	_walk(root, Transform3D.IDENTITY)
	root.free()

	if lo.x > INF:
		print("%-14s NO MESHES" % cid)
		return

	var size: Vector3 = hi - lo
	var probe := CarVisual.probe_nose(pts)
	var tip_neg: float = probe["tip_neg"]
	var tip_pos: float = probe["tip_pos"]
	var sign_v: float = probe["sign"]
	var yaw: float = 180.0 if sign_v > 0.0 else 0.0

	print("\n%-14s meshes=%-4d verts=%-8d textured=%d/%d" % [
		cid, meshes, verts, textured, meshes])
	print("   size     x=%9.3f  y(height)=%9.3f  z(length)=%9.3f" % [
		size.x, size.y, size.z])
	print("   tip      -Z end %9.3f (%.2f H)   +Z end %9.3f (%.2f H)   -> %s" % [
		tip_neg, tip_neg / size.y, tip_pos, tip_pos / size.y, _tail(tip_neg, tip_pos)])
	print("   roof     z=%9.3f  -> the nose is the %s end (%.1f%% / %.1f%% of length away)" % [
		probe["roof_z"],
		"-Z" if _nose_sign(probe["cabin"]) < 0.0 else "+Z",
		100.0 * absf(float(probe["roof_z"]) - lo.z) / size.z,
		100.0 * absf(hi.z - float(probe["roof_z"])) / size.z])
	print("   NOSE AT %s  yaw_deg=%.0f  (tip->%s, roof->%s)" % [
		_nose(sign_v), yaw,
		_nose(_nose_sign(probe["tip"])), _nose(_nose_sign(probe["cabin"]))])


## The tool only reports; the sign is `probe_nose`'s to give.
func _nose_sign(v: float) -> float:
	return v


func _nose(v: float) -> String:
	if v < 0.0:
		return "-Z"
	if v > 0.0:
		return "+Z"
	return "UNKNOWN (the two signals disagree or the margin is too small)"


func _tail(a: float, b: float) -> String:
	if absf(a - b) < 1e-9:
		return "INCONCLUSIVE (tie)"
	return "-Z" if a > b else "+Z"


func _walk(n: Node, parent_xf: Transform3D) -> void:
	var xf: Transform3D = parent_xf * (n as Node3D).transform if n is Node3D else parent_xf
	if n is MeshInstance3D:
		var mi := n as MeshInstance3D
		var m := mi.mesh
		if m == null:
			return
		meshes += 1
		for s in m.get_surface_count():
			var mat := m.surface_get_material(s) as BaseMaterial3D
			if mat != null and mat.albedo_texture != null:
				textured += 1
			var arr := m.surface_get_arrays(s)
			if arr[Mesh.ARRAY_VERTEX] == null:
				continue
			var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			verts += vs.size()
			for i in vs.size():
				var p: Vector3 = xf * vs[i]
				lo = Vector3(minf(lo.x, p.x), minf(lo.y, p.y), minf(lo.z, p.z))
				hi = Vector3(maxf(hi.x, p.x), maxf(hi.y, p.y), maxf(hi.z, p.z))
				pts.append(p)
	for c in n.get_children():
		_walk(c, xf)