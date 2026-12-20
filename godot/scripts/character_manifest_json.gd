extends RefCounted
## Bounded strict JSON reader for manifests. Godot's JSON reader accepts some
## non-JSON syntax and overwrites duplicate object keys; neither is safe here.
## Only scalar decoding is delegated to JSON. No files or resources are opened.

const MAX_BYTES := 262144
const MAX_DEPTH := 16

var _source := ""
var _cursor := 0
var _error: Dictionary = {}
var _number := RegEx.new()


func parse_text(text: String) -> Dictionary:
	_source = text
	_cursor = 0
	_error = {}
	# Check characters first so an oversized string needs no UTF-8 copy.
	if text.length() > MAX_BYTES or text.to_utf8_buffer().size() > MAX_BYTES:
		_fail("json_limit", "", "Manifest exceeds the 256 KiB UTF-8 limit.")
		return {"ok": false, "data": null, "error": _error}
	_number.compile("-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][+-]?[0-9]+)?")
	var data: Variant = _value(0, "")
	_space()
	if _error.is_empty() and _cursor != _source.length():
		_fail("invalid_json", "", "Unexpected content after JSON value.")
	return {"ok": _error.is_empty(), "data": data if _error.is_empty() else null, "error": _error}


func _value(depth: int, path: String) -> Variant:
	_space()
	if depth > MAX_DEPTH:
		_fail("json_limit", path, "JSON nesting exceeds 16 levels.")
		return null
	if _cursor >= _source.length():
		_fail("invalid_json", path, "Expected a JSON value.")
		return null
	match _source[_cursor]:
		"{":
			return _object(depth, path)
		"[":
			return _array(depth, path)
		'"':
			return _string(path)
	for literal in ["true", "false", "null"]:
		if _source.substr(_cursor, literal.length()) == literal:
			_cursor += literal.length()
			return {"true": true, "false": false, "null": null}[literal]
	var token := _number.search(_source, _cursor)
	if token == null or token.get_start() != _cursor:
		_fail("invalid_json", path, "Expected a JSON value.")
		return null
	_cursor = token.get_end()
	var number_text := token.get_string().to_lower()
	# Bound numeric spelling before the native decoder (which logs on huge
	# exponents). These are metadata limits, not media duration/frame limits.
	var exponent := number_text.get_slice("e", 1) if "e" in number_text else ""
	if number_text.length() > 64 or exponent.lstrip("+-0").length() > 3 or absi(exponent.to_int()) > 308:
		_fail("invalid_json", path, "Number exceeds the manifest numeric limits.")
		return null
	var parser := JSON.new()
	if parser.parse(token.get_string()) != OK or not is_finite(float(parser.data)):
		_fail("invalid_json", path, "Number is not finite or representable.")
		return null
	return parser.data


func _object(depth: int, path: String) -> Dictionary:
	var result: Dictionary = {}
	_cursor += 1
	_space()
	if _take("}"):
		return result
	while _error.is_empty():
		_space()
		var key := _string(path)
		if not _error.is_empty():
			break
		var child := path + "/" + key.replace("~", "~0").replace("/", "~1")
		if result.has(key):
			_fail("duplicate_key", child, "Duplicate JSON object key.")
			break
		_space()
		if not _take(":"):
			_fail("invalid_json", child, "Expected ':' after object key.")
			break
		result[key] = _value(depth + 1, child)
		_space()
		if _take("}"):
			break
		if not _take(","):
			_fail("invalid_json", path, "Expected ',' or '}' in object.")
	return result


func _array(depth: int, path: String) -> Array:
	var result: Array = []
	_cursor += 1
	_space()
	if _take("]"):
		return result
	while _error.is_empty():
		result.append(_value(depth + 1, path + "/" + str(result.size())))
		_space()
		if _take("]"):
			break
		if not _take(","):
			_fail("invalid_json", path, "Expected ',' or ']' in array.")
	return result


func _string(path: String) -> String:
	var start := _cursor
	if not _take('"'):
		_fail("invalid_json", path, "Expected a quoted string.")
		return ""
	while _cursor < _source.length():
		var code := _source.unicode_at(_cursor)
		if code < 32 or (code >= 0xD800 and code <= 0xDFFF):
			break
		if _take('"'):
			var parser := JSON.new()
			if parser.parse(_source.substr(start, _cursor - start)) == OK:
				return parser.data
			break
		if not _take("\\"):
			_cursor += 1
			continue
		if _cursor >= _source.length():
			break
		if _source[_cursor] in ['"', "\\", "/", "b", "f", "n", "r", "t"]:
			_cursor += 1
			continue
		if not _take("u"):
			break
		var unit := _hex_quad(_cursor)
		# Godot replaces NUL during decoding; reject instead of validating a
		# different string from the one the author supplied.
		if unit <= 0 or (unit >= 0xDC00 and unit <= 0xDFFF):
			break
		_cursor += 4
		if unit >= 0xD800 and unit <= 0xDBFF:
			if _source.substr(_cursor, 2) != "\\u":
				break
			var low := _hex_quad(_cursor + 2)
			if low < 0xDC00 or low > 0xDFFF:
				break
			_cursor += 6
	_fail("invalid_json", path, "Invalid or unterminated JSON string.")
	return ""


func _hex_quad(start: int) -> int:
	if start + 4 > _source.length():
		return -1
	var digits := _source.substr(start, 4)
	for digit in digits:
		if not digit in "0123456789abcdefABCDEF":
			return -1
	return digits.hex_to_int()


func _space() -> void:
	while _cursor < _source.length() and _source[_cursor] in [" ", "\t", "\r", "\n"]:
		_cursor += 1


func _take(token: String) -> bool:
	if _cursor < _source.length() and _source[_cursor] == token:
		_cursor += 1
		return true
	return false


func _fail(code: String, path: String, message: String) -> void:
	if _error.is_empty():
		_error = {"code": code, "path": path, "message": message, "offset": _cursor}
