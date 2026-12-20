extends RefCounted
## Read-only ZIP32 index. No extraction, schema/media validation or installation.
## Limits here bound the parser itself; S09 must impose payload/business budgets.

const MAX_ENTRIES := 4096
const MAX_METADATA_READ := 8 * 1024 * 1024
const MAX_READ := 65557 # EOCD + maximum ZIP comment; never an entire payload.
const MAX_PATH_BYTES := 1024
const MAX_COMPONENT_BYTES := 255
const MAX_PATH_DEPTH := 32
const MAX_PATH_NODES := 16384

var _file: FileAccess
var _snapshot := PackedByteArray()
var _in_memory := false
var _size := 0
var _bytes_read := 0
var _largest_read := 0
var _error: Dictionary = {}
var _nodes: Dictionary = {}


static func scan(archive_path: String) -> Dictionary:
	var parser = new()
	return parser._scan(archive_path)


static func scan_bytes(snapshot: PackedByteArray) -> Dictionary:
	# The caller bounds acquisition. PackedByteArray is a copy-on-write value:
	# index and payload validation can use the same snapshot, never a reopened path.
	var parser = new()
	parser._snapshot = snapshot
	parser._in_memory = true
	return parser._scan("")


func _scan(archive_path: String) -> Dictionary:
	var entries: Array[Dictionary] = []
	var result := {
		"ok": false, "index_path_status": "rejected", "entries": [], "errors": [],
		"content_schema_status": "not_checked", "media_decode_status": "not_checked",
		"install_status": "not_checked", "installable": false,
		"destination_status": "not_checked", "archive_size": 0, "metadata_bytes_read": 0,
		"largest_read": 0, "central_directory_offset": -1, "central_directory_size": 0,
		"eocd_offset": -1, "total_compressed_size": 0, "total_uncompressed_size": 0
	}
	if not _in_memory:
		_file = FileAccess.open(archive_path, FileAccess.READ)
	if not _in_memory and _file == null:
		_fail("open_failed", -1, "Cannot open archive for reading.")
	else:
		_size = _snapshot.size() if _in_memory else _file.get_length()
		result.archive_size = _size
		if _size >= 0xffffffff:
			_fail("unsupported_zip64", 0, "Archive exceeds the supported ZIP32 address space.")
		elif _size < 22:
			_fail("truncated_archive", 0, "Missing complete EOCD.")
		else:
			entries = _index(result)
		if not _in_memory:
			if _file.get_length() != _size:
				_fail("archive_changed", -1, "Archive size changed during scanning.")
			_file.close()
			_file = null
	if _error.is_empty():
		result.ok = true
		result.index_path_status = "passed"
		result.entries = entries
	else:
		result.errors = [_error]
		result.total_compressed_size = 0
		result.total_uncompressed_size = 0
	result.metadata_bytes_read = _bytes_read
	result.largest_read = _largest_read
	return result


func _index(result: Dictionary) -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	var tail_offset := maxi(0, _size - MAX_READ)
	var tail := _read(tail_offset, _size - tail_offset)
	var candidates: Array[int] = []
	for i in range(maxi(0, tail.size() - 21)):
		if tail.decode_u32(i) == 0x06054b50 and i + 22 + tail.decode_u16(i + 20) == tail.size():
			candidates.append(i)
	if candidates.size() != 1:
		_fail("invalid_eocd", tail_offset, "Require exactly one terminal EOCD; trailing/ambiguous records rejected.")
		return entries
	var e := candidates[0]
	var end_offset := tail_offset + e
	result.eocd_offset = end_offset
	if end_offset >= 20:
		var locator := _read(end_offset - 20, 4)
		if not _error.is_empty():
			return entries
		if locator.decode_u32(0) == 0x07064b50:
			_fail("unsupported_zip64", end_offset - 20, "ZIP64 locator is unsupported.")
			return entries
	var count := int(tail.decode_u16(e + 10))
	var cd_size := int(tail.decode_u32(e + 12))
	var cd_offset := int(tail.decode_u32(e + 16))
	result.central_directory_offset = cd_offset
	result.central_directory_size = cd_size
	if count == 0xffff or tail.decode_u16(e + 8) == 0xffff or cd_size == 0xffffffff or cd_offset == 0xffffffff:
		_fail("unsupported_zip64", end_offset, "ZIP64 sentinel is unsupported.")
	elif tail.decode_u16(e + 4) != 0 or tail.decode_u16(e + 6) != 0 or tail.decode_u16(e + 8) != count:
		_fail("unsupported_multidisk", end_offset, "Split/spanned archives are unsupported.")
	elif count > MAX_ENTRIES or cd_size > MAX_METADATA_READ:
		_fail("index_budget", end_offset, "Index exceeds parser metadata/count budget.")
	elif not _span(cd_offset, cd_size, end_offset) or cd_offset + cd_size != end_offset or count * 46 > cd_size:
		_fail("invalid_directory_bounds", end_offset, "Central directory must end exactly at EOCD.")
	if not _error.is_empty():
		return entries
	var cursor := cd_offset
	for index in range(count):
		var header := _read(cursor, 46, end_offset)
		if not _error.is_empty():
			break
		if header.decode_u32(0) != 0x02014b50:
			_fail("invalid_central_header", cursor, "Missing central directory file signature.")
			break
		var name_size := int(header.decode_u16(28))
		var extra_size := int(header.decode_u16(30))
		var comment_size := int(header.decode_u16(32))
		var record_size := 46 + name_size + extra_size + comment_size
		if not _span(cursor, record_size, end_offset):
			_fail("record_bounds", cursor, "Central variable fields exceed directory.")
			break
		if name_size == 0 or name_size > MAX_PATH_BYTES:
			_fail("unsafe_path", cursor, "Empty or oversized entry path.")
			break
		var entry := {
			"index": index, "central_offset": cursor, "central_end": cursor + record_size,
			"version_made_by": int(header.decode_u16(4)), "version_needed": int(header.decode_u16(6)),
			"flags": int(header.decode_u16(8)), "method": int(header.decode_u16(10)),
			"dos_time": int(header.decode_u16(12)), "dos_date": int(header.decode_u16(14)),
			"crc32": int(header.decode_u32(16)), "compressed_size": int(header.decode_u32(20)),
			"uncompressed_size": int(header.decode_u32(24)), "disk_start": int(header.decode_u16(34)),
			"internal_attributes": int(header.decode_u16(36)), "external_attributes": int(header.decode_u32(38)),
			"local_offset": int(header.decode_u32(42)), "name_size": name_size,
			"central_extra_size": extra_size, "comment_size": comment_size
		}
		if not _metadata(entry):
			break
		var raw_name := _read(cursor + 46, name_size, end_offset)
		var extra := _read(cursor + 46 + name_size, extra_size, end_offset)
		if not _error.is_empty() or not _extras(extra, cursor + 46 + name_size, true):
			break
		var path_result := check_path(raw_name, entry.flags)
		if not path_result.ok:
			_fail(path_result.code, cursor + 46, path_result.message)
			break
		entry.path = path_result.path
		entry.is_directory = path_result.is_directory
		if not _attributes(entry) or not _register_path(entry):
			break
		if not _local(entry, raw_name, cd_offset):
			break
		entries.append(entry)
		result.total_compressed_size += entry.compressed_size
		result.total_uncompressed_size += entry.uncompressed_size
		cursor += record_size
	if _error.is_empty() and cursor != end_offset:
		_fail("directory_count_mismatch", cursor, "Record count does not cover the exact directory size.")
	if _error.is_empty():
		var ordered := entries.duplicate()
		ordered.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.local_offset < b.local_offset)
		var expected := 0
		for entry in ordered:
			if entry.local_offset != expected:
				_fail("overlapping_records" if entry.local_offset < expected else "unsupported_record_gap",
					entry.local_offset, "Local extents must be disjoint and cover the entire pre-directory region.")
				break
			expected = entry.record_end
		if _error.is_empty() and expected != cd_offset:
			_fail("unsupported_record_gap", expected, "Preamble, hidden records, padding and signatures are unsupported.")
	return entries


func _metadata(entry: Dictionary) -> bool:
	var offset: int = entry.central_offset
	if entry.compressed_size == 0xffffffff or entry.uncompressed_size == 0xffffffff or entry.local_offset == 0xffffffff or entry.disk_start == 0xffff:
		return _fail("unsupported_zip64", offset, "ZIP64 entry sentinel is unsupported.")
	if entry.disk_start != 0:
		return _fail("unsupported_multidisk", offset, "Entry starts on another disk.")
	if entry.flags & (1 | 64 | 8192):
		return _fail("unsupported_encryption", offset, "Encryption/masked headers are unsupported.")
	if entry.method not in [0, 8]:
		return _fail("unsupported_method", offset, "Only Stored and Deflate indices are supported.")
	if entry.flags & ~0x080e or (entry.method == 0 and entry.flags & 6):
		return _fail("unsupported_flags", offset, "Unknown or method-incompatible flags.")
	if entry.version_needed not in [10, 20] or ((entry.method == 8 or entry.flags & 8) and entry.version_needed < 20):
		return _fail("unsupported_version", offset, "Unsupported extraction version.")
	if entry.method == 0 and entry.compressed_size != entry.uncompressed_size:
		return _fail("inconsistent_sizes", offset, "Stored entry sizes must agree.")
	return true


func _attributes(entry: Dictionary) -> bool:
	var host: int = entry.version_made_by >> 8
	var attributes: int = entry.external_attributes
	var mode: int = (attributes >> 16) & 0xffff
	var kind: int = mode & 0xf000
	if host not in [0, 3, 10]:
		return _fail("unsupported_attributes", entry.central_offset, "Unknown creator OS attribute semantics.")
	if entry.internal_attributes & ~1:
		return _fail("unsupported_attributes", entry.central_offset, "Unsupported internal attributes.")
	if host == 3 and kind == 0xa000:
		return _fail("symbolic_link", entry.central_offset, "Unix symbolic links are forbidden.")
	# Python's Windows ZIP writer puts permission bits (e.g. 0600) in the
	# upper word even with DOS host=0. Permit only those inert bits; never apply
	# permissions and never infer a file type for an unknown host convention.
	if (host == 3 and kind not in [0, 0x4000, 0x8000]) or (host != 3 and mode & ~0x1ff) or (attributes & 0xffff & ~0x37):
		return _fail("unsupported_special_entry", entry.central_offset, "Device, reparse, volume or special attributes.")
	var directory: bool = entry.is_directory
	if (kind == 0x4000 and not directory) or (kind == 0x8000 and directory) or (attributes & 0x10 and not directory):
		return _fail("inconsistent_entry_type", entry.central_offset, "Directory marker and attributes disagree.")
	if directory and (entry.method != 0 or entry.compressed_size != 0 or entry.uncompressed_size != 0 or entry.crc32 != 0 or entry.flags & 8):
		return _fail("unsupported_directory_data", entry.central_offset, "Directories must be empty Stored records without descriptors.")
	return true


func _local(entry: Dictionary, raw_name: PackedByteArray, cd_offset: int) -> bool:
	var offset: int = entry.local_offset
	var header := _read(offset, 30, cd_offset)
	if not _error.is_empty():
		return false
	if header.decode_u32(0) != 0x04034b50:
		return _fail("invalid_local_header", offset, "Missing local file signature.")
	if header.decode_u32(18) == 0xffffffff or header.decode_u32(22) == 0xffffffff:
		return _fail("unsupported_zip64", offset, "ZIP64 local sentinel is unsupported.")
	if header.decode_u16(4) != entry.version_needed or header.decode_u16(6) != entry.flags or header.decode_u16(8) != entry.method or header.decode_u16(10) != entry.dos_time or header.decode_u16(12) != entry.dos_date or header.decode_u16(26) != raw_name.size():
		return _fail("local_central_mismatch", offset, "Local/central version, flags, method, timestamp or name length differ.")
	var extra_size := int(header.decode_u16(28))
	var data_offset := offset + 30 + raw_name.size() + extra_size
	if not _span(offset, data_offset - offset, cd_offset) or not _span(data_offset, entry.compressed_size, cd_offset):
		return _fail("record_bounds", offset, "Local header/data extent crosses central directory.")
	var local_name := _read(offset + 30, raw_name.size(), cd_offset)
	var extra := _read(offset + 30 + raw_name.size(), extra_size, cd_offset)
	if not _error.is_empty():
		return false
	if local_name != raw_name:
		return _fail("local_central_mismatch", offset, "Raw local and central names differ.")
	if not _extras(extra, offset + 30 + raw_name.size(), false):
		return false
	var crc := int(header.decode_u32(14))
	var packed := int(header.decode_u32(18))
	var unpacked := int(header.decode_u32(22))
	var matches: bool = crc == entry.crc32 and packed == entry.compressed_size and unpacked == entry.uncompressed_size
	var end: int = data_offset + entry.compressed_size
	var descriptor_size := 0
	if entry.flags & 8:
		if not matches and not (crc == 0 and packed == 0 and unpacked == 0):
			return _fail("local_central_mismatch", offset, "Descriptor local fields must be all zero or exactly match central metadata.")
		var descriptor := _read(end, 12, cd_offset)
		if not _error.is_empty():
			return false
		if entry.crc32 == 0x08074b50:
			return _fail("ambiguous_descriptor", end, "CRC equal to descriptor signature is unsupported.")
		var start := 0
		if descriptor.decode_u32(0) == 0x08074b50:
			descriptor = _read(end, 16, cd_offset)
			start = 4
		if not _error.is_empty():
			return false
		if descriptor.decode_u32(start) != entry.crc32 or descriptor.decode_u32(start + 4) != entry.compressed_size or descriptor.decode_u32(start + 8) != entry.uncompressed_size:
			return _fail("descriptor_mismatch", end, "Descriptor CRC/sizes disagree with central record.")
		descriptor_size = 12 + start
	elif not matches:
		return _fail("local_central_mismatch", offset, "Local CRC/sizes disagree with central record.")
	entry.local_extra_size = extra_size
	entry.data_offset = data_offset
	entry.data_end = end
	entry.descriptor_size = descriptor_size
	entry.record_end = end + descriptor_size
	return true


func _extras(bytes: PackedByteArray, offset: int, central: bool) -> bool:
	var cursor := 0
	var seen := {}
	while cursor < bytes.size():
		if bytes.size() - cursor < 4:
			return _fail("malformed_extra", offset + cursor, "Truncated extra-field header.")
		var tag := int(bytes.decode_u16(cursor))
		var length := int(bytes.decode_u16(cursor + 2))
		if length > bytes.size() - cursor - 4 or seen.has(tag):
			return _fail("malformed_extra", offset + cursor, "Extra-field length or duplicate tag is invalid.")
		seen[tag] = true
		if tag == 1:
			return _fail("unsupported_zip64", offset + cursor, "ZIP64 extra is unsupported, even without sentinels.")
		if tag in [0x9901, 0x0017, 0x0018]:
			return _fail("unsupported_encryption", offset + cursor, "Encryption extra is unsupported.")
		# Only metadata with fully known, non-path semantics is admitted.
		if tag == 0x5455 and length >= 1:
			var flags := int(bytes[cursor + 4])
			var times := (flags & 1) + ((flags >> 1) & 1) + ((flags >> 2) & 1)
			if flags & ~7 or (length != 1 + 4 * times and not (central and length == 1 + 4 * (flags & 1))):
				return _fail("malformed_extra", offset + cursor, "Invalid extended timestamp extra.")
		elif tag == 0x000a and length == 32:
			if bytes.decode_u32(cursor + 4) != 0 or bytes.decode_u16(cursor + 8) != 1 or bytes.decode_u16(cursor + 10) != 24:
				return _fail("malformed_extra", offset + cursor, "Unsupported NTFS timestamp structure.")
		else:
			return _fail("unsupported_extra", offset + cursor, "Unknown extra (including alternate names/links) is unsupported.")
		cursor += 4 + length
	return true


static func check_path(raw: PackedByteArray, flags: int = 0x800) -> Dictionary:
	# Conservative Unicode subset avoids pretending to implement platform-wide
	# normalization/case folding. ASCII and unified Han U+4E00..U+9FFF only.
	var bad := {"ok": false, "code": "unsafe_path", "message": "Unsafe relative entry path."}
	if raw.is_empty() or raw.size() > MAX_PATH_BYTES or raw.has(0):
		return bad
	if not flags & 0x800:
		for byte in raw:
			if byte >= 0x80:
				return {"ok": false, "code": "unsupported_name_encoding", "message": "Non-ASCII names require the UTF-8 flag."}
	# Validate before decoding to avoid replacement characters or decoder errors.
	var i := 0
	while i < raw.size():
		var first := int(raw[i])
		if first < 0x80:
			i += 1
			continue
		# Supported Han range uses exactly three UTF-8 bytes, never surrogates.
		if i + 2 >= raw.size() or first < 0xe4 or first > 0xe9 or raw[i + 1] < 0x80 or raw[i + 1] > 0xbf or raw[i + 2] < 0x80 or raw[i + 2] > 0xbf:
			return {"ok": false, "code": "unsupported_path_unicode", "message": "Path is not supported ASCII/UTF-8 unified Han."}
		var point := ((first & 15) << 12) | ((raw[i + 1] & 63) << 6) | (raw[i + 2] & 63)
		if point < 0x4e00 or point > 0x9fff:
			return {"ok": false, "code": "unsupported_path_unicode", "message": "Path Unicode needs unsupported normalization/folding."}
		i += 3
	var path := raw.get_string_from_utf8()
	for c in path:
		if c.unicode_at(0) < 32 or c.unicode_at(0) == 127 or "\\<>:\"|?*%~".contains(c):
			return bad
	var directory := path.ends_with("/")
	var relative := path.left(-1) if directory else path
	var parts := relative.split("/", true)
	if parts.size() > MAX_PATH_DEPTH:
		return bad
	for part in parts:
		if part.is_empty() or part in [".", ".."] or part != part.strip_edges() or part.ends_with(".") or part.to_utf8_buffer().size() > MAX_COMPONENT_BYTES:
			return bad
		var base := part.get_slice(".", 0).to_upper().strip_edges()
		if base in ["CON", "PRN", "AUX", "NUL", "CLOCK$", "CONIN$", "CONOUT$"] or (base.length() == 4 and base.left(3) in ["COM", "LPT"] and base[3] in "123456789"):
			return bad
	# Compare against a synthetic absolute root; this is lexical containment only.
	var root := "/__character_zip_staging__"
	var target := root.path_join(relative).simplify_path()
	if not target.begins_with(root + "/") or target != root + "/" + relative:
		return bad
	return {"ok": true, "path": path, "is_directory": directory}


func _register_path(entry: Dictionary) -> bool:
	var relative: String = entry.path.left(-1) if entry.is_directory else entry.path
	var parts := relative.split("/")
	var path := ""
	for i in range(parts.size()):
		path = parts[i] if i == 0 else path + "/" + parts[i]
		var key := path.to_lower() # Full folding for the supported path alphabet.
		var directory: bool = i < parts.size() - 1 or entry.is_directory
		var explicit: bool = i == parts.size() - 1
		if _nodes.has(key):
			var old: Dictionary = _nodes[key]
			if old.path != path:
				return _fail("path_case_conflict", entry.central_offset, "Case-folded path/component collision.")
			if old.directory != directory:
				return _fail("path_conflict", entry.central_offset, "Path is both file and directory.")
			if explicit and old.explicit:
				return _fail("duplicate_entry", entry.central_offset, "Duplicate file or explicit directory entry.")
			old.explicit = old.explicit or explicit
		else:
			if _nodes.size() >= MAX_PATH_NODES:
				return _fail("index_budget", entry.central_offset, "Path-component index budget exceeded.")
			_nodes[key] = {"path": path, "directory": directory, "explicit": explicit}
	return true


func _read(offset: int, count: int, end: int = -1) -> PackedByteArray:
	if not _error.is_empty():
		return PackedByteArray()
	if end < 0:
		end = _size
	if not _span(offset, count, mini(end, _size)):
		_fail("record_bounds", offset, "Requested metadata lies outside its enclosing region.")
		return PackedByteArray()
	if count > MAX_READ or _bytes_read + count > MAX_METADATA_READ:
		_fail("index_budget", offset, "Bounded metadata read budget exceeded.")
		return PackedByteArray()
	var bytes: PackedByteArray
	if _in_memory:
		bytes = _snapshot.slice(offset, offset + count)
	else:
		_file.seek(offset)
		bytes = _file.get_buffer(count)
	_bytes_read += bytes.size()
	_largest_read = maxi(_largest_read, count)
	if bytes.size() != count:
		_fail("read_failed", offset, "Short metadata read.")
	return bytes


static func _span(offset: int, length: int, end: int) -> bool:
	return offset >= 0 and length >= 0 and offset <= end and length <= end - offset


func _fail(code: String, offset: int, message: String) -> bool:
	if _error.is_empty():
		_error = {"code": code, "offset": offset, "message": message}
	return false
