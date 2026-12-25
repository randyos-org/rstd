// A library `debuggee.c` loads as it runs.
__declspec(dllexport) int plugin_work(int by) {
  int inside = by * 3; // mark: plugin_line
  return inside + 1;
}
