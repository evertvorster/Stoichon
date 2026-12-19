extends RefCounted
## The nearby-star map catalogue, loaded from `addons/stoichon/sky/hyg_v44.map`.
##
## **A companion to `hyg_v44.stars`, not a replacement for it.** The sky asset is a bucketed direction,
## magnitude and B-V table for the shader; the map needs the two things that table deliberately does not
## carry — **distance and a name**. One HYG reduction writes both, so they cannot disagree about the
## same star.
##
## ## Format
##
## ```
## magic      8 bytes   "SPSSMAP1"
## version    uint32    1
## count      uint32    number of stars
## name_bytes uint32    length of the string blob after the records
## records    count x 20 bytes, little-endian:
##     int16  x, y, z      unit direction (J2000 equatorial, scaled by 32767)
##     float32 distance_ly
##     int16  mag_milli    V magnitude x 1000
##     int16  ci_milli     B-V colour index x 1000
##     uint32 name_offset  byte offset into the string blob
##     uint16 name_length  bytes of UTF-8
## names      name_bytes bytes of concatenated UTF-8 names
## ```
##
## A malformed file is refused rather than half-loaded: the map shows no catalogue and says so instead
## of drawing stars at invented places.

const MAGIC := "SPSSMAP1"
const VERSION := 1
const HEADER_BYTES := 20
const RECORD_BYTES := 20

var stars: Array[Dictionary] = []


func load_file(path: String) -> bool:
	stars.clear()
	if not FileAccess.file_exists(path):
		return false
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return false
	var blob := file.get_buffer(file.get_length())
	file.close()
	return load_bytes(blob)


func load_bytes(blob: PackedByteArray) -> bool:
	stars.clear()
	if blob.size() < HEADER_BYTES or blob.slice(0, 8).get_string_from_ascii() != MAGIC:
		return false
	var version := blob.decode_u32(8)
	if version != VERSION:
		push_warning("StoichonStarMapCatalogue: unsupported version %d" % version)
		return false
	var count := blob.decode_u32(12)
	var name_bytes := blob.decode_u32(16)
	var expected := HEADER_BYTES + count * RECORD_BYTES + name_bytes
	if blob.size() != expected:
		push_warning("StoichonStarMapCatalogue: %d bytes, header implies %d" % [blob.size(), expected])
		return false

	var names_base := HEADER_BYTES + count * RECORD_BYTES
	var loaded: Array[Dictionary] = []
	for index in count:
		var at := HEADER_BYTES + index * RECORD_BYTES
		var direction := Vector3(
			float(blob.decode_s16(at)) / 32767.0,
			float(blob.decode_s16(at + 2)) / 32767.0,
			float(blob.decode_s16(at + 4)) / 32767.0
		)
		if direction.length_squared() < 1.0e-12:
			return false
		var distance_ly := blob.decode_float(at + 6)
		if not is_finite(distance_ly) or distance_ly <= 0.0:
			return false
		var name_offset := blob.decode_u32(at + 14)
		var name_length := blob.decode_u16(at + 18)
		if name_offset + name_length > name_bytes:
			return false
		var star_name := blob.slice(
			names_base + int(name_offset), names_base + int(name_offset) + int(name_length)
		).get_string_from_utf8()
		loaded.append({
			"id": index,
			"name": star_name,
			"direction": direction.normalized(),
			"distance_ly": distance_ly,
			"magnitude": float(blob.decode_s16(at + 10)) / 1000.0,
			"colour_index": float(blob.decode_s16(at + 12)) / 1000.0,
		})
	stars = loaded
	return true
