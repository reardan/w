# 'unused-result' under --safe (docs/projects/unused_result.md): a
# dropped owner is the checker's error, and the lint rule does not
# report the same statement a second time. The plain result on the
# line before it is still the rule's.
import lib.lib


struct box:
	int v


@must_use("free the box")
own box* make_box(int v):
	own box* b = new box
	b.v = v
	return b


@must_use
int reserve(int port):
	return port + 1


int main():
	reserve(1)
	make_box(3)
	return 0
