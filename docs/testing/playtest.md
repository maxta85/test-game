# An agent must be able to see the game, not just assert on it

`./test.sh` was green at 1115 assertions while the cars drove backwards with dead
wheels. Every one of those assertions reads a number. Not one of them renders a
frame. A passing suite is a statement about the numbers, not about the game.

So the loop that actually decides anything is:

    ./playtest.sh                        drive the real game, capture, look
    ./playtest.sh --see                  the above, then have a model describe it
    ./playtest.sh --see "your question"  with a specific question
    ./playtest.sh --local                here instead of the renderbox (~10 min)

One command, no arguments, and it ends with frames on disk that you can open with
the read tool. That is the whole point: `read shots/pt/playtest_launch_10.png`
attaches the frame to your context, and from then on you are arguing about what
you can see rather than about a float.

## What it does

1. tars the working tree to a private dir on the renderbox (RTX 3060, its own GPU)
2. **deletes the old frames on the far side first** — a render that silently
   no-ops exits 0 and leaves the previous run's PNG in place
3. runs `Tools/playtest.tscn`: boots the real `Game/main.tscn`, starts a race,
   scripts throttle/steer/handbrake over 5 phases, saves a PNG every 0.5 s
4. fails loudly if no fresh frame came back
5. scp's frames and telemetry into `shots/pt/`
6. runs `check_shot.py` on each frame, so a black frame is named rather than filed
7. prints the verdict block: travel along start-forward, peak km/h, gear, wheel
   spin, slip angle, wheels down

Runtime is about 2 minutes, most of it the tar and the box's import pass. The
drive itself is ~13 s of game time. Never run it in the foreground where the
player can interrupt it; `nohup ./playtest.sh &` and read the log on a later turn.

## The two failure modes it exists to prevent

**A green suite is not evidence.** 1115 assertions, cars driving backwards.

**A stale PNG is not a measurement.** A render that dies before writing its frame
still exits 0. The previous run's image is still sitting at the target path. A
sweep that re-reads it three times reports three identical "results" and looks
like a finding. That has happened. Hence step 2 and step 4.

The same guard belongs in any render harness you write. Delete the target before
rendering; fail if it did not reappear. A positive control first: set the
parameter to a value that must visibly change the output, and only trust the
sweep after that control changes.

## Looking at the frames

Directly, with the read tool:

    read "shots/pt/playtest_drift_17.png"

Or through a model, which is better at "does this read as a wet tropical night"
than you are at staring at a PNG you have already decided about:

    ./Tools/see.py shots/pt/playtest_launch_10.png
    ./playtest.sh --see "which end of the car faces the camera?"

`see.py` talks to the LiteLLM relay (gemini-3.5-flash) or OpenRouter. The relay
runs 14-20 s for a small request and its free-tier quota is shared, so treat a
vision call as a background job with a 200 s+ timeout, not a foreground command.
It returns prose, not numbers — for numbers, read the verdict block and
`shots/pt/playtest_telemetry.tsv`.

## What the verdict block is for

Those six lines are the things that are easy to get silently wrong, and each has
its own failure message. They are not a score. A run with zero FAILURES still
tells you nothing about whether the city looks like Cairns.

    travel along start-forward   negative means the model is mounted 180 out
    max speed                   4 s of full throttle from rest should be > 40 km/h
    highest gear reached        1 means the gearbox is stuck or no torque
    max wheel spin_vis          near zero means the visual wheel nodes are not driven
    max body slip angle         near zero means the handbrake is not breaking the rear away
    min wheels on ground        below 3 means it left the ground

## For art and world work, one fixed camera is not enough

`./render.sh street aerial carhero` poses the camera from `Systems/camera/shot_poser.gd`
and renders single frames. Good for a still. Not a substitute for the drive: a
scene can photograph well from `aerial` and be broken from the chase camera,
which is where the player actually is.

When judging art, look at frames from the playtest run (player eye, in motion)
*and* at least one preset still. The presets are the diagnostic; the playtest is
the product.
