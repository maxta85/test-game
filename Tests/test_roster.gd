extends RefCounted
## The car roster: which imported model each car wears, and the written
## decision about the models no car wears.
##
## A box is correct behaviour for a car with no model, so nothing else in the
## suite can fail when the model mapping rots - every car quietly reverts to
## boxes and the build stays green. This suite is the thing that notices.
##
## It also measures. CarRoster.measure() and CarRoster.fitted() re-derive the
## scale and the pivot from the glb files on every run, so a re-export, a
## deleted file or a copy-pasted car id turns up as a number rather than as a
## screenshot somebody has to notice.

const CAR_VISUAL := "res://Systems/vehicle/car_visual.gd"

## Fitted width and height, in metres. Widths include mirrors on most of these
## uploads, so the ceiling is generous; the floor is there to catch a model
## fitted to a different car entirely, not a modelling difference.
const CAR_WIDTH := Vector2(1.5, 2.2)
const CAR_HEIGHT := Vector2(1.0, 1.7)
## Fitted model length against CarSpec.body_length. 10% is wide enough for the
## two cars whose model is a different generation of the same shape (hayate_turbo
## is a 4.30 m Evo body on a 4.61 m spec) and narrow enough to catch a model
## assigned to the wrong car.
const LENGTH_TOLERANCE := 0.10


func run(t: TestHarness) -> void:
	_every_car_is_accounted_for(t)
	_every_model_is_on_disk(t)
	_nothing_ships_unclaimed(t)
	_models_measure_as_cars(t)
	_no_two_cars_share_a_transform(t)
	_model_length_agrees_with_the_spec(t)
	_visual_model_table_agrees(t)
	_report()


## Every car in CarDB is either wearing a model or is on the box list with a
## reason. A car on neither is a car that draws a box because nobody decided,
## which is the failure this file exists for.
func _every_car_is_accounted_for(t: TestHarness) -> void:
	for id in CarDB.ALL_IDS:
		var stem: String = CarRoster.model_for(id)
		var boxed: bool = CarRoster.draws_box(id)
		if stem != "":
			t.fails(boxed, "%s wears %s and is not also on the box list" % [id, stem])
		else:
			t.ok(boxed, "%s has no model, so it is on the box list" % id)
			t.gt(CarRoster.box_reason(id).length(), 20,
				"%s says why it draws a box" % id)


## A model nobody spawns has to say so, in writing. A glb sitting in the asset
## directory with no car behind it is download weight for a player who will
## never see it, so leaving one unremarked is not a neutral state.
func _nothing_ships_unclaimed(t: TestHarness) -> void:
	for stem in CarRoster.unclaimed():
		t.gt(String(CarRoster.MODELS[stem]["why"]).length(), 20,
			"%s spawns no car and says why" % stem)
	for stem in CarRoster.files_on_disk():
		t.ok(stem in CarRoster.MODELS,
			"%s.glb is in the roster table, claimed or explained" % stem)
	for stem in CarRoster.MODELS:
		t.ok(stem in CarRoster.files_on_disk(),
			"%s is in the roster table and on disk" % stem)


## Everything the roster promises is a real file that really loads.
func _every_model_is_on_disk(t: TestHarness) -> void:
	for stem in CarRoster.MODELS:
		var path := CarRoster.path_for(stem)
		if not t.ok(FileAccess.file_exists(path), "%s.glb is on disk" % stem):
			continue
		t.eq(_glb_version(path), 2, "%s.glb is a glTF 2.0 binary" % stem)
		var m: Dictionary = CarRoster.measure(stem)
		if not t.ok(m["ok"], "%s parses into a scene" % stem):
			continue
		t.gt(int(m["meshes"]), 0, "%s has meshes in it" % stem)
		# load() is the only path the game takes, and it needs a .import sidecar.
		# Those are gitignored, so a fresh clone has none until the project is
		# opened once; the file-level checks above are the ones that hold either way.
		if not CarRoster.is_imported(stem):
			print("      [note] %s has no .import sidecar, so load() was not exercised" % stem)
			continue
		var packed: PackedScene = load(path)
		if not t.ok(packed != null, "%s loads as a PackedScene" % stem):
			continue
		var inst: Node = packed.instantiate()
		t.gt(_count_meshes(inst), 0, "%s instances with meshes in it" % stem)
		inst.free()


## A car model at the wrong scale is worse than a box, because it looks
## deliberate. The fit is re-derived from the raw file here rather than read out
## of the generated assets/cars/fit.gd, which is the place a wrong number hides.
func _models_measure_as_cars(t: TestHarness) -> void:
	for stem in CarRoster.MODELS:
		var f: Dictionary = CarRoster.fitted(stem)
		if not t.ok(f["ok"], "%s can be fitted" % stem):
			continue
		var size: Vector3 = f["size"]
		var off: Vector3 = f["offset"]
		var lo: Vector3 = f["min"]
		var s: float = float(f["scale"])
		t.eq(int(f["length_axis"]), 2,
			"%s has its length on Z, so the fit needs no rotation" % stem)
		t.near(size.z, float(CarRoster.MODELS[stem]["length"]), 0.001,
			"%s is fitted to its target length" % stem)
		t.between(size.x, CAR_WIDTH.x, CAR_WIDTH.y, "%s fitted width is a car's width" % stem)
		t.between(size.y, CAR_HEIGHT.x, CAR_HEIGHT.y, "%s fitted height is a car's height" % stem)
		# A sign flip here is the classic: the car spawns buried in the road or
		# hovering over it, and the numbers above still look right.
		t.near(off.y + lo.y * s, 0.0, 0.002, "%s sits on y=0 once offset" % stem)


## Two cars on one model is only ever a copy-paste, and it is invisible from
## outside: the second car looks fine, it just looks exactly like the first.
func _no_two_cars_share_a_transform(t: TestHarness) -> void:
	var worn := {}
	var fitted := {}
	for stem in CarRoster.MODELS:
		var car: String = String(CarRoster.MODELS[stem]["car"])
		if car == "":
			continue
		t.fails(worn.has(stem), "%s is not worn by two cars" % stem)
		worn[stem] = car
		t.ok(car in CarDB.ALL_IDS, "%s names a car that exists (%s)" % [stem, car])
	for car in CarDB.ALL_IDS:
		var stem2: String = CarRoster.model_for(car)
		if stem2 == "":
			continue
		var f: Dictionary = CarRoster.fitted(stem2)
		var off: Vector3 = f["offset"]
		var key := "%s|%.6f|%.4f,%.4f,%.4f" % [stem2, float(f["scale"]), off.x, off.y, off.z]
		t.fails(fitted.has(key), "%s does not share %s's transform" % [car, stem2])
		fitted[key] = car


## The model is what the player sees and the CarSpec is what the car collides
## with, so a model hundreds of millimetres out from its own collision box
## looks wrong in a way neither number explains.
func _model_length_agrees_with_the_spec(t: TestHarness) -> void:
	for stem in CarRoster.MODELS:
		var car: String = String(CarRoster.MODELS[stem]["car"])
		if car == "":
			continue
		var body: float = CarDB.get_spec(car).body_length
		var ratio: float = float(CarRoster.MODELS[stem]["length"]) / body
		t.between(ratio, 1.0 - LENGTH_TOLERANCE, 1.0 + LENGTH_TOLERANCE,
			"%s model length is within %d%% of its CarSpec body" % [car, int(LENGTH_TOLERANCE * 100.0)])


## The car-to-model mapping has two copies: this roster, and CarVisual.MODELS in
## the vehicle system. Only the vehicle system can read one, so it keeps its
## copy - but a copy nobody compares against a roster is how the mapping goes
## stale without anybody finding out. Read reflectively so this suite does not
## fail to parse on a tree where the vehicle system has not landed yet.
func _visual_model_table_agrees(t: TestHarness) -> void:
	if not ResourceLoader.exists(CAR_VISUAL):
		print("      [note] no %s; nothing to cross-check" % CAR_VISUAL)
		return
	var scr: Script = load(CAR_VISUAL)
	if scr == null:
		return
	var consts: Dictionary = scr.get_script_constant_map()
	if not consts.has("MODELS"):
		print("      [note] car_visual.gd has no MODELS table; nothing to cross-check")
		return
	var visual: Dictionary = consts["MODELS"]
	for car in CarDB.ALL_IDS:
		t.eq(String(visual.get(car, "")), CarRoster.model_for(car),
			"CarVisual.MODELS agrees with the roster for %s" % car)
	for car in visual:
		t.ok(car in CarDB.ALL_IDS, "CarVisual.MODELS only names cars that exist (%s)" % car)


## Not an assertion. The roster, printed from the files rather than from
## anything written down, so the table in the handover can be checked against a
## run rather than trusted.
func _report() -> void:
	print("\n  roster")
	for car in CarDB.ALL_IDS:
		var stem: String = CarRoster.model_for(car)
		if stem == "":
			print("    %-14s %-15s no model, draws a box" % [car, "-"])
			continue
		var f: Dictionary = CarRoster.fitted(stem)
		var size: Vector3 = f["size"]
		print("    %-14s %-15s %6.3f L x %6.3f W x %6.3f H m   (raw %s, scale %.6f)" % [
			car, stem, size.z, size.x, size.y,
			CarRoster.path_for(stem).get_file(), float(f["scale"])])
	var bytes: int = CarRoster.unclaimed_bytes()
	print("    %d model files, %d orphaned, %d bytes (%.1f MB) of glb that no car spawns" % [
		CarRoster.files_on_disk().size(), CarRoster.unclaimed().size(),
		bytes, bytes / 1048576.0])
	for stem in CarRoster.unclaimed():
		print("      %-14s %s" % [stem, String(CarRoster.MODELS[stem]["why"])])


## Read a glTF binary header: magic "glTF" (bytes 0-3), version (bytes 4-7),
## total length as a uint64 (bytes 8-15).
func _glb_version(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return -1
	var head := f.get_buffer(12)
	f.close()
	if head.size() < 12 or head.slice(0, 4).get_string_from_ascii() != "glTF":
		return -1
	return int(head.decode_u32(4))


func _count_meshes(n: Node) -> int:
	var c: int = 1 if n is MeshInstance3D else 0
	for child in n.get_children():
		c += _count_meshes(child)
	return c
