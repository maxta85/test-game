extends SceneTree
## EXPORT TRACK - dump every catalogue race route to KML + GeoJSON.
##
##     godot --headless --path . --script res://Tools/export_track.gd
##
## Writes /tmp/track.kml (one Placemark per race) and /tmp/track.geojson.
## Import the KML into Google My Maps to see the routes overlaid on the real
## streets, then drive them in Street View. Local-metre -> GPS is the inverse
## of Tools/osm_cairns.py project(): lat = lat0 - z/110574,
## lon = lon0 + x/(111320*cos(lat0)).

const LAT0 := -16.9319
const LON0 := 145.7513
const M_LAT := 110574.0


func _initialize() -> void:
	if not OSMLayout.available():
		push_error("[track] no OSM map data")
		quit(1)
		return
	var graph := RoadGraph.new()
	graph.build(OSMLayout.corridors())
	var m_lon := 111320.0 * cos(deg_to_rad(LAT0))
	var kml_tracks := ""
	var gj_features := []
	for d in RaceDef.catalogue(graph):
		if d == null or d.path.size() < 2:
			continue
		var coords := ""
		var ll := []
		for nid in d.path:
			var p: Vector2 = graph.node_pos(int(nid))
			var lat: float = LAT0 - p.y / M_LAT
			var lon: float = LON0 + p.x / m_lon
			coords += "%.6f,%.6f,0 " % [lon, lat]
			ll.append([lon, lat])
		kml_tracks += """<Placemark><name>%s</name><LineString><tessellate>1</tessellate><coordinates>%s</coordinates></LineString></Placemark>\n""" % [d.display_name, coords.strip_edges()]
		gj_features.append({"type": "Feature", "properties": {"name": d.display_name, "id": d.id}, "geometry": {"type": "LineString", "coordinates": ll}})
		print("[track] %s: %d junctions, %.0f m" % [d.display_name, d.path.size(), d.length_m(graph)])
	var kml := """<?xml version="1.0" encoding="UTF-8"?>
<kml xmlns="http://www.opengis.net/kml/2.2"><Document><name>Cairns After Dark tracks</name>
%s</Document></kml>
""" % kml_tracks
	var f := FileAccess.open("/tmp/track.kml", FileAccess.WRITE)
	f.store_string(kml)
	f.close()
	var g := FileAccess.open("/tmp/track.geojson", FileAccess.WRITE)
	g.store_string(JSON.stringify({"type": "FeatureCollection", "features": gj_features}, "  "))
	g.close()
	print("[track] wrote /tmp/track.kml + /tmp/track.geojson")
	quit()
