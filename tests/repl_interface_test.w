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
# The instantiation check in a session: a type that does not satisfy a
# bound is an error of the entry that uses it, which is forgotten; once
# the method is defined the same call compiles and runs, and so does a
# bounded struct. (The REPL has no operator definitions, so the session
# uses a method requirement and built-in operators.)
# wbuild: step="bin/repl_interface" stdin="interface shape[T]:\n\tint area(T* self)\n\ninterface ordered[T]:\n\tbool operator<(T a, T b)\n\nint area_of[T: shape](T* value):\n\treturn value.area()\n\nstruct blob:\n\tint size\n\nstruct holder[T: shape]:\n\tT* item\n\nstruct heap[T: ordered]:\n\tT* items\n\nblob b\nb.size = 3\nprintln(area_of[blob](&b))\nholder[blob] early\nint blob_area(blob* self):\n\treturn self.size * 2\n\nprintln(area_of[blob](&b))\nholder[blob] late\nlate.item = &b\nprintln(late.item.size + 1)\nheap[char*] text\nheap[int] numbers\nprintln(7)\n:quit\n" expect_stdout="6" expect_stdout="4" expect_stdout="7" expect_stderr="type 'blob' does not satisfy 'shape': no function 'blob_area' for 'int area(blob* self)'" expect_stderr="required by 'T: shape' of generic 'area_of'" expect_stderr="required by 'T: shape' of generic struct 'holder'" expect_stderr="type 'char*' does not satisfy 'ordered': '<' on 'char*' compares addresses, not text" reject_stderr="struct method" reject_stderr="type 'int' does not satisfy"
import lib.lib

# The steps above are the test; the program body only has to exist so
# the target's compile step succeeds.
int main():
	return 0
