// A DLL for the debug-format tests: rstd's build compiles it for
// x86_64-windows. Only `rstd.debug.reload`'s test loads it.

__declspec(dllexport) int lib_value = 42;

__declspec(dllexport) int lib_add(int a, int b) {
  return a + b; // mark: lib_add_body
}

__declspec(dllexport) int lib_sub(int a, int b) {
  return a - b;
}

int lib_hidden(int v) {
  return v;
}
