extends SceneTree
## Print the measurement of every car glb in the repo: world-space AABB, mesh
## and vertex counts, how many meshes kept their textures, and the scale and
## pivot that Tools/fit_cars.gd would apply.
##
## Run: /home/coder/tools/godot --headless --path . --script res://Tools/measure_cars.gd
## (run.sh eats --script, so call the binary directly.)
##
## The walk itself is CarRoster.measure() / CarRoster.fitted() - the same code
## Tests/test_roster.gd uses, so a number printed here is a number they agree
## with. That sharing is the point: the fit numbers used to live only in a
## generated file, which is exactly the place a wrong number hides.
##
## Known ceiling, not measured here: which end of each model is the nose.
## Nothing in a glb records it. A height profile along the length was tried and
## is not decisive - both ends of a car are bumpers, and a boot lid and a bonnet
## differ by about the same amount as the front and rear overhangs do. Settling
## it costs one render: instantiate each fitted model at the origin with a side
## camera and look, which is a scene this repo does not have a home for yet. A
## wrong answer is a 180-degree spin on every car, so it is a real risk, and it
## is not a risk worth guessing at.


func _initialize() -> void:
	for stem in CarRoster.files_on_disk():
		_measure(stem)
	quit()


func _measure(stem: String) -> void:
	var m: Dictionary = CarRoster.measure(stem, true)
	if not m["ok"]:
		print("%-16s %s" % [stem, String(m["reason"])])
		return
	var lo: Vector3 = m["min"]
	var raw: Vector3 = m["size"]
	var row: String = "%-16s %s" % [
		stem,
		"car=" + (String(CarRoster.MODELS[stem]["car"]) if stem in CarRoster.MODELS else "NOT IN ROSTER"),
	]
	row += "  meshes=%-4d verts=%-8d textured=%-3d/%-4d" % [
		int(m["meshes"]), int(m["verts"]), int(m["textured"]), int(m["meshes"])]
	row += "  min=(%8.2f,%8.2f,%8.2f)  raw=(%.3f, %.3f, %.3f)" % [
		lo.x, lo.y, lo.z, raw.x, raw.y, raw.z]
	print(row)

	var f: Dictionary = CarRoster.fitted(stem) if stem in CarRoster.MODELS else {"ok": false}
	if not f["ok"]:
		print("%-16s   no fit" % [""])
		return
	var out: Vector3 = f["size"]
	print("%-16s   scale=%-10.6f -> %6.3f L x %6.3f W x %6.3f H m   offset=(%6.3f, %6.3f, %6.3f)" % [
		"", float(f["scale"]), out.z, out.x, out.y,
		f["offset"].x, f["offset"].y, f["offset"].z])
