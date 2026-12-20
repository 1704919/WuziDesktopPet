extends RefCounted
## Application platform boundary. No environment/package override in the product.


static func is_windows() -> bool:
	return OS.get_name() == "Windows"
