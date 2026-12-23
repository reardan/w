/*
Field reflection prototype (docs/projects/field_reflection.md): the two
structs the prototype derives functions for, and the hand-written
functions the derived ones are compared with.

bin/wreflect (tools/wreflect.w) expands tests/field_reflection/derive.w.txt
against the layout of this file ('bin/wv2 symbols --json --layout') into
bin/field_reflection_expanded.w, which imports this module and checks
that every derived function agrees with its hand-written twin here.
*/
import lib.lib
import structures.string
import structures.json


struct fr_point:
	int x
	int y


struct fr_segment:
	fr_point a
	fr_point b
	char* label
	int weight
	int[3] tags


# One step of the hash both versions use: the same on 4-byte and 8-byte
# words, with no signed overflow.
int fr_mix(int h, int v):
	return ((h << 5) ^ (h >> 2) ^ v) & 0x3fffffff


int fr_mix_cstr(int h, char* s):
	int i = 0
	while (s[i] != 0):
		h = fr_mix(h, s[i])
		i = i + 1
	return h


int fr_point_equals(fr_point* a, fr_point* b):
	if (a.x != b.x): return 0
	if (a.y != b.y): return 0
	return 1


int fr_segment_equals(fr_segment* a, fr_segment* b):
	if (fr_point_equals(&a.a, &b.a) == 0): return 0
	if (fr_point_equals(&a.b, &b.b) == 0): return 0
	if (strcmp(a.label, b.label) != 0): return 0
	if (a.weight != b.weight): return 0
	for i in range(3):
		if (a.tags[i] != b.tags[i]): return 0
	return 1


int fr_point_hash(fr_point* p, int h):
	h = fr_mix(h, p.x)
	h = fr_mix(h, p.y)
	return h


int fr_segment_hash(fr_segment* s, int h):
	h = fr_point_hash(&s.a, h)
	h = fr_point_hash(&s.b, h)
	h = fr_mix_cstr(h, s.label)
	h = fr_mix(h, s.weight)
	for i in range(3):
		h = fr_mix(h, s.tags[i])
	return h


int fr_int_compare(int a, int b):
	if (a < b): return -1
	if (a > b): return 1
	return 0


int fr_point_compare(fr_point* a, fr_point* b):
	int c = fr_int_compare(a.x, b.x)
	if (c != 0): return c
	return fr_int_compare(a.y, b.y)


int fr_segment_compare(fr_segment* a, fr_segment* b):
	int c = fr_point_compare(&a.a, &b.a)
	if (c != 0): return c
	c = fr_point_compare(&a.b, &b.b)
	if (c != 0): return c
	c = fr_int_compare(strcmp(a.label, b.label), 0)
	if (c != 0): return c
	c = fr_int_compare(a.weight, b.weight)
	if (c != 0): return c
	for i in range(3):
		c = fr_int_compare(a.tags[i], b.tags[i])
		if (c != 0): return c
	return 0


void fr_point_describe(string_builder* out, fr_point* p):
	string_append(out, c"{x: ")
	string_append_int(out, p.x)
	string_append(out, c", y: ")
	string_append_int(out, p.y)
	string_append(out, c"}")


void fr_segment_describe(string_builder* out, fr_segment* s):
	string_append(out, c"{a: ")
	fr_point_describe(out, &s.a)
	string_append(out, c", b: ")
	fr_point_describe(out, &s.b)
	string_append(out, c", label: \"")
	string_append(out, s.label)
	string_append(out, c"\", weight: ")
	string_append_int(out, s.weight)
	string_append(out, c", tags: [")
	for i in range(3):
		if (i > 0): string_append(out, c", ")
		string_append_int(out, s.tags[i])
	string_append(out, c"]}")


json_value* fr_point_to_json(fr_point* p):
	json_value* out = json_object()
	json_object_set(out, c"x", json_int(p.x))
	json_object_set(out, c"y", json_int(p.y))
	return out


json_value* fr_segment_to_json(fr_segment* s):
	json_value* out = json_object()
	json_object_set(out, c"a", fr_point_to_json(&s.a))
	json_object_set(out, c"b", fr_point_to_json(&s.b))
	json_object_set(out, c"label", json_string(s.label))
	json_object_set(out, c"weight", json_int(s.weight))
	json_value* tags = json_array()
	for i in range(3):
		json_array_push(tags, json_int(s.tags[i]))
	json_object_set(out, c"tags", tags)
	return out


# 1 when v decoded into out; 0 when a member is missing or has the wrong
# JSON type (the strictness of structures/json_codec.w's decoder).
int fr_point_from_json(json_value* v, fr_point* out):
	if ((v == 0) || (v.type != json_type_object())): return 0
	json_value* x = json_object_get(v, c"x")
	if ((x == 0) || (x.type != json_type_int())): return 0
	out.x = x.int_value
	json_value* y = json_object_get(v, c"y")
	if ((y == 0) || (y.type != json_type_int())): return 0
	out.y = y.int_value
	return 1


int fr_segment_from_json(json_value* v, fr_segment* out):
	if ((v == 0) || (v.type != json_type_object())): return 0
	if (fr_point_from_json(json_object_get(v, c"a"), &out.a) == 0): return 0
	if (fr_point_from_json(json_object_get(v, c"b"), &out.b) == 0): return 0
	json_value* label = json_object_get(v, c"label")
	if ((label == 0) || (label.type != json_type_string())): return 0
	out.label = strclone(label.string_value)
	json_value* weight = json_object_get(v, c"weight")
	if ((weight == 0) || (weight.type != json_type_int())): return 0
	out.weight = weight.int_value
	json_value* tags = json_object_get(v, c"tags")
	if ((tags == 0) || (tags.type != json_type_array())): return 0
	if (json_array_length(tags) != 3): return 0
	for i in range(3):
		json_value* item = json_array_get(tags, i)
		if (item.type != json_type_int()): return 0
		out.tags[i] = item.int_value
	return 1
