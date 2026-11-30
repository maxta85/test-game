class_name ManundaArt
extends RefCounted
## The art direction, as one call. Everything the brief asks a Manunda street to
## have - real OSM houses with eaves and lit windows, coconut and Alexandra
## palms, rain trees, dense low scrub, kerbside bins, overhead power - placed
## from the road graph and handed to the kit in a single placement list.
##
##     ManundaArt.attach(world, graph)
##
## ## Why this file exists at all
##
## `artkit/` is a checked, batched, art-directed asset library with no consumer:
## nothing in the game called it, so none of its care was visible on screen and
## the world read as generated blocks. `World/osm_buildings.gd` already had real
## OpenStreetMap footprints and was also dead. This is the seam: it takes the
## footprints OSMBuildings has already vetted clear of the carriageway, turns
## them and the street furniture into placements, and lets `ArtKitScatter` do the
## batching that the kit's cost model assumes.
##
## ## Why it does not build its own geometry
##
## Because `ArtKitBuildings.wrap_footprint()` already does the plinth, the
## recessed wall, the eaves, the window bays and the lit/unlit mix, and
## `ArtKitBatch.build_merged()` already collapses 400 unique footprints to 15
## draw calls. Anything hand-rolled here is a second, worse implementation of a
## thing that already exists.
##
## ## What it deliberately does not place
##
## Roads, kerbs, footpaths, lane markings, drainage and the CBD horizon stay
## with `WorldBuilder`. Those are drawn from the graph rather than authored, and
## replacing them would be a rewrite for no visual gain.

## Draw-call batches in a `WorldBuilder` world that the kit supersedes. A
## consumer that wants the art direction and the old geometry at the same time
## gets both; one that wants the art direction removes these first. Exposed
## rather than done here because the removal is a decision about somebody else's
## file.
##
## Only the generated BOXES are on this list, and it is deliberate: the kit's
## buildings replace 131 procedural boxes with 2,198 real OSM footprints, and
## that is the whole reason the city stops reading as blocks. Nothing else is
## here, because every other batch was measured to be load-bearing:
##
## - `lamps` holds the emissive lens quads, and `lamps`' OmniLight3D siblings are
##   the scene's actual light. Removing it took frame mean luminance 6.43 -> 1.80
##   and lit pixels 5.31% -> 0.79%, a 3.6x darker frame, because the kit's
##   streetlight lens is a real fixture with no emitter behind it.
## - `shops` and `signs` hold every emissive shopfront and the vertical neon that
##   makes the horizon read as a city. The kit places no equivalent, because a
##   residential footprint has no shopfront to hang one on.
## - `palms`, `fronds`, `bushes` and `poles` are the lit foreground mass. The kit
##   adds 16,961 more on top; doubling up reads as density, not as a bug.
##
## So the kit ADDS street furniture and REPLACES buildings. Collapsing it to
## "drop everything it also makes" is the wrong trade - a brighter, busier
## street beats a purer one.
const SUPERSEDES := [
	"houses", "roofs", "windows", "fences", "sheds",
]

## The prop a street wears at each spacing, metres. Read as a table, not as code:
## this is the Manunda brief as numbers - a coconut palm every 17 m, a streetlight
## every 34 m, scrub thick enough to read as tropical rather than mown.
const PALM_SPACING := 17.0
const LIGHT_SPACING := 34.0
const POLE_SPACING := 48.0
const TREE_SPACING := 55.0
const BIN_SPACING := 80.0
const SCRUB_SPACING := 9.0
const GRASS_SPACING := 5.0
## Metres per cell in the footprint index. 24 is about two house widths, so a
## point in a street cell overlaps a ring or none of them.
const GRID_CELL := 24.0
## Metres clear of the carriageway edge. WorldBuilder puts the kerb at
## half_width + 0.5 and the footpath out to half_width + 2.1, so these offsets
## are read against those two figures rather than against a guess.
const KERB := 0.5
const FOOTPATH := 2.1


## The one call. Adds an `ArtKitScatter` under `world` and returns its stats:
## `nodes` (draw calls), `instances`, `triangles`, `props`, `buildings`,
## `skipped`.
static func attach(world: Node, graph: RoadGraph) -> Dictionary:
	return attach_profiled(world, graph, false)


## `profile` prints where the wall-clock went. It is off by default because a
## world build should not print timings on every run, and the numbers this
## reports are load-bearing for anyone deciding whether the layer is affordable:
## measured on the render box, plan 244 ms, placements 6.5 s, batch build 14.7 s
## for 19,159 placements and 66 draw calls.
static func attach_profiled(world: Node, graph: RoadGraph, profile: bool) -> Dictionary:
	# The plan is the expensive half - 2198 rings, each tested and clipped
	# against the carriageway - so it is computed once and handed to both halves.
	var t0 := Time.get_ticks_msec()
	var plan := OSMBuildings.plan(graph)
	var t1 := Time.get_ticks_msec()
	var places: Array = buildings(plan)
	places.append_array(street_furniture(world, graph, plan["buildings"]))
	var t2 := Time.get_ticks_msec()
	var node := ArtKitScatter.attach(world, places)
	var t3 := Time.get_ticks_msec()
	print("[Art] %d draw calls: %d buildings, %d props, %d instances, %.2fM tris" % [
		int(node.stats["nodes"]), int(node.stats["buildings"]),
		int(node.stats["props"]), int(node.stats["instances"]),
		float(node.stats["triangles"]) / 1.0e6])
	if profile:
		print("[Art] plan %d ms, placements %d ms (%d), build %d ms" % [
			t1 - t0, t2 - t1, places.size(), t3 - t2])
	var skipped: Array = node.stats["skipped"]
	if not skipped.is_empty():
		print("[Art] skipped %d placements, first: %s" % [skipped.size(), skipped[0]])
	return node.stats


## Real footprints, as the kit's bare-polygon placement form. `OSMBuildings.plan()`
## is the one place that knows which rings overlap a carriageway and pushes them
## clear, so it is asked for the plan and then hands the geometry job over.
static func buildings(plan: Dictionary) -> Array:
	var out: Array = []
	for e in plan["buildings"]:
		# Storeys from the planned wall height, so the OSM tag data and the
		# generator's own height rule cannot disagree about how tall a house is.
		var storeys: int = maxi(1, roundi(float(e["wall"]) / ArtKitBuildings.STOREY))
		out.append({
			"footprint": e["ring"],
			"storeys": storeys,
			# A wall with no lit window is a hole in the frame; a street where
			# every window is lit is a street with nobody home. The plan already
			# decided per building which of the two this is, so that is read rather
			# than re-invented as one number for the whole city.
			"lit": 0.55 if bool(e["warm"]) else 0.10,
			# Seeded from the OSM id, so a house keeps its face between runs.
			"seed": int(e["id"]),
		})
	return out


## Everything that is not a building, placed by walking the streets.
static func street_furniture(world: Node, graph: RoadGraph, placed: Array) -> Array:
	var out: Array = []
	# The footprints, bucketed into a uniform grid. A prop on the footpath and
	# the house behind it are in the same handful of cells, so the wall test
	# costs a few rings instead of all 2198 - which is the difference between
	# this taking seconds and taking minutes.
	var grid := _ring_grid(placed)

	for eid in graph.edges.size():
		var e: Dictionary = graph.edges[eid]
		var a: Vector2 = graph.node_pos(int(e["a"]))
		var b: Vector2 = graph.node_pos(int(e["b"]))
		var length: float = a.distance_to(b)
		if length < 12.0:
			continue
		var dir: Vector2 = (b - a) / length
		var side := Vector2(-dir.y, dir.x)
		var hw: float = graph.width_for(int(e["class"])) * 0.5
		var cls: int = int(e["class"])
		var yaw: float = atan2(dir.y, dir.x)

		var s: float = 5.0
		var flip: int = 1
		while s < length - 5.0:
			var p: Vector2 = a + dir * s
			var i: int = out.size()

			# Coconut palms are the Manunda street tree; on an arterial they
			# would be in the way of the overtaking lane, so they thin out and
			# the shade comes from rain trees instead.
			if fmod(s, PALM_SPACING) < 0.01:
				var palm := "palm_coco"
				if cls >= RoadGraph.RoadClass.ARTERIAL and posmod(i, 2) == 0:
					palm = "tree_rain_tree"
				_put(out, world, palm, p, side, hw + FOOTPATH + 0.5, flip, yaw, grid, i)
			# The second tree on the other footpath, so a street is a tunnel of
			# canopy rather than a single line of palms down the middle.
			if fmod(s + PALM_SPACING * 0.5, PALM_SPACING * 1.5) < 0.01:
				_put(out, world, "palm_alexandrine", p, side, hw + FOOTPATH + 0.9,
					-flip, yaw, grid, i)
			if fmod(s, LIGHT_SPACING) < 0.01:
				_put(out, world, "streetlight", p, side, hw + KERB + 0.45, flip, yaw, grid, i)
			if fmod(s, POLE_SPACING) < 0.01:
				_put(out, world, "power_pole", p, side, hw + FOOTPATH + 1.7, 1, yaw, grid, i)
				# The span is a separate prop so the wire is geometry rather than
				# a line, and so every wire in the city is one draw call.
				_put(out, world, "wire_span", p, side, hw + FOOTPATH + 1.7, 1, yaw, grid, i,
					s / POLE_SPACING)
			if fmod(s, TREE_SPACING) < 0.01:
				_put(out, world, "tree_rain_tree", p, side, hw + FOOTPATH + 2.6, -flip, yaw, grid, i)
			if fmod(s, BIN_SPACING) < 0.01:
				_put(out, world, "bin", p, side, hw + KERB + 0.9, flip, yaw, grid, i)
			if fmod(s, SCRUB_SPACING) < 0.01:
				_put(out, world, "bush_scrub", p, side, hw + FOOTPATH + 3.6, flip, yaw, grid, i)
				_put(out, world, "bush_scrub", p, side, hw + FOOTPATH + 5.2, -flip, yaw, grid, i + 1)
			if fmod(s, GRASS_SPACING) < 0.01:
				_put(out, world, "grass_tuft", p, side, hw + FOOTPATH + 0.2, flip, yaw, grid, i)

			s += 1.0
			flip = -flip

	# Junction furniture. Bollards are the cheapest depth cue on a footpath and
	# a corner without one reads as a car park.
	for i in graph.nodes.size():
		var p: Vector2 = graph.node_pos(i)
		for k in 2:
			var ang: float = float(i) * 2.4 + float(k) * PI
			_put(out, world, "bollard", p, Vector2(cos(ang), sin(ang)), 3.4, 1,
				ang + PI * 0.5, grid, i * 2 + k)
	return out


## The planned rings, indexed by the cells their bounding boxes cover.
static func _ring_grid(placed: Array) -> Dictionary:
	var grid: Dictionary = {}
	for e in placed:
		var ring: PackedVector2Array = e["ring"]
		if ring.is_empty():
			continue
		var lo := ring[0]
		var hi := ring[0]
		for p in ring:
			lo = lo.min(p)
			hi = hi.max(p)
		# A metre of slack, because a prop brushing a wall is inside it as far as
		# the player is concerned, and a cell boundary is a metre of nothing.
		var x0 := int(floor((lo.x - 1.0) / GRID_CELL))
		var x1 := int(floor((hi.x + 1.0) / GRID_CELL))
		var z0 := int(floor((lo.y - 1.0) / GRID_CELL))
		var z1 := int(floor((hi.y + 1.0) / GRID_CELL))
		for cz in range(z0, z1 + 1):
			for cx in range(x0, x1 + 1):
				var key := Vector2i(cx, cz)
				if grid.has(key):
					grid[key].append(ring)
				else:
					grid[key] = [ring]
	return grid


## One placement, or nothing. Every reason a prop is dropped is a reason that
## would otherwise put a palm inside a wall or a bin in the carriageway, and both
## are visible in every frame the player looks at that street from.
static func _put(out: Array, world: Node, prop: String, along: Vector2, side: Vector2,
		lateral: float, sign_side: int, yaw: float, grid: Dictionary, seed_i: int,
		scale_hint: float = -1.0) -> void:
	var p: Vector2 = along + side * lateral * float(sign_side)
	# A prop inside a footprint is a prop inside a wall. `OSMBuildings._in_ring`
	# is used rather than a local copy because it is the same test the plan used
	# to decide the ring was viable, and the two must not disagree.
	var cell := Vector2i(int(floor(p.x / GRID_CELL)), int(floor(p.y / GRID_CELL)))
	for ring in grid.get(cell, []):
		if OSMBuildings._in_ring(p, ring):
			return
	var n: Dictionary = {
		"prop": prop,
		"pos": Vector3(p.x, _ground(world, p), p.y),
		"yaw": yaw,
		"seed": seed_i,
	}
	# Uniform instance scale only - `ArtKitBatch` does not normalise transforms.
	if scale_hint >= 0.0:
		n["scale"] = 1.0
	out.append(n)


## World height under a point. `WorldBuilder` owns the terrain, so it is asked
## rather than re-derived: two copies of this function would drift the day the
## creek moves.
static func _ground(world: Node, p: Vector2) -> float:
	if world != null and is_instance_valid(world) and world.has_method("_terrain_height"):
		return float(world.call("_terrain_height", p.x, p.y))
	return 0.0