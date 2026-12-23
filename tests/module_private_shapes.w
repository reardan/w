# Imported by tests/module_private_test.w: a 'module private' file. Only
# the declarations marked 'export' are visible to its importers; the
# rest live in the file's own namespace, 'tests.module_private_shapes'
# (docs/projects/namespaces.md, "Module privacy").
import lib.lib
module private

int scale = 2

const int LIMIT = 9

type width = int

struct cell:
	int v

enum mood:
	calm
	loud

# The same name as a helper in tests/module_private_other.w and as a
# global in the test: three different symbols
int helper(int x):
	return x * scale

export struct rect:
	int w
	int h

# An exported method of an exported struct
export int rect_area(rect* r):
	return helper(r.w) * r.h

# A private method: only this file can call r.hidden()
int rect_hidden(rect* r):
	return r.w

export int shapes_total(int n):
	cell c
	c.v = helper(n)
	rect r
	r.w = n
	r.h = 1
	width w = r.hidden()
	return c.v + w

export enum shade:
	light
	dark

export int shapes_mood():
	mood m = loud
	return m + LIMIT

export const int shapes_limit = 9

export type shapes_id = int

export int shapes_counter = 0

export void shapes_bump():
	shapes_counter = shapes_counter + scale

# An exported generic: its body is compiled where it is instantiated, so
# it names exported and global declarations only
export T shapes_pick[T](T a, T b):
	if (shapes_limit > 0): return a
	return b

export union shapes_word:
	int i
	char c
