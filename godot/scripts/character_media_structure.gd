extends RefCounted
const Platform = preload("res://scripts/platform_support.gd")
## S09 media syntax candidate. Run inside the application-owned bounded worker.
## This layer alone is never an install permission or a GPU decode result.
const Inflate = preload("res://scripts/character_bounded_inflate.gd")
const MAX_FILE := 16 * 1024 * 1024
const MAX_PIXELS := 2 * 1024 * 1024
const MAX_RECORDS := 2048
const THEORA_CODES := {-30: "theora_header", -31: "theora_dimensions_or_profile",
	-32: "theora_memory", -33: "theora_frame_or_duration_budget", -34: "theora_missing_keyframe",
	-35: "theora_bitstream", -36: "theora_granule", -37: "theora_protocol",
	-38: "media_size_budget", -39: "theora_pixel_work_budget"}
var _native: Object


func _init() -> void:
	if Platform.is_windows() and ClassDB.class_exists("S09BoundedInflate"):
		_native = ClassDB.instantiate("S09BoundedInflate")


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and is_instance_valid(_native):
		_native.free()


static func failure(code: String) -> Dictionary:
	return {"ok": false, "code": code}


static func be32(data: PackedByteArray, offset: int) -> int:
	return (int(data[offset]) << 24) | (int(data[offset + 1]) << 16) | (int(data[offset + 2]) << 8) | data[offset + 3]


func _crc(data: PackedByteArray, ogg := false) -> int:
	var value := 0
	var crc := Inflate.new()
	for offset in range(0, data.size(), Inflate.CHUNK):
		var part := data.slice(offset, mini(data.size(), offset + Inflate.CHUNK))
		if ogg:
			if not is_instance_valid(_native):
				return -1
			var request := PackedByteArray()
			request.resize(8)
			request.encode_u32(0, 6)
			request.encode_u32(4, value)
			request.append_array(part)
			var response: PackedByteArray = _native.call("exchange", request)
			if response.size() != 64 or response.decode_s32(0) != 1:
				return -1
			value = response.decode_u32(32)
		else:
			var result: Dictionary = crc.crc_part(part, value)
			if not result.ok:
				return -1
			value = result.crc32
	return value


func png(data: PackedByteArray) -> Dictionary:
	if data.size() > MAX_FILE:
		return failure("media_size_budget")
	if data.size() < 33 or data.slice(0, 8) != PackedByteArray([137, 80, 78, 71, 13, 10, 26, 10]):
		return failure("png_signature")
	var offset := 8
	var records := 0
	var width := 0
	var height := 0
	var channels := 0
	var seen := {}
	var compressed := PackedByteArray()
	var idat_finished := false
	var ended := false
	while offset < data.size():
		records += 1
		if records > MAX_RECORDS:
			return failure("png_chunk_budget")
		if data.size() - offset < 12:
			return failure("png_truncated_chunk")
		var size := be32(data, offset)
		if size > data.size() - offset - 12:
			return failure("png_truncated_chunk")
		var kind := data.slice(offset + 4, offset + 8).get_string_from_ascii()
		if kind not in ["IHDR", "PLTE", "IDAT", "IEND", "tRNS", "sRGB", "gAMA", "pHYs", "sBIT"]:
			return failure("png_unsupported_chunk")
		if (records == 1) != (kind == "IHDR") or (kind != "IDAT" and seen.has(kind)):
			return failure("png_chunk_order")
		if _crc(data.slice(offset + 4, offset + 8 + size)) != be32(data, offset + 8 + size):
			return failure("png_crc")
		var start := offset + 8
		if kind == "IHDR":
			if size != 13:
				return failure("png_ihdr")
			width = be32(data, start)
			height = be32(data, start + 4)
			if width < 1 or height < 1 or width > 2048 or height > 2048 or width * height > MAX_PIXELS:
				return failure("png_dimensions_budget")
			if data[start + 8] != 8 or data[start + 9] not in [2, 6] or data[start + 10] != 0 or data[start + 11] != 0 or data[start + 12] != 0:
				return failure("png_unsupported_profile")
			channels = 4 if data[start + 9] == 6 else 3
		elif kind == "IDAT":
			if idat_finished:
				return failure("png_chunk_order")
			compressed.append_array(data.slice(start, start + size))
		elif kind == "IEND":
			if size != 0 or not seen.has("IDAT") or offset + 12 != data.size():
				return failure("png_iend_or_trailing")
			ended = true
		else:
			if seen.has("IDAT"):
				return failure("png_chunk_order")
			if kind in ["sRGB", "gAMA", "sBIT"] and seen.has("PLTE"):
				return failure("png_chunk_order")
			if kind == "PLTE" and (size < 3 or size > 768 or size % 3 != 0 or seen.has("tRNS")):
				return failure("png_palette")
			if kind == "tRNS":
				if channels != 3 or size != 6 or data[start] != 0 or data[start + 2] != 0 or data[start + 4] != 0:
					return failure("png_transparency")
			if kind == "sRGB" and (size != 1 or data[start] > 3):
				return failure("png_color_metadata")
			if kind == "gAMA" and (size != 4 or be32(data, start) == 0):
				return failure("png_color_metadata")
			if kind == "pHYs" and (size != 9 or data[start + 8] > 1):
				return failure("png_color_metadata")
			if kind == "sBIT":
				if size != channels:
					return failure("png_color_metadata")
				for i in range(size):
					if data[start + i] < 1 or data[start + i] > 8:
						return failure("png_color_metadata")
		if seen.has("IDAT") and kind != "IDAT":
			idat_finished = true
		seen[kind] = true
		offset += size + 12
	if not ended or compressed.is_empty():
		return failure("png_missing_end_or_data")
	var stride := width * channels + 1
	var expected := stride * height
	var decoder := Inflate.new()
	var steps := 8 + 2 * ceili(float(compressed.size()) / Inflate.CHUNK) + ceili(float(expected) / Inflate.CHUNK)
	var result: Dictionary = decoder.begin(compressed.size(), expected, steps, true)
	var consumed := 0
	var produced := 0
	while result.ok:
		var count := mini(Inflate.CHUNK, compressed.size() - consumed)
		result = decoder.step(compressed.slice(consumed, consumed + count), mini(Inflate.CHUNK, expected - produced), consumed + count == compressed.size())
		if not result.ok:
			return failure("png_" + result.code)
		for i in range((stride - produced % stride) % stride, result.produced, stride):
			if result.data[i] > 4:
				return failure("png_filter")
		consumed += result.consumed
		produced += result.produced
		if result.ended:
			break
	if not result.ok:
		return failure("png_" + result.code)
	if consumed != compressed.size() or produced != expected:
		return failure("png_decoded_size_or_trailing")
	return {"ok": true, "kind": "png", "width": width, "height": height,
		"frames": 1, "pixel_work": width * height, "decoded_bytes": produced, "chunks": records,
		"inflate_steps": result.steps, "inflate_arena": result.arena_bytes}


func ogv(data: PackedByteArray) -> Dictionary:
	if not is_instance_valid(_native):
		return failure("native_preflight_unavailable")
	if data.size() > MAX_FILE:
		return failure("media_size_budget")
	var reset := PackedByteArray()
	reset.resize(4)
	reset.encode_u32(0, 4)
	var response: PackedByteArray = _native.call("exchange", reset)
	if response.size() != 64 or response.decode_u32(4) != 0x53303953:
		return failure("strict_theora_unavailable")
	var offset := 0
	var pages := 0
	var serial := -1
	var packet := PackedByteArray()
	var packet_count := 0
	var eos := false
	while offset < data.size():
		if eos or data.size() - offset < 27 or data.slice(offset, offset + 4) != "OggS".to_ascii_buffer() or data[offset + 4] != 0:
			return failure("ogg_signature_or_trailing")
		if pages >= MAX_RECORDS:
			return failure("ogg_page_budget")
		var flags := data[offset + 5]
		var count := data[offset + 26]
		if flags > 7 or count == 0 or data.size() - offset - 27 < count:
			return failure("ogg_header")
		if bool(flags & 2) != (pages == 0) or bool(flags & 1) != (not packet.is_empty()):
			return failure("ogg_page_flags")
		var current_serial := data.decode_u32(offset + 14)
		if serial < 0:
			serial = current_serial
		if serial != current_serial or data.decode_u32(offset + 18) != pages:
			return failure("ogg_stream_or_sequence")
		var length := 27 + count
		var last_complete := -1
		for i in range(count):
			length += data[offset + 27 + i]
			if data[offset + 27 + i] < 255:
				last_complete = i
		if length > data.size() - offset:
			return failure("ogg_truncated_page")
		var page := data.slice(offset, offset + length)
		var stored_crc := page.decode_u32(22)
		page.encode_u32(22, 0)
		if _crc(page, true) != stored_crc:
			return failure("ogg_crc")
		var granule := data.decode_s64(offset + 6)
		if granule < -1 or (last_complete < 0 and granule != -1):
			return failure("ogg_granule")
		var body := offset + 27 + count
		for i in range(count):
			var lace := data[offset + 27 + i]
			var cap := 65536 if packet_count < 3 else 262144
			if lace > cap - packet.size():
				return failure("theora_packet_budget")
			packet.append_array(data.slice(body, body + lace))
			body += lace
			if lace == 255:
				continue
			if packet_count == 0 and (pages != 0 or count != 1 or packet.size() != 42 or packet.slice(7, 10) != PackedByteArray([3, 2, 1])):
				return failure("theora_unsupported_identification")
			if packet_count < 3 and (granule != 0 or (packet_count == 2 and i != count - 1)):
				return failure("ogg_header_placement")
			if packet_count >= 3 and i == last_complete and granule < 0:
				return failure("ogg_granule")
			var request := PackedByteArray()
			request.resize(16)
			request.encode_u32(0, 5)
			request.encode_u32(4, int(bool(flags & 4) and i == count - 1))
			request.encode_s64(8, granule if i == last_complete else -1)
			request.append_array(packet)
			response = _native.call("exchange", request)
			if response.size() != 64 or response.decode_u32(4) != 0x53303953:
				return failure("native_preflight_protocol")
			var status := response.decode_s32(0)
			if status < 0:
				var rejected := failure(THEORA_CODES.get(status, "theora_rejected"))
				rejected.packet = packet_count
				rejected.strict_error = response.decode_u32(60)
				return rejected
			packet.clear()
			packet_count += 1
		pages += 1
		offset += length
		eos = bool(flags & 4)
		if eos and (not packet.is_empty() or packet_count <= 3):
			return failure("ogg_incomplete_end")
	if not eos or not packet.is_empty() or packet_count <= 3:
		return failure("ogg_missing_end")
	var width := int(response.decode_u32(32))
	var height := int(response.decode_u32(36))
	var frames := int(response.decode_u64(24))
	return {"ok": true, "kind": "ogv", "width": width, "height": height, "frames": frames,
		"fps_num": response.decode_u32(44), "fps_den": response.decode_u32(48),
		"pixel_work": width * height * frames, "pages": pages, "packets": packet_count}
