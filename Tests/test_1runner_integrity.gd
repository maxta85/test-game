extends RefCounted
## The runner's guard on itself: `Tests/run_tests.gd` must keep the ability to
## prove its own integrity, on every run, forever.
##
## ## Why this is a source inspection and not a runtime assertion
##
## The obvious version of this test - "throw inside a suite and check the run
## notices" - cannot work, because it is the runner under test. If a branch
## deletes the self-check, the mechanism this suite would rely on to report the
## deletion is the thing that was deleted, and the suite dies quietly on its
## first line. That is precisely the failure being guarded against, reproduced
## by the guard. So this reads the runner's source and asserts the shape of it.
##
## ## The failure this exists for
##
## `agent/facades` carried a downgrade of `Tests/run_tests.gd` that removed the
## `_SelfCheck*` classes, reverted `await t.attach(self)` to a bare
## `t.tree = self`, and restored the pre-self-check comments - an older, tidier
## runner, presented as a merge. Nothing about it announced itself as a downgrade
## of the safety machinery, and a green run stays green through it: a suite that
## throws at its first line reports no assertions and no failures, so an entire
## suite can be dead while the summary reads "0 failed". The self-check is the
## only thing in the repo that can see that, and it was the thing removed.
##
## ## Why comments are stripped before matching
##
## Because the downgrade kept the old prose. A guard that grepped for the word
## `_self_check` anywhere in the file would be satisfied by a comment explaining
## what the self-check used to do - the check would pass on precisely the
## downgrade it exists to catch. So markers are matched against code only, with
## string literals preserved (a `"#"` inside a string is not a comment) and
## comments removed.
##
## ## Naming
##
## `test_1runner_integrity`, not `test_0...`: `test_0reachability.gd` builds the
## game's real world and must stay first in sort order or the run segfaults
## inside `main.gd`'s `_spawn_player()`. This suite reads two files and builds
## nothing, so it runs immediately after that one and fails early on a broken
## runner instead of after five minutes of confident green.

const RUNNER := "res://Tests/run_tests.gd"
const HARNESS := "res://Tests/harness.gd"

## Every marker the runner must contain, as code. `name` is what the failure
## calls it; `why` is what a future reader needs to know to tell a real
## regression from a legitimate refactor that renamed something.
const RUNNER_REQUIRES := [
	{
		"name": "_self_check is defined",
		"marker": "func _self_check(",
		"why": "the routine that checks the world steps, that an aborted suite is "
			+ "reported, and that an un-awaited async case is caught",
	},
	{
		"name": "_self_check is CALLED",
		"marker": "_self_check(t)",
		"why": "a self-check nobody calls is the same as no self-check. A downgrade "
			+ "can leave the function definition behind and drop only the call, and a "
			+ "grep for the definition alone would pass",
	},
	{
		"name": "_SelfCheckAbort exists",
		"marker": "class _SelfCheckAbort",
		"why": "the throwaway suite that throws with its world still standing; this is "
			+ "the shape the runner has to survive",
	},
	{
		"name": "_SelfCheckUnawaited exists",
		"marker": "class _SelfCheckUnawaited",
		"why": "the async case invoked without `await`, which is the mistake the brief "
			+ "requires to be loud",
	},
	{
		"name": "the world is attached, not assigned",
		"marker": "await t.attach(self)",
		"why": "attach() spends the first physics frame, in which a headless process "
			+ "dispatches no node callbacks. `t.tree = self` skips it, so the first "
			+ "suite's first `ticks(n)` returns having run n-1 steps and every physics "
			+ "number it measures is short by one",
	},
	{
		"name": "_isolate is defined",
		"marker": "func _isolate(",
		"why": "clears a suite's world without touching the autoloads, and reports a "
			+ "node that appears after the clear as an un-awaited coroutine",
	},
	{
		"name": "_isolate is called after every suite",
		"marker": "_isolate(t, name)",
		"why": "a definition is not a teardown; the call is what keeps one suite's world "
			+ "out of the next suite's physics",
	},
	{
		"name": "suites are bracketed",
		"marker": "begin_suite(name)",
		"why": "begin/end snapshot engine-wide state per suite, and are what turn a "
			+ "suite that threw into a reported problem instead of a silent pass",
	},
	{
		"name": "end_suite is called",
		"marker": "end_suite()",
		"why": "the half of the bracket that reports what the suite left behind",
	},
]

## The bare assignment the downgrade reverted to. Named explicitly so the failure
## can say what it found rather than only what it missed.
const RUNNER_FORBIDS := [
	{
		"name": "the bare `t.tree = self` assignment",
		"marker": "t.tree = self",
		"why": "replaces the physics-frame attach with a plain field write; see the "
			+ "attach marker above for what that costs",
	},
]

## The runner is only as good as the harness it drives, and the self-check is
## written against this API. Losing a method here breaks the self-check at
## runtime - a load error inside the runner's own first check, which is the worst
## possible place to discover it.
const HARNESS_REQUIRES := [
	{"name": "foreign_nodes", "marker": "func foreign_nodes(",
		"why": "root children that are neither an autoload nor the harness ticker: the "
			+ "definition of 'a suite left its world behind'"},
	{"name": "problem", "marker": "func problem(",
		"why": "reports a fault found outside an assertion; a fatal one is counted as a "
			+ "failure so a run that cannot trust itself is not green"},
	{"name": "attach", "marker": "func attach(",
		"why": "hands the runner a stepping world and spends the first physics frame"},
	{"name": "ticks", "marker": "func ticks(",
		"why": "advances the world a known number of steps"},
	{"name": "begin_suite", "marker": "func begin_suite(",
		"why": "snapshots the engine state a suite is entitled to change"},
	{"name": "end_suite", "marker": "func end_suite(",
		"why": "restores it and reports what was not restored"},
	{"name": "Ticker", "marker": "class Ticker",
		"why": "the counter node the self-check uses to prove the world really advanced"},
]


func run(t: TestHarness) -> void:
	_check(t, RUNNER, "runner", RUNNER_REQUIRES, RUNNER_FORBIDS)
	_check(t, HARNESS, "harness", HARNESS_REQUIRES, [] as Array)


## Reads one source file, strips its comments, and asserts the markers are
## present in the remaining code.
func _check(t: TestHarness, path: String, label: String, requires: Array,
		forbids: Array) -> void:
	if not FileAccess.file_exists(path):
		# Deleting the runner is the crudest downgrade there is, and it must not
		# read as "no failures".
		t.ok(false, "%s exists (%s)" % [label, path])
		return
	var raw := FileAccess.get_file_as_string(path)
	t.ok(not raw.is_empty(), "%s is readable and non-empty (%s)" % [label, path])
	var code := _code_only(raw)

	for entry in requires:
		var marker := String(entry["marker"])
		t.ok(code.contains(marker), "%s: %s [%s]" % [label, entry["name"], marker])

	for entry in forbids:
		var marker := String(entry["marker"])
		t.fails(code.contains(marker),
			"%s does NOT contain %s (%s) - %s" % [label, marker, entry["name"], entry["why"]])


## The source with every comment removed and every string literal kept.
##
## Single pass, tracking quote state, because these two files contain no
## triple-quoted strings and no `#` inside a literal - verified, not assumed. The
## escaping branch is kept anyway so this stays correct if someone adds a string
## containing a hash later, which is the obvious way to make this guard quietly
## start stripping real code.
static func _code_only(src: String) -> String:
	var out := ""
	var quote := ""
	var i := 0
	while i < src.length():
		var c := String(src)[i]
		if not quote.is_empty():
			out += c
			if c == "\\" and i + 1 < src.length():
				out += String(src)[i + 1]
				i += 2
				continue
			if c == quote:
				quote = ""
		elif c == "\"" or c == "'":
			quote = c
			out += c
		elif c == "#":
			while i < src.length() and String(src)[i] != "\n":
				i += 1
			continue
		else:
			out += c
		i += 1
	return out