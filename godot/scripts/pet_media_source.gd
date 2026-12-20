extends RefCounted
## Created by application code, never deserialized from a character manifest.
## External roots are existing, local, link-free directories. Recheck on reads.

const Manifest = preload("res://scripts/character_manifest.gd")
const BUILTIN_ROOT := "res://assets_display/"

var _external_root := ""


static func external(root_path: String) -> RefCounted:
	var path := root_path
	if path.begins_with("user://"):
		if not Manifest._safe_path(path.trim_prefix("user://").trim_suffix("/")):
			return null
		path = ProjectSettings.globalize_path(path)
	path = path.replace("\\", "/").trim_suffix("/")
	if not path.is_absolute_path() or path.begins_with("res:") or path.begins_with("//"):
		return null
	if path != path.simplify_path() or not DirAccess.dir_exists_absolute(path):
		return null
	if not _link_free(path):
		return null
	var source := new()
	source._external_root = path
	return source


func is_external() -> bool:
	return not _external_root.is_empty()


static func builtin_path(path: String, extension: String = "") -> bool:
	return (
		path.begins_with(BUILTIN_ROOT)
		and Manifest._safe_path(path.trim_prefix(BUILTIN_ROOT))
		and (extension.is_empty() or path.get_extension() == extension)
	)


func resolve(path: String, extension: String) -> String:
	if extension not in ["png", "ogv"]:
		return ""
	if not is_external():
		return path if builtin_path(path, extension) and ResourceLoader.exists(path) else ""
	if not Manifest._safe_path(path) or path.get_extension() != extension:
		return ""
	var absolute := _external_root.path_join(path)
	if not absolute.begins_with(_external_root + "/") or not _link_free(absolute):
		return ""
	return absolute if FileAccess.file_exists(absolute) else ""


func texture(path: String) -> Texture2D:
	var checked := resolve(path, "png")
	if checked.is_empty():
		return null
	if not is_external():
		return load(checked) as Texture2D
	var image := Image.new()
	if image.load(checked) != OK or image.is_empty():
		return null
	return ImageTexture.create_from_image(image)


func video(path: String) -> VideoStream:
	var checked := resolve(path, "ogv")
	if checked.is_empty():
		return null
	if not is_external():
		return load(checked) as VideoStream
	var stream := VideoStreamTheora.new()
	stream.file = checked
	# Stream creation is NOT decode validation. Playback has a bounded frame gate.
	return stream


static func _link_free(path: String) -> bool:
	var current := path
	while true:
		var parent := current.get_base_dir()
		if parent == current or parent.is_empty():
			return true
		var directory := DirAccess.open(parent)
		if directory == null or directory.is_link(current.get_file()):
			return false
		current = parent
	return false
