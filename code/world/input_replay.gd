extends Node

## Records the player's raw input as a sparse list of changes, saves/loads it as a
## rotating log, and replays it. Autoloaded as [code]InputReplay[/code].
##
## [b]What is recorded.[/b] [PlayerController._think] gathers every raw read it makes
## (stick, held buttons, just-pressed edges) into one array and passes it through
## [method filter] each frame. Recording stores [code][frame, array][/code] only when the
## array differs from the previous frame's - a held direction is one entry, not one per
## frame. Replay hands back the recorded array instead of the live one, so
## [method PlayerController._think] and everything downstream (mode lock, camera yaw,
## input modifiers, motion) runs exactly as it did live.
##
## [b]Start state.[/b] The player's [method Actor.to_save] and the RNG seed are captured
## at record start and restored at replay start, so playback begins where recording did.
## Only the player is restored - NPCs, followers and running events are not.
##
## [b]Timing.[/b] Changes are keyed by frame, and the game runs on its live delta, so
## record and replay match when both run at the same frame rate. For bit-exact replays
## run with [code]--fixed-fps 60[/code].

const SLOT_COUNT := 3
const SLOT_PATH_FORMAT := "user://input_replay_%d.json"
const META_PATH := "user://input_replay_meta.json"

var _recording := false
var _replaying := false

## [code][frame, input array][/code], one per change.
var _events: Array = []
## Frames in the log - the recording runs past its last change, so this is kept apart.
var _total := 0
var _seed := 0
## The player's [method Actor.to_save] at record start.
var _start: Dictionary = {}

## Frames seen since record/replay start.
var _frame := 0
## Next [member _events] index to apply during replay.
var _cursor := 0
## The last input recorded, or the one being replayed.
var _current: Array = []


# -- Recording --------------------------------------------------------------------

func start_recording(player: PlayerController) -> void:
	_events.clear()
	_current = []
	_frame = 0
	_start = player.actor().to_save()
	_seed = randi()
	seed(_seed)
	_recording = true


func is_recording() -> bool:
	return _recording


func stop_recording() -> void:
	_recording = false
	_total = _frame


## Called by [method PlayerController._think] once per frame with the live raw input;
## returns the input to actually use - the live one, or the recorded one during replay.
func filter(live: Array) -> Array:
	if _replaying:
		while _cursor < _events.size() and int(_events[_cursor][0]) <= _frame:
			_current = _events[_cursor][1]
			_cursor += 1
		_frame += 1
		var out := _current
		if _frame >= _total:
			_replaying = false
		return out

	if _recording:
		if live != _current:
			_events.append([_frame, live])
			_current = live
		_frame += 1
	return live


# -- Saving, with rotation ---------------------------------------------------------

## The slot [method save] will use next - kept in [constant META_PATH] so the rotation
## survives an engine restart instead of depending on file modified-times.
func _next_slot() -> int:
	if not FileAccess.file_exists(META_PATH):
		return 1
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(META_PATH))
	return int((parsed as Dictionary).get("next_slot", 1)) if parsed is Dictionary else 1


func _write_next_slot(next_slot: int) -> void:
	var f := FileAccess.open(META_PATH, FileAccess.WRITE)
	if f == null:
		push_error("InputReplay: could not open '%s' for writing." % META_PATH)
		return
	f.store_string(JSON.stringify({"next_slot": next_slot}))
	f.close()


## Writes the recorded log to the next rotating slot (1, 2, 3, 1, ...) and returns the
## slot number it wrote, or -1 on failure.
func save() -> int:
	var slot := _next_slot()
	var path := SLOT_PATH_FORMAT % slot
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_error("InputReplay: could not open '%s' for writing." % path)
		return -1
	# full_precision: a stick value that rounds differently on reload replays differently.
	f.store_string(JSON.stringify(
		{"seed": _seed, "frames": _total, "start": _start, "events": _events}, "", true, true))
	f.close()
	_write_next_slot((slot % SLOT_COUNT) + 1)
	return slot


# -- Loading and replay -------------------------------------------------------------

## Loads [param slot]'s log (1-based) without starting playback.
func load_slot(slot: int) -> bool:
	var path := SLOT_PATH_FORMAT % slot
	if not FileAccess.file_exists(path):
		push_warning("InputReplay: no log at '%s'." % path)
		return false
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not (parsed is Dictionary and (parsed as Dictionary).has("events")):
		push_warning("InputReplay: '%s' is not a valid log." % path)
		return false
	var doc: Dictionary = parsed
	_seed = int(doc.get("seed", 0))
	_total = int(doc.get("frames", 0))
	_start = doc.get("start", {})
	_events = doc.get("events", [])
	return true


## Puts [param player] back where the recording started and feeds the log to it from
## the next frame on. Real input is ignored until the log runs out.
func start_replay(slot: int, player: PlayerController) -> bool:
	if _recording or not load_slot(slot):
		return false
	var m := player.motion()
	if m != null:
		m.cancel()
	player.actor().from_save(_start)
	seed(_seed)
	_frame = 0
	_cursor = 0
	_current = []
	_replaying = _total > 0
	return true


func is_replaying() -> bool:
	return _replaying


func is_finished() -> bool:
	return not _replaying


# -- Status and cancel (for the debug menu) ----------------------------------------

## Frames in the log - recorded so far while recording, total otherwise.
func frame_count() -> int:
	return _frame if _recording else _total


## Frames of the loaded log already fed back during a replay.
func replay_cursor() -> int:
	return _frame


## Cuts a replay short, handing control back to real input.
func stop_replay() -> void:
	_replaying = false
