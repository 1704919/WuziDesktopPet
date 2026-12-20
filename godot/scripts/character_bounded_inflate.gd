extends RefCounted
## Application-owned native decoder; never loads code from a character package.
## exchange() is a private binary ABI. Public results use explicit metrics/codes.

const CHUNK := 16384
const Platform = preload("res://scripts/platform_support.gd")
const CODES := {
	-1: "inflate_argument", -2: "inflate_input_budget", -3: "inflate_output_budget",
	-4: "inflate_step_budget", -5: "inflate_malformed", -6: "inflate_truncated",
	-7: "inflate_no_progress", -8: "inflate_trailing", -9: "inflate_memory",
	-10: "inflate_state"
}
var _native: Object


func _init() -> void:
	if Platform.is_windows() and ClassDB.class_exists("S09BoundedInflate"):
		_native = ClassDB.instantiate("S09BoundedInflate")


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and is_instance_valid(_native):
		_native.free()


func begin(input_budget: int, output_budget: int, steps: int, zlib_wrapper := false) -> Dictionary:
	if input_budget < 0 or output_budget < 0 or steps <= 0:
		return {"ok": false, "code": "inflate_argument"}
	var request := PackedByteArray()
	request.resize(28)
	request.encode_u32(0, 0)
	request.encode_u32(4, 1 if zlib_wrapper else 0)
	request.encode_u64(8, input_budget)
	request.encode_u64(16, output_budget)
	request.encode_u32(24, steps)
	return _exchange(request)


func step(input: PackedByteArray, output_capacity: int, final_input: bool) -> Dictionary:
	if input.size() > CHUNK or output_capacity < 0 or output_capacity > CHUNK:
		return {"ok": false, "code": "inflate_argument"}
	var request := PackedByteArray()
	request.resize(16)
	request.encode_u32(0, 1)
	request.encode_u32(4, output_capacity)
	request.encode_u32(8, int(final_input))
	request.encode_u32(12, 0)
	request.append_array(input)
	return _exchange(request)


func crc_part(bytes: PackedByteArray, previous: int = 0) -> Dictionary:
	if bytes.size() > CHUNK:
		return {"ok": false, "code": "inflate_argument"}
	var request := PackedByteArray()
	request.resize(8)
	request.encode_u32(0, 2)
	request.encode_u32(4, previous)
	request.append_array(bytes)
	return _exchange(request)


func _exchange(request: PackedByteArray) -> Dictionary:
	if not is_instance_valid(_native):
		return {"ok": false, "code": "native_preflight_unavailable"}
	var response: PackedByteArray = _native.call("exchange", request)
	if response.size() < 64:
		return {"ok": false, "code": "native_preflight_protocol"}
	var status := response.decode_s32(0)
	return {
		"ok": status >= 0, "code": CODES.get(status, "stream_end" if status == 1 else "progress"),
		"consumed": int(response.decode_u32(4)), "produced": int(response.decode_u32(8)),
		"ended": response.decode_u32(12) != 0, "total_in": int(response.decode_u64(16)),
		"total_out": int(response.decode_u64(24)), "crc32": int(response.decode_u32(32)),
		"steps": int(response.decode_u32(36)), "arena_bytes": int(response.decode_u32(40)),
		"input_supplied": int(response.decode_u32(44)), "output_granted": int(response.decode_u32(48)),
		"data": response.slice(64)
	}
