extends SceneTree
## Preview harness: build the real world, add the art direction on top of it, and
## render one or more of the game's shot presets. Prints the draw-call budget the
## art layer actually spent, because "it looks better" is not measurable and
## draw calls are.
##
##     godot --path . --rendering-driver vulkan --script res://Tools/artkit_city.gd -- <preset> [--only-art]
##
## `--only-art` removes the WorldBuilder batches the kit supersedes (houses,
## palms, lamps, poles...) so the frame shows the art direction rather than the
## art direction doubled on top of generated geometry.

const OUT_DIR := "res://shots"

## Suffix on the output name: "art" when the kit replaced the generated
## geometry, "base" when it did not, "both" when the two overlap. Three
## different-looking shots of one preset are easy to mix up on the way back.
var _tag := ""


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var preset := "street"
	var only_art := false
	var with_art := true
	for a in args:
		if a == "--only-art":
			only_art = true
		elif a == "--no-art":
			with_art = false
		elif not String(a).begins_with("--"):
			preset = String(a)

	var graph := RoadGraph.new()
	graph.build(OSMLayout.corridors())

	var night := NightEnv.new()
	night.name = "NightEnvironment"
	root.add_child(night)

	var world := WorldBuilder.new()
	world.name = "World"
	root.add_child(world)
	world.build(graph)

	if only_art:
		_drop_superseded(world)
		_tag = "art"
	else:
		_tag = "both" if with_art else "base"

	# `--no-art` is the baseline: the world exactly as the game builds it today,
	# so the art layer is judged against what it replaces rather than against
	# nothing at all.
	if with_art:
		print("[Preview] art layer: %s" % str(ManundaArt.attach_profiled(world, graph, true)))
	else:
		print("[Preview] art layer: OFF (baseline)")
	print("[Preview] world children: %d" % world.get_child_count())

	await _shoot(preset)
	quit()


## Removes the WorldBuilder batches the kit replaces, so a preview is a preview
## of the art direction and not of both at once.
func _drop_superseded(world: Node) -> void:
	var gone: Array[String] = []
	for child in world.get_children():
		var n := String(child.name)
		if n.begins_with("Batch_") and ManundaArt.SUPERSEDES.has(n.substr(6)):
			world.remove_child(child)
			child.queue_free()
			gone.append(n)
	print("[Preview] dropped superseded batches: %s" % ", ".join(gone))


func _shoot(preset: String) -> void:
	# Headless has no swapchain, so `frame_post_draw` never fires and a wait on
	# it hangs forever. Say so and stop instead of looking like a slow build.
	if DisplayServer.get_name() == "headless":
		print("[Preview] headless: placements built, %s not rendered" % preset)
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	# `ShotPoser` sets `global_position` and calls `look_at`, both of which need
	# the camera to be inside a tree, and during `_initialize` the root window is
	# not yet one. A frame of settle is cheaper than rewriting the poser.
	await process_frame
	# The poser finds its camera among a node's children, so the camera goes on
	# the root window rather than being handed to it directly.
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.make_current()
	# The game's own preset poser, so a preview is framed exactly the way the
	# player will see it rather than from an angle invented here.
	if not ShotPoser.apply(root, preset):
		print("[Preview] no framing for preset '%s'" % preset)
		return
	for i in 90:
		await process_frame
	await RenderingServer.frame_post_draw
	var path := "%s/city_%s.png" % [OUT_DIR, preset]
	# The tag keeps three variants of the same preset apart on the way back.
	if _tag != "":
		path = "%s/city_%s_%s.png" % [OUT_DIR, preset, _tag]
	root.get_texture().get_image().save_png(path)
	print("[Preview] %s camera=%s -> %s" % [preset, str(cam.position.snapped(Vector3(0.1, 0.1, 0.1))), path])
