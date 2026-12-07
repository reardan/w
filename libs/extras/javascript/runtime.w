/*
Embeddable, bounded AST interpreter for the documented JS subset (64-bit W).
Each instance owns its heap, global lexical environment, scripts and roots.
Collection is explicit and only allowed between evaluations/host calls; no
moving pointers. Returned values are borrowed until collection. The most recent
completion is rooted until the next evaluation. Host-retained values need roots.
See docs/projects/javascript.md for the semantic and resource contract.
*/
import libs.extras.javascript.parser
import libs.extras.javascript.lower
import libs.extras.javascript.printer
import lib.float64_format
import lib.fmath64


# kind: undefined=0, null=1, boolean=2, number=3, string=4,
# object=5, array=6, callable=7, environment=8, host-callable=9, bounded BigInt=10,
# symbol=11 (runtime_symbols.w).
struct js_value:
	void* owner
	int kind
	float64 number
	js_text* text
	list[js_value*] properties
	js_value* parent
	js_node* code
	int host
	int array_length
	int marked
	js_text* key
	js_value* value
	int immutable
	int initialized
	js_value* prototype
	js_value* getter
	js_value* setter
	int accessor
	int writable
	int enumerable
	int configurable
	void* host_context
	int host_get
	int host_set
	int host_receiver
	js_value* this_value
	int variable_scope
	int lexical_binding
	int silent_immutable
	int strict
	# Host-visible immutable error brand; independent of mutable JS properties.
	char* intrinsic_error_name
	int promise_state
	js_value* promise_result
	list[js_value*] reactions
	# Binary storage is owned only by ArrayBuffer; views trace binary_buffer.
	int binary_kind
	byte* binary_bytes
	int binary_length
	int binary_offset
	int binary_owned
	int binary_detached
	js_value* binary_buffer
	int binary_constructor
	int host_construct
	int text_codec
	int bigint_bits
	int bigint_unsigned
	# Owned compiled RegExp (regexp_runtime.w js_regexp_program), or 0.
	void* regexp
	# Classes (runtime_classes.w). home_object: a method's [[HomeObject]].
	# Function environments record their function_object and new_target;
	# this_scope marks an environment with a this binding (uninitialized in
	# a derived constructor until super()). class_kind: 0 ordinary,
	# 1 base class constructor, 2 derived class constructor, 3 method.
	js_value* home_object
	js_value* function_object
	js_value* new_target
	int this_scope
	int class_kind
	# Built-in object brand and state (regexp_methods.w): String wrappers and
	# RegExp String Iterators; 0 for every other value.
	int builtin_state
	# Coroutines (runtime_coroutines.w). Generator and async generator objects
	# reference their activation record (kind 12) through coroutine. A record
	# keeps the function environment in parent, the function node in code,
	# its suspended evaluation frames (kind 12, innermost first) in reactions
	# and, for async generators, pending requests in coroutine_queue.
	js_value* coroutine
	int coroutine_state
	int coroutine_kind
	list[js_value*] coroutine_queue
	# Integrity state (runtime_object.w): zero means extensible / writable.
	int non_extensible
	int length_readonly
	# Arguments objects (runtime_arguments.w). A pending binding value keeps the
	# caller's vector in reactions; arguments_object brands the materialized
	# object. A mapped property names its parameter binding and environment;
	# the binding names the object and index back.
	int arguments_pending
	int arguments_object
	js_value* mapped_binding
	js_value* mapped_environment
	js_value* mapped_object
	int mapped_index


# builtin_state brand of module namespace exotic objects (modules.w). Their
# export properties carry accessor tag 2 like imported environment bindings.
const int JS_BRAND_MODULE_NAMESPACE = 32


type js_host_function = fn(void*, list[js_value*]) -> js_value*
# Null getter result and zero setter result delegate to ordinary properties.
# Negative setter result signals rejection. Keys/context are borrowed.
type js_host_getter = fn(void*, void*, js_value*, js_text*) -> js_value*
type js_host_setter = fn(void*, void*, js_value*, js_text*, js_value*) -> int
type js_host_receiver_function = fn(void*, void*, js_value*, list[js_value*]) -> js_value*


# status: normal=0, return=1 (internal), throw=2, break=3, continue=4
# (internal), limit=5, unsupported=6. message is static borrowed text.
struct js_completion:
	int status
	js_value* value
	char* message
	int steps


# Active labels borrow AST nodes and live on the evaluator stack. Function
# calls start a fresh label chain; completion targets never cross that boundary.
struct js_runtime_label:
	js_node* node
	js_runtime_label* parent


struct js_runtime:
	js_value* array_prototype
	js_value* object_prototype
	js_value* string_prototype
	list[js_value*] heap
	list[js_value*] roots
	list[js_node*] scripts
	js_value* global
	js_value* undefined_value
	js_completion* completion
	int running
	int depth
	int max_depth
	int max_values
	int max_properties
	int max_scripts
	int max_source_bytes
	js_parse_limits* parse_limits
	int remaining
	int empty
	js_runtime_label* label
	js_node* jump_target
	list[js_value*] microtasks
	int microtask_head
	int max_microtasks
	js_value* promise_prototype
	js_value* promise_constructor
	int max_binary_bytes
	int binary_bytes_used
	js_value* regexp_prototype
	# Error, TypeError, ... prototypes in runtime_constructors.w order.
	list[js_value*] error_prototypes
	js_value* arguments_thrower
	# Annex B.3.3/B.3.4 function declarations (runtime_annexb.w).
	list[js_node*] annexb_functions
	list[js_node*] annexb_clause_functions
	# Symbols, Function.prototype and String/RegExp intrinsics
	# (runtime_symbols.w, regexp_methods.w). symbols holds the well-known
	# symbols by id - 1; new_target is the host constructor being constructed.
	js_value* function_prototype
	js_value* symbol_prototype
	list[js_value*] symbols
	int symbol_next
	js_value* new_target
	js_value* string_constructor
	js_value* regexp_constructor
	js_value* regexp_iterator_prototype
	# Coroutines (runtime_coroutines.w): the running activation record, the
	# resumption being delivered while resuming re-enters saved frames, and
	# the kind of the pending suspension (status 7).
	js_value* coroutine
	int resuming
	int resume_mode
	js_value* resume_value
	int suspend_kind
	js_value* iterator_prototype
	js_value* async_iterator_prototype
	js_value* generator_prototype
	js_value* async_generator_prototype
	js_value* generator_function_prototype
	js_value* async_function_prototype
	js_value* async_generator_function_prototype
	js_value* async_from_sync_prototype
	js_value* list_iterator_prototype
	# Global object (runtime_global.w, reardan/w#907): built-ins and global
	# var/function declarations are its properties. rt.global is the global
	# declarative record (let/const/class); its parent is the global object
	# and its this value is the global object. Number/Boolean wrapper
	# prototypes live in runtime_wrappers.w; eval_code marks declarations
	# made by eval code, which are deletable.
	js_value* global_object
	js_value* number_prototype
	js_value* boolean_prototype
	js_value* eval_function
	int eval_code


js_value* js_runtime_binding_value(js_runtime* rt, js_value* binding);
void js_runtime_install_collections(js_runtime* rt);
int js_runtime_array_resize(js_runtime* rt, js_value* object, js_value* value);
int js_runtime_int32(float64 value);
int js_runtime_bit_operator(char* op);
js_value* js_runtime_bit_binary(js_runtime* rt, char* op, float64 left, float64 right);
float64 js_runtime_numeric_literal(char* text, int* consumed);
void js_runtime_pattern_declare(js_runtime* rt, js_node* pattern, js_value* env, int mode, int immutable);
void js_runtime_pattern_bind(js_runtime* rt, js_node* pattern, js_value* value, js_value* env);
void js_runtime_array_append(js_runtime* rt, js_value* array, js_value* value);
int js_runtime_compat_step(js_runtime* rt);
js_value* js_runtime_iter_next(js_runtime* rt, js_value* value, int* index);
void js_runtime_arguments(js_runtime* rt, js_node* node, js_value* env, list[js_value*] arguments);
js_value* js_runtime_chain(js_runtime* rt, js_node* node, js_value* env, int* skipped, js_value** receiver);
void js_runtime_install_bigint(js_runtime* rt);
js_value* js_runtime_bigint_i64(js_runtime* rt, int bits);
js_value* js_runtime_bigint_u64(js_runtime* rt, int bits);
js_value* js_runtime_bigint_convert(js_runtime* rt, js_value* value, int allow_number);
js_value* js_bigint_literal(js_runtime* rt, char* raw);
js_value* js_bigint_negate(js_runtime* rt, js_value* value);
char* js_bigint_text(js_value* value);
void js_runtime_install_builtins(js_runtime* rt);
void js_runtime_install_binary(js_runtime* rt);
js_value* js_runtime_binary_construct(js_runtime* rt, int kind, list[js_value*] args);
void js_runtime_install_promises(js_runtime* rt);
js_value* js_runtime_promise_construct(js_runtime* rt, list[js_value*] args);
void js_runtime_install_regexp(js_runtime* rt);
void js_runtime_install_symbols(js_runtime* rt);
void js_runtime_install_regexp_methods(js_runtime* rt);
js_text* js_runtime_to_text(js_runtime* rt, js_value* value);
js_text* js_runtime_property_key(js_runtime* rt, js_value* value);
js_value* js_runtime_to_primitive(js_runtime* rt, js_value* value, int hint);
float64 js_runtime_to_number(js_runtime* rt, js_value* value);
float64 js_runtime_string_number(js_text* text);
js_value* js_runtime_add(js_runtime* rt, js_value* left, js_value* right);
js_value* js_runtime_remainder(js_runtime* rt, js_value* left, js_value* right);
int js_sequence_applies(js_node* root);
js_value* js_runtime_sequence(js_runtime* rt, js_node* root, js_value* env);
void js_arguments_prepare(js_runtime* rt, js_value* env, list[js_value*] args, js_value* callable);
js_value* js_arguments_materialize(js_runtime* rt, js_value* pending);
void js_arguments_sync(js_value* binding, js_value* value);
js_value* js_runtime_loose_equal(js_runtime* rt, js_value* a, js_value* b, int negate);
js_value* js_numeric_value(js_runtime* rt, js_value* value);
js_value* js_numeric_bitwise(js_runtime* rt, char* operation, js_value* left, js_value* right);
js_value* js_numeric_not(js_runtime* rt, js_value* value);
js_value* js_bigint_binary(js_runtime* rt, char* op, js_value* a, js_value* b);
float64 js_equality_radix(js_text* text, int start, int end, int width);
js_value* js_runtime_iterator_open(js_runtime* rt, js_value* value);
js_value* js_runtime_iterator_step(js_runtime* rt, js_value* iterator);
void js_runtime_iterator_close(js_runtime* rt, js_value* iterator);
void js_regexp_program_free(void* program);
js_value* js_regexp_literal_value(js_runtime* rt, char* text);
int js_regexp_runtime_supported(char* text);
void js_runtime_install_constructors(js_runtime* rt);
js_value* js_runtime_error_prototype(js_runtime* rt, char* name);
void js_runtime_function_prototype(js_runtime* rt, js_value* callable, js_text* key);
int js_runtime_constructible(js_value* callable);
js_value* js_runtime_instanceof(js_runtime* rt, js_value* value, js_value* target);
js_value* js_runtime_switch(js_runtime* rt, js_node* node, js_value* env);


js_value* js_runtime_member_read(js_runtime* rt, js_value* object, js_text* key);
int js_runtime_member_write(js_runtime* rt, js_value* object, js_text* key, js_value* value);
js_value* js_runtime_call_receiver(js_runtime* rt, js_value* callable, js_value* receiver, list[js_value*] args);
int js_runtime_same_value(js_value* a, js_value* b);
js_value* js_runtime_error_value(js_runtime* rt, char* message);
void js_annexb_declare(js_runtime* rt, js_node* body, js_value* env);
int js_annexb_evaluate(js_runtime* rt, js_node* node, js_value* env);
int js_runtime_define_data(js_runtime* rt, js_value* object, js_text* key, js_value* value, int writable, int enumerable, int configurable);
int js_runtime_class_reference_error(char* message);
js_value* js_runtime_class(js_runtime* rt, js_node* node, js_value* env);
js_value* js_runtime_named_eval(js_runtime* rt, js_node* node, js_value* env, char* name);
js_value* js_runtime_super_base(js_runtime* rt, js_value* env, js_value** receiver);
js_value* js_runtime_super_member(js_runtime* rt, js_node* node, js_value* env, js_value** receiver);
js_value* js_runtime_super_call(js_runtime* rt, js_node* node, js_value* env);
js_value* js_runtime_new_target(js_runtime* rt, js_value* env);
js_value* js_runtime_construct(js_runtime* rt, js_value* callable, list[js_value*] arguments, js_value* new_target);
int js_runtime_class_supported(js_node* node);
void js_runtime_install_coroutines(js_runtime* rt);
void js_runtime_mark_coroutine_roots(js_runtime* rt, list[js_value*] pending);
js_value* js_frame_resume(js_runtime* rt, js_node* node);
js_value* js_frame_save(js_runtime* rt, js_node* node, int phase);
js_value* js_frame_get(js_value* frame, int index);
void js_frame_put(js_value* frame, js_value* value);
int js_frame_int(js_value* frame, int slot);
void js_frame_set_int(js_value* frame, int slot, int value);
int js_runtime_function_node(js_node* node);
int js_runtime_function_declaration(js_node* node);
int js_runtime_arrow_node(js_node* node);
int js_coroutine_kind_of(js_node* node);
void js_runtime_coroutine_function(js_runtime* rt, js_value* callable);
void js_runtime_coroutine_method_name(js_runtime* rt, js_value* callable, js_text* key);
js_value* js_coroutine_call(js_runtime* rt, js_value* callable, js_value* env);
js_value* js_coroutine_yield(js_runtime* rt, js_node* node, js_value* env);
js_value* js_coroutine_await_node(js_runtime* rt, js_node* node, js_value* env);
void js_coroutine_await(js_runtime* rt, js_value* value);
js_value* js_coroutine_received(js_runtime* rt);
int js_coroutine_async_generator_code(js_value* env);
js_value* js_coroutine_async_iterator(js_runtime* rt, js_value* value);
js_value* js_coroutine_iterator_next(js_runtime* rt, js_value* record, js_value* argument);
js_value* js_coroutine_close_begin(js_runtime* rt, js_value* record);
void js_coroutine_close_finish(js_runtime* rt, js_value* closing);
int js_coroutine_supported(js_node* node);
int js_list_iterator_intact(js_runtime* rt, js_value* value);
int js_runtime_global_declare(js_runtime* rt, js_text* key, js_value* value, int function);
int js_runtime_global_lexical_conflict(js_runtime* rt, js_text* key);
void js_runtime_identifier_put(js_runtime* rt, js_value* env, char* name, js_value* value);
void js_runtime_destructure(js_runtime* rt, js_node* target, js_value* value, js_value* env);
int js_runtime_assignment_pattern(js_node* node);
js_value* js_runtime_for_in(js_runtime* rt, js_node* node, js_value* env);
void js_runtime_head_assign(js_runtime* rt, js_node* node, js_value* value, js_value* env);
js_value* js_runtime_delete_operator(js_runtime* rt, js_node* node, js_value* env);
js_value* js_runtime_in_operator(js_runtime* rt, js_value* key, js_value* object);
js_value* js_runtime_to_object(js_runtime* rt, js_value* value);
js_value* js_runtime_lookup_prototype(js_runtime* rt, js_value* value);
js_value* js_number_function(void* runtime, void* context, js_value* receiver, list[js_value*] args);
void js_runtime_install_global(js_runtime* rt);
void js_runtime_install_wrappers(js_runtime* rt);
void js_install_numeric(js_runtime* rt);
void js_install_object(js_runtime* rt);
void js_install_function(js_runtime* rt);
void js_install_array(js_runtime* rt);
void js_install_string(js_runtime* rt);
void js_install_promise(js_runtime* rt);
js_value* js_runtime_direct_eval(js_runtime* rt, js_node* node, js_value* env, list[js_value*] arguments);


void js_runtime_fail(js_runtime* rt, int status, char* message):
	if (rt.completion.status != 0): return
	rt.completion.status = status
	rt.completion.message = message
	rt.completion.value = rt.undefined_value
	if (status == 2): rt.completion.value = js_runtime_error_value(rt, message)


js_value* js_runtime_alloc(js_runtime* rt, int kind):
	if (rt.heap.length >= rt.max_values):
		js_runtime_fail(rt, 5, c"JavaScript heap value limit")
		return rt.undefined_value
	js_value* value = new js_value()
	value.owner = rt
	value.kind = kind
	value.number = 0.0
	value.text = 0
	value.properties = new list[js_value*]
	value.parent = 0
	value.code = 0
	value.host = 0
	value.array_length = 0
	value.marked = 0
	value.key = 0
	value.value = 0
	value.immutable = 0
	value.initialized = 1
	value.prototype = 0
	if (kind == 5): value.prototype = rt.object_prototype
	if (kind == 6): value.prototype = rt.array_prototype
	if (kind == 7 || kind == 9): value.prototype = rt.function_prototype
	value.getter = 0
	value.setter = 0
	value.accessor = 0
	value.writable = 1
	value.enumerable = 1
	value.configurable = 1
	value.host_context = 0
	value.host_get = 0
	value.host_set = 0
	value.host_receiver = 0
	value.this_value = 0
	value.variable_scope = 0
	value.lexical_binding = 0
	value.silent_immutable = 0
	value.strict = 0
	value.promise_state = 0
	value.promise_result = 0
	value.reactions = 0
	value.binary_kind = 0
	value.binary_bytes = 0
	value.binary_length = 0
	value.binary_offset = 0
	value.binary_owned = 0
	value.binary_detached = 0
	value.binary_buffer = 0
	value.binary_constructor = 0
	value.host_construct = 0
	value.text_codec = 0
	value.bigint_bits = 0
	value.bigint_unsigned = 0
	value.regexp = 0
	value.home_object = 0
	value.function_object = 0
	value.new_target = 0
	value.this_scope = 0
	value.class_kind = 0
	value.builtin_state = 0
	value.coroutine = 0
	value.coroutine_state = 0
	value.coroutine_kind = 0
	value.coroutine_queue = 0
	value.intrinsic_error_name = c""
	value.non_extensible = 0
	value.length_readonly = 0
	value.arguments_pending = 0
	value.arguments_object = 0
	value.mapped_binding = 0
	value.mapped_environment = 0
	value.mapped_object = 0
	value.mapped_index = 0
	rt.heap.push(value)
	return value


js_value* js_runtime_number(js_runtime* rt, float64 number):
	js_value* value = js_runtime_alloc(rt, 3)
	if (value != rt.undefined_value): value.number = number
	return value


js_value* js_runtime_boolean(js_runtime* rt, int truth):
	js_value* value = js_runtime_alloc(rt, 2)
	if (value != rt.undefined_value): value.number = cast(float64, truth != 0)
	return value


js_value* js_runtime_string(js_runtime* rt, js_text* text):
	if (text == 0 || text.units.length > rt.max_properties):
		js_runtime_fail(rt, 5, c"JavaScript string length limit")
		return rt.undefined_value
	for i in range(text.units.length):
		if (text.units[i] < 0 || text.units[i] > 65535):
			js_runtime_fail(rt, 2, c"invalid UTF-16 code unit")
			return rt.undefined_value
	js_value* value = js_runtime_alloc(rt, 4)
	if (value != rt.undefined_value): value.text = js_text_clone(text)
	return value


js_value* js_runtime_property(js_value* object, js_text* key):
	for i in range(object.properties.length):
		if (js_text_equal(object.properties[i].key, key)): return object.properties[i]
	return 0


int js_runtime_put(js_runtime* rt, js_value* object, js_text* key, js_value* value):
	if (object == 0 || value == 0 || object.owner != rt || value.owner != rt): return 0
	if (object.kind < 5 || object.kind > 9): return 0
	if (key == 0 || key.units.length > rt.max_properties):
		js_runtime_fail(rt, 5, c"JavaScript property key length limit")
		return 0
	js_value* property = js_runtime_property(object, key)
	if (property == 0):
		if (object.non_extensible): return 0
		if (object.properties.length >= rt.max_properties):
			js_runtime_fail(rt, 5, c"JavaScript property limit")
			return 0
		property = new js_value()
		property.key = js_text_clone(key)
		property.immutable = 0
		property.initialized = 1
		property.accessor = 0
		property.writable = 1
		property.enumerable = 1
		property.configurable = 1
		property.getter = 0
		property.setter = 0
		property.lexical_binding = 0
		property.silent_immutable = 0
		property.variable_scope = 0
		property.host_get = 0
		property.host_set = 0
		property.mapped_binding = 0
		property.mapped_environment = 0
		property.mapped_object = 0
		property.mapped_index = 0
		object.properties.push(property)
	else if (property.immutable):
		js_runtime_fail(rt, 2, c"assignment to constant binding")
		return 0
	property.value = value
	if (property.mapped_binding != 0): property.mapped_binding.value = value
	if (property.mapped_object != 0): js_arguments_sync(property, value)
	return 1


js_text* js_runtime_key(char* text):
	return js_text_from_utf8(text, strlen(text))


int js_runtime_set(js_runtime* rt, js_value* object, char* key, js_value* value):
	js_text* text = js_runtime_key(key)
	if (text == 0): return 0
	int ok = js_runtime_member_write(rt, object, text, value)
	js_text_free(text)
	return ok


js_value* js_runtime_get(js_runtime* rt, js_value* object, char* key):
	if (object == 0 || object.owner != rt): return rt.undefined_value
	js_text* text = js_runtime_key(key)
	if (text == 0): return rt.undefined_value
	js_value* value = js_runtime_member_read(rt, object, text)
	js_text_free(text)
	return value


int js_runtime_prefix(char* text, char* prefix):
	int i = 0
	while (prefix[i] != 0):
		if (text[i] != prefix[i]): return 0
		i = i + 1
	return 1


# Minimal typed runtime errors. Full Error intrinsics/prototypes are separate;
# allocation failure while reporting an error remains bounded.
js_value* js_runtime_error_value(js_runtime* rt, char* message):
	if (rt.max_values - rt.heap.length < 3 || rt.max_properties < 2 || strlen(message) > rt.max_properties || rt.max_properties < 14): return rt.undefined_value
	char* name = c"TypeError"
	if (strcmp(message, c"uninitialized or missing binding") == 0 || strcmp(message, c"invalid assignment target") == 0 || strcmp(message, c"uninitialized module binding") == 0): name = c"ReferenceError"
	if (js_runtime_class_reference_error(message)): name = c"ReferenceError"
	if (strcmp(message, c"duplicate lexical binding") == 0 || strcmp(message, c"duplicate callable binding") == 0): name = c"SyntaxError"
	if (js_runtime_prefix(message, c"invalid regular expression")): name = c"SyntaxError"
	# Module linking failures (modules.w, module_graph.w).
	if (js_runtime_prefix(message, c"module export cannot be resolved") || js_runtime_prefix(message, c"ambiguous star export binding")): name = c"SyntaxError"
	js_value* error = js_runtime_alloc(rt, 5)
	error.intrinsic_error_name = name
	error.prototype = js_runtime_error_prototype(rt, name)
	js_text* key = js_runtime_key(name)
	js_value* label = js_runtime_string(rt, key)
	js_text_free(key)
	key = js_runtime_key(message)
	js_value* detail = js_runtime_string(rt, key)
	js_text_free(key)
	# Error creation bypasses host operations and cannot invoke user code.
	key = js_runtime_key(c"name")
	js_runtime_put(rt, error, key, label)
	js_text_free(key)
	key = js_runtime_key(c"message")
	js_runtime_put(rt, error, key, detail)
	js_text_free(key)
	return error


js_runtime* js_runtime_new():
	js_runtime* rt = new js_runtime()
	rt.microtasks = new list[js_value*]
	rt.microtask_head = 0
	rt.max_microtasks = 10000
	rt.object_prototype = 0
	rt.promise_prototype = 0
	rt.promise_constructor = 0
	rt.max_binary_bytes = 67108864
	rt.binary_bytes_used = 0
	rt.regexp_prototype = 0
	rt.error_prototypes = new list[js_value*]
	rt.arguments_thrower = 0
	rt.annexb_functions = 0
	rt.annexb_clause_functions = 0
	rt.function_prototype = 0
	rt.symbol_prototype = 0
	rt.symbols = new list[js_value*]
	rt.symbol_next = 0
	rt.new_target = 0
	rt.string_constructor = 0
	rt.regexp_constructor = 0
	rt.regexp_iterator_prototype = 0
	rt.coroutine = 0
	rt.resuming = 0
	rt.resume_mode = 0
	rt.resume_value = 0
	rt.suspend_kind = 0
	rt.iterator_prototype = 0
	rt.async_iterator_prototype = 0
	rt.generator_prototype = 0
	rt.async_generator_prototype = 0
	rt.generator_function_prototype = 0
	rt.async_function_prototype = 0
	rt.async_generator_function_prototype = 0
	rt.async_from_sync_prototype = 0
	rt.list_iterator_prototype = 0
	rt.global_object = 0
	rt.number_prototype = 0
	rt.boolean_prototype = 0
	rt.eval_function = 0
	rt.eval_code = 0
	rt.heap = new list[js_value*]
	rt.roots = new list[js_value*]
	rt.scripts = new list[js_node*]
	rt.completion = new js_completion()
	rt.completion.status = 0
	rt.completion.value = 0
	rt.completion.message = c""
	rt.completion.steps = 0
	rt.running = 0
	rt.depth = 0
	rt.max_depth = 256
	rt.max_values = 100000
	rt.max_properties = 10000
	rt.max_scripts = 1000
	rt.max_source_bytes = 1048576
	rt.parse_limits = js_parse_limits_new()
	rt.remaining = 0
	rt.empty = 1
	rt.label = 0
	rt.jump_target = 0
	rt.undefined_value = 0
	rt.undefined_value = js_runtime_alloc(rt, 0)
	rt.global_object = js_runtime_alloc(rt, 5)
	rt.global = js_runtime_alloc(rt, 8)
	rt.global.variable_scope = 1
	rt.global.parent = rt.global_object
	rt.global.this_value = rt.global_object
	rt.completion.value = rt.undefined_value
	# Created first so every callable inherits Function.prototype.
	rt.function_prototype = js_runtime_alloc(rt, 5)
	js_runtime_install_global(rt)
	js_runtime_install_promises(rt)
	js_runtime_install_binary(rt)
	js_runtime_install_collections(rt)
	js_runtime_install_builtins(rt)
	js_runtime_install_bigint(rt)
	js_runtime_install_regexp(rt)
	js_runtime_install_constructors(rt)
	js_runtime_install_symbols(rt)
	js_runtime_install_regexp_methods(rt)
	js_runtime_install_coroutines(rt)
	js_runtime_install_wrappers(rt)
	js_install_numeric(rt)
	js_install_object(rt)
	js_install_function(rt)
	js_install_array(rt)
	js_install_string(rt)
	js_install_promise(rt)
	# Built-in globals are non-enumerable properties of the global object.
	for i in range(rt.global_object.properties.length): rt.global_object.properties[i].enumerable = 0
	return rt


int js_runtime_root(js_runtime* rt, js_value* value):
	if (value == 0 || value.owner != rt): return 0
	for i in range(rt.roots.length):
		if (rt.roots[i] == value): return 1
	rt.roots.push(value)
	return 1


void js_runtime_unroot(js_runtime* rt, js_value* value):
	for i in range(rt.roots.length):
		if (rt.roots[i] == value):
			rt.roots[i] = rt.roots[rt.roots.length - 1]
			rt.roots.pop()
			return


void js_runtime_value_free(js_value* value):
	if (value.binary_owned):
		js_runtime* rt = cast(js_runtime*, value.owner)
		rt.binary_bytes_used = rt.binary_bytes_used - value.binary_length
		free(value.binary_bytes)
	if (value.reactions != 0): __w_list_free(cast(__w_list*, value.reactions))
	if (value.coroutine_queue != 0): __w_list_free(cast(__w_list*, value.coroutine_queue))
	if (value.regexp != 0): js_regexp_program_free(value.regexp)
	js_text_free(value.text)
	# Symbols own their description text.
	js_text_free(value.key)
	for i in range(value.properties.length):
		js_value* property = value.properties[i]
		js_text_free(property.key)
		free(property)
	__w_list_free(cast(__w_list*, value.properties))
	free(value)


void js_runtime_mark(list[js_value*] pending, js_value* value):
	if (value == 0 || value.marked): return
	value.marked = 1
	pending.push(value)


# Returns reclaimed values, or -1 while executing. Iterative tracing handles
# object cycles and closure/environment cycles without recursive C/W calls.
int js_runtime_collect(js_runtime* rt):
	if (rt.running): return -1
	list[js_value*] pending = new list[js_value*]
	js_runtime_mark(pending, rt.promise_constructor)
	js_runtime_mark(pending, rt.promise_prototype)
	for i in range(rt.microtask_head, rt.microtasks.length): js_runtime_mark(pending, rt.microtasks[i])
	js_runtime_mark(pending, rt.array_prototype)
	js_runtime_mark(pending, rt.object_prototype)
	js_runtime_mark(pending, rt.string_prototype)
	js_runtime_mark(pending, rt.regexp_prototype)
	js_runtime_mark(pending, rt.function_prototype)
	js_runtime_mark(pending, rt.symbol_prototype)
	for i in range(rt.symbols.length): js_runtime_mark(pending, rt.symbols[i])
	js_runtime_mark(pending, rt.string_constructor)
	js_runtime_mark(pending, rt.regexp_constructor)
	js_runtime_mark(pending, rt.regexp_iterator_prototype)
	for i in range(rt.error_prototypes.length): js_runtime_mark(pending, rt.error_prototypes[i])
	js_runtime_mark(pending, rt.global)
	js_runtime_mark(pending, rt.global_object)
	js_runtime_mark(pending, rt.number_prototype)
	js_runtime_mark(pending, rt.boolean_prototype)
	js_runtime_mark(pending, rt.eval_function)
	js_runtime_mark(pending, rt.arguments_thrower)
	js_runtime_mark(pending, rt.undefined_value)
	js_runtime_mark(pending, rt.completion.value)
	js_runtime_mark_coroutine_roots(rt, pending)
	for i in range(rt.roots.length): js_runtime_mark(pending, rt.roots[i])
	while (pending.length > 0):
		js_value* value = pending.pop()
		js_runtime_mark(pending, value.promise_result)
		js_runtime_mark(pending, value.binary_buffer)
		js_runtime_mark(pending, value.getter)
		js_runtime_mark(pending, value.setter)
		if (value.reactions != 0):
			for i in range(value.reactions.length): js_runtime_mark(pending, value.reactions[i])
		js_runtime_mark(pending, value.parent)
		js_runtime_mark(pending, value.prototype)
		js_runtime_mark(pending, value.this_value)
		js_runtime_mark(pending, value.home_object)
		js_runtime_mark(pending, value.function_object)
		js_runtime_mark(pending, value.new_target)
		js_runtime_mark(pending, value.coroutine)
		if (value.coroutine_queue != 0):
			for i in range(value.coroutine_queue.length): js_runtime_mark(pending, value.coroutine_queue[i])
		for i in range(value.properties.length):
			js_runtime_mark(pending, value.properties[i].value)
			js_runtime_mark(pending, value.properties[i].getter)
			js_runtime_mark(pending, value.properties[i].setter)
			js_runtime_mark(pending, value.properties[i].mapped_environment)
			js_runtime_mark(pending, value.properties[i].mapped_object)
	__w_list_free(cast(__w_list*, pending))
	int live = 0
	int before = rt.heap.length
	for i in range(before):
		js_value* value = rt.heap[i]
		if (value.marked):
			value.marked = 0
			rt.heap[live] = value
			live = live + 1
		else: js_runtime_value_free(value)
	while (rt.heap.length > live): rt.heap.pop()
	return before - live


void js_runtime_free(js_runtime* rt):
	if (rt == 0): return
	for i in range(rt.heap.length): js_runtime_value_free(rt.heap[i])
	for i in range(rt.scripts.length): js_node_free(rt.scripts[i])
	__w_list_free(cast(__w_list*, rt.microtasks))
	__w_list_free(cast(__w_list*, rt.error_prototypes))
	__w_list_free(cast(__w_list*, rt.symbols))
	__w_list_free(cast(__w_list*, rt.heap))
	__w_list_free(cast(__w_list*, rt.roots))
	__w_list_free(cast(__w_list*, rt.scripts))
	if (rt.annexb_functions != 0): __w_list_free(cast(__w_list*, rt.annexb_functions))
	if (rt.annexb_clause_functions != 0): __w_list_free(cast(__w_list*, rt.annexb_clause_functions))
	free(rt.parse_limits)
	free(rt.completion)
	free(rt)


int js_runtime_bind(js_runtime* rt, char* name, js_host_function* callback):
	if (rt.running || callback == 0): return 0
	js_value* callable = js_runtime_alloc(rt, 9)
	if (callable == rt.undefined_value): return 0
	callable.host = cast(int, callback)
	return js_runtime_set(rt, rt.global, name, callable)


void js_runtime_throw(js_runtime* rt, js_value* value):
	if (value == 0 || value.owner != rt):
		js_runtime_fail(rt, 2, c"foreign host exception value")
		return
	if (rt.completion.status != 0): return
	rt.completion.status = 2
	rt.completion.value = value
	rt.completion.message = c"host exception"


int js_runtime_truth(js_value* value):
	if (value.kind == 10): return value.bigint_bits != 0
	if (value.kind == 0 || value.kind == 1): return 0
	if (value.kind == 2 || value.kind == 3): return value.number != 0.0 && f64is_nan(value.number) == 0
	if (value.kind == 4): return value.text.units.length != 0
	return 1


js_value* js_runtime_binding(js_value* env, char* name):
	js_text* key = js_runtime_key(name)
	while (env != 0):
		js_value* property = js_runtime_property(env, key)
		if (property != 0):
			js_text_free(key)
			return property
		if (strcmp(name, c"arguments") == 0 && env.code != 0 && js_runtime_arrow_node(env.code) == 0):
			js_text_free(key)
			js_runtime_fail(cast(js_runtime*, env.owner), 6, c"implicit arguments object is outside the runtime subset")
			return 0
		env = env.parent
	js_text_free(key)
	return 0


js_value* js_runtime_environment(js_runtime* rt, js_value* parent):
	js_value* env = js_runtime_alloc(rt, 8)
	if (env != rt.undefined_value):
		env.parent = parent
		if (parent != 0): env.strict = parent.strict
	return env


int js_runtime_strict_body(js_node* body):
	for i in range(body.children.length):
		js_node* statement = body.children[i]
		if (js_kind(statement, c"expression_statement") == 0 || statement.children.length != 1): return 0
		js_node* expression = statement.children[0]
		if (js_kind(expression, c"string") && strcmp(expression.text, c"use strict") == 0): return 1
		if (js_kind(expression, c"string") == 0 && js_kind(expression, c"string_non_directive") == 0 && js_kind(expression, c"string_utf16") == 0): return 0
	return 0


js_value* js_runtime_function(js_runtime* rt, js_node* node, js_value* env):
	js_value* callable = js_runtime_alloc(rt, 7)
	if (callable == rt.undefined_value): return callable
	callable.code = node
	callable.parent = env
	callable.strict = env.strict || js_runtime_strict_body(node.children[1])
	js_runtime_coroutine_function(rt, callable)
	js_text* name = js_runtime_key(node.text)
	js_value* name_value = js_runtime_string(rt, name)
	js_text_free(name)
	name = js_runtime_key(c"name")
	js_runtime_define_data(rt, callable, name, name_value, 0, 0, 1)
	js_text_free(name)
	# ExpectedArgumentCount: parameters before the first default or rest.
	int length = 0
	while (length < node.children[0].children.length && js_kind(node.children[0].children[length], c"default_pattern") == 0 && js_kind(node.children[0].children[length], c"rest") == 0): length = length + 1
	name = js_runtime_key(c"length")
	js_runtime_define_data(rt, callable, name, js_runtime_number(rt, cast(float64, length)), 0, 0, 1)
	js_text_free(name)
	if ((js_kind(node, c"function_expression") || js_kind(node, c"generator_function_expression") || js_kind(node, c"async_function_expression") || js_kind(node, c"async_generator_function_expression")) && strlen(node.text) > 0):
		callable.parent = js_runtime_environment(rt, env)
		js_runtime_set(rt, callable.parent, node.text, callable)
		js_value* binding = js_runtime_binding(callable.parent, node.text)
		if (binding != 0):
			binding.immutable = 1
			binding.silent_immutable = 1
	return callable


# The two-pass variable scan validates the whole body before installing names.
# It crosses statement blocks but never descends into nested functions.
void js_runtime_var_declare(js_runtime* rt, js_node* node, js_value* env, int install):
	if (rt.completion.status != 0): return
	if (js_runtime_function_node(node)): return
	int mode = 2
	if (install): mode = 3
	if (js_kind(node, c"variable")):
		if (strcmp(node.text, c"var") != 0): return
		for i in range(node.children.length): js_runtime_pattern_declare(rt, node.children[i].children[0], env, mode, 0)
		return
	# for (var pattern in/of ...) heads declare their bound names.
	if ((js_kind(node, c"for_in") || js_kind(node, c"for_of")) && strcmp(node.text, c"var") == 0): js_runtime_pattern_declare(rt, node.children[0], env, mode, 0)
	for i in range(node.children.length): js_runtime_var_declare(rt, node.children[i], env, install)


# Lexical declarations are distinct from function/var/parameter bindings.
# Function and global body functions share the variable environment; ordinary
# nested block functions remain block lexical (Annex B is not implemented).
# Annex B.3.2 labelled function declarations declare like unlabelled ones.
js_node* js_runtime_declared(js_node* statement):
	js_node* inner = statement
	while (js_kind(inner, c"label") && inner.children.length == 1): inner = inner.children[0]
	if (js_kind(inner, c"function")): return inner
	return statement


void js_runtime_declare(js_runtime* rt, js_node* node, js_value* env):
	for i in range(node.children.length):
		js_node* statement = js_runtime_declared(node.children[i])
		if (js_kind(statement, c"variable") && strcmp(statement.text, c"var") != 0):
			for j in range(statement.children.length):
				js_runtime_pattern_declare(rt, statement.children[j].children[0], env, 0, 0)
				if (rt.completion.status != 0): return
		else if (js_kind(statement, c"class")):
			js_node* name = js_identifier(statement.text)
			js_runtime_pattern_declare(rt, name, env, 0, 0)
			js_node_free(name)
			if (rt.completion.status != 0): return
		else if (js_runtime_function_declaration(statement)):
			js_text* key = js_runtime_key(statement.text)
			js_value* binding = js_runtime_property(env, key)
			int duplicate = binding != 0 && (env.variable_scope == 0 || binding.lexical_binding)
			if (env == rt.global): duplicate = js_runtime_global_lexical_conflict(rt, key)
			js_text_free(key)
			if (duplicate):
				js_runtime_fail(rt, 2, c"duplicate callable binding")
				return
	for i in range(node.children.length):
		if (rt.completion.status != 0): return
		js_node* statement = js_runtime_declared(node.children[i])
		if (js_kind(statement, c"variable") && strcmp(statement.text, c"var") != 0):
			for j in range(statement.children.length):
				js_runtime_pattern_declare(rt, statement.children[j].children[0], env, 1, strcmp(statement.text, c"const") == 0)
		else if (js_kind(statement, c"class")):
			js_node* name = js_identifier(statement.text)
			js_runtime_pattern_declare(rt, name, env, 1, 0)
			js_node_free(name)
		else if (js_runtime_function_declaration(statement) && env == rt.global):
			js_text* key = js_runtime_key(statement.text)
			js_runtime_global_declare(rt, key, js_runtime_function(rt, statement, env), 1)
			js_text_free(key)
		else if (js_runtime_function_declaration(statement)):
			js_text* key = js_runtime_key(statement.text)
			js_runtime_put(rt, env, key, js_runtime_function(rt, statement, env))
			js_value* binding = js_runtime_property(env, key)
			if (binding != 0):
				binding.lexical_binding = env.variable_scope == 0
				if (rt.eval_code && env.variable_scope): binding.variable_scope = 2
			js_text_free(key)


js_value* js_runtime_eval_node(js_runtime* rt, js_node* node, js_value* env);


int js_runtime_equal(js_value* a, js_value* b):
	if (a.kind != b.kind): return 0
	if (a.kind == 10): return a.bigint_bits == b.bigint_bits && a.bigint_unsigned == b.bigint_unsigned
	if (a.kind == 0 || a.kind == 1): return 1
	if (a.kind == 2 || a.kind == 3): return f64is_nan(a.number) == 0 && f64is_nan(b.number) == 0 && a.number == b.number
	if (a.kind == 4): return js_text_equal(a.text, b.text)
	return a == b


js_value* js_runtime_binary(js_runtime* rt, char* op, js_value* a, js_value* b):
	if (strcmp(op, c"==") == 0): return js_runtime_loose_equal(rt, a, b, 0)
	if (strcmp(op, c"!=") == 0): return js_runtime_loose_equal(rt, a, b, 1)
	if (strcmp(op, c"===") == 0): return js_runtime_boolean(rt, js_runtime_equal(a, b))
	if (strcmp(op, c"!==") == 0): return js_runtime_boolean(rt, js_runtime_equal(a, b) == 0)
	if (strcmp(op, c"+") == 0): return js_runtime_add(rt, a, b)
	if (strcmp(op, c"%") == 0): return js_runtime_remainder(rt, a, b)
	if (js_runtime_bit_operator(op)): return js_numeric_bitwise(rt, op, a, b)
	if (strcmp(op, c"-") == 0 || strcmp(op, c"*") == 0 || strcmp(op, c"/") == 0):
		a = js_numeric_value(rt, a)
		if (rt.completion.status != 0): return rt.undefined_value
		b = js_numeric_value(rt, b)
		if (rt.completion.status != 0): return rt.undefined_value
	if (a.kind == 10 || b.kind == 10): return js_bigint_binary(rt, op, a, b)
	if (a.kind != 3 || b.kind != 3):
		js_runtime_fail(rt, 6, c"implicit coercion is outside the runtime subset")
		return rt.undefined_value
	float64 x = a.number
	float64 y = b.number
	if (strcmp(op, c"-") == 0): return js_runtime_number(rt, x - y)
	if (strcmp(op, c"*") == 0): return js_runtime_number(rt, x * y)
	if (strcmp(op, c"/") == 0): return js_runtime_number(rt, x / y)
	int ordered = f64is_nan(x) == 0 && f64is_nan(y) == 0
	if (strcmp(op, c"<") == 0): return js_runtime_boolean(rt, ordered && x < y)
	if (strcmp(op, c">") == 0): return js_runtime_boolean(rt, ordered && x > y)
	if (strcmp(op, c"<=") == 0): return js_runtime_boolean(rt, ordered && x <= y)
	if (strcmp(op, c">=") == 0): return js_runtime_boolean(rt, ordered && x >= y)
	js_runtime_fail(rt, 6, c"unsupported binary operator")
	return rt.undefined_value


# The ToPropertyKey of a computed reference, after RequireObjectCoercible of
# its base: a null or undefined base throws before the key is converted.
js_text* js_runtime_reference_key(js_runtime* rt, js_value* object, js_value* key_value):
	if (object.kind == 0 || object.kind == 1):
		js_runtime_fail(rt, 2, c"cannot read or write a property of null or undefined")
		return 0
	return js_runtime_property_key(rt, key_value)


# ToPropertyKey (runtime_symbols.w): strings, symbols, and the ToString of
# every other value, including ToPrimitive on objects.
js_text* js_runtime_member_key(js_runtime* rt, js_node* node, js_value* env):
	if (js_kind(node, c"member")): return js_runtime_key(node.children[1].text)
	js_value* key = js_runtime_eval_node(rt, node.children[1], env)
	if (rt.completion.status != 0): return 0
	return js_runtime_property_key(rt, key)


# As js_runtime_member_key for a base already evaluated: a null or undefined
# base throws a TypeError before the key is converted.
js_text* js_runtime_member_key_of(js_runtime* rt, js_node* node, js_value* env, js_value* object):
	if (js_kind(node, c"member") || js_kind(node, c"optional_member")): return js_runtime_key(node.children[1].text)
	js_value* key = js_runtime_eval_node(rt, node.children[1], env)
	if (rt.completion.status != 0): return 0
	return js_runtime_reference_key(rt, object, key)


int js_runtime_array_index(js_text* key):
	if (key.units.length == 0 || key.units.length > 10): return -1
	if (key.units.length > 1 && key.units[0] == '0'): return -1
	int index = 0
	for i in range(key.units.length):
		int digit = key.units[i] - '0'
		if (digit < 0 || digit > 9): return -1
		index = index * 10 + digit
	if (index >= (1 << 32) - 1): return -1
	return index


int js_runtime_key_is(js_text* key, char* name):
	if (key.units.length != strlen(name)): return 0
	for i in range(key.units.length):
		if (key.units[i] != name[i]): return 0
	return 1


# Object internal operations. Environments keep their own parent/binding path;
# prototype never aliases a closure's environment link.
int js_runtime_object(js_value* value):
	return value != 0 && (value.kind == 5 || value.kind == 6 || value.kind == 7 || value.kind == 9)


int js_runtime_set_prototype(js_runtime* rt, js_value* object, js_value* prototype):
	if (js_runtime_object(object) == 0 || object.owner != rt): return 0
	if (prototype != 0 && (js_runtime_object(prototype) == 0 || prototype.owner != rt)): return 0
	if (object.prototype == prototype): return 1
	if (object.non_extensible): return 0
	js_value* current = prototype
	int depth = 0
	while (current != 0):
		if (current == object): return 0
		depth = depth + 1
		if (depth >= rt.max_depth):
			js_runtime_fail(rt, 5, c"JavaScript prototype depth limit")
			return 0
		current = current.prototype
	object.prototype = prototype
	return 1


int js_runtime_set_host_hooks(js_runtime* rt, js_value* object, void* context, js_host_getter* getter, js_host_setter* setter):
	if (js_runtime_object(object) == 0 || object.owner != rt): return 0
	object.host_context = context
	object.host_get = cast(int, getter)
	object.host_set = cast(int, setter)
	return 1


js_value* js_runtime_host_callable(js_runtime* rt, void* context, js_host_receiver_function* callback):
	if (callback == 0): return rt.undefined_value
	js_value* callable = js_runtime_alloc(rt, 9)
	if (callable != rt.undefined_value):
		callable.host = cast(int, callback)
		callable.host_receiver = 1
		callable.host_context = context
	return callable


# Fully specified descriptors, not partial ECMAScript descriptor records.
# Attributes are booleans. A null getter/setter denotes its absence.
int js_runtime_define(js_runtime* rt, js_value* object, js_text* key, js_value* value, js_value* getter, js_value* setter, int accessor, int writable, int enumerable, int configurable):
	if (js_runtime_object(object) == 0 || object.owner != rt || key == 0): return 0
	if (value == 0 || value.owner != rt): return 0
	if (getter != 0 && (getter.owner != rt || (getter.kind != 7 && getter.kind != 9))): return 0
	if (setter != 0 && (setter.owner != rt || (setter.kind != 7 && setter.kind != 9))): return 0
	js_value* property = js_runtime_property(object, key)
	if (object.builtin_state == JS_BRAND_MODULE_NAMESPACE && (property == 0 || property.accessor == 2)): return 0
	if (property != 0 && property.configurable == 0):
		if (configurable || enumerable != property.enumerable || accessor != property.accessor): return 0
		if (accessor):
			if (getter != property.getter || setter != property.setter): return 0
		else if (property.writable == 0):
			if (writable || js_runtime_same_value(property.value, value) == 0): return 0
	if (property == 0):
		if (js_runtime_put(rt, object, key, value) == 0): return 0
		property = js_runtime_property(object, key)
	if (property.mapped_binding != 0):
		if (accessor == 0): property.mapped_binding.value = value
		if (accessor || writable == 0):
			property.mapped_binding = 0
			property.mapped_environment = 0
	if (property.mapped_object != 0 && accessor == 0): js_arguments_sync(property, value)
	property.value = value
	property.getter = getter
	property.setter = setter
	property.accessor = accessor != 0
	property.writable = writable != 0
	property.enumerable = enumerable != 0
	property.configurable = configurable != 0
	return 1


int js_runtime_same_value(js_value* a, js_value* b):
	if (a.kind == 3 && b.kind == 3):
		if (f64is_nan(a.number) && f64is_nan(b.number)): return 1
		if (a.number == 0.0 && b.number == 0.0): return float64_bits(a.number) == float64_bits(b.number)
	return js_runtime_equal(a, b)


int js_runtime_define_data(js_runtime* rt, js_value* object, js_text* key, js_value* value, int writable, int enumerable, int configurable):
	return js_runtime_define(rt, object, key, value, 0, 0, 0, writable, enumerable, configurable)


int js_runtime_define_accessor(js_runtime* rt, js_value* object, js_text* key, js_value* getter, js_value* setter, int enumerable, int configurable):
	return js_runtime_define(rt, object, key, rt.undefined_value, getter, setter, 1, 0, enumerable, configurable)


int js_runtime_delete(js_runtime* rt, js_value* object, js_text* key):
	if (js_runtime_object(object) == 0 || object.owner != rt || key == 0): return 0
	for i in range(object.properties.length):
		js_value* property = object.properties[i]
		if (js_text_equal(property.key, key)):
			if (property.configurable == 0): return 0
			js_text_free(property.key)
			free(property)
			for j in range(i, object.properties.length - 1): object.properties[j] = object.properties[j + 1]
			object.properties.pop()
			return 1
	return 1


# Property callbacks cannot collect or reenter evaluation, including when a
# host initiates a read outside evaluation. Recursive hooks share depth/budget.
int js_runtime_property_enter(js_runtime* rt):
	if (rt.depth >= rt.max_depth || (rt.running && rt.remaining <= 0)):
		js_runtime_fail(rt, 5, c"JavaScript property execution limit")
		return 0
	if (rt.running == 0): rt.remaining = 10000
	rt.remaining = rt.remaining - 1
	rt.depth = rt.depth + 1
	rt.running = rt.running + 1
	return 1


void js_runtime_property_leave(js_runtime* rt):
	rt.depth = rt.depth - 1
	rt.running = rt.running - 1


js_value* js_runtime_read_receiver(js_runtime* rt, js_value* object, js_text* key, js_value* receiver):
	if (key == 0 || object == 0 || object.owner != rt || receiver == 0 || receiver.owner != rt): return rt.undefined_value
	js_value* current = object
	int depth = 0
	while (current != 0):
		depth = depth + 1
		if (depth > rt.max_depth):
			js_runtime_fail(rt, 5, c"JavaScript prototype depth limit")
			return rt.undefined_value
		if (current.host_get != 0):
			if (js_runtime_property_enter(rt) == 0): return rt.undefined_value
			js_host_getter* callback = cast(js_host_getter*, current.host_get)
			js_value* value = callback(rt, current.host_context, receiver, key)
			js_runtime_property_leave(rt)
			if (rt.completion.status != 0): return rt.undefined_value
			if (value != 0):
				if (value.owner == rt): return value
				js_runtime_fail(rt, 2, c"host getter returned a foreign value")
				return rt.undefined_value
		js_value* property = js_runtime_property(current, key)
		if (property != 0):
			if (property.accessor == 0): return property.value
			# Module namespace export: a live alias of the exported binding.
			if (property.accessor == 2): return js_runtime_binding_value(rt, property)
			if (property.getter == 0): return rt.undefined_value
			if (js_runtime_property_enter(rt) == 0): return rt.undefined_value
			list[js_value*] arguments = new list[js_value*]
			js_value* value = js_runtime_call_receiver(rt, property.getter, receiver, arguments)
			__w_list_free(cast(__w_list*, arguments))
			js_runtime_property_leave(rt)
			return value
		current = current.prototype
	return rt.undefined_value


js_value* js_runtime_member_read(js_runtime* rt, js_value* object, js_text* key):
	if (key == 0 || object == 0 || object.owner != rt): return rt.undefined_value
	# Host reads of the global environment see lexical bindings, then the
	# global object.
	if (object == rt.global):
		js_value* lexical = js_runtime_property(object, key)
		if (lexical != 0): return js_runtime_binding_value(rt, lexical)
		object = rt.global_object
	if (js_runtime_key_is(key, c"length")):
		if (object.kind == 6): return js_runtime_number(rt, cast(float64, object.array_length))
		if (object.kind == 4): return js_runtime_number(rt, cast(float64, object.text.units.length))
	if (object.kind == 4):
		int index = js_runtime_array_index(key)
		if (index >= 0 && index < object.text.units.length):
			js_text* unit = js_text_new()
			unit.units.push(object.text.units[index])
			js_value* value = js_runtime_string(rt, unit)
			js_text_free(unit)
			return value
		return js_runtime_read_receiver(rt, rt.string_prototype, key, object)
	if (object.kind == 11 && rt.symbol_prototype != 0): return js_runtime_read_receiver(rt, rt.symbol_prototype, key, object)
	if (object.kind == 3 && rt.number_prototype != 0): return js_runtime_read_receiver(rt, rt.number_prototype, key, object)
	if (object.kind == 2 && rt.boolean_prototype != 0): return js_runtime_read_receiver(rt, rt.boolean_prototype, key, object)
	if (object.kind == 2 || object.kind == 3 || object.kind == 10): return rt.undefined_value
	if (object.kind < 5 || object.kind > 9):
		js_runtime_fail(rt, 2, c"property receiver is not an object")
		return rt.undefined_value
	if (object.kind == 7): js_runtime_function_prototype(rt, object, key)
	# String wrapper objects expose their code units as read-only indices.
	if (object.builtin_state == 1):
		int unit_index = js_runtime_array_index(key)
		if (unit_index >= 0 && unit_index < object.text.units.length):
			js_text* unit = js_text_new()
			unit.units.push(object.text.units[unit_index])
			js_value* value = js_runtime_string(rt, unit)
			js_text_free(unit)
			return value
	return js_runtime_read_receiver(rt, object, key, object)


int js_runtime_write_receiver(js_runtime* rt, js_value* object, js_text* key, js_value* value, js_value* receiver):
	if (object == 0 || object.owner != rt || value == 0 || value.owner != rt || receiver == 0 || receiver.owner != rt || key == 0): return 0
	js_value* current = object
	int depth = 0
	while (current != 0):
		depth = depth + 1
		if (depth > rt.max_depth):
			js_runtime_fail(rt, 5, c"JavaScript prototype depth limit")
			return 0
		# Module namespace objects reject every [[Set]] and are not extensible.
		if (current.builtin_state == JS_BRAND_MODULE_NAMESPACE && current == receiver): return 0
		if (current.host_set != 0):
			if (js_runtime_property_enter(rt) == 0): return 0
			js_host_setter* callback = cast(js_host_setter*, current.host_set)
			int handled = callback(rt, current.host_context, receiver, key, value)
			js_runtime_property_leave(rt)
			if (rt.completion.status != 0): return 0
			if (handled > 0): return 1
			if (handled < 0):
				js_runtime_fail(rt, 2, c"host property write rejected")
				return 0
		js_value* property = js_runtime_property(current, key)
		if (property != 0):
			if (property.accessor == 2): break
			if (property.accessor):
				if (property.setter == 0): return 0
				if (js_runtime_property_enter(rt) == 0): return 0
				list[js_value*] arguments = new list[js_value*]
				arguments.push(value)
				js_runtime_call_receiver(rt, property.setter, receiver, arguments)
				__w_list_free(cast(__w_list*, arguments))
				js_runtime_property_leave(rt)
				return rt.completion.status == 0
			if (property.writable == 0): return 0
			break
		current = current.prototype
	js_value* own = js_runtime_property(receiver, key)
	# A namespace export's [[GetOwnProperty]] throws in its TDZ.
	if (own != 0 && own.accessor == 2): js_runtime_binding_value(rt, own)
	if (own != 0 && (own.accessor || own.writable == 0)): return 0
	if (own == 0 && receiver.kind == 6 && receiver.length_readonly && js_runtime_array_index(key) >= receiver.array_length): return 0
	return js_runtime_put(rt, receiver, key, value)


int js_runtime_member_write(js_runtime* rt, js_value* object, js_text* key, js_value* value):
	if (key == 0 || object == 0 || value == 0 || object.owner != rt || value.owner != rt): return 0
	if (object == rt.global && js_runtime_property(object, key) == 0): object = rt.global_object
	if (object.kind == 8): return js_runtime_put(rt, object, key, value)
	if (js_runtime_object(object) == 0):
		js_runtime_fail(rt, 2, c"property receiver is not mutable")
		return 0
	int index = -1
	if (object.kind == 6):
		if (js_runtime_key_is(key, c"length")):
			if (object.length_readonly): return 0
			return js_runtime_array_resize(rt, object, value)
		index = js_runtime_array_index(key)
		if (index >= rt.max_properties):
			js_runtime_fail(rt, 5, c"JavaScript array length limit")
			return 0
	int ok = js_runtime_write_receiver(rt, object, key, value, object)
	if (ok && index >= object.array_length && js_runtime_property(object, key) != 0): object.array_length = index + 1
	return ok


# The ES2021 logical assignment operators &&= ||= ??=, which short-circuit on
# the current value and only evaluate/store the right operand when they do not.
int js_runtime_logical_assignment(char* op):
	return strcmp(op, c"&&=") == 0 || strcmp(op, c"||=") == 0 || strcmp(op, c"??=") == 0


# Whether the current value short-circuits (so the right operand is neither
# evaluated nor assigned and the current value is the result).
int js_runtime_logical_skip(char* op, js_value* old):
	if (strcmp(op, c"&&=") == 0): return js_runtime_truth(old) == 0
	if (strcmp(op, c"||=") == 0): return js_runtime_truth(old) != 0
	return old.kind != 0 && old.kind != 1


js_value* js_runtime_assign(js_runtime* rt, js_node* node, js_value* env):
	js_node* target = node.children[0]
	js_value* binding = 0
	js_value* object = 0
	js_text* key = 0
	js_value* receiver = 0
	js_value* old = rt.undefined_value
	js_value* key_value = 0
	int update = js_kind(node, c"assignment") == 0
	int read = update || strcmp(node.text, c"=") != 0
	int identifier = js_kind(target, c"identifier")
	int unresolvable = 0
	# Destructuring assignment (runtime_global.w) yields the right operand.
	# In a generator the right operand may suspend (frame phase 0); the
	# pattern itself never does (js_coroutine_scan).
	if (read == 0 && js_runtime_assignment_pattern(target)):
		js_frame_resume(rt, node)
		js_value* source = js_runtime_eval_node(rt, node.children[1], env)
		if (js_frame_save(rt, node, 0) != 0): return rt.undefined_value
		if (rt.completion.status == 0): js_runtime_destructure(rt, target, source, env)
		return source
	# Frame phases: 0 member object, 1 computed key, 2 right-hand side. A
	# resumed assignment keeps the object, the old value, the key and
	# whether the identifier was unresolvable before the right operand.
	js_value* frame = js_frame_resume(rt, node)
	int phase = 0
	if (frame != 0): phase = frame.array_length
	if (identifier):
		# A plain assignment resolves its binding when it stores the value,
		# so an unresolvable sloppy reference creates a global property.
		if (phase == 2): unresolvable = js_frame_int(frame, 0)
		else if (read == 0): unresolvable = js_runtime_binding(env, target.text) == 0
		if (read):
			binding = js_runtime_binding(env, target.text)
			if (binding == 0 || binding.initialized == 0): js_runtime_fail(rt, 2, c"uninitialized or missing binding")
			else if (phase == 2): old = js_frame_get(frame, 1)
			else: old = js_runtime_binding_value(rt, binding)
	else if (js_kind(target, c"call")):
		# Annex B web-compat call target (sloppy only; strict is an early
		# error): evaluate the call, then throw a ReferenceError.
		js_runtime_eval_node(rt, target, env)
		if (rt.completion.status == 0): js_runtime_fail(rt, 2, c"invalid assignment target")
		return rt.undefined_value
	else if (js_kind(target.children[0], c"super")):
		object = js_runtime_super_base(rt, env, &receiver)
		key = js_runtime_member_key(rt, target, env)
		if (rt.completion.status == 0 && object == 0): js_runtime_fail(rt, 2, c"super base is null")
		if (read && rt.completion.status == 0): old = js_runtime_read_receiver(rt, object, key, receiver)
	else if (phase == 2):
		object = js_frame_get(frame, 0)
		old = js_frame_get(frame, 1)
		key_value = js_frame_get(frame, 2)
		if (frame.text != 0): key = js_text_clone(frame.text)
	else:
		if (phase == 0):
			object = js_runtime_eval_node(rt, target.children[0], env)
			if (js_frame_save(rt, node, 0) != 0): return rt.undefined_value
		else: object = js_frame_get(frame, 0)
		# A computed key stays an unconverted value: ToPropertyKey runs at
		# each GetValue/PutValue, after the base is known to be coercible.
		if (js_kind(target, c"member")): key = js_runtime_key(target.children[1].text)
		else: key_value = js_runtime_eval_node(rt, target.children[1], env)
		js_value* keyed = js_frame_save(rt, node, 1)
		if (keyed != 0):
			js_frame_put(keyed, object)
			return rt.undefined_value
		if (read && rt.completion.status == 0):
			if (key_value != 0): key = js_runtime_reference_key(rt, object, key_value)
			if (rt.completion.status == 0): old = js_runtime_member_read(rt, object, key)
			if (key_value != 0):
				js_text_free(key)
				key = 0
	js_value* value = rt.undefined_value
	int skip_write = 0
	if (rt.completion.status == 0):
		if (update):
			char* op = c"+"
			if (strcmp(node.text, c"--") == 0): op = c"-"
			# ToNumeric(oldValue) first: postfix yields the numeric old value.
			old = js_numeric_value(rt, old)
			if (rt.completion.status == 0):
				js_value* one = js_runtime_number(rt, 1.0)
				if (old.kind == 10): one = js_runtime_bigint_i64(rt, 1)
				value = js_runtime_binary(rt, op, old, one)
		else:
			# Logical assignment short-circuits on the current value: when it
			# does, the result is the old value and nothing is stored.
			int logical = read && js_runtime_logical_assignment(node.text)
			if (logical && js_runtime_logical_skip(node.text, old)):
				value = old
				skip_write = 1
			else:
				if (identifier && (read == 0 || logical)): value = js_runtime_named_eval(rt, node.children[1], env, target.text)
				else: value = js_runtime_eval_node(rt, node.children[1], env)
				js_value* assigning = js_frame_save(rt, node, 2)
				if (assigning != 0):
					js_frame_put(assigning, object)
					js_frame_put(assigning, old)
					js_frame_put(assigning, key_value)
					js_frame_set_int(assigning, 0, unresolvable)
					assigning.text = key
					return rt.undefined_value
				if (read && logical == 0 && rt.completion.status == 0):
					char* op = strclone(node.text)
					op[strlen(op) - 1] = 0
					value = js_runtime_binary(rt, op, old, value)
					free(op)
	if (rt.completion.status == 0 && key_value != 0 && key == 0): key = js_runtime_reference_key(rt, object, key_value)
	if (rt.completion.status == 0 && skip_write == 0):
		# A reference unresolvable before the right operand stays so in strict code.
		if (identifier && unresolvable && env.strict): js_runtime_fail(rt, 2, c"uninitialized or missing binding")
		else if (identifier): js_runtime_identifier_put(rt, env, target.text, value)
		else if (receiver != 0):
			if (js_runtime_write_receiver(rt, object, key, value, receiver) == 0 && rt.completion.status == 0): js_runtime_fail(rt, 2, c"property write rejected")
		else if (js_runtime_member_write(rt, object, key, value) == 0 && env.strict):
			js_runtime_fail(rt, 2, c"property write rejected")
	js_text_free(key)
	if (js_kind(node, c"update_postfix")): return old
	return value


js_value* js_runtime_call_code(js_runtime* rt, js_value* callable, js_value* receiver, list[js_value*] args, js_value* new_target, js_value** frame);


# Evaluates call arguments from child index start. Returns the index of the
# argument whose evaluation suspended (a generator resumes there), else 0.
int js_runtime_arguments_from(js_runtime* rt, js_node* node, js_value* env, list[js_value*] arguments, int start):
	for i in range(start, node.children.length):
		if (rt.completion.status != 0): break
		js_node* child = node.children[i]
		if (js_kind(child, c"spread")):
			js_value* value = js_runtime_eval_node(rt, child.children[0], env)
			if (rt.completion.status == 7): return i
			int index = 0
			while (js_runtime_compat_step(rt)):
				js_value* next = js_runtime_iter_next(rt, value, &index)
				if (next == 0): break
				arguments.push(next)
		else:
			js_value* value = js_runtime_eval_node(rt, child, env)
			if (rt.completion.status == 7): return i
			arguments.push(value)
	return 0


js_value* js_runtime_call_receiver(js_runtime* rt, js_value* callable, js_value* receiver, list[js_value*] args):
	if (callable.class_kind == 1 || callable.class_kind == 2):
		js_runtime_fail(rt, 2, c"class constructor cannot be invoked without new")
		return rt.undefined_value
	return js_runtime_call_code(rt, callable, receiver, args, rt.undefined_value, 0)


# A null receiver leaves this uninitialized (derived constructors). frame,
# when nonnull, receives the function environment.
js_value* js_runtime_call_code(js_runtime* rt, js_value* callable, js_value* receiver, list[js_value*] args, js_value* new_target, js_value** frame):
	if (callable.kind == 9):
		js_value* value = rt.undefined_value
		if (callable.host_receiver):
			js_host_receiver_function* callback = cast(js_host_receiver_function*, callable.host)
			value = callback(rt, callable.host_context, receiver, args)
		else:
			js_host_function* callback = cast(js_host_function*, callable.host)
			value = callback(rt, args)
		if (value == 0 || value.owner != rt):
			js_runtime_fail(rt, 2, c"host returned a foreign or null value")
			return rt.undefined_value
		return value
	if (callable.kind != 7):
		js_runtime_fail(rt, 2, c"value is not callable")
		return rt.undefined_value
	js_value* env = js_runtime_environment(rt, callable.parent)
	if (frame != 0): *frame = env
	if (env != rt.undefined_value):
		if (js_runtime_arrow_node(callable.code) == 0):
			# OrdinaryCallBindThis: sloppy functions see the global object for
			# undefined/null and a wrapper object for other primitives.
			if (callable.strict == 0 && receiver != 0 && (receiver.kind == 0 || receiver.kind == 1)): receiver = rt.global_object
			else if (callable.strict == 0 && receiver != 0 && js_runtime_object(receiver) == 0): receiver = js_runtime_to_object(rt, receiver)
			env.this_value = receiver
			env.this_scope = 1
			env.function_object = callable
			env.new_target = new_target
		env.variable_scope = 1
		env.strict = callable.strict
		env.code = callable.code
	js_node* parameters = callable.code.children[0]
	for i in range(parameters.children.length): js_runtime_pattern_declare(rt, parameters.children[i], env, 4, 0)
	js_arguments_prepare(rt, env, args, callable)
	for i in range(parameters.children.length):
		if (rt.completion.status != 0): break
		js_node* parameter = parameters.children[i]
		js_value* argument = rt.undefined_value
		if (js_kind(parameter, c"rest")):
			argument = js_runtime_alloc(rt, 6)
			for j in range(i, args.length): js_runtime_array_append(rt, argument, args[j])
		else if (i < args.length): argument = args[i]
		js_runtime_pattern_bind(rt, parameter, argument, env)
	# Generators and async functions evaluate their body as a coroutine.
	if (js_coroutine_kind_of(callable.code) != 0): return js_coroutine_call(rt, callable, env)
	js_node* body = callable.code.children[1]
	js_runtime_label* saved_label = rt.label
	rt.label = 0
	js_value* result = js_runtime_eval_node(rt, body, env)
	rt.label = saved_label
	if (js_runtime_arrow_node(callable.code) && js_kind(body, c"block") == 0): return result
	if (rt.completion.status == 1):
		rt.completion.status = 0
		return rt.completion.value
	return rt.undefined_value


# Arrays use a live length and strings yield Unicode code points (including
# lone surrogate code units). Every iteration has a fresh lexical binding.
# for await (async functions) awaits each next() result and the close.
js_value* js_runtime_for_of_save(js_runtime* rt, js_node* node, int phase, js_value* initial, js_value* iterable, js_value* iterator, js_value* scope, int index, js_value* closing):
	js_value* saved = js_frame_save(rt, node, phase)
	if (saved == 0): return 0
	js_frame_put(saved, initial)
	js_frame_put(saved, iterable)
	js_frame_put(saved, iterator)
	js_frame_put(saved, scope)
	js_frame_put(saved, closing)
	js_frame_set_int(saved, 0, index)
	return saved


js_value* js_runtime_for_of(js_runtime* rt, js_node* node, js_value* env):
	js_node* pattern = node.children[0]
	int is_async = js_kind(node, c"for_await_of")
	# var and assignment-target heads (js_runtime_head_assign) bind in env.
	int lexical = strcmp(node.text, c"let") == 0 || strcmp(node.text, c"const") == 0
	# Frame phases: 0 iterable expression, 1 body, 2 awaiting a next()
	# result, 3 awaiting an iterator close (for await only).
	js_value* frame = js_frame_resume(rt, node)
	int phase = 0
	js_value* initial = 0
	js_value* iterable = 0
	js_value* iterator = 0
	js_value* scope = 0
	int index = 0
	if (frame != 0):
		phase = frame.array_length
		initial = js_frame_get(frame, 0)
		iterable = js_frame_get(frame, 1)
		iterator = js_frame_get(frame, 2)
		scope = js_frame_get(frame, 3)
		index = js_frame_int(frame, 0)
	else:
		initial = env
		if (lexical):
			initial = js_runtime_environment(rt, env)
			js_runtime_pattern_declare(rt, pattern, initial, 1, 0)
		if (rt.completion.status != 0): return rt.undefined_value
	if (phase == 0):
		iterable = js_runtime_eval_node(rt, node.children[1], initial)
		if (js_runtime_for_of_save(rt, node, 0, initial, 0, 0, 0, 0, 0) != 0 || rt.completion.status != 0): return rt.undefined_value
		# Other objects use the iterator protocol (runtime_symbols.w); an abrupt
		# exit from the body closes the iterator.
		if (is_async):
			iterator = js_coroutine_async_iterator(rt, iterable)
			if (iterator == 0): return rt.undefined_value
		else if (iterable.kind != 4 && iterable.kind != 6):
			iterator = js_runtime_iterator_open(rt, iterable)
			if (iterator == 0): return rt.undefined_value
	js_value* result = rt.undefined_value
	while (rt.completion.status == 0 || phase == 3):
		if (phase == 3):
			js_coroutine_close_finish(rt, js_frame_get(frame, 4))
			break
		if (phase != 1):
			js_value* value = rt.undefined_value
			if (is_async):
				js_value* step = 0
				if (phase == 2): step = js_coroutine_received(rt)
				else:
					step = js_coroutine_iterator_next(rt, iterator, 0)
					if (rt.completion.status == 0): js_coroutine_await(rt, step)
					if (js_runtime_for_of_save(rt, node, 2, initial, iterable, iterator, 0, 0, 0) != 0): return rt.undefined_value
				if (rt.completion.status != 0): break
				if (js_runtime_object(step) == 0):
					js_runtime_fail(rt, 2, c"iterator result is not an object")
					break
				js_value* done = js_runtime_get(rt, step, c"done")
				if (rt.completion.status != 0 || js_runtime_truth(done)): break
				value = js_runtime_get(rt, step, c"value")
				if (rt.completion.status != 0): break
			else if (iterator != 0):
				value = js_runtime_iterator_step(rt, iterator)
				if (value == 0): break
			else if (iterable.kind == 6):
				if (index >= iterable.array_length): break
				char* key = itoa(index)
				value = js_runtime_get(rt, iterable, key)
				free(key)
				index = index + 1
			else:
				if (index >= iterable.text.units.length): break
				js_text* text = js_text_new()
				int unit = iterable.text.units[index]
				text.units.push(unit)
				index = index + 1
				if (unit >= 55296 && unit <= 56319 && index < iterable.text.units.length):
					int low = iterable.text.units[index]
					if (low >= 56320 && low <= 57343):
						text.units.push(low)
						index = index + 1
				value = js_runtime_string(rt, text)
				js_text_free(text)
			scope = env
			if (lexical):
				scope = js_runtime_environment(rt, env)
				js_runtime_pattern_declare(rt, pattern, scope, 1, strcmp(node.text, c"const") == 0)
				js_runtime_pattern_bind(rt, pattern, value, scope)
			else: js_runtime_head_assign(rt, node, value, env)
			if (rt.completion.status != 0):
				if (rt.completion.status < 5 && iterator != 0):
					if (is_async):
						js_value* closing = js_coroutine_close_begin(rt, iterator)
						if (closing != 0 && js_runtime_for_of_save(rt, node, 3, initial, iterable, iterator, scope, index, closing) != 0): return rt.undefined_value
					else: js_runtime_iterator_close(rt, iterator)
				break
		phase = 0
		js_value* body_value = js_runtime_eval_node(rt, node.children[2], scope)
		if (js_runtime_for_of_save(rt, node, 1, initial, iterable, iterator, scope, index, 0) != 0): return rt.undefined_value
		if (rt.empty == 0): result = body_value
		int exiting = 0
		if (rt.completion.status == 3 && rt.jump_target == 0):
			rt.completion.status = 0
			exiting = 1
		if (rt.completion.status == 4 && (rt.jump_target == 0 || rt.jump_target == node)):
			rt.completion.status = 0
			rt.jump_target = 0
		if (rt.completion.status != 0 && rt.completion.status < 5): exiting = 1
		if (exiting && iterator != 0):
			if (is_async):
				js_value* closing = js_coroutine_close_begin(rt, iterator)
				if (closing != 0 && js_runtime_for_of_save(rt, node, 3, initial, iterable, iterator, scope, index, closing) != 0): return rt.undefined_value
			else: js_runtime_iterator_close(rt, iterator)
		if (exiting): break
	rt.empty = 0
	return result


# The initializer and each iteration have distinct let environments. In
# particular a closure created by the initializer cannot observe body writes.
js_value* js_runtime_iteration(js_runtime* rt, js_value* scope):
	js_value* next = js_runtime_environment(rt, scope.parent)
	for i in range(scope.properties.length):
		if (rt.completion.status != 0): break
		js_value* binding = scope.properties[i]
		js_runtime_put(rt, next, binding.key, binding.value)
		js_value* copy = js_runtime_property(next, binding.key)
		if (copy != 0):
			copy.immutable = binding.immutable
			copy.initialized = binding.initialized
	return next


js_value* js_runtime_loop_save(js_runtime* rt, js_node* node, int phase, js_value* scope, int first):
	js_value* saved = js_frame_save(rt, node, phase)
	if (saved == 0): return 0
	saved.parent = scope
	js_frame_set_int(saved, 0, first)
	return saved


# Frame phases (generators): 0 for initializer, 1 condition, 2 body, 3 for
# update. The frame keeps the iteration scope and the do-while first flag.
js_value* js_runtime_loop(js_runtime* rt, js_node* node, js_value* env):
	int is_for = js_kind(node, c"for")
	int is_do = js_kind(node, c"do_while")
	js_node* condition = node.children[0]
	js_node* body = node.children[1]
	js_value* scope = env
	int lexical = 0
	int first = 1
	js_value* frame = js_frame_resume(rt, node)
	int phase = 0
	if (frame != 0):
		phase = frame.array_length
		scope = frame.parent
		first = js_frame_int(frame, 0)
	if (is_for):
		condition = node.children[1]
		body = node.children[3]
		js_node* init = node.children[0]
		lexical = js_kind(init, c"variable") && strcmp(init.text, c"let") == 0
		if (phase == 0):
			if (frame == 0 && js_kind(init, c"variable") && strcmp(init.text, c"var") != 0):
				scope = js_runtime_environment(rt, env)
				# A temporary borrowed wrapper drives the ordinary TDZ declaration pass.
				js_node* wrapper = js_node_new(c"block", c"")
				js_node_add(wrapper, init)
				js_runtime_declare(rt, wrapper, scope)
				wrapper.children.pop()
				js_node_free(wrapper)
			js_runtime_eval_node(rt, init, scope)
			if (js_runtime_loop_save(rt, node, 0, scope, first) != 0): return rt.undefined_value
			if (lexical && rt.completion.status == 0): scope = js_runtime_iteration(rt, scope)
			phase = 1
	js_value* result = rt.undefined_value
	while (rt.completion.status == 0):
		if (phase != 3):
			if (phase <= 1 && (is_do == 0 || first == 0) && js_kind(condition, c"empty") == 0):
				js_value* test = js_runtime_eval_node(rt, condition, scope)
				if (js_runtime_loop_save(rt, node, 1, scope, first) != 0): return rt.undefined_value
				if (rt.completion.status != 0 || js_runtime_truth(test) == 0): break
			first = 0
			js_value* body_value = js_runtime_eval_node(rt, body, scope)
			if (js_runtime_loop_save(rt, node, 2, scope, first) != 0): return rt.undefined_value
			if (rt.empty == 0): result = body_value
			if (rt.completion.status == 3 && rt.jump_target == 0):
				rt.completion.status = 0
				break
			if (rt.completion.status == 4 && (rt.jump_target == 0 || rt.jump_target == node)):
				rt.completion.status = 0
				rt.jump_target = 0
			if (rt.completion.status != 0): break
		if (is_for):
			if (lexical && phase != 3): scope = js_runtime_iteration(rt, scope)
			js_runtime_eval_node(rt, node.children[2], scope)
			if (js_runtime_loop_save(rt, node, 3, scope, first) != 0): return rt.undefined_value
		phase = 0
	rt.empty = 0
	return result


# Reformat the shortest round-tripping decimal into ECMAScript's decimal /
# exponent thresholds, without converting through a word-sized integer.
char* js_runtime_number_text(float64 number):
	if (f64is_nan(number)): return strclone(c"NaN")
	if (number == 0.0): return strclone(c"0")
	float64 infinity = float64_from_bits(0x7ff << 52)
	if (number == infinity): return strclone(c"Infinity")
	if (number == -infinity): return strclone(c"-Infinity")
	char* raw = f64toa(number)
	string_builder* digits = string_new()
	int i = 0
	int negative = raw[0] == '-'
	if (negative): i = 1
	int point = -1
	while (raw[i] != 0 && raw[i] != 'e'):
		if (raw[i] == '.'): point = digits.length
		else: string_append_char(digits, raw[i])
		i = i + 1
	if (point < 0): point = digits.length
	if (raw[i] == 'e'):
		i = i + 1
		if (raw[i] == '+'): i = i + 1
		point = point + atoi(raw + i)
	int start = 0
	while (start < digits.length - 1 && digits.data[start] == '0'):
		start = start + 1
		point = point - 1
	int end = digits.length
	while (end > start + 1 && digits.data[end - 1] == '0'): end = end - 1
	int count = end - start
	string_builder* out = string_new()
	if (negative): string_append_char(out, '-')
	if (point > 0 && point <= 21):
		for j in range(point):
			if (j < count): string_append_char(out, digits.data[start + j])
			else: string_append_char(out, '0')
		if (point < count):
			string_append_char(out, '.')
			string_append_bytes(out, digits.data + start + point, count - point)
	else if (point <= 0 && point > -6):
		string_append(out, c"0.")
		for j in range(-point): string_append_char(out, '0')
		string_append_bytes(out, digits.data + start, count)
	else:
		string_append_char(out, digits.data[start])
		if (count > 1):
			string_append_char(out, '.')
			string_append_bytes(out, digits.data + start + 1, count - 1)
		string_append_char(out, 'e')
		if (point > 0): string_append_char(out, '+')
		char* exponent = itoa(point - 1)
		string_append(out, exponent)
		free(exponent)
	free(raw)
	string_free(digits)
	char* result = out.data
	free(out)
	return result


js_text* js_runtime_primitive_text(js_runtime* rt, js_value* value):
	if (value.kind == 4): return js_text_clone(value.text)
	char* raw = c"undefined"
	if (value.kind == 1): raw = c"null"
	if (value.kind == 2):
		raw = c"false"
		if (js_runtime_truth(value)): raw = c"true"
	if (value.kind == 3): raw = js_runtime_number_text(value.number)
	if (value.kind == 10): raw = js_bigint_text(value)
	if (value.kind > 4 && value.kind != 10): return js_runtime_to_text(rt, value)
	js_text* result = js_runtime_key(raw)
	if (value.kind == 3 || value.kind == 10): free(raw)
	return result


# Convert raw template text into a quoted token for the shared UTF-16 decoder.
# Raw CR and CRLF normalize to LF; escaped line terminators disappear.
js_text* js_runtime_template_text(char* raw):
	string_builder* quoted = string_new()
	string_append_char(quoted, 34)
	int i = 0
	while (raw[i] != 0):
		int ch = raw[i]
		if (ch == 92):
			int width = js_string_escape(raw, i)
			if (width == 0):
				string_free(quoted)
				return 0
			string_append_bytes(quoted, raw + i, width)
			i = i + width
			continue
		if (ch == 34): string_append_char(quoted, 92)
		if (ch == 13 || ch == 10):
			string_append(quoted, c"\\n")
			if (ch == 13 && raw[i + 1] == 10): i = i + 1
		else: string_append_char(quoted, ch)
		i = i + 1
	string_append_char(quoted, 34)
	js_text* result = js_text_decode(quoted.data, quoted.length)
	string_free(quoted)
	return result


js_value* js_runtime_template(js_runtime* rt, js_node* node, js_value* env):
	# A resumed template keeps its joined prefix (frame text) and part index.
	js_value* frame = js_frame_resume(rt, node)
	js_text* joined = 0
	int start = 0
	if (frame != 0):
		joined = js_text_clone(frame.text)
		start = frame.array_length
	else: joined = js_text_new()
	for i in range(start, node.children.length):
		js_node* part = node.children[i]
		js_text* text = 0
		if (js_kind(part, c"template_text")): text = js_runtime_template_text(part.text)
		else:
			js_value* value = js_runtime_eval_node(rt, part, env)
			js_value* saved = js_frame_save(rt, node, i)
			if (saved != 0):
				saved.text = joined
				return rt.undefined_value
			if (rt.completion.status == 0): text = js_runtime_primitive_text(rt, value)
		if (text == 0): js_runtime_fail(rt, 6, c"unsupported template conversion")
		else if (text.units.length > rt.max_properties - joined.units.length): js_runtime_fail(rt, 5, c"JavaScript string length limit")
		if (rt.completion.status == 0):
			for j in range(text.units.length): joined.units.push(text.units[j])
		js_text_free(text)
		if (rt.completion.status != 0): break
	js_value* result = rt.undefined_value
	if (rt.completion.status == 0): result = js_runtime_string(rt, joined)
	js_text_free(joined)
	return result


js_value* js_runtime_eval_impl(js_runtime* rt, js_node* node, js_value* env):
	if (js_kind(node, c"bigint")): return js_bigint_literal(rt, node.text)
	int count = node.children.length
	if (js_kind(node, c"label")):
		js_runtime_label label
		label.node = node
		label.parent = rt.label
		rt.label = &label
		js_value* value = js_runtime_eval_node(rt, node.children[0], env)
		rt.label = label.parent
		if (rt.completion.status == 3 && rt.jump_target == node):
			rt.completion.status = 0
			rt.jump_target = 0
		return value
	if (js_kind(node, c"try")):
		# Frame phases (generators): 0 try block, 1 catch block (scope in
		# parent), 2 finally block with the completion it will restore.
		js_value* frame = js_frame_resume(rt, node)
		int phase = 0
		if (frame != 0): phase = frame.array_length
		js_value* value = rt.undefined_value
		js_node* handler = node.children[1]
		if (phase == 0):
			value = js_runtime_eval_node(rt, node.children[0], env)
			if (js_frame_save(rt, node, 0) != 0): return rt.undefined_value
		if (phase == 1 || (phase == 0 && rt.completion.status == 2 && js_kind(handler, c"catch"))):
			js_node* handler_body = handler.children[handler.children.length - 1]
			js_value* scope = 0
			if (phase == 1): scope = frame.parent
			else:
				js_value* exception = rt.completion.value
				rt.completion.status = 0
				rt.completion.message = c""
				scope = js_runtime_environment(rt, env)
				if (strlen(handler.text) != 0):
					# Simple catch parameters are marked for eval (Annex B.3.5).
					scope.builtin_state = 9
					js_runtime_set(rt, scope, handler.text, exception)
				else if (handler.children.length == 2):
					# catch (pattern): a destructured parameter in the catch scope.
					js_runtime_pattern_declare(rt, handler.children[0], scope, 1, 0)
					js_runtime_pattern_bind(rt, handler.children[0], exception, scope)
			value = js_runtime_eval_node(rt, handler_body, scope)
			js_value* caught = js_frame_save(rt, node, 1)
			if (caught != 0):
				caught.parent = scope
				return rt.undefined_value
		# Resource/unsupported failures and suspensions are terminal here,
		# not catchable exceptions.
		if ((phase == 2 || rt.completion.status < 5) && js_kind(node.children[2], c"empty") == 0):
			int saved_status = rt.completion.status
			js_value* saved_value = rt.completion.value
			char* saved_message = rt.completion.message
			js_node* saved_target = rt.jump_target
			if (phase == 2):
				saved_status = js_frame_int(frame, 0)
				saved_value = js_frame_get(frame, 0)
				saved_message = cast(char*, js_frame_int(frame, 1))
				saved_target = cast(js_node*, js_frame_int(frame, 2))
				value = js_frame_get(frame, 1)
			rt.jump_target = 0
			rt.completion.status = 0
			js_value* final_value = js_runtime_eval_node(rt, node.children[2], env)
			js_value* finishing = js_frame_save(rt, node, 2)
			if (finishing != 0):
				js_frame_set_int(finishing, 0, saved_status)
				js_frame_set_int(finishing, 1, cast(int, saved_message))
				js_frame_set_int(finishing, 2, cast(int, saved_target))
				js_frame_put(finishing, saved_value)
				js_frame_put(finishing, value)
				return rt.undefined_value
			if (rt.completion.status == 0):
				rt.completion.status = saved_status
				rt.completion.value = saved_value
				rt.completion.message = saved_message
				rt.jump_target = saved_target
			else: value = final_value
		rt.empty = 0
		return value
	if (js_kind(node, c"template")): return js_runtime_template(rt, node, env)
	if (js_kind(node, c"empty")):
		rt.empty = 1
		return rt.undefined_value
	if (js_kind(node, c"number")):
		int consumed = 0
		float64 number = js_runtime_numeric_literal(node.text, &consumed)
		if (consumed != strlen(node.text)):
			js_runtime_fail(rt, 6, c"only decimal number literals are in the runtime subset")
			return rt.undefined_value
		return js_runtime_number(rt, number)
	if (js_kind(node, c"string") || js_kind(node, c"string_non_directive")):
		js_text* text = js_runtime_key(node.text)
		js_value* value = js_runtime_string(rt, text)
		js_text_free(text)
		return value
	if (js_kind(node, c"string_utf16")): return js_runtime_string(rt, node.string_units)
	if (js_kind(node, c"regex")): return js_regexp_literal_value(rt, node.text)
	if (js_kind(node, c"literal")):
		if (strcmp(node.text, c"this") == 0):
			js_value* scope = env
			while (scope != 0):
				if (scope.this_value != 0):
					if (scope.strict == 0 && js_runtime_object(scope.this_value) == 0 && scope.this_value.kind != 8):
						js_runtime_fail(rt, 6, c"sloppy receiver conversion is outside the runtime subset")
						return rt.undefined_value
					return scope.this_value
				if (scope.this_scope):
					js_runtime_fail(rt, 2, c"this is not initialized before super()")
					return rt.undefined_value
				scope = scope.parent
			js_runtime_fail(rt, 6, c"global this is outside the runtime subset")
			return rt.undefined_value
		if (strcmp(node.text, c"null") == 0): return js_runtime_alloc(rt, 1)
		return js_runtime_boolean(rt, strcmp(node.text, c"true") == 0)
	if (js_kind(node, c"identifier")):
		js_value* property = js_runtime_binding(env, node.text)
		if (property == 0 || property.initialized == 0):
			js_runtime_fail(rt, 2, c"uninitialized or missing binding")
			return rt.undefined_value
		return js_runtime_binding_value(rt, property)
	if (js_kind(node, c"function_expression") || js_kind(node, c"arrow") || js_kind(node, c"async_arrow") || js_kind(node, c"generator_function_expression") || js_kind(node, c"async_function_expression") || js_kind(node, c"async_generator_function_expression")): return js_runtime_function(rt, node, env)
	if (js_kind(node, c"yield")): return js_coroutine_yield(rt, node, env)
	if (js_kind(node, c"await")): return js_coroutine_await_node(rt, node, env)
	if (js_kind(node, c"generator_function") || js_kind(node, c"async_function") || js_kind(node, c"async_generator_function")):
		rt.empty = 1
		return rt.undefined_value
	if (js_kind(node, c"class") || js_kind(node, c"class_expression")): return js_runtime_class(rt, node, env)
	if (js_kind(node, c"new_target")): return js_runtime_new_target(rt, env)
	if (js_kind(node, c"function")):
		js_annexb_evaluate(rt, node, env)
		rt.empty = 1
		return rt.undefined_value
	if (js_kind(node, c"program") || js_kind(node, c"block")):
		# A resumed block keeps its scope and statement index (frame phase).
		js_value* frame = js_frame_resume(rt, node)
		js_value* scope = env
		int start = 0
		if (frame != 0):
			scope = frame.parent
			start = frame.array_length
		else:
			if (js_kind(node, c"program")): scope.strict = js_runtime_strict_body(node)
			if (js_kind(node, c"block") && (env.code == 0 || env.code.children[1] != node)): scope = js_runtime_environment(rt, env)
			if (scope.variable_scope): js_runtime_var_declare(rt, node, scope, 0)
			if (rt.completion.status == 0): js_runtime_declare(rt, node, scope)
			if (rt.completion.status == 0 && scope.variable_scope): js_runtime_var_declare(rt, node, scope, 1)
			if (rt.completion.status == 0 && scope.variable_scope): js_annexb_declare(rt, node, scope)
		js_value* result = rt.undefined_value
		int empty = 1
		for i in range(start, count):
			if (rt.completion.status != 0): break
			js_value* value = js_runtime_eval_node(rt, node.children[i], scope)
			js_value* saved = js_frame_save(rt, node, i)
			if (saved != 0):
				saved.parent = scope
				return rt.undefined_value
			if (rt.empty == 0):
				result = value
				empty = 0
		rt.empty = empty
		return result
	if (js_kind(node, c"variable")):
		js_value* frame = js_frame_resume(rt, node)
		int start = 0
		if (frame != 0): start = frame.array_length
		for i in range(start, count):
			js_node* declaration = node.children[i]
			if (strcmp(node.text, c"var") == 0 && declaration.children.length == 1): continue
			js_value* value = rt.undefined_value
			if (declaration.children.length == 2 && js_kind(declaration.children[0], c"identifier")): value = js_runtime_named_eval(rt, declaration.children[1], env, declaration.children[0].text)
			else if (declaration.children.length == 2): value = js_runtime_eval_node(rt, declaration.children[1], env)
			if (js_frame_save(rt, node, i) != 0): return rt.undefined_value
			if (rt.completion.status != 0): break
			js_runtime_pattern_bind(rt, declaration.children[0], value, env)
		rt.empty = 1
		return rt.undefined_value
	if (js_kind(node, c"expression_statement")):
		js_value* value = js_runtime_eval_node(rt, node.children[0], env)
		rt.empty = 0
		return value
	if (js_kind(node, c"return") || js_kind(node, c"throw")):
		# return in an async generator awaits its operand (frame phase 1).
		js_value* frame = js_frame_resume(rt, node)
		js_value* value = rt.undefined_value
		if (frame != 0 && frame.array_length == 1): value = js_coroutine_received(rt)
		else:
			if (count > 0): value = js_runtime_eval_node(rt, node.children[0], env)
			if (js_frame_save(rt, node, 0) != 0): return rt.undefined_value
			if (rt.completion.status == 0 && count > 0 && js_kind(node, c"return") && js_coroutine_async_generator_code(env)):
				js_coroutine_await(rt, value)
				if (js_frame_save(rt, node, 1) != 0): return rt.undefined_value
		if (rt.completion.status == 0):
			rt.completion.status = 1
			if (js_kind(node, c"throw")):
				rt.completion.status = 2
				rt.completion.message = c"JavaScript exception"
			rt.completion.value = value
		return value
	if (js_kind(node, c"break") || js_kind(node, c"continue")):
		rt.completion.status = 3
		if (js_kind(node, c"continue")): rt.completion.status = 4
		rt.jump_target = 0
		if (strlen(node.text) != 0):
			js_runtime_label* label = rt.label
			while (label != 0 && strcmp(label.node.text, node.text) != 0): label = label.parent
			# Validated source guarantees an enclosing target in this function.
			if (label != 0):
				rt.jump_target = label.node
				if (rt.completion.status == 4):
					while (js_kind(rt.jump_target, c"label")): rt.jump_target = rt.jump_target.children[0]
		rt.empty = 1
		return rt.undefined_value
	if ((js_kind(node, c"binary") || js_kind(node, c"conditional")) && js_sequence_applies(node)): return js_runtime_sequence(rt, node, env)
	if (js_kind(node, c"if") || js_kind(node, c"conditional")):
		# Frame phase: 0 condition, 1 consequent, 2 alternative.
		js_value* frame = js_frame_resume(rt, node)
		int branch = 0
		if (frame != 0): branch = frame.array_length
		if (branch == 0):
			js_value* condition = js_runtime_eval_node(rt, node.children[0], env)
			if (js_frame_save(rt, node, 0) != 0 || rt.completion.status != 0): return rt.undefined_value
			branch = 3
			if (js_runtime_truth(condition)): branch = 1
			else if (count == 3): branch = 2
		js_value* value = rt.undefined_value
		if (branch == 1 || branch == 2): value = js_runtime_eval_node(rt, node.children[branch], env)
		if (js_frame_save(rt, node, branch) != 0): return rt.undefined_value
		rt.empty = 0
		return value
	if (js_kind(node, c"for_of") || js_kind(node, c"for_await_of")): return js_runtime_for_of(rt, node, env)
	if (js_kind(node, c"for_in")): return js_runtime_for_in(rt, node, env)
	if (js_kind(node, c"switch")): return js_runtime_switch(rt, node, env)
	if (js_kind(node, c"while") || js_kind(node, c"do_while") || js_kind(node, c"for")): return js_runtime_loop(rt, node, env)
	if (js_kind(node, c"assignment") || js_kind(node, c"update_prefix") || js_kind(node, c"update_postfix")): return js_runtime_assign(rt, node, env)
	if (js_kind(node, c"binary")):
		# Frame phase 1 resumes the right operand with the saved left value.
		js_value* frame = js_frame_resume(rt, node)
		js_value* left = 0
		if (frame != 0 && frame.array_length == 1): left = js_frame_get(frame, 0)
		else:
			left = js_runtime_eval_node(rt, node.children[0], env)
			if (js_frame_save(rt, node, 0) != 0 || rt.completion.status != 0): return rt.undefined_value
			if (strcmp(node.text, c"&&") == 0 && js_runtime_truth(left) == 0): return left
			if (strcmp(node.text, c"||") == 0 && js_runtime_truth(left)): return left
			if (strcmp(node.text, c"??") == 0 && left.kind != 0 && left.kind != 1): return left
		js_value* right = js_runtime_eval_node(rt, node.children[1], env)
		js_value* saved = js_frame_save(rt, node, 1)
		if (saved != 0):
			js_frame_put(saved, left)
			return rt.undefined_value
		if (rt.completion.status != 0): return rt.undefined_value
		if (strcmp(node.text, c"&&") == 0 || strcmp(node.text, c"||") == 0 || strcmp(node.text, c"??") == 0 || strcmp(node.text, c",") == 0): return right
		if (strcmp(node.text, c"instanceof") == 0): return js_runtime_instanceof(rt, left, right)
		if (strcmp(node.text, c"in") == 0): return js_runtime_in_operator(rt, left, right)
		return js_runtime_binary(rt, node.text, left, right)
	if (js_kind(node, c"unary") && strcmp(node.text, c"delete") == 0): return js_runtime_delete_operator(rt, node.children[0], env)
	if (js_kind(node, c"unary")):
		js_node* operand = node.children[0]
		js_value* value = rt.undefined_value
		int missing_typeof = strcmp(node.text, c"typeof") == 0 && js_kind(operand, c"identifier") && js_runtime_binding(env, operand.text) == 0
		if (missing_typeof == 0): value = js_runtime_eval_node(rt, operand, env)
		if (rt.completion.status != 0): return rt.undefined_value
		if (strcmp(node.text, c"typeof") == 0):
			char* name = c"object"
			if (value.kind == 0): name = c"undefined"
			else if (value.kind == 2): name = c"boolean"
			else if (value.kind == 3): name = c"number"
			else if (value.kind == 4): name = c"string"
			else if (value.kind == 10): name = c"bigint"
			else if (value.kind == 11): name = c"symbol"
			else if (value.kind == 7 || value.kind == 9): name = c"function"
			js_text* text = js_runtime_key(name)
			js_value* result = js_runtime_string(rt, text)
			js_text_free(text)
			return result
		if (strcmp(node.text, c"!") == 0): return js_runtime_boolean(rt, js_runtime_truth(value) == 0)
		if (strcmp(node.text, c"void") == 0): return rt.undefined_value
		if (strcmp(node.text, c"+") == 0):
			if (value.kind == 3): return value
			return js_runtime_number(rt, js_runtime_to_number(rt, value))
		value = js_numeric_value(rt, value)
		if (rt.completion.status != 0): return rt.undefined_value
		if (strcmp(node.text, c"~") == 0): return js_numeric_not(rt, value)
		if (value.kind == 10): return js_bigint_negate(rt, value)
		return js_runtime_number(rt, -value.number)
	if (js_kind(node, c"optional_chain")):
		int skipped = 0
		js_value* receiver = rt.undefined_value
		return js_runtime_chain(rt, node.children[0], env, &skipped, &receiver)
	if (js_kind(node, c"member") || js_kind(node, c"computed_member")):
		if (js_kind(node.children[0], c"super")):
			js_value* this_value = rt.undefined_value
			return js_runtime_super_member(rt, node, env, &this_value)
		# Frame phase 1 resumes a computed key with the saved object.
		js_value* frame = js_frame_resume(rt, node)
		js_value* object = 0
		if (frame != 0 && frame.array_length == 1): object = js_frame_get(frame, 0)
		else:
			object = js_runtime_eval_node(rt, node.children[0], env)
			if (js_frame_save(rt, node, 0) != 0): return rt.undefined_value
		js_text* key = js_runtime_member_key_of(rt, node, env, object)
		js_value* saved = js_frame_save(rt, node, 1)
		if (saved != 0):
			js_frame_put(saved, object)
			return rt.undefined_value
		js_value* value = js_runtime_member_read(rt, object, key)
		js_text_free(key)
		return value
	if (js_kind(node, c"array") || js_kind(node, c"object")):
		int kind = 5
		if (js_kind(node, c"array")): kind = 6
		# A resumed literal keeps the partially built object (frame slot 0), the
		# element index (phase) and, after a computed key, the key (frame text).
		js_value* frame = js_frame_resume(rt, node)
		js_value* object = 0
		int start = 0
		js_text* resumed_key = 0
		if (frame != 0):
			object = js_frame_get(frame, 0)
			start = frame.array_length
			if (frame.text != 0): resumed_key = js_text_clone(frame.text)
		else: object = js_runtime_alloc(rt, kind)
		for i in range(start, count):
			if (rt.completion.status != 0): break
			if (js_kind(node.children[i], c"spread")):
				js_value* spread = js_runtime_eval_node(rt, node.children[i].children[0], env)
				js_value* spreading = js_frame_save(rt, node, i)
				if (spreading != 0):
					js_frame_put(spreading, object)
					return rt.undefined_value
				if (rt.completion.status != 0): break
				if (kind == 6):
					int index = 0
					while (js_runtime_compat_step(rt)):
						js_value* item = js_runtime_iter_next(rt, spread, &index)
						if (item == 0): break
						js_runtime_array_append(rt, object, item)
				else:
					for j in range(spread.properties.length):
						js_value* property = spread.properties[j]
						if (property.enumerable == 0): continue
						if (js_runtime_compat_step(rt) == 0): break
						js_value* item = js_runtime_member_read(rt, spread, property.key)
						if (rt.completion.status == 0): js_runtime_member_write(rt, object, property.key, item)
				continue
			js_text* key = 0
			js_value* value = rt.undefined_value
			# Array holes (elisions) extend the length without a property.
			if (kind == 6 && js_kind(node.children[i], c"empty")):
				object.array_length = object.array_length + 1
				continue
			if (kind == 6):
				char* index = itoa(object.array_length)
				key = js_runtime_key(index)
				free(index)
				value = js_runtime_eval_node(rt, node.children[i], env)
				js_value* element = js_frame_save(rt, node, i)
				if (element != 0):
					js_frame_put(element, object)
					js_text_free(key)
					return rt.undefined_value
			else:
				js_node* property = node.children[i]
				if (resumed_key != 0):
					key = resumed_key
					resumed_key = 0
				else if (js_kind(property, c"computed_property") || (js_kind(property, c"method") && js_kind(property.children[0], c"computed_key"))):
					js_node* expression = property.children[0]
					if (js_kind(property, c"method")): expression = expression.children[0]
					js_value* name = js_runtime_eval_node(rt, expression, env)
					js_value* naming = js_frame_save(rt, node, i)
					if (naming != 0):
						js_frame_put(naming, object)
						return rt.undefined_value
					if (rt.completion.status != 0): break
					key = js_runtime_property_key(rt, name)
					if (key == 0): break
				else if (js_kind(property, c"method")): key = js_runtime_key(property.children[0].text)
				else: key = js_runtime_key(property.text)
				if (js_kind(property, c"method") && strcmp(property.text, c"method") == 0):
					# Generator and async methods: ordinary enumerable data
					# properties whose [[HomeObject]] is the literal.
					js_value* routine = js_runtime_eval_node(rt, property.children[1], env)
					if (rt.completion.status == 0):
						routine.home_object = object
						js_runtime_coroutine_method_name(rt, routine, key)
						js_runtime_delete(rt, object, key)
						js_runtime_define_data(rt, object, key, routine, 1, 1, 1)
					js_text_free(key)
					continue
				if (js_kind(property, c"method")):
					# Object literal get/set accessors: enumerable, configurable,
					# merged with an existing accessor of the same key.
					js_value* routine = js_runtime_eval_node(rt, property.children[1], env)
					if (rt.completion.status == 0):
						js_value* existing = js_runtime_property(object, key)
						js_value* getter = 0
						js_value* setter = 0
						if (existing != 0 && existing.accessor):
							getter = existing.getter
							setter = existing.setter
						if (strcmp(property.text, c"get") == 0): getter = routine
						else: setter = routine
						js_runtime_delete(rt, object, key)
						js_runtime_define_accessor(rt, object, key, getter, setter, 1, 1)
					js_text_free(key)
					continue
				if (js_kind(property, c"computed_property")):
					value = js_runtime_eval_node(rt, property.children[1], env)
					js_value* valuing = js_frame_save(rt, node, i)
					if (valuing != 0):
						js_frame_put(valuing, object)
						valuing.text = key
						return rt.undefined_value
				else if (js_kind(property, c"property_shorthand")):
					js_value* binding = js_runtime_binding(env, property.text)
					if (binding == 0 || binding.initialized == 0): js_runtime_fail(rt, 2, c"uninitialized or missing binding")
					else: value = js_runtime_binding_value(rt, binding)
				else:
					value = js_runtime_eval_node(rt, property.children[0], env)
					js_value* valuing = js_frame_save(rt, node, i)
					if (valuing != 0):
						js_frame_put(valuing, object)
						js_text_free(key)
						return rt.undefined_value
			# Object literals use CreateDataProperty, never an inherited setter.
			if (rt.completion.status == 0 && kind == 5): js_runtime_define_data(rt, object, key, value, 1, 1, 1)
			else if (rt.completion.status == 0): js_runtime_member_write(rt, object, key, value)
			js_text_free(key)
		js_text_free(resumed_key)
		return object
	if (js_kind(node, c"call") || js_kind(node, c"construct")):
		# Frame phases: 0 callee (or member object), 1 computed callee key,
		# 2 arguments from the child index in int slot 0. Slots hold the
		# receiver, the callee and the arguments evaluated so far.
		js_value* frame = js_frame_resume(rt, node)
		int phase = 0
		js_node* target = node.children[0]
		js_value* receiver = rt.undefined_value
		js_value* callable = rt.undefined_value
		list[js_value*] arguments = new list[js_value*]
		int argument = 1
		if (frame != 0):
			phase = frame.array_length
			receiver = js_frame_get(frame, 0)
			callable = js_frame_get(frame, 1)
			argument = js_frame_int(frame, 0)
			for j in range(2, frame.reactions.length): arguments.push(frame.reactions[j])
		if (js_kind(target, c"super") && js_kind(node, c"call")):
			__w_list_free(cast(__w_list*, arguments))
			return js_runtime_super_call(rt, node, env)
		if (phase < 2):
			if ((js_kind(target, c"member") || js_kind(target, c"computed_member")) && js_kind(target.children[0], c"super")): callable = js_runtime_super_member(rt, target, env, &receiver)
			else if (js_kind(target, c"member") || js_kind(target, c"computed_member")):
				if (phase == 0): receiver = js_runtime_eval_node(rt, target.children[0], env)
				if (rt.completion.status == 7): phase = 0
				else if (rt.completion.status == 0):
					js_text* key = js_runtime_member_key_of(rt, target, env, receiver)
					phase = 1
					if (rt.completion.status == 0): callable = js_runtime_member_read(rt, receiver, key)
					js_text_free(key)
			else if (js_kind(target, c"optional_chain")):
				int skipped = 0
				callable = js_runtime_chain(rt, target.children[0], env, &skipped, &receiver)
			else: callable = js_runtime_eval_node(rt, target, env)
		if (rt.completion.status == 0):
			phase = 2
			argument = js_runtime_arguments_from(rt, node, env, arguments, argument)
		js_value* saved = js_frame_save(rt, node, phase)
		if (saved != 0):
			js_frame_set_int(saved, 0, argument)
			js_frame_put(saved, receiver)
			js_frame_put(saved, callable)
			for j in range(arguments.length): js_frame_put(saved, arguments[j])
			__w_list_free(cast(__w_list*, arguments))
			return rt.undefined_value
		js_value* result = rt.undefined_value
		if (rt.completion.status == 0):
			if (js_kind(node, c"construct")): result = js_runtime_construct(rt, callable, arguments, callable)
			else if (callable == rt.eval_function && js_kind(target, c"identifier") && strcmp(target.text, c"eval") == 0): result = js_runtime_direct_eval(rt, node, env, arguments)
			else: result = js_runtime_call_receiver(rt, callable, receiver, arguments)
		__w_list_free(cast(__w_list*, arguments))
		return result
	js_runtime_fail(rt, 6, c"unsupported AST node")
	return rt.undefined_value


js_value* js_runtime_eval_node(js_runtime* rt, js_node* node, js_value* env):
	if (rt.completion.status != 0): return rt.undefined_value
	if (rt.remaining <= 0 || rt.depth >= rt.max_depth):
		js_runtime_fail(rt, 5, c"JavaScript execution limit")
		return rt.undefined_value
	rt.remaining = rt.remaining - 1
	rt.completion.steps = rt.completion.steps + 1
	rt.depth = rt.depth + 1
	rt.empty = 0
	js_value* value = js_runtime_eval_impl(rt, node, env)
	rt.depth = rt.depth - 1
	return value


# Nonzero while preflight is inside a class method body (arrows included),
# where super has a [[HomeObject]]. Ordinary functions reset it.
int js_runtime_super_allowed = 0
# The coroutine kind of the function preflight is inside (runtime_coroutines.w):
# yield needs a generator body, await and for await an async one.
int js_runtime_coroutine_context = 0


# Shape validity is established by lowering. Preflight rejects unsupported
# syntax before execution, so unsupported syntax cannot leave partial effects.
int js_runtime_supported(js_node* node):
	char* kind = node.kind
	int supported = js_kind(node, c"bigint") || js_kind(node, c"construct") || js_kind(node, c"label") || js_kind(node, c"template") || js_kind(node, c"template_text") || js_kind(node, c"arrow") || js_kind(node, c"for_of") || js_kind(node, c"for_in") || js_kind(node, c"try") || js_kind(node, c"catch") || js_kind(node, c"program") || js_kind(node, c"block") || js_kind(node, c"empty") || js_kind(node, c"number") || js_kind(node, c"string") || js_kind(node, c"string_utf16") || js_kind(node, c"string_non_directive") || js_kind(node, c"identifier") || js_kind(node, c"literal") || js_kind(node, c"function") || js_kind(node, c"function_expression") || js_kind(node, c"parameters") || js_kind(node, c"variable") || js_kind(node, c"declarator") || js_kind(node, c"expression_statement") || js_kind(node, c"return") || js_kind(node, c"throw") || js_kind(node, c"break") || js_kind(node, c"continue") || js_kind(node, c"if") || js_kind(node, c"conditional") || js_kind(node, c"while") || js_kind(node, c"do_while") || js_kind(node, c"for") || js_kind(node, c"assignment") || js_kind(node, c"update_prefix") || js_kind(node, c"update_postfix") || js_kind(node, c"binary") || js_kind(node, c"unary") || js_kind(node, c"member") || js_kind(node, c"computed_member") || js_kind(node, c"array") || js_kind(node, c"object") || js_kind(node, c"property") || js_kind(node, c"property_shorthand") || js_kind(node, c"call")
	if (supported == 0): supported = js_kind(node, c"object_pattern") || js_kind(node, c"array_pattern") || js_kind(node, c"pattern_property") || js_kind(node, c"default_pattern") || js_kind(node, c"rest") || js_kind(node, c"spread") || js_kind(node, c"optional_chain") || js_kind(node, c"optional_member") || js_kind(node, c"optional_computed_member") || js_kind(node, c"optional_call")
	if (supported == 0): supported = js_kind(node, c"switch") || js_kind(node, c"case") || js_kind(node, c"default")
	if (supported == 0): supported = js_kind(node, c"computed_property") || js_kind(node, c"property_key") || js_kind(node, c"computed_key")
	# Generators, async functions/arrows and their methods (runtime_coroutines.w).
	if (supported == 0 && js_kind(node, c"yield")): supported = js_runtime_coroutine_context == 1 || js_runtime_coroutine_context == 3
	if (supported == 0 && (js_kind(node, c"await") || js_kind(node, c"for_await_of"))): supported = js_runtime_coroutine_context == 2 || js_runtime_coroutine_context == 3
	if (supported == 0): supported = js_kind(node, c"async_arrow")
	if (supported == 0 && js_coroutine_kind_of(node) != 0): supported = js_coroutine_supported(node)
	if (supported == 0 && js_kind(node, c"method") && strcmp(node.text, c"method") == 0): supported = js_coroutine_kind_of(node.children[1]) != 0
	# Object literal accessors (get/set over an ordinary function expression).
	if (supported == 0 && js_kind(node, c"method") && (strcmp(node.text, c"get") == 0 || strcmp(node.text, c"set") == 0)): supported = js_kind(node.children[1], c"function_expression")
	if (supported == 0 && js_kind(node, c"regex")): supported = js_regexp_runtime_supported(node.text)
	if (supported == 0 && (js_kind(node, c"class") || js_kind(node, c"class_expression"))): return js_runtime_class_supported(node)
	if (supported == 0 && js_kind(node, c"new_target")): return 1
	if (supported == 0 && js_kind(node, c"super")): return js_runtime_super_allowed
	if (supported == 0): return 0
	# Destructuring assignment targets (runtime_global.w) are checked as
	# patterns: elisions, defaults, rest and nested targets. A cover-initialized
	# shorthand property only occurs inside such a target, which validation
	# guarantees. Compound assignment needs a simple target.
	if (js_kind(node, c"assignment") && js_kind(node.children[0], c"identifier") == 0 && js_kind(node.children[0], c"member") == 0 && js_kind(node.children[0], c"computed_member") == 0 && js_kind(node.children[0], c"call") == 0 && (strcmp(node.text, c"=") != 0 || js_runtime_assignment_pattern(node.children[0]) == 0)): return 0
	if (strcmp(kind, c"number") == 0):
		int consumed = 0
		js_runtime_numeric_literal(node.text, &consumed)
		if (consumed != strlen(node.text)): return 0
	if (strcmp(kind, c"property") == 0 && strcmp(node.text, c"__proto__") == 0): return 0
	if (strcmp(kind, c"unary") == 0 && strcmp(node.text, c"!") != 0 && strcmp(node.text, c"+") != 0 && strcmp(node.text, c"-") != 0 && strcmp(node.text, c"void") != 0 && strcmp(node.text, c"typeof") != 0 && strcmp(node.text, c"~") != 0 && strcmp(node.text, c"delete") != 0): return 0
	if (strcmp(kind, c"assignment") == 0 && strcmp(node.text, c"=") != 0 && strcmp(node.text, c"+=") != 0 && strcmp(node.text, c"-=") != 0 && strcmp(node.text, c"*=") != 0 && strcmp(node.text, c"/=") != 0 && strcmp(node.text, c"%=") != 0 && strcmp(node.text, c"|=") != 0 && strcmp(node.text, c"&=") != 0 && strcmp(node.text, c"^=") != 0 && strcmp(node.text, c"<<=") != 0 && strcmp(node.text, c">>=") != 0 && strcmp(node.text, c">>>=") != 0 && js_runtime_logical_assignment(node.text) == 0): return 0
	if (strcmp(kind, c"binary") == 0):
		char* op = node.text
		if (strcmp(op, c"+") != 0 && strcmp(op, c"-") != 0 && strcmp(op, c"*") != 0 && strcmp(op, c"/") != 0 && strcmp(op, c"%") != 0 && strcmp(op, c"==") != 0 && strcmp(op, c"!=") != 0 && strcmp(op, c"===") != 0 && strcmp(op, c"!==") != 0 && strcmp(op, c"<") != 0 && strcmp(op, c">") != 0 && strcmp(op, c"<=") != 0 && strcmp(op, c">=") != 0 && strcmp(op, c"&&") != 0 && strcmp(op, c"||") != 0 && strcmp(op, c"??") != 0 && strcmp(op, c",") != 0 && js_runtime_bit_operator(op) == 0 && strcmp(op, c"instanceof") != 0 && strcmp(op, c"in") != 0): return 0
	int saved = js_runtime_super_allowed
	int saved_context = js_runtime_coroutine_context
	if (js_runtime_function_node(node) && js_runtime_arrow_node(node) == 0): js_runtime_super_allowed = 0
	if (js_runtime_function_node(node)): js_runtime_coroutine_context = js_coroutine_kind_of(node)
	for i in range(node.children.length):
		if (supported && js_runtime_supported(node.children[i]) == 0): supported = 0
	js_runtime_super_allowed = saved
	js_runtime_coroutine_context = saved_context
	return supported


# Both script evaluation and host invocation replace the instance completion.
# Reentrant entry returns null without disturbing the active operation.
int js_runtime_begin(js_runtime* rt, int budget):
	if (rt.running): return 0
	rt.completion.status = 0
	rt.completion.value = rt.undefined_value
	rt.completion.message = c""
	rt.completion.steps = 0
	rt.depth = 0
	rt.label = 0
	rt.jump_target = 0
	rt.remaining = budget
	return 1


# Call a borrowed same-instance function with borrowed same-instance arguments.
# The host roots retained functions/arguments across intervening collection.
# Invocation consumes one step plus AST visits, and retains no new script AST.
js_completion* js_runtime_invoke_receiver(js_runtime* rt, js_value* callable, js_value* receiver, list[js_value*] arguments, int budget):
	if (js_runtime_begin(rt, budget) == 0): return 0
	if (budget <= 0 || rt.max_depth <= 0):
		js_runtime_fail(rt, 5, c"JavaScript execution limit")
		return rt.completion
	if (receiver == 0 || receiver.owner != rt):
		js_runtime_fail(rt, 2, c"foreign or null receiver")
		return rt.completion
	if (callable == 0 || callable.owner != rt):
		js_runtime_fail(rt, 2, c"foreign or null callable")
		return rt.completion
	if (arguments == 0):
		js_runtime_fail(rt, 2, c"null argument list")
		return rt.completion
	if (arguments.length > rt.max_properties):
		js_runtime_fail(rt, 5, c"JavaScript host argument count limit")
		return rt.completion
	for i in range(arguments.length):
		js_value* argument = arguments[i]
		if (argument == 0 || argument.owner != rt):
			js_runtime_fail(rt, 2, c"foreign or null argument")
			return rt.completion
	rt.remaining = budget - 1
	rt.completion.steps = 1
	rt.depth = 1
	rt.running = 1
	js_value* value = js_runtime_call_receiver(rt, callable, receiver, arguments)
	rt.running = 0
	rt.depth = 0
	if (rt.completion.status == 0): rt.completion.value = value
	return rt.completion


# Returns the instance-owned completion, overwritten by the next evaluation
# or invocation. Limit aborts return synchronously; they are not resumable.
# Side effects already performed remain visible, as with a thrown exception.
js_completion* js_runtime_eval(js_runtime* rt, char* source, int length, int budget):
	if (js_runtime_begin(rt, budget) == 0): return 0
	if (budget <= 0 || length < 0 || length > rt.max_source_bytes || rt.scripts.length >= rt.max_scripts):
		js_runtime_fail(rt, 5, c"JavaScript input or execution limit")
		return rt.completion
	pg_parse_result* parsed = js_parse_with_limits(source, length, c"<embedded JavaScript>", 0, rt.parse_limits)
	js_node* tree = js_lower(parsed)
	if (tree == 0):
		if (parsed.stream.resource_failed): js_runtime_fail(rt, 5, c"JavaScript parser resource limit")
		else: js_runtime_fail(rt, 6, c"JavaScript parse or AST lowering failed")
		pg_parse_result_free(parsed)
		return rt.completion
	pg_parse_result_free(parsed)
	if (js_runtime_supported(tree) == 0):
		js_node_free(tree)
		js_runtime_fail(rt, 6, c"syntax outside the JavaScript runtime subset")
		return rt.completion
	rt.scripts.push(tree)
	rt.running = 1
	js_value* value = js_runtime_eval_node(rt, tree, rt.global)
	rt.running = 0
	if (rt.completion.status == 0): rt.completion.value = value
	return rt.completion


js_value* js_runtime_call(js_runtime* rt, js_value* callable, list[js_value*] arguments):
	return js_runtime_call_receiver(rt, callable, rt.undefined_value, arguments)


js_completion* js_runtime_invoke(js_runtime* rt, js_value* callable, list[js_value*] arguments, int budget):
	return js_runtime_invoke_receiver(rt, callable, rt.undefined_value, arguments, budget)


import libs.extras.javascript.promises

import libs.extras.javascript.binary

import libs.extras.javascript.runtime_compat

import libs.extras.javascript.runtime_builtins

import libs.extras.javascript.runtime_collections

import libs.extras.javascript.bigint

import libs.extras.javascript.runtime_symbols

import libs.extras.javascript.regexp_runtime

import libs.extras.javascript.runtime_constructors
import libs.extras.javascript.runtime_classes
import libs.extras.javascript.runtime_annexb
import libs.extras.javascript.regexp_methods
import libs.extras.javascript.runtime_coroutines
import libs.extras.javascript.runtime_global
import libs.extras.javascript.runtime_wrappers
import libs.extras.javascript.runtime_eval
import libs.extras.javascript.runtime_evaluator
import libs.extras.javascript.runtime_port_numeric
import libs.extras.javascript.runtime_port_object
import libs.extras.javascript.runtime_port_function
import libs.extras.javascript.runtime_port_array
import libs.extras.javascript.runtime_port_string
import libs.extras.javascript.runtime_port_promise
