// The program the Debugger Engine's tests debug, of 64 and of 32 bits: a
// console program that opens no window, reads no input and ends by itself
// within seconds. Its first argument picks what it does; `mark:` comments
// name lines the tests find.
#include <stdio.h>
#include <string.h>
#include <windows.h>

struct point {
  int x;
  int y;
  double weight;
};

struct node {
  struct point at;
  const char *name;
  struct node *next;
  unsigned flag : 1;
  unsigned level : 5;
};

enum color { color_red, color_green = 5, color_blue };

typedef unsigned long long big;

int counter = 7;
static const wchar_t wide_name[] = L"wide";

__attribute__((noinline)) int add(int a, int b) {
  int sum = a + b; // mark: add_sum
  return sum;      // mark: add_return
}

__attribute__((noinline)) int values(int seed) {
  struct node last = {{1, 2, 0.5}, "last", NULL, 0, 3};
  struct node first = {{seed, -4, 2.25}, "first", &last, 1, 9};
  int grid[2][3] = {{1, 2, 3}, {4, 5, 6}};
  enum color hue = color_green;
  big huge = 0x1122334455667788ull;
  float half = 0.5f;
  char letter = 'q';
  const wchar_t *title = wide_name;
  void *nothing = NULL;
  int total = add(first.at.x, grid[1][2]); // mark: values_call
  counter += total;                        // mark: values_after
  printf("total %d %d %d\n", total, (int)hue, (int)(huge >> 60) + (int)half + letter + (title != NULL) + (nothing != NULL) + first.level + last.flag);
  fflush(stdout);
  return total; // mark: values_return
}

__attribute__((noinline)) int loop(int times) {
  int i, seen = 0;
  for (i = 0; i < times; i++) {
    seen += i; // mark: loop_body
  }
  return seen;
}

__attribute__((noinline)) void crash(volatile int *where) {
  *where = 1; // mark: crash_write
}

static DWORD WINAPI worker(void *unused) {
  (void)unused;
  Sleep(20000);
  return 0;
}

int main(int argc, char **argv) {
  const char *what = argc > 1 ? argv[1] : "values"; // mark: main_first
  if (strcmp(what, "values") == 0) return values(3) + 11;
  if (strcmp(what, "loop") == 0) return loop(6);
  if (strcmp(what, "crash") == 0) crash(NULL);
  if (strcmp(what, "say") == 0) {
    char text[64];
    OutputDebugStringA("said once\n");
    fprintf(stderr, "an error line\n");
    printf("%s in %s\n", argc > 2 ? argv[2] : "nothing", GetEnvironmentVariableA("DBGENG_TEST", text, sizeof text) ? text : "none");
    return 5;
  }
  if (strcmp(what, "load") == 0 && argc > 2) {
    HMODULE plugin = LoadLibraryA(argv[2]);
    int (*work)(int) = plugin ? (int (*)(int))(void *)GetProcAddress(plugin, "plugin_work") : NULL;
    return work ? work(4) : 2;
  }
  if (strcmp(what, "wait") == 0) {
    volatile int go_on = 0; // mark: wait_first
    int rounds = 0;
    CreateThread(NULL, 0, worker, NULL, 0, NULL);
    while (!go_on && rounds < 1000) {
      Sleep(20);
      rounds++; // mark: wait_round
    }
    return go_on ? 21 : 3;
  }
  return 1;
}
