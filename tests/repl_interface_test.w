# wbuild: step="bin/wv2 repl.w -o bin/repl_interface"
# A REPL session with interface declarations
# (docs/projects/bounded_generics.md): an interface entry persists like
# a generic definition, so declaring it again is an error that names
# the first entry; an entry whose body is rejected leaves nothing
# behind, so the corrected entry declares the same name; and
# 'interface' stays an ordinary name for a variable. Blank lines close
# blocks.
# wbuild: step="bin/repl_interface" stdin="interface shape[T]:\n\tint area(T* self)\n\ninterface shape[T]:\n\tint area(T* self)\n\ninterface broken[T]:\n\tint size(T* self)\n\tint area(T self)\n\ninterface broken[T]:\n\tint area(T* self)\n\nint interface = 4\nprintln(interface + 1)\n:quit\n" expect_stdout="5" expect_stderr="interface 'shape' redefined" expect_stderr="previous declaration of interface 'shape' is here" expect_stderr="a method requirement takes 'T*' first: 'int area(T self)'" reject_stderr="interface 'broken' redefined"
# A bounded generic in a session: an unknown bound is reported at the
# end of the entry that wrote it and the entry is forgotten, so the
# corrected header declares the same generic; function and struct
# headers alike.
# wbuild: step="bin/repl_interface" stdin="interface ordered[T]:\n\tbool operator<(T a, T b)\n\nT largest[T: orderd](T a, T b):\n\tif (a < b): return b\n\treturn a\n\nT largest[T: ordered](T a, T b):\n\tif (a < b): return b\n\treturn a\n\nprintln(largest[int](3, 9))\nstruct box[T: nothing]:\n\tT value\n\nstruct box[T: ordered]:\n\tT value\n\nbox[int] b\nb.value = 6\nprintln(b.value)\n:quit\n" expect_stdout="9" expect_stdout="6" expect_stderr="unknown interface 'orderd'" expect_stderr="did you mean 'ordered'?" expect_stderr="unknown interface 'nothing'" reject_stderr="redefined"
import lib.lib

# The steps above are the test; the program body only has to exist so
# the target's compile step succeeds.
int main():
	return 0
