# Imported by tests/namespace_private_test.w: a namespace with private
# members declared in another module, which the importer reopens.
namespace vault:
	private int stored = 40

	private int unlock(int key):
		return stored + key

	int open(int key):
		return unlock(key)
