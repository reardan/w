# The type argument is the receiver's own type: a pointer to a struct
# is not the struct, and the message shows the receiver it would need.
# expect_fail
# expect_stderr: type 'node*' does not satisfy 'shape': no method call on 'node*' for 'int area(node** self)'
interface shape[T]:
	int area(T* self)


int area_of[T: shape](T* value):
	return 1


struct node:
	int size


int node_area(node* self):
	return self.size


int main():
	node n
	node* p = &n
	return area_of[node*](&p)
# wbuild: fixture_group=interface_error_test
