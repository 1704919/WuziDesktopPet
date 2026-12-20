extends Node

signal weather_updated(summary: Dictionary)
signal reminder_due(text: String)
signal request_failed(message: String)

var location_query := ""
var location_name := ""
var latitude: Variant = null
var longitude: Variant = null
var enabled := false

var geocode_candidates := PackedStringArray()
var geocode_candidate_index := 0

var check_interval_sec := 36000.0
var check_countdown_sec := 0.0
var rain_threshold := 50
var hot_threshold_c := 35.0
var cold_threshold_c := 5.0

var geocode_request: HTTPRequest
var weather_request: HTTPRequest
var last_reminder_signature := ""
var last_reminder_unix := 0
var request_pending := false
var manual_check_pending := false
var intent_token := 0
var geocode_token := -1
var weather_token := -1
var _geocode_callback: Callable
var _weather_callback: Callable


func _ready() -> void:
	geocode_request = HTTPRequest.new()
	weather_request = HTTPRequest.new()
	add_child(geocode_request)
	add_child(weather_request)

	geocode_request.timeout = 15.0
	weather_request.timeout = 15.0
	# Fixed API targets: never forward city/coordinates through redirects.
	for request in [geocode_request, weather_request]:
		request.max_redirects = 0
		request.body_size_limit = 1048576
	set_process(true)


func configure(spec: Dictionary, stored: Dictionary = {}) -> void:
	_drop_in_flight()
	location_name = str(
		stored.get("location_name", spec.get("location_name", ""))
	).strip_edges()
	location_query = str(
		stored.get("location_query", location_name)
	).strip_edges()

	if "·" in location_query:
		location_query = str(location_query.split("·")[0]).strip_edges()

	if location_name.is_empty():
		location_name = location_query

	latitude = stored.get("latitude", spec.get("latitude"))
	longitude = stored.get("longitude", spec.get("longitude"))
	enabled = bool(stored.get("enabled", spec.get("enabled", false)))

	check_interval_sec = maxf(
		300.0,
		float(spec.get("check_interval_minutes", 600.0)) * 60.0
	)
	rain_threshold = int(spec.get("rain_probability_threshold", 50))
	hot_threshold_c = float(spec.get("hot_threshold_c", 35.0))
	cold_threshold_c = float(spec.get("cold_threshold_c", 5.0))
	# Check once on the first process frame after startup, then wait for
	# the configured interval (10 hours in the default feature config).
	check_countdown_sec = 0.0


## Called only after the entire settings document has committed.
func apply_settings(stored: Dictionary) -> void:
	var query := str(stored.get("location_query", location_query))
	var next_enabled := bool(stored.get("enabled", enabled))
	if query != location_query or next_enabled != enabled:
		_drop_in_flight()
		check_countdown_sec = 2.0
	if query != location_query:
		last_reminder_signature = ""
	location_query = query
	location_name = str(stored.get("location_name", query))
	latitude = stored.get("latitude", latitude)
	longitude = stored.get("longitude", longitude)
	enabled = next_enabled


func _drop_in_flight() -> void:
	request_pending = false
	manual_check_pending = false
	intent_token += 1
	geocode_token = -1
	weather_token = -1
	if is_instance_valid(geocode_request):
		if _geocode_callback.is_valid() and geocode_request.request_completed.is_connected(_geocode_callback):
			geocode_request.request_completed.disconnect(_geocode_callback)
		geocode_request.cancel_request()
	if is_instance_valid(weather_request):
		if _weather_callback.is_valid() and weather_request.request_completed.is_connected(_weather_callback):
			weather_request.request_completed.disconnect(_weather_callback)
		weather_request.cancel_request()


func export_settings() -> Dictionary:
	return {
		"location_query": location_query,
		"location_name": location_name,
		"latitude": latitude,
		"longitude": longitude,
		"enabled": enabled
	}


func _process(delta: float) -> void:
	if not enabled or location_query.is_empty():
		return

	check_countdown_sec -= delta
	if check_countdown_sec <= 0.0:
		check_countdown_sec = check_interval_sec
		refresh()


func is_busy() -> bool:
	return request_pending or geocode_request.get_http_client_status() != HTTPClient.STATUS_DISCONNECTED or weather_request.get_http_client_status() != HTTPClient.STATUS_DISCONNECTED


func refresh_now() -> bool:
	return _begin_refresh(true)


func refresh() -> bool:
	return _begin_refresh(false)


func _begin_refresh(manual: bool) -> bool:
	if is_busy():
		return false
	if location_query.is_empty():
		request_failed.emit("请先设置天气城市。")
		return false
	# Every query owns a generation, including retries for the same city.
	intent_token += 1
	request_pending = true
	manual_check_pending = manual
	if manual:
		check_countdown_sec = check_interval_sec
	if latitude == null or longitude == null:
		_request_geocode()
	else:
		_request_weather(intent_token)
	return request_pending


func _fail(message: String) -> void:
	request_pending = false
	manual_check_pending = false
	geocode_token = -1
	weather_token = -1
	request_failed.emit(message)


func _request_geocode() -> void:
	if (
		geocode_request.get_http_client_status()
		!= HTTPClient.STATUS_DISCONNECTED
	):
		return

	geocode_candidates = _build_geocode_candidates(location_query)
	geocode_candidate_index = 0
	_request_current_geocode_candidate(intent_token)


func _build_geocode_candidates(query: String) -> PackedStringArray:
	var result := PackedStringArray()
	var clean := query.strip_edges()
	if "·" in clean:
		clean = str(clean.split("·")[0]).strip_edges()

	if clean.is_empty():
		return result

	result.append(clean)

	for suffix in ["市", "省", "区", "县", "州"]:
		if clean.ends_with(suffix) and clean.length() > 1:
			var shorter := clean.left(clean.length() - 1).strip_edges()
			if not shorter.is_empty() and not result.has(shorter):
				result.append(shorter)

	return result


func _request_current_geocode_candidate(token: int) -> void:
	if token != intent_token or not request_pending:
		return
	if geocode_candidates.is_empty():
		_fail("没有可用的城市搜索词。")
		return
	if geocode_candidate_index >= geocode_candidates.size():
		_fail("没有找到“%s”。" % location_query)
		return

	var query := geocode_candidates[geocode_candidate_index]
	var url := (
		"https://geocoding-api.open-meteo.com/v1/search"
		+ "?name=" + query.uri_encode()
		+ "&count=1&language=zh&format=json"
	)

	geocode_token = token
	_geocode_callback = _on_geocode_completed.bind(token)
	geocode_request.request_completed.connect(_geocode_callback, CONNECT_ONE_SHOT)
	var error := geocode_request.request(url)
	if error != OK:
		geocode_token = -1
		geocode_request.request_completed.disconnect(_geocode_callback)
		_fail("天气城市查询启动失败。")


func _on_geocode_completed(
	result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray,
	token: int
) -> void:
	if token != intent_token or token != geocode_token:
		return
	geocode_token = -1
	if result != HTTPRequest.RESULT_SUCCESS or response_code != 200:
		_fail("城市查询失败，请稍后重试。")
		return

	var parser := JSON.new()
	if parser.parse(body.get_string_from_utf8()) != OK or not parser.data is Dictionary:
		_fail("天气城市数据格式异常。")
		return
	var parsed: Dictionary = parser.data

	var results := (parsed as Dictionary).get("results", []) as Array
	if results.is_empty():
		geocode_candidate_index += 1
		if geocode_candidate_index < geocode_candidates.size():
			call_deferred("_request_current_geocode_candidate", token)
		else:
			_fail("没有找到“%s”。" % location_query)
		return

	var first := results[0] as Dictionary
	latitude = first.get("latitude")
	longitude = first.get("longitude")

	var resolved_name := str(first.get("name", location_name))
	var admin1 := str(first.get("admin1", ""))
	var country := str(first.get("country", ""))

	var parts := PackedStringArray([resolved_name])
	if not admin1.is_empty() and admin1 != resolved_name:
		parts.append(admin1)
	if not country.is_empty():
		parts.append(country)

	location_name = " · ".join(parts)
	_request_weather(token)


func _request_weather(token: int) -> void:
	if token != intent_token:
		return
	if (
		weather_request.get_http_client_status()
		!= HTTPClient.STATUS_DISCONNECTED
	):
		return

	var url := (
		"https://api.open-meteo.com/v1/forecast"
		+ "?latitude=" + str(latitude)
		+ "&longitude=" + str(longitude)
		+ "&current=temperature_2m,apparent_temperature,"
		+ "weather_code,wind_speed_10m"
		+ "&hourly=temperature_2m,precipitation_probability,weather_code"
		+ "&daily=temperature_2m_max,temperature_2m_min,"
		+ "precipitation_probability_max,weather_code"
		+ "&forecast_days=2&timezone=auto"
	)

	weather_token = token
	_weather_callback = _on_weather_completed.bind(token)
	weather_request.request_completed.connect(_weather_callback, CONNECT_ONE_SHOT)
	var error := weather_request.request(url)
	if error != OK:
		weather_token = -1
		weather_request.request_completed.disconnect(_weather_callback)
		_fail("天气请求启动失败。")


func _on_weather_completed(
	result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray,
	token: int
) -> void:
	if token != intent_token or token != weather_token:
		return
	weather_token = -1
	if result != HTTPRequest.RESULT_SUCCESS or response_code != 200:
		_fail("天气获取失败（HTTP %d）。" % response_code)
		return

	var parser := JSON.new()
	if parser.parse(body.get_string_from_utf8()) != OK or not parser.data is Dictionary:
		_fail("天气数据格式异常。")
		return
	var parsed: Dictionary = parser.data

	var summary := _parse_weather(parsed as Dictionary)
	if summary.is_empty():
		_fail("天气数据不完整。")
		return

	var manual := manual_check_pending
	request_pending = false
	manual_check_pending = false
	summary["manual"] = manual
	weather_updated.emit(summary)
	if token == intent_token and enabled and not manual:
		_emit_weather_reminder_if_needed(summary)


func _parse_weather(data: Dictionary) -> Dictionary:
	var current := data.get("current", {}) as Dictionary
	if current.is_empty():
		return {}

	var hourly := data.get("hourly", {}) as Dictionary
	var daily := data.get("daily", {}) as Dictionary

	var max_rain_6h := _next_hours_max(
		hourly.get("time", []) as Array,
		hourly.get("precipitation_probability", []) as Array,
		str(current.get("time", "")),
		6
	)

	var temp := float(current.get("temperature_2m", 0.0))
	var feels := float(current.get("apparent_temperature", temp))
	var current_code := int(current.get("weather_code", -1))

	var today_max := _first_float(
		daily.get("temperature_2m_max", []) as Array,
		temp
	)
	var today_min := _first_float(
		daily.get("temperature_2m_min", []) as Array,
		temp
	)
	var today_rain := _first_int(
		daily.get("precipitation_probability_max", []) as Array,
		max_rain_6h
	)
	var today_code := _first_int(
		daily.get("weather_code", []) as Array,
		current_code
	)

	return {
		"location": location_name,
		"temperature_c": temp,
		"feels_like_c": feels,
		"condition": _weather_code_text(current_code),
		"wind_kph": float(current.get("wind_speed_10m", 0.0)),
		"rain_probability_next_6h": max_rain_6h,
		"today_min_c": today_min,
		"today_max_c": today_max,
		"today_rain_probability_max": today_rain,
		"today_condition": _weather_code_text(today_code),
		"today_weather_code": today_code
	}


func _first_float(values: Array, fallback: float) -> float:
	if values.is_empty():
		return fallback
	return float(values[0])


func _first_int(values: Array, fallback: int) -> int:
	if values.is_empty():
		return fallback
	return int(values[0])


func _next_hours_max(
	times: Array,
	values: Array,
	current_time: String,
	hours: int
) -> int:
	var result := 0
	var count := 0

	for i in range(mini(times.size(), values.size())):
		if str(times[i]) < current_time:
			continue

		result = maxi(result, int(values[i]))
		count += 1

		if count >= hours:
			break

	return result


func _emit_weather_reminder_if_needed(summary: Dictionary) -> void:
	var temp := float(summary.get("temperature_c", 0.0))
	var today_max := float(summary.get("today_max_c", temp))
	var today_min := float(summary.get("today_min_c", temp))
	var rain_6h := int(summary.get("rain_probability_next_6h", 0))
	var rain_today := int(
		summary.get("today_rain_probability_max", rain_6h)
	)
	var weather_code := int(summary.get("today_weather_code", -1))
	var city := _short_location(
		str(summary.get("location", location_name))
	)

	var message := ""
	var signature := ""

	if weather_code in [95, 96, 99]:
		message = "今天%s可能会有雷暴，天气有点闹腾，出门多留意一下呀～" % city
		signature = "storm|%s|%d" % [city, weather_code]
	elif rain_6h >= rain_threshold:
		message = (
			"%s接下来几小时下雨的机会不小，大概 %d%%，出门顺手带把伞吧～"
			% [city, rain_6h]
		)
		signature = "rain6h|%s|%d" % [city, int(rain_6h / 10)]
	elif rain_today >= rain_threshold + 20:
		message = (
			"今天%s下雨的可能挺高，最高大概 %d%%，有出门计划的话带伞更稳妥。"
			% [city, rain_today]
		)
		signature = "raintoday|%s|%d" % [
			city,
			int(rain_today / 10)
		]
	elif today_max >= hot_threshold_c:
		message = (
			"今天%s最高差不多 %.0f℃，会挺热的，记得防晒，也多喝点水～"
			% [city, today_max]
		)
		signature = "hot|%s|%d" % [city, roundi(today_max)]
	elif today_min <= cold_threshold_c:
		message = (
			"今天%s最低只有 %.0f℃ 左右，早晚会冷，出门多带一件吧。"
			% [city, today_min]
		)
		signature = "cold|%s|%d" % [city, roundi(today_min)]

	if message.is_empty():
		return

	var now_unix := int(Time.get_unix_time_from_system())
	if (
		signature == last_reminder_signature
		and now_unix - last_reminder_unix < 10800
	):
		return

	last_reminder_signature = signature
	last_reminder_unix = now_unix
	reminder_due.emit(message)


func _short_location(full_name: String) -> String:
	var parts := full_name.split("·")
	if parts.is_empty():
		return full_name.strip_edges()
	return str(parts[0]).strip_edges()


func _weather_code_text(code: int) -> String:
	if code == 0:
		return "晴"
	if code in [1, 2]:
		return "少云"
	if code == 3:
		return "阴"
	if code in [45, 48]:
		return "有雾"
	if code in [51, 53, 55, 56, 57]:
		return "有毛毛雨"
	if code in [61, 63, 65, 66, 67, 80, 81, 82]:
		return "有雨"
	if code in [71, 73, 75, 77, 85, 86]:
		return "有雪"
	if code in [95, 96, 99]:
		return "有雷暴"
	return "天气情况未知"
