# wbuild: step="bin/wv2 repl.w -o bin/repl_interface"
# A REPL session with interface declarations
# (docs/projects/bounded_generics.md): an interface entry persists like
# a generic definition, so declaring it again is an error that names
# the first entry; an entry whose body is rejected leaves nothing
# behind, so the corrected entry declares the same name; and
# 'interface' stays an ordinary name for a variable. Blank lines close
# blocks.
# wbuild: step="bin/repl_interface" stdin="interface shape[T]:\n\tint area(T* self)\n\ninterface shape[T]:\n\tint area(T* self)\n\ninterface broken[T]:\n\tint size(T* self)\n\tint area(T self)\n\ninterface broken[T]:\n\tint area(T* self)\n\nint interface = 4\nprintln(interface + 1)\n:quit\n" expect_stdout="5" expect_stderr="interface 'shape' redefined" expect_stderr="previous declaration of interface 'shape' is here" expect_stderr="a method requirement takes 'T*' first: 'int area(T self)'" reject_stderr="interface 'broken' redefined"
import lib.lib

# The steps above are the test; the program body only has to exist so
# the target's compile step succeeds.
int main():
	return 0
