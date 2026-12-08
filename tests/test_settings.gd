extends RefCounted
## Settings: declared defaults in code, one sparse file for what differs.

const Settings := preload("res://addons/stoichon/settings/settings.gd")
const Xdg := preload("res://addons/stoichon/settings/xdg.gd")

const Fixture := preload("res://tests/settings_fixture.gd")

var _fixture := Fixture.new()


func run(h, root: Node) -> void:
	print("  settings")
	Fixture.clean()
	_test_declared_keys_round_trip(h)
	_test_sparse_and_self_cleaning(h)
	_test_validation(h)
	_test_unreadable_values_fall_back(h)
	_test_a_second_bad_file_keeps_the_first(h)
	_test_coercion(h)
	_test_unknown_keys_survive(h)
	_test_legacy_directory_is_adopted(h)
	_test_xdg_fallbacks(h)
	Fixture.clean()
	_fixture.release()


func _test_declared_keys_round_trip(h) -> void:
	# A declared key that cannot be set and read back is the bug class that made settings
	# silently never persist in the vegastrike config work. Every key is checked, not a sample.
	var settings := _fixture.open()
	var failures: Array[String] = []
	for key in Settings.declared_keys():
		if int(Settings.scope_of(key)) != Settings.Scope.PLAYER:
			continue
		var changed_value: Variant = _something_else(key)
		if not settings.set_value(key, changed_value):
			failures.append("%s: rejected" % key)
			continue
		if settings.get_value(key) != changed_value:
			failures.append("%s: read back as %s" % [key, settings.get_value(key)])
	h.check(failures.is_empty(), "every player-settable key round-trips%s" % Fixture.detail(failures))
	settings.save(true)

	# And again from a fresh instance, so it is the file doing the work.
	var reloaded := _fixture.open()
	var persisted: Array[String] = []
	for key in Settings.declared_keys():
		if int(Settings.scope_of(key)) != Settings.Scope.PLAYER:
			continue
		if reloaded.get_value(key) != _something_else(key):
			persisted.append(key)
	h.check(persisted.is_empty(), "and survives a reload%s" % Fixture.detail(persisted))


func _test_sparse_and_self_cleaning(h) -> void:
	Fixture.clean()
	var settings := _fixture.open()
	settings.set_value("camera.fov", 90.0)
	settings.save(true)

	var text := FileAccess.get_file_as_string(Fixture.TEST_PATH)
	h.check(text.contains("fov=90.0"), "a changed value is written")
	h.check(not text.contains("pool_size"), "and values left at their default are not")
	h.check(text.contains("[camera]"), "under the section its key names")

	settings.set_value("camera.fov", Settings.default_of("camera.fov"))
	settings.save(true)
	text = FileAccess.get_file_as_string(Fixture.TEST_PATH)
	h.check(not text.contains("fov"), "returning a value to its default removes it again")


func _test_validation(h) -> void:
	var settings := _fixture.open()
	h.check(not settings.set_value("camera.fov", 10000.0), "a value out of range is refused")
	h.check(
		settings.get_value("camera.fov") == Settings.default_of("camera.fov"),
		"and the value that stood is unchanged"
	)
	h.check(not settings.set_value("nobody.declared_this", 1.0), "an undeclared key is refused")



func _test_coercion(h) -> void:
	# INI hands back an int for a float that happens to be whole.
	var settings := _fixture.open()
	settings.set_value("camera.fov", 75)
	h.check(settings.get_value("camera.fov") == 75.0, "an int given for a float reads back as a float")


func _test_unknown_keys_survive(h) -> void:
	Fixture.clean()
	var settings := _fixture.open()
	settings.set_value("camera.fov", 90.0)
	settings.save(true)

	# Something newer wrote a key this build does not know about.
	var text := FileAccess.get_file_as_string(Fixture.TEST_PATH)
	text = text.replace("[camera]", "[camera]\nfuture_setting=42")
	var file := FileAccess.open(Fixture.TEST_PATH, FileAccess.WRITE)
	file.store_string(text)
	file.close()

	var reloaded := _fixture.open()
	reloaded.set_value("markers.moon_count", 20)
	reloaded.save(true)
	h.check(
		FileAccess.get_file_as_string(Fixture.TEST_PATH).contains("future_setting=42"),
		"a key this build does not know about is preserved, not dropped"
	)



## **A directory from before the rename is adopted, once, and never deleted.** The world is the player's;
## the game learning a new name is not a reason to lose one.
func _test_legacy_directory_is_adopted(h) -> void:
	var saved_config := OS.get_environment("XDG_CONFIG_HOME")
	var saved_data := OS.get_environment("XDG_DATA_HOME")
	var root := "/tmp/stoichon-adopt-test"
	var configs: String = root.path_join("config")
	var data: String = root.path_join("data")
	_remove_tree(root)
	DirAccess.make_dir_recursive_absolute(configs.path_join(Xdg.LEGACY_APP_DIR))
	DirAccess.make_dir_recursive_absolute(
		data.path_join(Xdg.LEGACY_APP_DIR).path_join("worlds").path_join("sol")
	)
	var file := FileAccess.open(
		configs.path_join(Xdg.LEGACY_APP_DIR).path_join("settings.cfg"), FileAccess.WRITE
	)
	file.store_string("[camera]\nfov=90.0\n")
	file.close()

	OS.set_environment("XDG_CONFIG_HOME", configs)
	OS.set_environment("XDG_DATA_HOME", data)
	Xdg.adopt_legacy(true)

	h.check(
		not DirAccess.dir_exists_absolute(configs.path_join(Xdg.LEGACY_APP_DIR)),
		"a pre-rename settings directory is moved to the new name"
	)
	h.check(
		FileAccess.get_file_as_string(
			configs.path_join(Xdg.APP_DIR).path_join("settings.cfg")
		).contains("fov=90.0"),
		"and the settings in it arrive intact"
	)
	h.check(
		DirAccess.dir_exists_absolute(
			data.path_join(Xdg.APP_DIR).path_join("worlds").path_join("sol")
		),
		"the worlds move with them"
	)
	h.check(
		Xdg.config_dir() == configs.path_join(Xdg.APP_DIR),
		"and the store now asks for the new directory"
	)

	# A second run must not fight a directory that is already there: an old one left beside a new one is
	# not merged, because the new one is what the player has been using since the rename.
	DirAccess.make_dir_recursive_absolute(configs.path_join(Xdg.LEGACY_APP_DIR))
	Xdg.adopt_legacy(true)
	h.check(
		DirAccess.dir_exists_absolute(configs.path_join(Xdg.APP_DIR))
			and DirAccess.dir_exists_absolute(configs.path_join(Xdg.LEGACY_APP_DIR)),
		"an old directory beside a new one is left alone, not merged"
	)

	_remove_tree(root)
	OS.set_environment("XDG_CONFIG_HOME", saved_config)
	OS.set_environment("XDG_DATA_HOME", saved_data)


func _remove_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for name in dir.get_directories():
		_remove_tree(path.path_join(name))
	for name in dir.get_files():
		DirAccess.remove_absolute(path.path_join(name))
	DirAccess.remove_absolute(path)


func _test_xdg_fallbacks(h) -> void:
	# The specification: unset, empty, or not absolute means the fallback.
	var saved := OS.get_environment("XDG_CONFIG_HOME")
	var home := OS.get_environment("HOME")

	OS.set_environment("XDG_CONFIG_HOME", "")
	h.check(
		Xdg.config_home() == home.path_join(".config"), "unset falls back to ~/.config"
	)

	OS.set_environment("XDG_CONFIG_HOME", "relative/path")
	h.check(Xdg.config_home() == home.path_join(".config"), "a relative value is ignored, not used")

	OS.set_environment("XDG_CONFIG_HOME", "/tmp/stoichon-xdg-test")
	h.check(Xdg.config_home() == "/tmp/stoichon-xdg-test", "an absolute value is used")
	h.check(
		Xdg.settings_path() == "/tmp/stoichon-xdg-test/stoichon/settings.cfg",
		"and the settings path is built from it"
	)

	OS.set_environment("XDG_CONFIG_HOME", saved)


## **A bad file is set aside, not replaced.** `rename_absolute` is a POSIX rename, so a plain `.broken` target is
## overwritten and two bad files in a row used to leave one. The naming is checked directly rather than through a
## corrupt file: the engine prints an `ERROR:` for a parse failure and `tests/run.sh` refuses any `ERROR:` in the
## log, so a file-level version of this check would fail the run for doing exactly what it asserts.
func _test_a_second_bad_file_keeps_the_first(h) -> void:
	Fixture.clean()
	var path := Fixture.TEST_PATH
	h.check(Settings.aside_path(path) == path + ".broken",
		"an unreadable file with no earlier copy is set aside beside it")
	for serial in [0, 1, 2]:
		var taken := path + ".broken" if serial == 0 else "%s.broken.%d" % [path, serial]
		var file := FileAccess.open(taken, FileAccess.WRITE)
		file.store_string("[camera]\nfov=%d\n" % serial)
		file.close()
		var got := Settings.aside_path(path)
		h.check(got == "%s.broken.%d" % [path, serial + 1],
			"and '%s' taken moves the next one to %d (got '%s')"
				% [taken.get_file(), serial + 1, got.get_file()])
	h.check(FileAccess.get_file_as_string(path + ".broken").contains("fov=0"),
		"so the first bad file still holds what it held")
	Fixture.clean()


## The file is the player's to edit, so reading must be as careful as writing.
func _test_unreadable_values_fall_back(h) -> void:
	Fixture.clean()
	var settings := _fixture.open()
	settings.set_value("camera.fov", 90.0)
	settings.save(true)

	var file := FileAccess.open(Fixture.TEST_PATH, FileAccess.WRITE)
	file.store_string("[camera]\nfov=\"not a number\"\nrange_space=42\nrange_surface=Vector2(0, 0)\n")
	file.close()

	var reloaded := _fixture.open()
	h.check(
		reloaded.get_value("camera.fov") == Settings.default_of("camera.fov"),
		"a value of the wrong type falls back to the default"
	)
	h.check(
		reloaded.get_value("camera.range_space") == Settings.default_of("camera.range_space"),
		"a wrong type on a Vector2 key does too"
	)
	h.check(
		reloaded.get_value("camera.range_surface") == Settings.default_of("camera.range_surface"),
		"and a Vector2 below its bounds does too, rather than giving a black screen"
	)


## A value of the same type that differs from the default **and is inside whatever range the
## registry declares** — otherwise the round-trip test trips the validation it is next to.
func _something_else(key: String) -> Variant:
	var default: Variant = Settings.default_of(key)
	var row: Dictionary = Settings.REGISTRY.get(key, {})
	match typeof(default):
		TYPE_FLOAT:
			var wanted := float(default) + 1.0
			if row.has("max"):
				wanted = minf(wanted, float(row["max"]))
			return wanted
		TYPE_INT:
			var wanted_int := int(default) + 1
			if row.has("max"):
				wanted_int = mini(wanted_int, int(row["max"]))
			return wanted_int
		TYPE_VECTOR2:
			return default + Vector2(1.0, 1.0)
		TYPE_VECTOR2I:
			return default + Vector2i(1, 1)
		TYPE_COLOR:
			# Any other colour: the store only checks the type.
			return Color(0.1, 0.2, 0.3, 1.0)
		TYPE_STRING:
			# A row that offers choices can only be given one of them, or it would not be acceptable.
			var listed: Variant = row.get("choices", null)
			if listed is Array:
				for choice in listed:
					if String(choice) != String(default):
						return String(choice)
			# A different valid binding, so the round-trip test does not accidentally stage the
			# default and trip over the self-cleaning.
			return "Alt+U" if String(default) == "Alt+V" else "Alt+V"
	return default
