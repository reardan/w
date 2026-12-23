# Imported by tests/interface_test.w and tests/bounded_generic_test.w: a
# 'module private' file keeps an interface to itself unless it is
# exported, like any other declaration (docs/projects/namespaces.md).
import lib.lib
module private


export interface im_exported[T]:
	int weight(T* self)


interface im_kept[T]:
	bool operator==(T a, T b)


export int im_value():
	return 11
