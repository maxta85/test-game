extends SceneTree
## Inspect the imported car glb models: node tree, per-mesh world AABB, and the
## wheel quad.
##
## Run: ./run.sh --script res://Tools/measure_cars.gd
##      ./run.sh --script res://Tools/measure_cars.gd -- <id> [max_meshes]
##
## Reads the *imported* PackedScene, not GLTFDocument at runtime, because that is
## the thing the game loads - the importer applies its own root-scale handling and
## its own node naming, and a fit derived from the raw document is a fit for a
## model the game never shows.
##
## Transforms are accumulated by hand down the node chain. The first version of
## this file used `get_global_transform()`, which returns an identity
## Transform3D (with an engine error) for a node that is not in the tree yet, and
## that silently hid the 0.01 scale on the Evo's FBX root node. That is the
## difference between a 4.3 m car and a 4.3 cm one.

const DIR := "res://assets/cars"

## Name fragments that mark a mesh as part of a wheel. Checked against the
## mesh's own name and the names of its ancestors, because the wheels are
## sometimes a parent node holding several meshes (tyre, rim, brake disc).
const WHEEL_WORDS := ["wheel", "tyre", "tire", "rim", "brake_disc", "brakedisc", "hub", "roadwheel"]

var _lo := Vector3.INF
var _hi := -Vector3.INF
var _verts := 0
var _meshes := 0
var _textured := 0
var _only := ""
var _cap := 0


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		_only = String(args[0])
	if args.size() > 1:
		_cap = int(args[1])

	for cid in _car_ids():
		if _only != "" and cid != _only:
			continue
		_inspect(cid)
	quit()


func _car_ids() -> Array:
	var out: Array = []
	for f in DirAccess.open(DIR).get_files():
		if f.ends_with(".glb"):
			out.append(f.get_basename())
	out.sort()
	return out


func _inspect(cid: String) -> void:
	var path := "%s/%s.glb" % [DIR, cid]
	var root: Node = (load(path) as PackedScene).instantiate()
	if root == null:
		printerr("%s: LOAD FAILED" % cid)
		return

	print("\n================= %s =================" % cid)
	print("--- non-identity node transforms ---")
	_print_tree(root, "", 0)

	_lo = Vector3.INF
	_hi = -Vector3.INF
	_verts = 0
	_meshes = 0
	_textured = 0
	var rows: Array = []
	_walk(root, Transform3D.IDENTITY, "", rows)

	print("--- %d meshes, %d verts, %d textured ---" % [_meshes, _verts, _textured])
	if _lo.x < INF:
		var sz: Vector3 = _hi - _lo
		print("AABB min=(%9.4f,%9.4f,%9.4f) size=(%9.4f,%9.4f,%9.4f)" % [
			_lo.x, _lo.y, _lo.z, sz.x, sz.y, sz.z])

	var wheels: Array = _find_wheels(rows)
	print("--- %d wheel-ish meshes, %d wheel clusters ---" % [
		_count_named(rows), wheels.size()])
	for r in rows:
		if r["wheel"]:
			var sz: Vector3 = r["hi"] - r["lo"]
			print("  named %-28s c=(%8.4f,%8.4f,%8.4f) s=(%7.4f,%7.4f,%7.4f)" % [
				String(r["name"]).left(28), (r["lo"] as Vector3).x, (r["lo"] as Vector3).y, (r["lo"] as Vector3).z,
				sz.x, sz.y, sz.z])
	for w in wheels:
		var sz: Vector3 = w["hi"] - w["lo"]
		print("  WHEEL %s hub=(%8.4f,%8.4f,%8.4f) r=%7.4f axle=%s size=(%7.4f,%7.4f,%7.4f) n=%d" % [
			String(w["tag"]), w["hub"].x, w["hub"].y, w["hub"].z, w["r"],
			str(w["axle"]), sz.x, sz.y, sz.z, w["n"]])
	_quad(wheels)

	if _cap > 0:
		print("--- all %d meshes by lowest-y ---" % _cap)
		rows.sort_custom(func(a, b): return (a["lo"] as Vector3).y < (b["lo"] as Vector3).y)
		for i in mini(_cap, rows.size()):
			var r: Dictionary = rows[i]
			var sz: Vector3 = r["hi"] - r["lo"]
			print("  %-34s c=(%8.4f,%8.4f,%8.4f) s=(%7.4f,%7.4f,%7.4f)" % [
				String(r["name"]).left(34), (r["lo"] as Vector3).x, (r["lo"] as Vector3).y, (r["lo"] as Vector3).z,
				sz.x, sz.y, sz.z])
	root.free()


func _count_named(rows: Array) -> int:
	var n := 0
	for r in rows:
		if r["wheel"]:
			n += 1
	return n


## Finds the four wheels geometrically, because three of the seven models name
## nothing a human would call a wheel and one of them calls the steering wheel
## "TYRE".
##
## A wheel is a disc: two of its three extents are the same and the third is the
## axle. So sort the AABB extents (a <= b <= c), demand b/c within 25% - which
## rejects the long thin panels that would otherwise pass on `a << c` alone - and
## a/c below 0.7. Then demand a horizontal axle, and a diameter small next to the
## car, because a wheel is never a third of the length of the car it is on.
func _find_wheels(rows: Array) -> Array:
	var size: Vector3 = _hi - _lo
	var tallest: float = maxf(size.y, maxf(size.x, size.z) * 0.9)
	var cands: Array = []
	for r in rows:
		var sz: Vector3 = (r["hi"] as Vector3) - (r["lo"] as Vector3)
		var s := [sz.x, sz.y, sz.z]
		s.sort()
		var a: float = s[0]
		var b: float = s[1]
		var c: float = s[2]
		if c <= 0.0:
			continue
		# A tyre is a disc with the tolerance of a moulded rubber part, so the two
		# in-plane extents have to be near-equal. A body panel is not: its long
		# and short in-plane extents differ by 30% or more, which is why the
		# looser test let half a bodyshell through as "wheels".
		if b / c < 0.93 or b / c > 1.08:
			continue
		if a / c < 0.22 or a / c > 0.62:
			continue
		# A wheel is never taller than the car it belongs to.
		if c > tallest * 1.05:
			continue
		# A wheel's axle is horizontal: the thin axis must not be Y.
		var axis: int = 0
		if sz.y < sz.x and sz.y <= sz.z:
			axis = 1
		elif sz.z < sz.x and sz.z < sz.y:
			axis = 2
		if axis == 1:
			continue
		cands.append({"c": ((r["lo"] as Vector3) + (r["hi"] as Vector3)) * 0.5,
			"lo": r["lo"], "hi": r["hi"], "axis": axis, "name": r["name"]})
	if cands.size() < 4:
		print("  (only %d disc candidates)" % cands.size())
		for p in cands:
			print("    cand %-24s c=(%.4f,%.4f,%.4f) s=(%.4f,%.4f,%.4f)" % [
				String(p["name"]).left(24), p["c"].x, p["c"].y, p["c"].z,
				(p["hi"] - p["lo"]).x, (p["hi"] - p["lo"]).y, (p["hi"] - p["lo"]).z])
		return []

	# Two sides by X, then two ends by Z. Splitting on the widest gap rather than
	# the midpoint, so a car whose left track is wider than its right still lands
	# 2-and-2.
	var by_x: Array = cands.duplicate()
	by_x.sort_custom(func(p, q): return p["c"].x < q["c"].x)
	var gap_x: int = _widest_gap(by_x, "x")
	var groups: Array = [by_x.slice(0, gap_x + 1), by_x.slice(gap_x + 1)]
	if groups[0].size() < 2 or groups[1].size() < 2:
		return []
	var out: Array = []
	for gi in 2:
		var by_z: Array = (groups[gi] as Array).duplicate()
		by_z.sort_custom(func(p, q): return p["c"].z < q["c"].z)
		var gap_z: int = _widest_gap(by_z, "z")
		for half in [by_z.slice(0, gap_z + 1), by_z.slice(gap_z + 1)]:
			if (half as Array).size() < 1:
				return []
			out.append(_cluster(half, ("L" if gi == 0 else "R") + ("F" if (half as Array)[0]["c"].z < 0.0 else "R")))
	return out


func _widest_gap(sorted_by_axis: Array, axis: String) -> int:
	var best := 0
	var best_d := -INF
	for i in range(sorted_by_axis.size() - 1):
		var d: float = (sorted_by_axis[i + 1]["c"][axis] - sorted_by_axis[i]["c"][axis]) / longest_or(_hi - _lo)
		if d > best_d:
			best_d = d
			best = i
	return best


func longest_or(v: Vector3) -> float:
	return maxf(maxf(v.x, v.y), v.z)


## Union of a group of wheel-part meshes: the hub is the centre of the union box
## and the radius is half the larger of the two in-plane extents.
func _cluster(parts: Array, tag: String) -> Dictionary:
	var lo := Vector3.INF
	var hi := -Vector3.INF
	var axes := {}
	for p in parts:
		lo = Vector3(minf(lo.x, p["lo"].x), minf(lo.y, p["lo"].y), minf(lo.z, p["lo"].z))
		hi = Vector3(maxf(hi.x, p["hi"].x), maxf(hi.y, p["hi"].y), maxf(hi.z, p["hi"].z))
		axes[p["axis"]] = int(axes.get(p["axis"], 0)) + 1
	var sz: Vector3 = hi - lo
	# A tyre is widest across the axle, so the diameter is max of the two axes
	# that are not the axle. Take the biggest extent that is still not thinner
	# than the other: for a disc, the two in-plane extents are equal anyway.
	var r: float = sz.y * 0.5
	if absf(sz.x) > absf(sz.z):
		r = maxf(r, sz.x * 0.5)
	var best_axis: int = 0
	for k in axes:
		if int(axes[k]) > int(axes.get(best_axis, 0)):
			best_axis = k
	return {
		"tag": tag, "hub": (lo + hi) * 0.5, "lo": lo, "hi": hi, "r": r,
		"axle": best_axis,
		"n": parts.size(),
	}


func _quad(wheels: Array) -> void:
	if wheels.size() != 4:
		print("  (did not resolve into 4 corners)")
		return
	var front := 0.0
	var rear := 0.0
	var hub_y := 0.0
	var hub_x := 0.0
	var r := 0.0
	for w in wheels:
		if String(w["tag"]).ends_with("F"):
			front += w["hub"].z
		else:
			rear += w["hub"].z
		hub_y += w["hub"].y
		hub_x += absf(w["hub"].x)
		r += w["r"]
	front *= 0.5
	rear *= 0.5
	print("  QUAD wheelbase=%.4f (front z=%+.4f rear z=%+.4f)  hub_y=%.4f  track=%.4f  r=%.4f" % [
		rear - front, front, rear, hub_y * 0.25, hub_x * 0.5, r * 0.25])


func _print_tree(n: Node, path: String, depth: int) -> void:
	if depth > 8:
		return
	if n is Node3D:
		var t: Transform3D = (n as Node3D).transform
		var sc: Vector3 = t.basis.get_scale()
		if not t.is_finite() or sc.distance_to(Vector3.ONE) > 0.0001 \
				or t.origin.length() > 0.0001 or t.basis.get_euler().length() > 0.0001:
			print("%s%-24s origin=(%9.4f,%9.4f,%9.4f) scale=(%.6f,%.6f,%.6f)%s" % [
				"  ".repeat(depth), String(n.name).left(24),
				t.origin.x, t.origin.y, t.origin.z, sc.x, sc.y, sc.z,
				"  TOP_LEVEL" if (n as Node3D).top_level else ""])
	for c in n.get_children():
		_print_tree(c, path + "/" + String(n.name), depth + 1)


func _walk(n: Node, parent_xf: Transform3D, trail: String, rows: Array) -> void:
	# Hand-accumulated, so the result never depends on tree membership, and a
	# node with `top_level` set breaks the chain instead of silently not.
	var here: Transform3D = parent_xf
	if n is Node3D:
		here = (n as Node3D).transform if (n as Node3D).top_level \
				else parent_xf * (n as Node3D).transform
	var here_trail: String = trail + "/" + String(n.name)

	if n is MeshInstance3D:
		var m: Mesh = (n as MeshInstance3D).mesh
		if m != null:
			_meshes += 1
			var tex := 0
			if m.get_surface_count() > 0:
				var mt := m.surface_get_material(0) as BaseMaterial3D
				if mt != null and mt.albedo_texture != null:
					tex = 1
					_textured += 1
				var arr := m.surface_get_arrays(0)
				if arr != null and arr[Mesh.ARRAY_VERTEX] != null:
					_verts += (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
			var lo := Vector3.INF
			var hi := -Vector3.INF
			for i in 8:
				var c: Vector3 = here * m.get_aabb().get_endpoint(i)
				lo = Vector3(minf(lo.x, c.x), minf(lo.y, c.y), minf(lo.z, c.z))
				hi = Vector3(maxf(hi.x, c.x), maxf(hi.y, c.y), maxf(hi.z, c.z))
			_lo = Vector3(minf(_lo.x, lo.x), minf(_lo.y, lo.y), minf(_lo.z, lo.z))
			_hi = Vector3(maxf(_hi.x, hi.x), maxf(_hi.y, hi.y), maxf(_hi.z, hi.z))
			rows.append({
				"name": String(n.name), "path": here_trail, "lo": lo, "hi": hi, "tex": tex,
				"wheel": _looks_like_wheel(here_trail),
			})

	for c in n.get_children():
		_walk(c, here, here_trail, rows)


func _looks_like_wheel(trail: String) -> bool:
	var t := trail.to_lower()
	for w in WHEEL_WORDS:
		if t.contains(w):
			return true
	return false
