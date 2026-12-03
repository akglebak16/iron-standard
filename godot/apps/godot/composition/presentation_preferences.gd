extends RefCounted
## App-owned persistence shared by game scenes. Keep the existing path for audio settings.
const DEFAULT_PATH := "user://audio.cfg"
const SECTION := "audio"
const EFFECTS_KEY := "effects"
const MUSIC_KEY := "music"
const EFFECTS_VOLUME_KEY := "effects_volume"
const MUSIC_VOLUME_KEY := "music_volume"
const VISUAL_SECTION := "visual"
const BLOOD_KEY := "blood"
const FPS_KEY := "fps"

var _path: String

func _init(path: String = DEFAULT_PATH) -> void:
	_path = path

## `effects` / `music` say whether that sound plays at all, `effects_volume` / `music_volume` are the sliders, 0–100.
## A file from before the sliders has only the on/off flags: on is 100 %, off is 0 %.
func read() -> Dictionary:
	var config := ConfigFile.new()
	config.load(_path)
	var effects := _read_flag(config, SECTION, EFFECTS_KEY)
	var music := _read_flag(config, SECTION, MUSIC_KEY)
	var ev := _read_volume(config, EFFECTS_VOLUME_KEY, effects)
	var mv := _read_volume(config, MUSIC_VOLUME_KEY, music)
	return {"effects": effects and ev > 0, "music": music and mv > 0, "effects_volume": ev, "music_volume": mv}

func read_blood() -> bool:
	var config := ConfigFile.new()
	config.load(_path)
	return _read_flag(config, VISUAL_SECTION, BLOOD_KEY)

## On/off switches (the battle screen keys). Switching on a sound whose slider stands at 0 brings it back to 100 %.
func save(effects: bool, music: bool) -> Error:
	var config := ConfigFile.new()
	config.load(_path)
	var ev := _read_volume(config, EFFECTS_VOLUME_KEY, _read_flag(config, SECTION, EFFECTS_KEY))
	var mv := _read_volume(config, MUSIC_VOLUME_KEY, _read_flag(config, SECTION, MUSIC_KEY))
	config.set_value(SECTION, EFFECTS_KEY, effects)
	config.set_value(SECTION, MUSIC_KEY, music)
	config.set_value(SECTION, EFFECTS_VOLUME_KEY, 100 if effects and ev <= 0 else ev)
	config.set_value(SECTION, MUSIC_VOLUME_KEY, 100 if music and mv <= 0 else mv)
	return config.save(_path)

## Slider volumes, 0–100; a sound is on while its slider is above 0.
func save_volumes(effects: int, music: int) -> Error:
	var config := ConfigFile.new()
	config.load(_path)
	config.set_value(SECTION, EFFECTS_VOLUME_KEY, clampi(effects, 0, 100))
	config.set_value(SECTION, MUSIC_VOLUME_KEY, clampi(music, 0, 100))
	config.set_value(SECTION, EFFECTS_KEY, effects > 0)
	config.set_value(SECTION, MUSIC_KEY, music > 0)
	return config.save(_path)

func save_blood(enabled: bool) -> Error:
	var config := ConfigFile.new()
	config.load(_path)
	config.set_value(VISUAL_SECTION, BLOOD_KEY, enabled)
	return config.save(_path)

## The FPS counter is off unless the player switched it on.
func read_fps() -> bool:
	var config := ConfigFile.new()
	config.load(_path)
	return config.get_value(VISUAL_SECTION, FPS_KEY, false) == true

func save_fps(enabled: bool) -> Error:
	var config := ConfigFile.new()
	config.load(_path)
	config.set_value(VISUAL_SECTION, FPS_KEY, enabled)
	return config.save(_path)

static func _read_flag(config: ConfigFile, section: String, key: String) -> bool:
	var value: Variant = config.get_value(section, key, true)
	return value if value is bool else true

static func _read_volume(config: ConfigFile, key: String, on: bool) -> int:
	var value: Variant = config.get_value(SECTION, key, -1) if config.has_section_key(SECTION, key) else null
	if (value is int or value is float) and value >= 0:
		return clampi(int(value), 0, 100)
	return 100 if on else 0
