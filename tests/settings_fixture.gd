extends RefCounted
## Shared plumbing for the settings suites: one throwaway file, and the stores that own it.
##
## Two copies of this drifted the moment there were two settings suites — the same four helpers,
## one different temp path — so there is one.

const Settings := preload("res://addons/stoichon/settings/settings.gd")
const Store := preload("res://addons/stoichon/input/bindings_store.gd")

const TEST_PATH := "user://test-settings.cfg"
const BINDINGS_PATH := "user://test-bindings.cfg"

var _instances: Array[Node] = []


## A store on the throwaway file. Free it with [method release].
func open() -> Node:
	var settings := Settings.new()
	settings.open(TEST_PATH)
	_instances.append(settings)
	return settings


## A bindings store on the throwaway file, for the screen that edits both.
func bindings() -> StoichonBindingsStore:
	var store := Store.new()
	store.open(BINDINGS_PATH, TEST_PATH)
	return store


func release() -> void:
	for instance in _instances:
		instance.free()
	_instances.clear()


static func clean() -> void:
	# **The `.broken` copies too**: a corrupt settings file is set aside rather than deleted, so a run that tests
	# that behaviour would otherwise leave files that make the next run's existence checks pass by themselves.
	var paths: Array = [TEST_PATH, BINDINGS_PATH]
	for path in [TEST_PATH, BINDINGS_PATH]:
		paths.append(path + ".broken")
		# **The whole numbering range the store can produce**, not just the first: leaving `.broken.2` behind makes
		# the next run's first-available check start one number late, which is a failure that only appears twice.
		for serial in range(1, 10):
			paths.append("%s.broken.%d" % [path, serial])
	for path in paths:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


## The tail of a check's message: what went wrong, or nothing when nothing did.
static func detail(problems: Array[String]) -> String:
	return "" if problems.is_empty() else ": " + ", ".join(problems)
