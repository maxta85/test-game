extends Node
##
## Playtest harness: boots the real game and drives it with scripted input.
##
## Unit tests pass on this project while the car drives backwards with dead
## wheels, because a test asserts on numbers and never looks at a frame. This
## exists so "does it drive" is answered by driving it: it captures PNGs at
## each phase and prints a verdict block on the things that are easy to get
## silently wrong (facing vs travelling, wheels spinning, gears engaging, the
## car actually accelerating).
##
##   godot --path . res://Tools/playtest.tscn --fixed-fps 60
##
## Frames land in shots/playtest_*.png and the summary goes to stdout.

const OUT_DIR := "res://shots"
const FRAME_EVERY := 0.5

## Phases in order. Each holds its actions for `hold` seconds.
## steer is signed: the controller documents -1 as full right.
const PHASES := [
	{"name": "grid", "hold": 1.5, "throttle": 0.0, "steer": 0.0, "handbrake": 0.0},
	{"name": "launch", "hold": 4.0, "throttle": 1.0, "steer": 0.0, "handbrake": 0.0},
	{"name": "corner", "hold": 2.5, "throttle": 0.45, "steer": -0.7, "handbrake": 0.0},
	{"name": "drift", "hold": 1.5, "throttle": 0.0, "steer": -0.9, "handbrake": 1.0},
	{"name": "power", "hold": 3.0, "throttle": 1.0, "steer": 0.0, "handbrake": 0.0},
]

var main: Node
var log: Array[String] = []
var next_frame_at := 0.0
var elapsed := 0.0

var origin := Vector3.ZERO
var origin_basis := Basis.IDENTITY
var max_speed := 0.0
var max_spin := 0.0
var max_slip := 0.0
var max_gear := 0
var min_wheels_ground := 99
var samples := 0

## The player smoke test above only ever looks at the car the player drives, so the
## rival -- the one thing the AI is actually judged on -- was invisible to it. These
## are the numbers the AI has to be measured on: how long a lap takes, and how much
## of it happens off the tarmac.
var rival: Node = null
var rival_frames := 0
var rival_off_frames := 0
var rival_excursions := 0
var rival_was_off := false
var rival_max_over := 0.0
var rival_max_lateral := 0.0
var rival_lap_start := -1.0
var rival_lap_time := -1.0
var rival_started_off := 0.0
var RIVAL_LAP_TIMEOUT := 240.0
## A lap is minutes long, and every grab is a PNG write. Watching the player smoke
## test every tenth frame is fine; watching a whole lap that way buries the run in
## thousands of screenshots.
var RIVAL_FRAME_EVERY := 180.0


func _ready() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	main = load("res://Game/main.tscn").instantiate()
	add_child(main)
	await get_tree().process_frame
	await _wait_for_boot()
	await _start_race()
	await _drive()


func _wait_for_boot() -> void:
	var t := 0.0
	while main.world == null and t < 60.0:
		await get_tree().process_frame
		t += get_process_delta_time()
	if main.world == null:
		print("PLAYTEST FATAL: world never built")
		get_tree().quit(1)
		return
	print("[playtest] world ready after %.1f s" % t)


func _start_race() -> void:
	if main.has_method("_auto_start_race"):
		main.call("_auto_start_race")
	else:
		print("PLAYTEST FATAL: no _auto_start_race on the entry point")
		get_tree().quit(1)
		return
	# let the lights and the field settle
	for i in 60:
		await get_tree().process_frame
	print("[playtest] race started, player car =", main.player_car != null)
	if main._rivals.size() > 0:
		rival = main._rivals[0]
		print("[playtest] observing rival car =", rival.name)


## One tick of rival bookkeeping. `over` is how many metres past the edge of the
## tarmac the car is, so a car clipping a kerb reads ~0 and only real excursions
## accumulate distance.
func _sample_rival() -> void:
	if rival == null or main.graph == null:
		return
	rival_frames += 1
	var near: Dictionary = main.graph.nearest_road(rival.global_position)
	if near.is_empty() or int(near["edge"]) < 0:
		return
	var lat := absf(float(near["lateral"]))
	var half := float(main.graph.edges[int(near["edge"])]["width"]) * 0.5
	var over := lat - half
	rival_max_lateral = maxf(rival_max_lateral, lat)
	if over > 0.5:
		rival_off_frames += 1
		rival_max_over = maxf(rival_max_over, over)
		if not rival_was_off:
			rival_excursions += 1
			rival_was_off = true
			if rival_excursions == 1:
				rival_started_off = over
	else:
		rival_was_off = false


## Hand the race back to the AI and time a full lap. The player parks on the racing
## line with the brakes on so it does not interfere, and we watch the rival from the
## lights to the flag.
func _rival_race() -> void:
	if rival == null:
		print("[playtest] RIVAL: no rival car in the race, cannot measure the AI")
		return
	_hold({"brake": 1.0})
	var start_laps: int = main.race.laps(1)
	rival_lap_start = main.race.race_time
	var frames := 0
	var next_report := 0.0
	next_frame_at = elapsed + RIVAL_FRAME_EVERY
	print("[playtest] --- rival lap: AI driving, player parked ---")
	while frames < int(RIVAL_LAP_TIMEOUT * 60.0):
		await get_tree().process_frame
		var dt := get_process_delta_time()
		elapsed += dt
		frames += 1
		if elapsed >= next_frame_at:
			next_frame_at = elapsed + RIVAL_FRAME_EVERY
			await _grab("rival_%02d" % int(elapsed / RIVAL_FRAME_EVERY))
		_sample_rival()
		# A live trace, because "the AI never finishes the lap" is only
		# diagnosable if you can see where it stops making progress.
		if main.race.race_time >= next_report:
			next_report = main.race.race_time + 5.0
			print("[playtest]   t=%5.1fs lap=%d pos=%.0f,%.0f lat=%.1fm kph=%.0f off=%d" % [
				main.race.race_time, main.race.laps(1),
				rival.global_position.x, rival.global_position.z,
				rival_max_lateral, float(rival.speed_kph), rival_off_frames])
		if main.race.laps(1) > start_laps:
			break
	rival_lap_time = main.race.race_time - rival_lap_start


func _hold(actions: Dictionary) -> void:
	for k in ["throttle", "steer_left", "steer_right", "handbrake", "brake"]:
		if Input.is_action_pressed(k):
			Input.action_release(k)
	if float(actions.get("throttle", 0.0)) > 0.0:
		Input.action_press("throttle", float(actions["throttle"]))
	if float(actions.get("steer", 0.0)) < 0.0:
		Input.action_press("steer_right", absf(float(actions["steer"])))
	if float(actions.get("steer", 0.0)) > 0.0:
		Input.action_press("steer_left", absf(float(actions["steer"])))
	if float(actions.get("handbrake", 0.0)) > 0.0:
		Input.action_press("handbrake", float(actions["handbrake"]))
	if float(actions.get("brake", 0.0)) > 0.0:
		Input.action_press("brake", float(actions["brake"]))


func _drive() -> void:
	var car: Node = main.player_car
	if car == null:
		print("PLAYTEST FATAL: no player_car after race start")
		get_tree().quit(1)
		return

	origin = car.global_position
	origin_basis = car.global_transform.basis

	for phase in PHASES:
		_hold(phase)
		var name_s: String = phase["name"]
		var hold: float = phase["hold"]
		var phase_t := 0.0
		next_frame_at = elapsed
		print("[playtest] --- %s (%.1fs) ---" % [name_s, hold])
		while phase_t < hold:
			await get_tree().process_frame
			var dt := get_process_delta_time()
			elapsed += dt
			phase_t += dt
			_sample(car, name_s)
			_sample_rival()
			if elapsed >= next_frame_at:
				next_frame_at = elapsed + FRAME_EVERY
				await _grab("%s_%02d" % [name_s, int(elapsed / FRAME_EVERY)])
		_hold({})

	await _rival_race()
	_report(car)
	get_tree().quit(0)


func _sample(car: Node, phase: String) -> void:
	samples += 1
	max_speed = maxf(max_speed, float(car.speed_kph))
	max_gear = maxi(max_gear, int(car.current_gear))
	max_slip = maxf(max_slip, absf(float(car.slip_angle_body)))
	min_wheels_ground = mini(min_wheels_ground, int(car.wheels_on_ground))
	for wn in ["FL", "FR", "RL", "RR"]:
		var w: Dictionary = car.get_wheel(wn)
		if w.has("spin_vis"):
			max_spin = maxf(max_spin, absf(float(w["spin_vis"])))
	log.append("%.2f\t%s\tspd=%.1f\tgear=%d\trpm=%.0f\tslip=%.3f\tspin=%.2f\tpos=%.1f,%.1f\tground=%d" % [
		elapsed, phase, float(car.speed_kph), int(car.current_gear),
		float(car.engine_rpm), float(car.slip_angle_body), max_spin,
		car.global_position.x, car.global_position.z, int(car.wheels_on_ground),
	])


func _grab(tag: String) -> void:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	if img == null:
		return
	img.save_png("%s/playtest_%s.png" % [OUT_DIR, tag])


func _report(car: Node) -> void:
	# Travel measured along the car's own forward axis at the start, so a model
	# mounted 180 degrees out shows up as negative travel rather than as a
	# plausible-looking distance.
	var moved: Vector3 = car.global_position - origin
	var forward := -origin_basis.z
	var along := moved.dot(forward)
	var lateral := moved.dot(origin_basis.x)

	print("")
	print("=".repeat(58))
	print("PLAYTEST VERDICT   (%d samples over %.1f s)" % [samples, elapsed])
	print("=".repeat(58))
	print("travel along start-forward : %+.1f m   (sideways %+.1f m)" % [along, lateral])
	print("max speed                  : %.1f km/h" % max_speed)
	print("highest gear reached       : %d" % max_gear)
	print("max wheel spin_vis         : %.2f rad" % max_spin)
	print("max body slip angle        : %.3f rad (%.1f deg)" % [max_slip, rad_to_deg(max_slip)])
	print("min wheels on ground       : %d" % min_wheels_ground)

	# The player checks above say nothing about the AI, so the rival gets its own
	# verdict: a full lap driven by the AI, and how much of it was on the tarmac.
	var pct_off := 100.0 * float(rival_off_frames) / float(maxi(rival_frames, 1))
	print("")
	print("RIVAL (AI) VERDICT   (%d samples)" % rival_frames)
	print("  lap time, AI driving a full lap : %s" % (
		"%.1f s" % rival_lap_time if rival_lap_time > 0.0 else "DID NOT FINISH A LAP"))
	print("  off-road excursions (>0.5 m past the edge) : %d" % rival_excursions)
	print("  off-road samples                 : %d of %d (%.1f%%)" % [rival_off_frames, rival_frames, pct_off])
	print("  worst excursion past the tarmac  : %.1f m" % rival_max_over)
	print("  farthest from any road centreline : %.1f m" % rival_max_lateral)

	var fails: Array[String] = []
	if along <= 1.0:
		fails.append("CAR NOT TRAVELLING FORWARD (%.1f m) - model is backwards or input is inverted" % along)
	if max_speed < 15.0:
		fails.append("CAR DID NOT ACCELERATE (max %.1f km/h) - throttle is not reaching the tyre model" % max_speed)
	if max_spin < 0.5:
		fails.append("WHEELS NEVER SPUN (max spin_vis %.2f rad) - the visual wheel nodes are not being driven" % max_spin)
	if max_gear < 2:
		fails.append("NEVER SHIFTED UP (gear %d) - gearbox is stuck or the engine is not making torque" % max_gear)
	if max_slip < 0.15:
		fails.append("HANDBRAKE PRODUCED NO SLIP (max %.1f deg) - the rear is not breaking away" % rad_to_deg(max_slip))
	if min_wheels_ground < 3:
		fails.append("CAR LEFT THE GROUND (min %d wheels down) - suspension or ride height is wrong" % min_wheels_ground)
	if rival == null:
		fails.append("NO RIVAL CAR - there was no AI in the race to measure")
	else:
		if rival_lap_time <= 0.0:
			fails.append("AI DID NOT COMPLETE A LAP in %.0f s" % RIVAL_LAP_TIMEOUT)
		if rival_excursions > 0:
			fails.append("AI GOES OFF ROAD (%d excursions, worst %.1f m past the edge, %.1f%% of the lap)" % [
				rival_excursions, rival_max_over, pct_off])

	print("")
	if fails.is_empty():
		print("ALL CHECKS PASSED")
	else:
		print("FAILURES (%d):" % fails.size())
		for f in fails:
			print("  - %s" % f)
	print("")
	print("telemetry -> %s/playtest_telemetry.tsv" % OUT_DIR)
	print("frames    -> %s/playtest_*.png" % OUT_DIR)
	print("=".repeat(58))

	var f := FileAccess.open("%s/playtest_telemetry.tsv" % OUT_DIR, FileAccess.WRITE)
	if f != null:
		f.store_line("t\tphase\tspeed_kph\tgear\trpm\tslip_rad\tspin_rad\tx\tz\twheels_down")
		for line in log:
			f.store_line(line)
		f.close()
