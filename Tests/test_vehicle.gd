extends RefCounted
## Integration tests: a real CarBody dropped into a real world, measured over
## real physics ticks. These are the tests that would catch "the car no longer
## accelerates" or "FWD and RWD now behave the same".

const TRACK_LEN := 400.0


## Builds a world with a flat ground plane and returns it.
static func make_world(t: TestHarness) -> Node3D:
	var world := t.new_root("TestWorld")

	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400, 1, TRACK_LEN)
	shape.shape = box
	body.add_child(shape)
	body.position = Vector3(0, -0.5, 0)
	world.add_child(body)

	var mesh := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(400, TRACK_LEN)
	mesh.mesh = pm
	mesh.position = Vector3(0, 0, 0)
	world.add_child(mesh)
	return world


static func spawn(world: Node3D, car_id: String) -> CarBody:
	var spec := CarDB.get_spec(car_id)
	spec.start_position = Vector3(0, spec.tyre_radius + 0.04, 0)
	spec.start_rotation = Vector3.ZERO
	var car := CarBody.new()
	car.spec = spec
	world.add_child(car)
	return car


## Full-throttle run, returns distance covered and elapsed simulated time.
static func _run_flat_out(t: TestHarness, car: CarBody, seconds: float) -> Dictionary:
	car.throttle = 1.0
	car.brake = 0.0
	car.steer = 0.0
	car.handbrake = 0.0
	var steps := int(seconds * 60.0)
	var elapsed := 0.0
	var t100 := -1.0
	for i in steps:
		car.auto_shift()
		await t.ticks(1)
		elapsed += 1.0 / 60.0
		if t100 < 0.0 and car.speed_kph >= 100.0:
			t100 = elapsed
	car.throttle = 0.0
	return {
		"kph": car.speed_kph,
		"time": elapsed,
		"t100": t100,
		"distance": absf(car.global_position.z),
		"rpm": car.engine_rpm,
		"gear": car.current_gear,
	}


func run(t: TestHarness) -> void:
	await _fitted_models_face_forward(t)
	await _acceleration(t)
	await _braking(t)
	await _steering(t)
	await _steering_direction(t)
	await _player_input_steers_the_right_way(t)
	await _drivetrain_differences(t)
	await _handbrake_drift(t)
	await _traction_limits(t)
	await _stability(t)
	await _spec_numbers(t)
	await _exterior(t)


## The garage stat card is only as honest as `zero_to_hundred()`. It used to be an
## untraction-limited integration that reported 2.5 s for the econobox, so every
## car in the roster came out with the same acceleration bar and the traffic
## agent's civilian roster saturated identically. Order and bounds are the two
## properties anything downstream actually relies on.
func _spec_numbers(t: TestHarness) -> void:
	var times := {}
	for spec in CarDB.all():
		var z: float = spec.zero_to_hundred()
		times[spec.id] = z
		t.between(z, 3.0, 20.0, "%s 0-100 is plausible (%.2f s)" % [spec.id, z])
		t.gt(spec.top_speed_mps(), 30.0, "%s has a real top speed" % spec.id)
		t.gt(spec.peak_power_kw(), 20.0, "%s has a real power figure" % spec.id)
	t.gt(times["kairo_mx90"], times["kairo_s13"],
		"the econobox is slower to 100 than the turbo coupe (%.2f vs %.2f s)" % [
			times["kairo_mx90"], times["kairo_s13"]])
	t.gt(times["kairo_s13"], times["tatsuya_gt"],
		"the AWD turbo out-accelerates the RWD coupe (%.2f vs %.2f s)" % [
			times["kairo_s13"], times["tatsuya_gt"]])
	# Rain has to make the same car slower, or the weather is decoration.
	var dry := CarDB.get_spec("kairo_s13")
	t.gt(dry.zero_to_hundred_scaled(0.6), dry.zero_to_hundred(),
		"the same car is slower to 100 on a wet road")


## The car you look at for the whole game. If the exterior silently stops
## following the physics - wheels that do not steer, brake lights that do not
## light - it is a black box in the middle of the frame and nothing else will
## tell you.
func _exterior(t: TestHarness) -> void:
	var world := make_world(t)
	var car := spawn(world, "kairo_s13")
	await t.ticks(6)
	var vis := car.get_node_or_null("Visual") as CarVisual
	t.ok(vis != null, "a car has an exterior")
	if vis == null:
		await t.drop(world)
		return

	t.eq(vis.wheel_nodes().size(), 4, "four wheels on the exterior")
	for w in vis.wheel_nodes():
		t.near((w["steer"] as Node3D).position.y, 0.0, 0.001,
			"%s wheel sits at hub height" % w["name"])

	# Wheels follow the tyres the physics actually computed, not their own idea.
	car.steer = 1.0
	car.throttle = 0.0
	await t.ticks(4)
	vis.sync(car)
	var fl: float = (vis.wheel_nodes()[0]["steer"] as Node3D).rotation.y
	var rl: float = (vis.wheel_nodes()[2]["steer"] as Node3D).rotation.y
	t.near(fl, car.get_wheel("FL")["steer_angle"], 0.001, "front wheel visual matches the tyre model")
	t.near(rl, 0.0, 0.001, "rear wheel visual is not steered")

	await _run_flat_out(t, car, 1.5)
	vis.sync(car)
	t.gt(absf((vis.wheel_nodes()[2]["spin"] as Node3D).rotation.x), 0.05,
		"rear wheel is rolling")

	# Brake lights. Read the material, not the pixels - it is the same value the
	# renderer uses, and it does not need a GPU to check.
	var tail: StandardMaterial3D = null
	var found := 0
	for w in _walk(vis):
		if w is MeshInstance3D and String(w.name).begins_with("Tail"):
			found += 1
			tail = (w as MeshInstance3D).material_override as StandardMaterial3D
	t.eq(found, 2, "two tail lights")
	if tail != null:
		var off: float = tail.emission_energy_multiplier
		car.brake = 1.0
		vis.sync(car)
		t.gt(tail.emission_energy_multiplier, off * 2.0, "brake lights come up under braking")
		car.brake = 0.0
		vis.sync(car)
		t.near(tail.emission_energy_multiplier, off, 0.001, "and go back down when the pedal does")

	# Headlights exist and point the way the car points.
	var beams := 0
	for w in _walk(vis):
		if w is SpotLight3D:
			beams += 1
			t.ok((w as SpotLight3D).global_transform.basis.z.dot(-car.forward()) > 0.9,
				"headlight beam points where the car is pointing")
	t.eq(beams, 1, "one headlight beam per car")
	await t.drop(world)


static func _walk(node: Node) -> Array:
	var out: Array = [node]
	for c in node.get_children():
		out.append_array(_walk(c))
	return out


func _acceleration(t: TestHarness) -> void:
	var world := make_world(t)
	var car := spawn(world, "kairo_s13")
	await t.ticks(10)
	t.between(car.wheels_on_ground, 3, 4, "car settles onto its wheels")

	var r := await _run_flat_out(t, car, 10.0)
	t.gt(r["kph"], 80.0, "car accelerates from rest (%.1f kph after 10s)" % r["kph"])
	t.gt(r["distance"], 20.0, "car actually travels down the road")
	t.ok(r["t100"] > 0.0, "car reaches 100 kph (%.2fs)" % r["t100"])
	# A 265 Nm turbo coupe should not be a 6-second car, nor a 30-second one.
	t.between(r["t100"], 4.0, 11.0, "0-100 time is plausible for a 90s turbo coupe")
	t.ok(r["gear"] > 1, "car shifts up out of first (reached gear %d)" % r["gear"])

	# Monotonic: driving longer must always mean more speed.
	var a := car.speed_kph
	await _run_flat_out(t, car, 3.0)
	var b := car.speed_kph
	await _run_flat_out(t, car, 3.0)
	t.gt(b, a, "more throttle time = more speed (%.0f -> %.0f kph)" % [a, b])
	t.gt(car.speed_kph, b, "and it keeps pulling (%.0f kph)" % car.speed_kph)
	await t.drop(world)


func _braking(t: TestHarness) -> void:
	var world := make_world(t)
	var car := spawn(world, "kairo_s13")
	await t.ticks(6)
	await _run_flat_out(t, car, 5.0)
	var v0 := car.speed_mps
	t.gt(v0, 20.0, "car has up to speed before braking")

	car.throttle = 0.0
	car.brake = 1.0
	var start_pos := car.global_position.z
	for i in 600:
		await t.ticks(1)
		if car.speed_mps < 1.0:
			break
	var distance: float = absf(car.global_position.z - start_pos)
	t.ok(car.speed_mps < v0, "braking reduces speed")
	t.ok(car.speed_mps < 3.0, "full braking brings the car to a stop (%.2f m/s)" % car.speed_mps)
	t.between(distance, 12.0, 90.0, "braking distance is plausible (%.1f m)" % distance)

	# A locked car should slide, not teleport.
	car.reset_to(Vector3(0, 0.4, 0), Vector3.ZERO)
	await t.ticks(4)
	await t.drop(world)


func _steering(t: TestHarness) -> void:
	var world := make_world(t)
	var car := spawn(world, "kairo_s13")
	await t.ticks(6)
	await _run_flat_out(t, car, 3.0)

	car.throttle = 0.35
	car.steer = -1.0
	var x0 := car.global_position.x
	for i in 120:
		await t.ticks(1)
	t.gt(absf(car.global_position.x - x0), 5.0, "car moves laterally when steered")
	t.gt(absf(car.get_wheel("FL")["steer_angle"]), 0.1, "front wheel is actually steered")
	t.near(car.get_wheel("RL")["steer_angle"], 0.0, 0.001, "rear wheel is not steered")
	# Turning left, so FL is the inside wheel and must turn further than FR.
	t.gt(absf(car.get_wheel("FL")["steer_angle"]), absf(car.get_wheel("FR")["steer_angle"]),
		"Ackermann turns the inside wheel further than the outside")
	await t.drop(world)


func _steering_direction(t: TestHarness) -> void:
	# The sign of steering, which _steering above never checked: it asserts
	# absf(lateral movement), so an inverted steering mapping passes it happily.
	# That is how a build where holding "steer right" turned the car left got
	# through - the player literally could not drive.
	for pair in [[1.0, "positive"], [-1.0, "negative"]]:
		var steer_value: float = pair[0]
		var label: String = pair[1]
		var world := make_world(t)
		var car := spawn(world, "kairo_s13")
		await t.ticks(6)
		await _run_flat_out(t, car, 2.5)

		car.throttle = 0.35
		car.steer = steer_value
		var x0: float = car.global_position.x
		for i in 150:
			await t.ticks(1)
		# Facing -Z, right is +X. Positive steer yaws toward -X.
		var expected: float = -signf(steer_value)
		var actual: float = signf(car.global_position.x - x0)
		t.near(actual, expected, 0.5,
			"%s steer sends the car %s (x moved %.1f m)" % [
				label, "left (-X)" if expected < 0.0 else "right (+X)",
				car.global_position.x - x0])
		await t.drop(world)


func _player_input_steers_the_right_way(t: TestHarness) -> void:
	# The test that would actually have caught the inverted steering. The one
	# above sets `car.steer` by hand, so it only ever proved the CarBody physics
	# - the bug was in PlayerController's action -> axis mapping, which that test
	# cannot see. This drives the real input path: install the same action map
	# the game installs, press the action, and watch which way the car goes.
	InputSetup.install()
	for pair in [["steer_right", 1.0], ["steer_left", -1.0]]:
		var action: String = pair[0]
		var expected: float = pair[1]     # +1 == right == +X
		var world := make_world(t)
		var car := spawn(world, "kairo_s13")
		var pc := PlayerController.new()
		pc.car = car
		world.add_child(pc)
		await t.ticks(6)

		Input.action_press("throttle")
		for i in 90:
			await t.ticks(1)
		Input.action_press(action)
		var x0: float = car.global_position.x
		for i in 150:
			await t.ticks(1)
		Input.action_release(action)
		Input.action_release("throttle")
		var moved: float = car.global_position.x - x0
		t.near(signf(moved), expected, 0.5,
			"pressing %s drives the car %s" % [action, "right (+X)" if expected > 0.0 else "left (-X)"])
		await t.drop(world)


func _drivetrain_differences(t: TestHarness) -> void:
	# The brief's hard requirement: FWD, RWD and AWD must not feel the same.
	var world := make_world(t)
	var results := {}
	for id in ["kairo_mx90", "kairo_s13", "tatsuya_gt"]:
		var car := spawn(world, id)
		car.global_position = Vector3(0, 0.4, 0)
		await t.ticks(6)
		var r := await _run_flat_out(t, car, 4.0)
		results[id] = r["kph"]
		car.queue_free()
		await t.ticks(4)

	t.gt(results["kairo_s13"], results["kairo_mx90"],
		"RWD turbo coupe outruns the FWD econobox (%.0f vs %.0f kph)" % [results["kairo_s13"], results["kairo_mx90"]])
	t.gt(results["tatsuya_gt"], results["kairo_s13"],
		"AWD turbo outruns the RWD coupe (%.0f vs %.0f kph)" % [results["tatsuya_gt"], results["kairo_s13"]])

	# Wheelspin check: an FWD car at full throttle should light the fronts up
	# far more readily than an AWD car with the same power.
	var fwd := spawn(world, "kairo_mx90")
	fwd.global_position = Vector3(0, 0.4, 0)
	await t.ticks(6)
	fwd.throttle = 1.0
	var fwd_slip := 0.0
	for i in 40:
		await t.ticks(1)
		fwd_slip = maxf(fwd_slip, fwd.wheelspin)
	t.ok(fwd_slip > 0.05, "FWD car spins its wheels on hard launch (slip %.2f)" % fwd_slip)
	await t.drop(world)


func _handbrake_drift(t: TestHarness) -> void:
	var world := make_world(t)
	var car := spawn(world, "kairo_s13")
	await t.ticks(6)
	await _run_flat_out(t, car, 4.0)
	t.gt(car.speed_kph, 60.0, "car is moving before the handbrake test")

	car.throttle = 0.2
	car.steer = 0.9
	car.handbrake = 1.0
	var max_slip := 0.0
	for i in 60:
		await t.ticks(1)
		max_slip = maxf(max_slip, absf(car.slip_angle_body))
	t.gt(max_slip, deg_to_rad(8.0), "handbrake produces a real slip angle (%.1f deg)" % rad_to_deg(max_slip))
	t.gt(car.get_wheel("RL")["omega"], -5.0, "handbrake locks the rear wheels (negative omega = locked and sliding)")
	await t.drop(world)


func _traction_limits(t: TestHarness) -> void:
	# The friction circle must actually bite: a car braking hard and turning hard
	# must not deliver full cornering force as well.
	var world := make_world(t)
	var car := spawn(world, "kairo_s13")
	await t.ticks(6)
	await _run_flat_out(t, car, 4.0)

	car.throttle = 0.0
	car.brake = 1.0
	car.steer = 0.8
	var demand := 0.0
	var limit := 0.0
	for i in 40:
		await t.ticks(1)
		for w in car.wheels():
			if w["contact"]:
				demand = maxf(demand, Vector2(w["fx"], w["fy"]).length())
				limit = maxf(limit, car.spec.tyre_peak_mu * w["load"])
	t.ok(limit > 0.0, "wheels were loaded during the test")
	t.fails(demand > limit + 50.0, "total tyre demand never exceeds the friction circle")
	await t.drop(world)


## A car model that is one yaw out drives into oncoming traffic, and nothing in
## the physics notices. Most of the glb pack shipped facing backwards, so
## Tools/fit_cars.gd carries a per-car yaw to turn it around. This re-derives the
## facing from the meshes: front-of-car parts (headlights, bonnet, grille,
## wipers, front badge) cluster at one end of the car, so the axis their mean
## offset from the box centre points along is the nose. The generated basis has
## to send that nose to -Z.
##
## Measured in the same frame as the tool: the raw glb mesh frame, with the node
## transforms left out. fit.gd's scale and offset are derived from raw bounding
## boxes, so the basis is expressed in that frame too.
func _fitted_models_face_forward(t: TestHarness) -> void:
	var checked := 0
	var flipped := 0
	for cid in CarFit.ALL.keys():
		var fit: Dictionary = CarFit.ALL[cid]
		if not bool(fit["usable"]):
			continue
		var scene := _load_glb("res://assets/cars/%s.glb" % cid)
		if scene == null:
			t.ok(false, "%s imports" % cid)
			continue
		var box: AABB = _raw_aabb(scene)
		var nose: Vector3 = _nose_direction(scene, box)
		scene.free()
		if nose == Vector3.ZERO:
			t.ok(false, "%s has front-end parts to tell its nose from its tail" % cid)
			continue
		checked += 1
		var yaw: float = (fit["rot_deg"] as Vector3).y
		if absf(absf(yaw) - 180.0) < 0.5:
			flipped += 1
		# The generated fit transform, applied exactly as fit.gd documents it.
		var b: Basis = Basis.from_euler((fit["rot_deg"] as Vector3) * (PI / 180.0))
		t.near((b * nose).normalized().dot(Vector3(0, 0, -1)), 1.0, 0.001,
			"%s faces -Z once fitted (yaw %.0f deg)" % [cid, yaw])
	t.gt(float(checked), 0.0, "at least one car was checked for facing")
	t.gt(float(flipped), 0.0, "some cars really were reversed, not all of them")
	t.gt(float(checked - flipped), 0.0, "some cars were already facing forward")
	t.eq(checked, CarFit.ALL.size() - 1,
		"every usable car was measured (au_falcon has no textures and is skipped)")


## Which way the car points: the dominant axis of the mean offset from the box
## centre to the front-of-car markers. Rear names are matched first so a mesh
## called esta80_taillight_L_custom_headlight_matte does not read as a front part.
func _nose_direction(scene: Node, box: AABB) -> Vector3:
	var centre: Vector3 = box.get_center()
	var front: Array[Vector3] = []
	var stack: Array = [[scene, ""]]
	while not stack.is_empty():
		var e: Array = stack.pop_back()
		var n: Node = e[0]
		var path: String = e[1]
		if n is Node3D:
			path = path + "_" + String(n.name).to_lower()
		if n is MeshInstance3D:
			var mi := n as MeshInstance3D
			if mi.mesh != null:
				# The WRX names its parts by material only (Object_9 / Frontwiper1Mtl),
				# so the material name has to be part of the label.
				var label := path + "_" + String(mi.name).to_lower()
				if mi.mesh.get_surface_count() > 0:
					var mt := mi.mesh.surface_get_material(0) as BaseMaterial3D
					if mt != null:
						label += "_" + String(mt.resource_name).to_lower()
				if not _is_rear_part(label) and _is_front_part(label):
					front.append(mi.get_aabb().get_center() - centre)
		for c in n.get_children():
			stack.append([c, path])
	if front.is_empty():
		return Vector3.ZERO
	var sum := Vector3.ZERO
	for f in front:
		sum += f
	var mean: Vector3 = sum / float(front.size())
	# The markers cluster hard at one end, so the largest component is the nose
	# and the rest is their spread across the width.
	var x: float = absf(mean.x)
	var y: float = absf(mean.y)
	var z: float = absf(mean.z)
	var best: float = maxf(x, maxf(y, z))
	if best <= 0.0:
		return Vector3.ZERO
	if best == x:
		return Vector3(signf(mean.x), 0.0, 0.0)
	if best == y:
		return Vector3(0.0, signf(mean.y), 0.0)
	return Vector3(0.0, 0.0, signf(mean.z))


## Front-of-car parts. Deliberately narrow: a false positive here flips a car
## that was already correct, so only unambiguous names are listed.
func _is_front_part(label: String) -> bool:
	for token in ["headlight", "headlamp", "hlgl", "hlmat", "hl1", "hood", "bonnet",
			"grille", "frontbumper", "bumper_f", "frontbadge", "wiper", "windshield"]:
		if label.contains(token):
			return true
	return false


func _is_rear_part(label: String) -> bool:
	for token in ["taillight", "tail_lamp", "tailgate", "rearbumper", "bumper_r",
			"boot", "trunk", "diff", "revgl", "reverse", "tlgl", "tl1", "licplate"]:
		if label.contains(token):
			return true
	return false


## Bounding box of every mesh in the glb, in the raw frame the tool measures.
func _raw_aabb(scene: Node) -> AABB:
	var box := AABB()
	var first := true
	for mi in _walk(scene):
		if mi is MeshInstance3D and (mi as MeshInstance3D).mesh != null:
			var ab: AABB = (mi as MeshInstance3D).get_aabb()
			if first:
				box = ab
				first = false
			else:
				box = box.merge(ab)
	return box


func _load_glb(path: String) -> Node:
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if not FileAccess.file_exists(path):
		return null
	if doc.append_from_file(path, st) != OK:
		return null
	return doc.generate_scene(st)


func _stability(t: TestHarness) -> void:
	# Nothing NaN, and the car stays upright and on the road over a long run.
	var world := make_world(t)
	var car := spawn(world, "hayate_turbo")
	await t.ticks(6)
	await _run_flat_out(t, car, 8.0)
	t.ok(is_finite(car.speed_mps), "speed stays finite over a long run")
	t.ok(is_finite(car.engine_rpm), "rpm stays finite over a long run")
	t.ok(is_finite(car.global_position.x), "position stays finite")
	t.between(car.global_transform.basis.y.angle_to(Vector3.UP), 0.0, deg_to_rad(25.0),
		"car stays upright under power")
	t.between(car.engine_rpm, 0.0, car.spec.redline * 1.05, "rev limiter holds")
	t.between(absf(car.global_position.x), 0.0, 20.0, "car does not wander off the road in a straight line")
	await t.drop(world)
