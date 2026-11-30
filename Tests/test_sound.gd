extends RefCounted
## Every sound the game claims to make, measured where it comes out.
## Run with: ./test.sh sound
##
## The failure this exists to catch is a sound that nothing triggers. 1047 lines
## of correct audio sat in the tree with no consumer, and that bug has the same
## shape as the artkit: it compiles, every gate on the synthesis passes, and
## nothing plays it.
##
## So nothing here reads the synthesis. Every check drives the trigger the game
## uses and then reads the audio server's own bus meters, which are computed from
## the real post-fader mix. A buffer can be full of samples and still be silent
## in the mix - on a muted bus, at -80 dB, on a bus nothing sends to - and only
## the meter knows. Equally, a sound with no trigger cannot move a meter at all,
## which is the whole point.
##
## Under `--audio-driver Dummy` the mix still runs: the driver discards the
## samples rather than declining to compute them, so the meters are live
## headless. Measured on a plain boot, before this suite touched anything:
## Master -22 dB, Music -29, Ambience -33.
##
## Three directions, because each catches something the others cannot:
##   - each declared sound moves its bus when its trigger fires
##   - every cue in the bank comes out of one of those triggers, so a recipe
##     nothing plays fails rather than sitting there. That check is what found
##     `screech`: in the bank, correct, and played by nothing, ever, because the
##     tyre bed is that sound now.
##   - a sweep at the end that nothing is still sounding when nothing is driving.
##     That is the same bug pointed the other way: an engine holding its last
##     revs and a tyre at full squeal with no car in the world are sounds with no
##     cause, which is not a soundtrack either.
##
## ORIGINAL GAME CONTENT.

## A bus at or below this is silence. A meter with nothing playing on it floors
## near -200, and a bed left at its -80 dB trim reads about -87.
const SILENT := -70.0
## An SFX bus with a bed player on it never reads -200: the bed is still
## playing, it is just playing its own silence at the bed floor, which lands
## here after the SFX fader. So the SFX silence test is against that floor.
const BUS_FLOOR := -80.0
## ...and a bus has to clear this to count as heard. Everything measured here
## lands between -47 and -19, so the threshold is nowhere near any of them.
const AUDIBLE := -55.0
## How loud a bed's own bus has to be before it counts as reaching the mix.
const BED_AUDIBLE := -60.0
## A trigger has to move its bus by at least this much to count as having caused
## something. The tyre squeal is a 40 dB jump and the UI click 58, so 20 dB is
## half the quietest real event and far above the meter's own drift.
const CAUSED := 20.0
## How long to watch a bus, in seconds. A click is 140 ms and the meters update
## on the audio thread, so one read can miss it entirely: the peak is sampled
## across a window and the maximum kept.
const WATCH := 0.45
## ...and the longer window for proving a bed is a loop rather than a blip.
const WATCH_LOOP := 0.6

## Metres between the car and the wall it is thrown at. A contact is a trigger
## that cannot be faked - `body_entered` needs a closing speed - so this suite
## throws a car at something rather than calling the impact handler.
const CRASH_GAP := 5.0
## 54 kph, over the speed at which a contact is a crash rather than a bump, and
## slow enough that five metres is a comfortable margin.
const CRASH_KPH := 54.0
## Physics frames for that to happen, plus the frames the contact needs to be
## reported and the cue played.
const CRASH_FRAMES := 40

## A captured buffer under this RMS is silence, whatever a meter said about the
## same window: the buses read -92 dBFS when only a bed's own silence is
## playing, and 0.0 outright when nothing is.
const SILENT_RMS := 0.0005
## The floor a real sound has to clear off its bus to be heard over a night
## street. The quietest thing that is meant to be audible is the night bed at
## 0.0084, and the loudest thing that is meant to be silent is 0.00002, so this
## sits in the middle of a hundredfold gap rather than near either edge.
const LIVE_RMS := 0.004
## The engine written at a fixed rpm for the pitch checks, and the rpm the
## firing pulse train should put that at for a four and a six: rpm/60 * cyl/2.
const PITCH_RPM := 3000.0
const PITCH_HZ_4 := 100.0
const PITCH_HZ_6 := 150.0

var _tree: SceneTree
var _service: AudioService
var _director: AudioDirector
## Every cue name the triggers below actually produced. Compared against the bank
## at the end, which is what makes a recipe nothing plays a failure.
var _heard: Dictionary = {}
var _world: Node3D
var _car: CarBody


func run(t: TestHarness) -> void:
	t.suite("sound")
	_tree = t.tree
	# An autoload's `_ready` is not called until the tree starts iterating, so at
	# the top of the run the service is in the tree and not live yet.
	await _frames(3)
	_service = AudioService.instance
	if not t.ok(_service != null, "the audio service is in the tree"):
		return
	_director = _service._director()
	t.ok(_director != null, "with a director to play cues through")
	await _at_rest(t)
	await _beds(t)
	await _engine(t)
	await _cylinders(t)
	await _tyres(t)
	await _collision(t)
	await _ui(t)
	await _countdown(t)
	await _quiet_again(t)
	_declared(t)


# ------------------------------------------------------------------- at rest

## The main menu: two beds and nothing else. No car exists, so no engine and no
## tyres may be making a sound. A soundtrack full of things with no cause is the
## same bug as one with nothing playing.
func _at_rest(t: TestHarness) -> void:
	t.eq(_tree.root.find_children("*", "CarBody", true, false).size(), 0,
			"the menu really has no car in it")
	await _settle()
	var engine := await _peak(AudioBuses.ENGINE)
	t.between(engine, -200.0, SILENT, "an engine with no car is silent  (%.1f dB)" % engine)
	var sfx := await _peak(AudioBuses.SFX)
	t.between(sfx, -200.0, SILENT, "and so are the tyres  (%.1f dB)" % sfx)

	# The same claim on the samples rather than on the meter, because "silent" is
	# the one word in this file that cannot be trusted to a number that has
	# already been through a log and a fader. This is the evidence: two buffers
	# of nothing.
	var engine_buf := await _capture(AudioBuses.ENGINE, 0.5)
	var sfx_buf := await _capture(AudioBuses.SFX, 0.5)
	t.ok(_rms(engine_buf) < SILENT_RMS,
			"captured engine is silence  (rms %.6f)" % _rms(engine_buf))
	t.ok(_rms(sfx_buf) < SILENT_RMS,
			"captured SFX is silence too  (rms %.6f)" % _rms(sfx_buf))


# --------------------------------------------------------------------- beds

## The two continuous layers, on their own buses, into Master, on both channels,
## and still going half a second later - a bed that stops is a cue.
func _beds(t: TestHarness) -> void:
	var music := await _peak(AudioBuses.MUSIC, WATCH_LOOP)
	t.between(music, BED_AUDIBLE, 6.0, "the music bed reaches its bus  (%.1f dB)" % music)
	var night := await _peak(AudioBuses.AMBIENCE, WATCH_LOOP)
	t.between(night, BED_AUDIBLE, 6.0, "the night reaches its bus  (%.1f dB)" % night)

	var master := await _peak(AudioBuses.MASTER, WATCH_LOOP)
	t.between(master, BED_AUDIBLE, 6.0, "and they reach Master  (%.1f dB)" % master)
	var pair := await _peak_both(AudioBuses.MASTER, WATCH_LOOP)
	t.ok(absf(pair.x - pair.y) <= 1.5,
			"on both channels  (%.1f vs %.1f dB)" % [pair.x, pair.y])

	var later := await _peak(AudioBuses.MUSIC, WATCH_LOOP)
	t.between(later, BED_AUDIBLE, 6.0,
			"and it is still going half a second later  (%.1f dB)" % later)

	# The buffers themselves, and what they say about the mix. A bed that is
	# quieter than nothing is a bed that is not there; a bed louder than the
	# music is the bug MIX was written to stop and did not.
	# Whole loops, because the music bed's level is not flat over its eight
	# seconds - a 0.6 s window lands somewhere different on the filter's cycle
	# every run, which is a comparison that moves by 3 dB for reasons that have
	# nothing to do with the mix.
	var loop := maxf(float(AudioBeds.RECIPES["music"]["dur"]),
			float(AudioBeds.RECIPES["night"]["dur"])) + 0.3
	var music_buf := await _capture(AudioBuses.MUSIC, loop)
	var night_buf := await _capture(AudioBuses.AMBIENCE, loop)
	var m_rms := _rms(music_buf)
	var n_rms := _rms(night_buf)
	t.ok(m_rms > LIVE_RMS, "the music bed is a non-silent buffer  (rms %.5f)" % m_rms)
	t.ok(n_rms > LIVE_RMS, "and so is the night  (rms %.5f)" % n_rms)
	t.ok(m_rms > n_rms,
			"and the music is the louder of the two  (%.5f vs %.5f, %.1f dB)" % [
					m_rms, n_rms, _db(m_rms) - _db(n_rms)])
	t.ok(absf(_corr(music_buf, night_buf)) < 0.4,
			"and they are two sounds rather than one  (corr %.2f)" % _corr(music_buf, night_buf))

	# Every musical rate in a bed has to divide its loop, or the loop is audible
	# as a loop: the crossfade joins the tail to the head arithmetically, but it
	# cannot join a pulse that arrives 0.4 of the way through its decay to one
	# that has not started. 72 BPM over eight seconds was 9.6 pulses.
	var beats := AudioBeds.PAD_PULSE_BPM / 60.0 * float(AudioBeds.RECIPES["music"]["dur"])
	t.ok(absf(beats - roundf(beats)) < 0.001,
			"the music bed's pulse divides its loop  (%.1f pulses in %.1f s)" % [
					beats, float(AudioBeds.RECIPES["music"]["dur"])])
	for i in AudioBeds.CRICKET_GATE_HZ.size():
		var cycles: float = AudioBeds.CRICKET_GATE_HZ[i] * float(AudioBeds.RECIPES["night"]["dur"])
		t.ok(absf(cycles - roundf(cycles)) < 0.001,
				"and cricket %d divides the night  (%.1f cycles)" % [i, cycles])


# ------------------------------------------------------------------- engine

## The engine is a voice per car, fed by the car's own drivetrain through the
## bridge. So: silent with no car, sounding with one, following the revs, and
## stopping when the car is freed.
func _engine(t: TestHarness) -> void:
	_world_ready()
	var before := await _peak(AudioBuses.ENGINE)
	t.between(before, -200.0, SILENT, "the engine is silent before there is a car  (%.1f dB)" % before)

	_car = _make_car("kairo_s13")
	await _frames(4)
	var idle := await _peak(AudioBuses.ENGINE)
	t.between(idle, AUDIBLE, 6.0, "a car on the grid has an engine  (%.1f dB)" % idle)
	t.gt(idle - before, CAUSED,
			"which is %d dB louder than no car at all" % int(idle - before))

	# It follows the revs rather than sitting at idle whatever happens, which is
	# the difference between an engine and a drone.
	_car.throttle = 1.0
	await _frames(30)
	var hot := await _peak(AudioBuses.ENGINE)
	t.between(hot, AUDIBLE, 6.0, "and on full throttle it is louder  (%.1f dB)" % hot)
	t.gt(hot - idle, 3.0, "by %d dB" % int(hot - idle))
	var revs := _car.engine_rpm
	t.gt(revs, _car.spec.idle_rpm * 2.0,
			"the revs themselves moved, so the louder engine is the drivetrain  (%.0f rpm)" % revs)

	# The note, not the loudness. rpm is written straight onto the car here: this
	# is the audio path under test (car -> bridge -> synth -> bus) and the
	# drivetrain's half of it is the line above. A held rpm is the only way to
	# read a pitch out of a buffer, because a capture over a rev-up is a sweep and
	# a sweep has no note to measure.
	_car.throttle = 0.0
	await _stop_the_car()
	# `engine_rpm` is derived - the drivetrain rewrites it every step from the
	# wheels and the throttle - so a written value lasts exactly one frame. A
	# frozen body is what holds a note still long enough to measure one, and the
	# bridge goes on reading the car every physics frame either way.
	_car.freeze = true
	_car.engine_rpm = PITCH_RPM
	await _frames(4)
	var buf := await _capture(AudioBuses.ENGINE, 0.5)
	t.ok(_rms(buf) > LIVE_RMS, "the engine is a non-silent buffer  (rms %.5f)" % _rms(buf))
	var hz := _hz(buf, 400.0)
	t.ok(absf(hz - PITCH_HZ_4) <= 12.0,
			"and it sounds the rpm says it should  (%.0f rpm on four cylinders is %.0f Hz, measured %.1f)" % [
					PITCH_RPM, PITCH_HZ_4, hz])
	_car.freeze = false
	_car.engine_rpm = _car.spec.idle_rpm
	await _frames(2)


# ------------------------------------------------------------------ cylinders

## Two cars, one rpm, and the pitch has to differ by the cylinder ratio. This is
## the symptom a player describes as "the cars all sound the same": the whole
## point of the table in `AudioService.CYLINDERS` is 4 firing pulses against 6.
func _cylinders(t: TestHarness) -> void:
	_car.queue_free()
	await _frames(3)
	# shinobi_rs: the all-pounds AWD six against kairo_s13's turbo four.
	_car = _make_car("shinobi_rs")
	await _frames(4)
	_car.freeze = true
	_car.engine_rpm = PITCH_RPM
	await _frames(4)
	var six := await _capture(AudioBuses.ENGINE, 0.5)
	var six_hz := _hz(six, 400.0)
	t.ok(_rms(six) > LIVE_RMS, "the six is a non-silent buffer  (rms %.5f)" % _rms(six))
	t.ok(absf(six_hz - PITCH_HZ_6) <= 12.0,
			"and six cylinders at %.0f rpm is %.0f Hz  (measured %.1f)" % [
					PITCH_RPM, PITCH_HZ_6, six_hz])
	t.eq(_director.engine_synth().cylinders, 6,
			"and the voice was retuned to six for this car")
	_car.freeze = false
	_car.engine_rpm = _car.spec.idle_rpm
	await _frames(2)


# -------------------------------------------------------------------- tyres

## The tyres are a loop the service opens with the slip: silent with the tyres
## straight, a squeal in a slide, silent again - and never a 40 dB step, which
## is a click.
func _tyres(t: TestHarness) -> void:
	var bed := _tyre()
	# Full throttle from the grid left the wheels spinning, which is a real
	# squeal and not the at-rest state this section is about, so the car is
	# brought to a genuine stop first.
	await _stop_the_car()
	t.between(bed.volume_db, -200.0, SILENT,
			"the tyre voice is silent with the car stopped  (%.1f dB)" % bed.volume_db)
	var rest := await _peak(AudioBuses.SFX)
	t.between(rest, -200.0, BUS_FLOOR, "so the SFX bus is the bed's own silence  (%.1f dB)" % rest)

	# The wheel state is written by the car's own tyre model every physics step,
	# so standing in for a slide means standing in for one the model is not
	# going to overwrite: the service's read of the wheels and its level mapping
	# are what is under test, and those run on their own frames as usual.
	_car.set_physics_process(false)
	_slide(1.0)
	var closed := bed.volume_db
	await _physics_step()
	t.near(bed.volume_db, closed + AudioService.TYRE_SLEW_DB, 0.5,
			"a slide opens the voice by exactly one slew step  (%.1f -> %.1f dB)" % [
					closed, bed.volume_db])
	var slid := await _peak(AudioBuses.SFX)
	t.between(slid, AUDIBLE, 6.0, "a full slide is a squeal on the bus  (%.1f dB)" % slid)
	var squeal := await _capture(AudioBuses.SFX, 0.3)
	t.ok(_rms(squeal) > LIVE_RMS, "and the squeal is a non-silent buffer  (rms %.5f)" % _rms(squeal))
	t.gt(slid - rest, CAUSED, "which is %d dB above the quiet road" % int(slid - rest))

	# The whole climb, one physics frame at a time, is a slew the whole way: a
	# jump straight to the target would be a click at the moment the squeal
	# starts, which is the one instant a tyre noise is allowed to be heard.
	var full := _service._tyre_db(1.0)
	var worst_step := 0.0
	var last := bed.volume_db
	for _i in 40:
		await _physics_step()
		worst_step = maxf(worst_step, bed.volume_db - last)
		last = bed.volume_db
	t.ok(worst_step <= AudioService.TYRE_SLEW_DB + 0.001,
			"and it never opens faster than %.0f dB a frame  (worst step %.1f dB)" % [
					AudioService.TYRE_SLEW_DB, worst_step])
	t.near(bed.volume_db, full, 0.5,
			"and it gets all the way to a full slide  (%.1f dB)" % bed.volume_db)

	_slide(0.0)
	await _physics_step()
	t.near(bed.volume_db, full - AudioService.TYRE_SLEW_DB, 0.5,
			"letting go starts closing it, one step at a time  (%.1f dB)" % bed.volume_db)
	await _wait_silent(AudioBuses.SFX, 400)
	var quiet := await _peak(AudioBuses.SFX, 0.3)
	t.between(quiet, -200.0, BUS_FLOOR, "and the squeal goes  (%.1f dB)" % quiet)
	t.near(bed.volume_db, AudioBuses.SILENCE_DB, 0.5,
			"right back to silence  (%.1f dB)" % bed.volume_db)


# ---------------------------------------------------------------- collision

## The trigger that cannot be faked: two physics bodies meeting. A car is thrown
## at a wall at 54 kph and the bus is watched, so the cue has been through the
## contact monitor, the speed read and the cue pool.
func _collision(t: TestHarness) -> void:
	# The quiet road, before anything is thrown: a baseline measured after the
	# throw would be a baseline of the car's own tyres.
	var before := await _peak(AudioBuses.SFX)
	var fx := _capture_open(AudioBuses.SFX, 0.8)
	_car.set_physics_process(true)
	var wall := _wall()
	_car.global_position = wall.position + Vector3(0, _car.spec.tyre_radius + 0.02, CRASH_GAP)
	_car.linear_velocity = Vector3(0, 0, -CRASH_KPH / 3.6)
	var played := _director.cues_played
	for _i in CRASH_FRAMES:
		await _physics_step()
		if _director.cues_played > played:
			break

	t.eq(_director.last_cue, "hit", "hitting something is a hit  (got \"%s\")" % _director.last_cue)
	_heard["hit"] = true
	var hit := await _peak(AudioBuses.SFX)
	t.between(hit, AUDIBLE, 6.0, "and it is loud on the bus  (%.1f dB)" % hit)
	var crash := _capture_close(fx, AudioBuses.SFX)
	t.ok(_rms(crash) > LIVE_RMS, "and the crash is a non-silent buffer  (rms %.5f)" % _rms(crash))
	t.gt(hit - before, CAUSED, "which is %d dB above the quiet road" % int(hit - before))

	# A pile-up is many contacts in a row, and a stream of thumps is a machine
	# gun rather than a crash, so the cooldown has to hold through the bounce.
	var after := _director.cues_played
	await _frames(15)
	t.ok(_director.cues_played - after <= 1,
			"and one crash is one thump  (%d more)" % (_director.cues_played - after))

	# Against a wall with its brakes on, the car comes to rest and the squeal of
	# the stop goes with it, so the next section starts on a quiet road too.
	await _stop_the_car()


# ----------------------------------------------------------------------- ui

## A screen change is the click. MenuFlow is built by the host's `_ready`, so this
## drives the entry point the service calls rather than standing up a screen
## stack to click.
func _ui(t: TestHarness) -> void:
	var before := await _peak(AudioBuses.SFX)
	# The click is 140 ms long, so the window opens first and the press happens
	# inside it: captured afterwards it is 140 ms of silence.
	var fx := _capture_open(AudioBuses.SFX, 0.5)
	await _tree.process_frame
	_service._on_ui()
	t.eq(_director.last_cue, "ui_ok", "a UI press is a click  (got \"%s\")" % _director.last_cue)
	_heard["ui_ok"] = true
	var clicked := await _peak(AudioBuses.SFX)
	t.between(clicked, AUDIBLE, 6.0, "and it clicks on the bus  (%.1f dB)" % clicked)
	var click := _capture_close(fx, AudioBuses.SFX)
	t.ok(_rms(click) > LIVE_RMS, "and the click is a non-silent buffer  (rms %.5f)" % _rms(click))
	t.gt(clicked - before, CAUSED, "which is %d dB above the quiet road" % int(clicked - before))


# ---------------------------------------------------------------- countdown

## The lights, through the bridge, from a real race director - the loudest moment
## in the game, and the one that used to be correct synthesis with nothing driving
## it. `lights` is set directly rather than through a full race because what is
## under test is the poll from the race to the cue, not the race.
func _countdown(t: TestHarness) -> void:
	var race := RaceDirector.new()
	_service.bridge.race = race
	var before := await _peak(AudioBuses.SFX)
	var seq: Array[String] = []
	var fx := _capture_open(AudioBuses.SFX, 0.8)
	for lights in [3, 2, 1, 0, 0, 0]:
		race.lights = lights
		await _frames(2)
		if _director.last_cue != "" and (seq.is_empty() or seq[seq.size() - 1] != _director.last_cue):
			seq.append(_director.last_cue)
	t.eq(seq, ["count_3", "count_2", "count_1", "go"] as Array[String],
			"3-2-1-GO comes out of the race's lights  (got %s)" % str(seq))
	for name in seq:
		_heard[name] = true
	var beeped := await _peak(AudioBuses.SFX)
	t.between(beeped, AUDIBLE, 6.0, "and the countdown is on the bus  (%.1f dB)" % beeped)
	t.ok(_rms(beeps) > LIVE_RMS, "and it is a non-silent buffer  (rms %.5f)" % _rms(beeps))
	t.gt(beeped - before, CAUSED, "which is %d dB above the quiet road" % int(beeped - before))
	_service.bridge.race = null

	# A gear change, which is the cue that happens on a car's own.
	var gears := _director.cues_played
	_car.current_gear = 3
	await _frames(1)
	_car.current_gear = 2
	await _frames(2)
	t.eq(_director.last_cue, "shift", "a gear change shifts  (got \"%s\")" % _director.last_cue)
	_heard["shift"] = true
	t.eq(_director.cues_played, gears + 1, "once per gear, not once per frame")


# -------------------------------------------------------------- quiet again

## The end of the sweep: nothing driving, nothing sounding. Each of these was a
## measurement, not a prediction - the engine held -20 dB with no car in the
## world, and the squeal stayed at -40 dB after the car it belonged to was freed.
func _quiet_again(t: TestHarness) -> void:
	if _car != null and is_instance_valid(_car):
		_car.queue_free()
		_car = null
	var frames := await _wait_silent(AudioBuses.ENGINE)
	t.ok(frames >= 0, "the engine stops when the car goes  (%d frames)" % frames)
	var engine := await _peak(AudioBuses.ENGINE, 0.3)
	t.between(engine, -200.0, SILENT, "and the engine bus is empty  (%.1f dB)" % engine)
	var tyre_frames := await _wait_silent(AudioBuses.SFX, 400)
	t.ok(tyre_frames >= 0, "and the tyres stop with it  (%d frames)" % tyre_frames)
	var sfx := await _peak(AudioBuses.SFX, 0.3)
	t.between(sfx, -200.0, BUS_FLOOR, "so SFX is the bed floor again  (%.1f dB)" % sfx)

	# The beds are meant to still be there: they are the game, not an event.
	var music := await _peak(AudioBuses.MUSIC)
	t.between(music, BED_AUDIBLE, 6.0,
			"while the music carries on regardless  (%.1f dB)" % music)


# --------------------------------------------------------------- the bank

## The audio reachability invariant, in the shape `test_0reachability.gd` takes
## for every other subsystem: a declared sound counts as shipped only when
## something can actually play it.
##
## Two halves, because either alone misses a real bug. The dynamic half is the
## sweep above: every cue in the bank has to have fired during this session, so a
## trigger that was deleted cannot quietly leave a recipe behind. The static half
## is that the name has to appear somewhere outside the file that declares it and
## outside this suite: `AudioCues.RECIPES["screech"]` was a correct, expensive
## recipe that nothing played, ever, and a bank entry driven only by a test is
## the same bug artkit was - it compiles, its own suite is green, and it is dead.
func _declared(t: TestHarness) -> void:
	var sources := _sources()
	for name in AudioCues.names():
		var where := _referenced_by(sources, name, "res://Audio/audio_cues.gd")
		t.ok(not where.is_empty(),
				"cue %s is reachable from the game's own code%s" % [
						name, "" if where.is_empty() else " (%s)" % ", ".join(where)])
		t.ok(_heard.has(name), "and it played during this session")
	for name in AudioBeds.RECIPES.keys():
		var where := _referenced_by(sources, name, "res://Audio/audio_beds.gd")
		t.ok(not where.is_empty(),
				"bed %s is reachable from the game's own code%s" % [
						name, "" if where.is_empty() else " (%s)" % ", ".join(where)])
		var player := _service.get_node_or_null("Bed_" + String(name).capitalize())
		t.ok(player != null and (player as AudioStreamPlayer).playing,
				"and it has a player running it")


## The non-test sources that mention `name` as a quoted string, minus the file
## that declares it. `Tests/` is excluded because a trigger that only ever
## appears here is a trigger the player never gets.
func _referenced_by(sources: Dictionary, name: String, bank: String) -> Array[String]:
	var needle := '"%s"' % name
	var hits: Array[String] = []
	for path in sources:
		if path == bank or path.begins_with("res://Tests/") or path.begins_with("res://addons/"):
			continue
		if String(sources[path]).contains(needle):
			hits.append(path)
	return hits


## Every `.gd` the project ships, read once.
func _sources() -> Dictionary:
	var out := {}
	_walk("res://", out)
	return out


func _walk(dir: String, out: Dictionary) -> void:
	for f in DirAccess.get_files_at(dir):
		if f.ends_with(".gd"):
			var path := dir.path_join(f)
			if not path.begins_with("res://.godot/"):
				out[path] = FileAccess.get_file_as_string(path)
	for sub in DirAccess.get_directories_at(dir):
		if not sub.begins_with("."):
			_walk(dir.path_join(sub), out)


# ----------------------------------------------------------------- fixtures

## A ground plate and a wall. The car needs something under it or it is in free
## fall, and a free-falling car is not one whose drivetrain means anything.
func _world_ready() -> void:
	_world = _tree.root.get_node_or_null("SoundWorld") as Node3D
	if _world != null:
		return
	_world = Node3D.new()
	_world.name = "SoundWorld"
	_tree.root.add_child(_world)
	var ground := StaticBody3D.new()
	ground.collision_layer = 1
	ground.collision_mask = 0
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1600, 1, 1600)
	shape.shape = box
	ground.add_child(shape)
	ground.position = Vector3(0, -0.5, 0)
	_world.add_child(ground)


func _wall() -> StaticBody3D:
	var wall := _world.get_node_or_null("Wall") as StaticBody3D
	if wall != null:
		return wall
	wall = StaticBody3D.new()
	wall.name = "Wall"
	wall.collision_layer = 1
	wall.collision_mask = 0
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(8, 4, 1)
	shape.shape = box
	wall.add_child(shape)
	wall.position = Vector3(0, 1.0, 0)
	_world.add_child(wall)
	return wall


func _make_car(id: String) -> CarBody:
	var spec := CarDB.get_spec(id)
	spec.start_position = Vector3(0, spec.tyre_radius + 0.04, 0)
	spec.start_rotation = Vector3.ZERO
	var car := CarBody.new()
	car.name = "SoundCar"
	car.spec = spec
	car.build_visual = false
	_world.add_child(car)
	return car


## One physics frame, run to completion. The `physics_frame` signal is emitted
## before the nodes in the frame have had their step, so a read taken straight
## after it sees the state before the step rather than after it.
## Brakes the car to a standstill under its own physics and lets the tyre slip
## decay. Nothing is teleported: a car that is at rest with its wheels still
## turning is a state the game cannot reach, and the squeal it makes would be
## the test's own artefact rather than the game's bug.
func _stop_the_car() -> void:
	_car.throttle = 0.0
	_car.brake = 1.0
	for _i in 400:
		await _tree.physics_frame
		if _car.speed_kph < 0.5:
			break
	_car.brake = 0.0
	# The squeal outlives the slide: the tyre model's slip is smoothed over a
	# relaxation length, so a stopped car is still squeaking for the first
	# fraction of a second. A second is ten of those constants.
	await _settle(1.0)


func _physics_step() -> void:
	await _tree.physics_frame
	await _tree.process_frame


func _tyre() -> AudioStreamPlayer:
	return _service.get_node_or_null("Bed_Tyre") as AudioStreamPlayer


## Standing in for a tyre that is being abused, by hand: the wheel state is what
## the tyre model writes every step, and a car driven into a slide under power
## would be testing the tyre model as much as the audio.
func _slide(amount: float) -> void:
	for w in _car.wheels():
		w["load"] = 400.0
		w["sr_smooth"] = amount
		w["slip_angle"] = amount * 0.4


## Both channels of a bus from a single window, as a Vector2 of peaks. Left and
## right have to be read together: two windows of the same noise bed are two
## different pieces of noise, and comparing their peaks measures the bed's
## noise rather than the mixer.
## The audio server's own capture on a bus: the samples the mix actually
## carried, rather than what a meter says it carried. `get_buffer` consumes, and
## rejects a read as long as the ring it is reading, so this drains in chunks.
## This is the only path that produces the evidence - a non-silent buffer per
## sound - rather than a summary of one.
func _capture(bus: String, secs: float) -> PackedFloat32Array:
	var fx := _capture_open(bus, secs)
	await _tree.create_timer(secs).timeout
	return _capture_close(fx, bus)


## Opened and closed separately for the one-shots, which are over in a tenth of a
## second: the cause has to happen *inside* the window, and a meter only proves
## the window was long enough afterwards.
func _capture_open(bus: String, secs: float) -> AudioEffectCapture:
	var fx := AudioEffectCapture.new()
	fx.set_buffer_length(secs + 1.0)
	AudioServer.add_bus_effect(AudioServer.get_bus_index(bus), fx, 0)
	return fx


func _capture_close(fx: AudioEffectCapture, bus: String) -> PackedFloat32Array:
	var stereo := PackedVector2Array()
	while fx.can_get_buffer(2048):
		stereo.append_array(fx.get_buffer(2048))
	AudioServer.remove_bus_effect(AudioServer.get_bus_index(bus), 0)
	var out := PackedFloat32Array()
	out.resize(stereo.size())
	for i in stereo.size():
		out[i] = stereo[i].x
	return out


func _rms(buf: PackedFloat32Array) -> float:
	if buf.is_empty():
		return 0.0
	var sum := 0.0
	for v in buf:
		sum += v * v
	return sqrt(sum / float(buf.size()))


func _db(rms: float) -> float:
	return 20.0 * log(maxf(rms, 1e-9)) / log(10.0)


## The loudest frequency in the signal, by Goertzel over a Hann-windowed prefix.
## Counting waveform peaks would be wrong on an engine: it is a pulse train with
## strong harmonics, and once the filter opens the peak count stops being the
## pitch. Resolution is the rate over the prefix, so the tolerances here are a
## couple of bins rather than a hair.
func _hz(buf: PackedFloat32Array, max_hz: float) -> float:
	var rate := AudioServer.get_mix_rate()
	var n := mini(buf.size(), 8192)
	if n < 256:
		return 0.0
	var top := clampi(int(max_hz * float(n) / rate), 1, n / 2 - 1)
	var best := -1.0
	var best_hz := 0.0
	for k in range(1, top + 1):
		var w := TAU * float(k) / float(n)
		var re := 0.0
		var im := 0.0
		for i in n:
			var x := buf[i] * (0.5 - 0.5 * cos(TAU * float(i) / float(n)))
			re += x * cos(w * float(i))
			im += x * sin(w * float(i))
		var mag := re * re + im * im
		if mag > best:
			best = mag
			best_hz = float(k) * rate / float(n)
	return best_hz


## How much of one signal is the other, -1..1. Two beds that are the same sound
## correlate near 1 whatever their levels; two different ones do not.
func _corr(a: PackedFloat32Array, b: PackedFloat32Array) -> float:
	var n := mini(a.size(), b.size())
	if n < 256:
		return 0.0
	var sa := 0.0
	var sb := 0.0
	var sab := 0.0
	for i in n:
		sa += a[i] * a[i]
		sb += b[i] * b[i]
		sab += a[i] * b[i]
	if sa <= 0.0 or sb <= 0.0:
		return 0.0
	return sab / sqrt(sa * sb)


func _peak_both(bus: String, secs: float = WATCH) -> Vector2:
	var idx := AudioServer.get_bus_index(bus)
	var peak := Vector2(-200.0, -200.0)
	var until := Time.get_ticks_msec() + int(secs * 1000.0)
	while Time.get_ticks_msec() < until:
		peak.x = maxf(peak.x, AudioServer.get_bus_peak_volume_left_db(idx, 0.0))
		peak.y = maxf(peak.y, AudioServer.get_bus_peak_volume_right_db(idx, 0.0))
		await _tree.process_frame
	peak.x = maxf(peak.x, AudioServer.get_bus_peak_volume_left_db(idx, 0.0))
	peak.y = maxf(peak.y, AudioServer.get_bus_peak_volume_right_db(idx, 0.0))
	return peak


## Real time, where something is time-based: a bed fading in over its own
## envelope, or the physics settling onto its springs.
func _settle(secs: float = 0.5) -> void:
	await _tree.create_timer(secs).timeout


## Frames until the bus is quiet, or the budget runs out. Both voices fade per
## *rendered* frame, so this is a frame count on purpose: the test runner runs
## frames flat out, and a wall-clock wait would expire long before the fade had
## moved. Returns the frames it took so the caller can assert it was not the
## budget.
func _wait_silent(bus: String, budget: int = 4000) -> int:
	var idx := AudioServer.get_bus_index(bus)
	var peak := 0.0
	for i in budget:
		peak = maxf(peak, AudioServer.get_bus_peak_volume_left_db(idx, 0.0))
		if peak <= SILENT:
			return i
		await _tree.process_frame
	peak = maxf(peak, AudioServer.get_bus_peak_volume_left_db(idx, 0.0))
	return budget if peak > SILENT else -1


func _frames(n: int) -> void:
	for _i in n:
		await _tree.physics_frame


## The highest the audio server's own meter for a bus reached across a window of
## real time. The meters are updated on the audio thread, so a single read can
## miss a 140 ms click entirely - which is how the first version of this read
## nothing at all and looked like a dead cue.
func _peak(bus: String, secs: float = WATCH, right: bool = false) -> float:
	var idx := AudioServer.get_bus_index(bus)
	if idx < 0:
		return -200.0
	var best := -200.0
	var deadline := Time.get_ticks_msec() + int(secs * 1000.0)
	while Time.get_ticks_msec() < deadline:
		var level := AudioServer.get_bus_peak_volume_right_db(idx, 0.0) if right \
				else AudioServer.get_bus_peak_volume_left_db(idx, 0.0)
		best = maxf(best, level)
		await _tree.process_frame
	return best
