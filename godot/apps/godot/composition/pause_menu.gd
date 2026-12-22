extends "res://apps/godot/presentation/campaign/modal_window.gd"
## Pause menu with settings: save, sound and music volume, gore, back to the title (openMenu in src/06_ui.js).
const Preferences = preload("res://apps/godot/composition/presentation_preferences.gd")
const FpsOverlay = preload("res://apps/godot/composition/fps_overlay.gd")
const SoundBank = preload("res://apps/godot/presentation/battle/audio/sound_bank.gd")

signal save_requested
signal load_requested
signal title_requested
signal settings_changed(effects: bool, music: bool, blood: bool)
var preferences: Preferences
var battle_mode := false

func open_menu(prefs: Preferences) -> void:
	preferences = prefs
	open_window()

func _input(event: InputEvent) -> void:
	if visible and event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		close_window()

func render() -> void:
	if preferences == null:
		return
	set_width(560)
	title_label.text = "Пауза"
	sub_label.text = "Настройки сохраняются сразу"
	set_tabs([], "")
	clear_body()
	sub_label.hide()
	_crest.hide()
	close_button.hide()
	_panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_scroll.custom_minimum_size.y = 450
	var audio := preferences.read()
	var blood := preferences.read_blood()
	_menu_button("Продолжить", close_window, true)
	if not battle_mode:
		_menu_button("Сохранить игру", func(): save_requested.emit())
		_menu_button("Загрузить игру", func(): load_requested.emit())
	_volume_row("EffectsVolume", "Звуки", "Бой и интерфейс", int(audio.effects_volume))
	_volume_row("MusicVolume", "Музыка", "На карте и в бою", int(audio.music_volume))
	_menu_button("Расчленёнка: %s" % ("включена" if blood else "выключена"), func(): _blood_setting(not blood))
	var fps := preferences.read_fps()
	_menu_button("Счётчик FPS: %s" % ("включён" if fps else "выключен"), func(): _fps_setting(not fps))
	_menu_button("В главное меню", func(): title_requested.emit(), false, true)
	heading("Управление")
	if battle_mode:
		note("WASD — движение, Shift — бег, ЛКМ — удар, ПКМ — блок, X — смена оружия. Колесо — масштаб.")
		note("Лук: зажми ЛКМ — натянуть тетиву, отпусти — выстрел в точку под курсором; чем сильнее натянут, тем дальше летит стрела. ПКМ — опустить лук.")
		note("1–4 — группа, Q — держать, E — за мной, R — в атаку, F — отойти. P — пауза, T — скорость, Esc — меню.")
	else:
		note("Клик по карте — идти, по городу — войти, по отряду или логову — догнать и напасть. Колесо — масштаб, перетаскивание — сдвиг карты.")
		note("Пробел — пауза, 1/2/3 — скорость, P — отряд, H — герой, J — журнал, F5 — быстрое сохранение, Esc — закрыть окно или открыть это меню.")

## A volume slider, 0–100 %, in a card like the menu buttons. The bus follows the slider at once; the file is written when
## the slider is let go (or on each key step), and the scenes hear about it only when the sound switches on or off.
func _volume_row(node_name: String, text: String, hint: String, value: int) -> void:
	var card := card_panel()
	card.name = node_name
	card.tooltip_text = hint
	body.add_child(card)
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 12)
	card.add_child(line)
	var label := Label.new()
	label.text = text
	label.custom_minimum_size.x = 110
	label.add_theme_font_override("font", GameSkin.BODY_BOLD)
	line.add_child(label)
	var slider := HSlider.new()
	slider.name = "Slider"
	slider.min_value = 0
	slider.max_value = 100
	slider.step = 5
	slider.value = value
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slider.tooltip_text = hint
	line.add_child(slider)
	var shown := Label.new()
	shown.name = "Value"
	shown.text = "%d %%" % value
	shown.custom_minimum_size.x = 64
	shown.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	line.add_child(shown)
	var dragging := [false]
	slider.drag_started.connect(func(): dragging[0] = true)
	slider.drag_ended.connect(func(_changed: bool):
		dragging[0] = false
		_set_volume(node_name, int(slider.value), true))
	slider.value_changed.connect(func(v: float):
		shown.text = "%d %%" % int(v)
		_set_volume(node_name, int(v), not dragging[0]))

func _set_volume(node_name: String, value: int, store: bool) -> void:
	var was := preferences.read()
	var effects: int = value if node_name == "EffectsVolume" else int(was.effects_volume)
	var music: int = value if node_name == "MusicVolume" else int(was.music_volume)
	SoundBank.set_volumes(effects, music)
	if not store:
		return
	preferences.save_volumes(effects, music)
	if (effects > 0) != bool(was.effects) or (music > 0) != bool(was.music):
		settings_changed.emit(effects > 0, music > 0, preferences.read_blood())

func _blood_setting(blood: bool) -> void:
	preferences.save_blood(blood)
	var audio := preferences.read()
	settings_changed.emit(audio.effects, audio.music, blood)

func _fps_setting(on: bool) -> void:
	preferences.save_fps(on)
	FpsOverlay.set_enabled(on)

func _menu_button(text: String, action: Callable, primary := false, danger := false) -> void:
	var button := Button.new()
	button.text = text
	if primary: GameSkin.primary(button)
	if danger: button.add_theme_stylebox_override("normal", GameSkin.box("danger", 12))
	button.pressed.connect(func(): action.call(); render())
	body.add_child(button)
