class_name CarBody
extends "res://addons/gevp/scripts/vehicle.gd"
## A car: a [Vehicle] from the vendored GEVP addon, dressed in this project's
## data ([CarSpec]) and this project's input surface.
##
## The physics - struts, tyres, gearbox, drivetrain, aero - belongs to GEVP. This
## script's whole job is to translate a [CarSpec] into GEVP's export block, hand
## the driver and the AI the handful of names they already use, and re-expose the
## wheel state as plain dictionaries so the exterior, the HUD and the diagnostics
## keep working unchanged.
##
## Sign conventions, in Godot 3D:  +X right, +Y up, -Z forward.
##
## GEVP drives the other way: its wheels face local +Z. So every wheel is mounted
## yawed 180 degrees, and the steering input is negated, because GEVP reads
## positive as a right turn and this project reads positive `steer` as left.

signal telemetry_changed(t: Dictionary)

const G := 9.8

@export var spec: CarSpec
## Build the exterior. Physics-only runs (and a couple of headless benches) can
## turn this off; in the game every car is seen.
@export var build_visual := true

## The exterior this body is wearing, if any. Null when `build_visual` is off.
var visual: CarVisual = null

# --- driver inputs (set by the player controller or the AI) ---
var throttle := 0.0:
	get:
		return throttle_input
	set(v):
		throttle_input = clampf(v, 0.0, 1.0)
var brake := 0.0:
	get:
		return brake_input
	set(v):
		brake_input = clampf(v, 0.0, 1.0)
## -1 (full right) .. +1 (full left). Positive yaws toward -X from a -Z heading.
## This was documented as the opposite for a while.
var steer := 0.0:
	get:
		return -steering_input
	set(v):
		steering_input = clampf(v, -1.0, 1.0)
var handbrake := 0.0:
	get:
		return handbrake_input
	set(v):
		handbrake_input = clampf(v, 0.0, 1.0)

# --- drivetrain state ---
## GEVP keeps `current_gear` (-1 reverse, 0 neutral, 1..n forward). It is
## inherited rather than redeclared so the HUD's "R" and the gearbox share one
## number - two gear counters is how the tacho and the gear label drift apart.
var engine_rpm := 850.0
var engine_torque := 0.0  ## Nm at the crank, after boost and redline cut
var boost := 0.0          ## 0..1 turbo spool

# --- readouts for HUD / AI / audio ---
var speed_mps := 0.0
var speed_kph := 0.0
var slip_angle_body := 0.0
var wheels_on_ground := 0
var wheelspin := 0.0
var extra_grip := 0.0     ## from downforce, as a fraction of g

var _wheels: Array = []
var _telemetry_tick := 0


func _ready() -> void:
	if spec == null:
		spec = CarSpec.new()
	# Cars collide with the world and with each other. Ground contact itself comes
	# from the suspension rays, not this shape - the shape's job is car-to-car
	# contact AND, critically, giving the solver a real inertia tensor. Without a
	# shape the body has effectively zero rotational inertia and any asymmetric
	# force spins it like a top.
	collision_layer = 2
	collision_mask = 1 | 2 | 3
	angular_damp = 0.4
	linear_damp = 0.0
	continuous_cd = true
	_configure_vehicle()
	_build_collision_shape()
	_mount_wheels()
	initialize()
	# GEVP's mount yaw lives in `toe` because `Wheel.steer()` rewrites the node's
	# own rotation.y every step, leaving no other place to put it.
	for wheel in wheel_array:
		wheel.toe = 0.0
	# initialize() also derived the handbrake force from its own fudge factor.
	# That one the roster owns, so replace it with the spec's torque: the rear
	# axle receives `max_handbrake_force` scaled by its brake bias, twice.
	max_handbrake_force = spec.handbrake_torque / maxf(rear_axle.brake_bias, 0.05)
	_publish_wheels(0.0)
	if build_visual:
		visual = CarVisual.new()
		visual.name = "Visual"
		add_child(visual)
		visual.build(spec)
	reset_to(spec.start_position, spec.start_rotation)


## Translates a [CarSpec] into GEVP's export block. Everything physical the roster
## controls lands here; whatever is left alone is GEVP's own tuning.
func _configure_vehicle() -> void:
	vehicle_mass = spec.mass
	# GEVP's own automatic transmission is off because it fights the manual
	# paddles, and because shift_up_rpm / shift_down_rpm in the roster are the
	# shift policy - they are applied by auto_shift() instead.
	automatic_transmission = false
	inertia_multiplier = 1.0

	# --- geometry ---
	# GEVP measures spring length from the wheel node down to the contact patch
	# and derives its own spring rate from the compression it wants at rest, so
	# handing it our travel and our static sag gives it our spring rate.
	var travel := spec.suspension_travel
	var front_weight := clampf(0.5 - spec.mass_bias_z / spec.wheelbase, 0.2, 0.8)
	front_weight_distribution = front_weight
	front_spring_length = travel
	rear_spring_length = travel
	front_resting_ratio = _rest_ratio()
	rear_resting_ratio = _rest_ratio()
	# One damper number for compression and rebound, so GEVP's asymmetry
	# multipliers stay at 1 and the damping ratio carries the whole of it.
	front_bump_damp_multiplier = 1.0
	front_rebound_damp_multiplier = 1.0
	rear_bump_damp_multiplier = 1.0
	rear_rebound_damp_multiplier = 1.0
	_configure_axle(true, front_weight)
	_configure_axle(false, 1.0 - front_weight)
	# The origin is at hub height, so the CoG offset is measured from there.
	center_of_gravity_height_offset = cg_height_offset() - _strut_top()

	# --- tyres ---
	front_tire_radius = spec.tyre_radius
	rear_tire_radius = spec.tyre_radius
	# GEVP's coefficient of friction is the same "mu" this roster means by
	# tyre_peak_mu, so it is the one that has to move with the car. Its default
	# longitudinal share is 0.5, which caps drive and brake force at half of mu
	# and leaves every car traction-limited to about 1.4 m/s2; the brush model
	# enforces the friction circle through `deflect` instead, so 1.0 is both
	# faster and no less physical.
	coefficient_of_friction["Road"] = spec.tyre_peak_mu
	longitudinal_grip_ratio["Road"] = 1.0
	front_wheel_mass = _wheel_mass()
	rear_wheel_mass = _wheel_mass()

	# --- brakes and steering ---
	front_brake_bias = spec.brake_bias
	max_steering_angle = spec.max_steer
	# The roster has no toe-in field, and GEVP adds `toe` to the reported steer
	# angle, so leaving the default in would put 0.01 rad into every wheel.
	front_toe = 0.0
	rear_toe = 0.0

	# --- engine and gearbox ---
	max_rpm = spec.redline
	idle_rpm = spec.idle_rpm
	motor_moment = spec.engine_inertia
	motor_drag = spec.engine_brake_torque / maxf(spec.redline, 1.0)
	max_torque = spec.na_peak_torque_nm()
	torque_curve = _torque_curve()
	var ratios: Array[float] = []
	for g in spec.gears:
		if float(g) > 0.0:
			ratios.append(float(g))
	gear_ratios = ratios
	reverse_ratio = float(spec.gears[1]) if spec.gears.size() > 1 else 3.0
	final_drive = spec.final_drive
	shift_time = spec.shift_time

	# --- drivetrain: FWD / RWD / AWD is one number here ---
	match spec.drive:
		"fwd": front_torque_split = 1.0
		"rwd": front_torque_split = 0.0
		"awd": front_torque_split = 1.0 - spec.torque_split
		_: front_torque_split = 0.0

	# --- aero ---
	air_density = CarSpec.AIR_DENSITY
	frontal_area = spec.drag_area
	coefficient_of_drag = spec.drag_coefficient


## Sets the strut numbers for the axle carrying `front_weight` of the car's
## weight. GEVP turns these into the per-wheel spring and damper coefficients
## from the same formulas, so they are derived here rather than restated.
func _configure_axle(front: bool, front_weight: float) -> void:
	var weight := _static_load(front_weight)
	var travel := spec.suspension_travel
	var rest := _rest_ratio()
	var rate := weight / (travel * rest * 1000.0)   ## N/mm
	var critical := 2.0 * sqrt(rate * weight) * 0.01 ## N/(mm/s)
	var zeta := spec.damper * 0.001 / maxf(critical, 0.0001)
	var arb := spec.anti_roll * 0.001 / maxf(rate, 0.0001)
	if front:
		front_damping_ratio = zeta
		front_arb_ratio = arb
	else:
		rear_damping_ratio = zeta
		rear_arb_ratio = arb


## Static load carried by one wheel at a given front-weight fraction, in newtons.
func _static_load(front_weight: float) -> float:
	return spec.mass * front_weight * G * 0.5


## Fraction of the strut travel the car sits on at rest, i.e. the static sag.
func _rest_ratio() -> float:
	var travel := spec.suspension_travel
	return clampf(_static_load(0.5) / (spec.spring_rate * travel), 0.05, 0.95)


## Wheel mass that gives the rotational inertia the spec asks for.
func _wheel_mass() -> float:
	return 2.0 * spec.wheel_inertia / maxf(spec.tyre_radius * spec.tyre_radius, 0.01)


## Height of the wheel nodes above the origin: the strut length left over after
## the car has settled onto its springs, so the hub lands on the origin.
func _strut_top() -> float:
	return spec.suspension_travel * (1.0 - _rest_ratio())


## GEVP's torque curve is normalised: x is rpm as a fraction of the redline, y
## is torque as a fraction of `max_torque`. Boost rides on `max_torque` instead,
## which is what keeps the spool alive.
func _torque_curve() -> Curve:
	var curve := Curve.new()
	var peak := maxf(spec.na_peak_torque_nm(), 1.0)
	for p in spec.torque_curve:
		curve.add_point(Vector2(clampf(float(p[0]) / spec.redline, 0.0, 1.0), float(p[1]) / peak))
	curve.bake()
	return curve


## Chassis box, sitting above the origin so its underside clears the road at
## full droop. The suspension rays, not this shape, carry the car's weight.
func _build_collision_shape() -> void:
	for c in get_children():
		if c is CollisionShape3D:
			c.queue_free()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(spec.body_width * 0.92, spec.body_height, spec.body_length * 0.92)
	shape.shape = box
	shape.position = Vector3(0.0, spec.body_height * 0.5, 0.0)
	add_child(shape)


## Builds the four [Wheel] rays.
##
## The nodes carry the mount positions in the car's own space (-Z forward), which
## is what GEVP reads the axle positions and the track width off. They are not
## yawed: measured, GEVP's tyre forces work out with the wheel's +Z pointing at
## the car's rear, and it drives the car forwards.
func _mount_wheels() -> void:
	_wheels.clear()
	var top := _strut_top()
	var half_base := spec.wheelbase * 0.5
	var half_track := spec.track_width * 0.5
	var layout := [
		{"name": "FL", "pos": Vector3(-half_track, top, -half_base), "front": true},
		{"name": "FR", "pos": Vector3(half_track, top, -half_base), "front": true},
		{"name": "RL", "pos": Vector3(-half_track, top, half_base), "front": false},
		{"name": "RR", "pos": Vector3(half_track, top, half_base), "front": false},
	]
	for w in layout:
		var wheel := Wheel.new()
		wheel.name = String(w["name"])
		wheel.position = w["pos"]
		# GEVP dereferences this unconditionally in Wheel.initialize().
		var hub := Node3D.new()
		hub.name = "Hub"
		wheel.add_child(hub)
		wheel.wheel_node = hub
		add_child(wheel)
		_wheels.append({
			"name": w["name"],
			"wheel": wheel,
			"front": w["front"],
			"radius": spec.tyre_radius,
			"omega": 0.0,                      ## rad/s, positive rolling forward
			"load": 0.0,                       ## N of vertical wheel load
			"contact": false,
			"compression": 0.0,
			"slip_ratio": 0.0,                 ## positive = spinning faster than the road
			"slip_angle": 0.0,
			"fx": 0.0,
			"fy": 0.0,
			"spin_vis": 0.0,                   ## radians, for the visual wheel mesh
			"steer_angle": 0.0,
		})
	front_left_wheel = _wheel("FL")
	front_right_wheel = _wheel("FR")
	rear_left_wheel = _wheel("RL")
	rear_right_wheel = _wheel("RR")


func _wheel(wheel_name: String) -> Wheel:
	return get_wheel(wheel_name)["wheel"]


## Reads GEVP's per-step wheel state into the dictionaries everything else reads.
## GEVP's signs are the mirror image of ours: its wheels face local +Z, so `spin`
## runs negative going forward, and its x/y force axes are lateral/longitudinal.
func _publish_wheels(delta: float) -> void:
	wheelspin = 0.0
	for w in _wheels:
		var wheel: Wheel = w["wheel"]
		w["omega"] = -wheel.spin
		w["load"] = wheel.spring_force
		w["contact"] = wheel.is_colliding()
		w["compression"] = (wheel.spring_length - wheel.spring_current_length) * 1000.0
		w["slip_ratio"] = -wheel.slip_vector.y
		w["slip_angle"] = wheel.slip_vector.x
		w["fx"] = wheel.force_vector.y
		w["fy"] = wheel.force_vector.x
		w["steer_angle"] = wrapf(wheel.rotation.y, -PI, PI)
		w["spin_vis"] = fposmod(float(w["spin_vis"]) + float(w["omega"]) * delta, TAU)
		if wheel.is_driven and bool(w["contact"]):
			wheelspin = maxf(wheelspin, float(w["slip_ratio"]))


func reset_to(pos: Vector3, rot: Vector3) -> void:
	linear_velocity = Vector3.ZERO
	angular_velocity = Vector3.ZERO
	global_transform = Transform3D(Basis.from_euler(rot), pos)
	# GEVP derives its velocity from the last position delta and its dampers from
	# the last compression, so a teleport that leaves those behind launches the
	# car on the next step.
	local_velocity = Vector3.ZERO
	previous_global_position = global_position
	speed = 0.0
	motor_rpm = spec.idle_rpm
	current_gear = 1
	requested_gear = 1
	is_shifting = false
	throttle_amount = 0.0
	brake_amount = 0.0
	clutch_amount = 0.0
	steering_amount = 0.0
	for w in _wheels:
		var wheel: Wheel = w["wheel"]
		wheel.spin = 0.0
		wheel.previous_compression = 0.0
		wheel.previous_global_position = global_position
		wheel.slip_vector = Vector2.ZERO
		wheel.force_vector = Vector2.ZERO
		wheel.spring_force = 0.0
		w["omega"] = 0.0
		w["spin_vis"] = 0.0
		w["load"] = 0.0
	_publish_wheels(0.0)


## Re-seeds GEVP's integrators after something else moved the car, so the jump is
## a new resting place rather than a step input. Reads the same geometry
## Wheel.process_suspension() will read next step, so the dampers see no change.
func _settle_after_teleport() -> void:
	local_velocity = linear_velocity * global_transform.basis
	previous_global_position = global_position
	for w in _wheels:
		var wheel: Wheel = w["wheel"]
		wheel.previous_global_position = wheel.global_position
		wheel.force_raycast_update()
		var length := wheel.spring_length
		if wheel.is_colliding():
			length = wheel.get_collision_point().distance_to(wheel.global_position) - wheel.tire_radius
		wheel.previous_compression = clampf(
			(wheel.spring_length - length) * 1000.0, 0.0, wheel.spring_length * 1000.0)


func get_wheel(wheel_name: String) -> Dictionary:
	for w in _wheels:
		if w["name"] == wheel_name:
			return w
	return {}


func wheels() -> Array:
	return _wheels


func forward() -> Vector3:
	return -global_transform.basis.z


## Vertical CoM offset in body space. The origin is at hub height (tyre_radius
## above the ground at rest), so this converts "CoG height above the road" into a
## body-space offset.
func cg_height_offset() -> float:
	return spec.cg_height - spec.tyre_radius


func right() -> Vector3:
	return global_transform.basis.x


## The car's up axis in world space.
func car_up() -> Vector3:
	return global_transform.basis.y


func shift_up() -> bool:
	return _shift(1)


func shift_down() -> bool:
	return _shift(-1)


func _shift(count: int) -> bool:
	if is_shifting:
		return false
	var wanted := current_gear + count
	if wanted > gear_ratios.size() or wanted < -1:
		return false
	shift(count)
	return true


## Picks the gear that suits road speed. Used by the AI and available to the
## player; the manual paddles above still work if they want them.
##
## Decides on ROAD speed, not wheel speed. Using wheel speed means a wheelspinning
## launch runs the box up to top gear in second and the car then bogs.
func auto_shift() -> void:
	if is_shifting:
		return
	if current_gear <= 0:
		if throttle > 0.3:
			shift(1)
		return
	var rpm_in_gear: float = speed_mps / maxf(spec.tyre_radius, 0.05) * get_gear_ratio(current_gear) * 60.0 / TAU
	if rpm_in_gear > spec.shift_up_rpm and current_gear < gear_ratios.size():
		shift(1)
	elif rpm_in_gear < spec.shift_down_rpm and current_gear > 1:
		shift(-1)


func power_to_weight() -> float:
	return spec.power_to_weight()


func _physics_process(delta: float) -> void:
	if delta <= 0.0:
		return
	# The race director holds a car on its grid slot by writing global_position
	# directly, and a Manunda slot sits about a wheel radius below the ride height
	# the springs want. GEVP's bump stop answers any strut closing faster than
	# 5 m/s with roughly 300 m/s2, so that one-frame step throws the car off the
	# line. Same reason reset_to() below resets the dampers' history.
	if (global_position - previous_global_position).length() > maxf(0.5, speed_mps * delta * 3.0):
		_settle_after_teleport()
	_update_turbo(delta)
	# GEVP scales its normalised torque curve by this, so the boost belongs here.
	max_torque = spec.na_peak_torque_nm() * (1.0 + boost * spec.turbo_boost_multiplier)
	super._physics_process(delta)
	engine_rpm = motor_rpm
	engine_torque = torque_output
	_publish_wheels(delta)
	_apply_downforce()
	_update_telemetry()
	_telemetry_tick += 1
	if _telemetry_tick % 6 == 0:
		telemetry_changed.emit({
			"kph": speed_kph, "rpm": engine_rpm, "gear": current_gear,
			"boost": boost, "slip": slip_angle_body,
			"wheels_on_ground": wheels_on_ground, "wheelspin": wheelspin,
		})


## First-order turbo lag. Spool time shortens as revs climb past the threshold,
## because the compressor outruns demand - this is what makes a big single
## feel like it comes alive in one pull.
func _update_turbo(delta: float) -> void:
	var headroom: float = clampf((engine_rpm - spec.turbo_threshold_rpm) / 2500.0, 0.0, 1.0)
	if throttle > 0.05 and engine_rpm > spec.turbo_threshold_rpm:
		var tau: float = maxf(spec.turbo_spool_time * (1.0 - 0.55 * headroom), 0.02)
		boost = move_toward(boost, throttle, delta / tau)
	else:
		boost = move_toward(boost, 0.0, delta / maxf(spec.turbo_blowoff_time, 0.02))


func _apply_downforce() -> void:
	if speed_mps < 0.5:
		extra_grip = 0.0
		return
	# Downforce adds load, which adds grip, in the fast corners. GEVP models drag
	# but not this.
	var df: float = 0.5 * CarSpec.AIR_DENSITY * spec.lift_area * spec.downforce_coefficient * speed_mps * speed_mps
	apply_force(Vector3.DOWN * df, Vector3(0.0, 0.5, 0.0))
	extra_grip = df / (spec.mass * G)


func _update_telemetry() -> void:
	speed_mps = linear_velocity.length()
	speed_kph = speed_mps * 3.6
	wheels_on_ground = get_wheel_contact_count()
	if speed_mps > 1.0:
		slip_angle_body = atan2(linear_velocity.dot(right()), maxf(absf(linear_velocity.dot(forward())), 0.8))
	else:
		slip_angle_body = 0.0