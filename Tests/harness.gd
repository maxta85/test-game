class_name TestHarness
extends RefCounted
## Minimal assert-based harness. No framework, no plugins, no fixtures.
##
## Suites are RefCounted objects exposing `run(t: TestHarness)`. The harness owns
## the pass/fail counting so suites stay declarative and short.

var passed: int = 0
var failed: int = 0
var _suite: String = ""
var _failures: Array[String] = []
## Per-suite tally. `summary` prints one `-- <name>: N passed, N failed` line per
## suite because a total that moves between two identical runs cannot be
## attributed to anything otherwise: the global number is the only other thing
## reported, so the delta lands on the merge gate as "the tests are flaky" with
## no way to tell which suite actually changed.
var _tally: Array[Dictionary] = []
var _cur: Dictionary = {}
## Set by the runner. MainLoop is null inside `_init`, so the tree is handed in.
var tree: SceneTree = null


## Advances `n` physics frames.
func ticks(n: int) -> void:
	for i in n:
		await tree.physics_frame


## Builds a scene tree root the tests can hang a world off.
func new_root(name: String) -> Node:
	var root := Node3D.new()
	root.name = name
	tree.root.add_child(root)
	return root


func drop(node: Node) -> void:
	if node != null and is_instance_valid(node):
		node.queue_free()
	await tree.process_frame


func suite(name: String) -> void:
	_suite = name
	_cur = {"name": name, "passed": 0, "failed": 0}
	_tally.append(_cur)
	print("\n  %s" % name)


func ok(condition: bool, label: String) -> bool:
	if not _cur.is_empty():
		var key: String = "passed" if condition else "failed"
		_cur[key] = int(_cur.get(key, 0)) + 1
	if condition:
		passed += 1
		print("    [PASS] %s" % label)
	else:
		failed += 1
		var msg := "%s / %s" % [_suite, label]
		_failures.append(msg)
		print("    [FAIL] %s" % label)
	return condition


func eq(actual: Variant, expected: Variant, label: String) -> bool:
	return ok(actual == expected, "%s  (got %s, want %s)" % [label, str(actual), str(expected)])


func near(actual: float, expected: float, tol: float, label: String) -> bool:
	var d: float = absf(actual - expected)
	return ok(d <= tol, "%s  (got %.4f, want %.4f +/- %.4f)" % [label, actual, expected, tol])


func between(actual: float, lo: float, hi: float, label: String) -> bool:
	return ok(actual >= lo and actual <= hi, "%s  (got %.4f, want %.4f..%.4f)" % [label, actual, lo, hi])


func gt(actual: float, threshold: float, label: String) -> bool:
	return ok(actual > threshold, "%s  (got %.4f, want > %.4f)" % [label, actual, threshold])


func fails(cond: bool, label: String) -> bool:
	return ok(not cond, "NOT %s" % label)


func summary() -> int:
	print("")
	for e in _tally:
		print("    -- %s: %d passed, %d failed" % [e["name"], e["passed"], e["failed"]])
	print("\n%s\n  %d passed, %d failed\n%s" % ["=".repeat(58), passed, failed, "=".repeat(58)])
	for f in _failures:
		print("  FAILED: %s" % f)
	print("=".repeat(58))
	return failed
