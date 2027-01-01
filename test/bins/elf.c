// A program of no operating system for the ELF tests: rstd's build compiles it
// for x86_64-freestanding with DWARF, plain and optimized, and never runs it.
// `mark:` comments name lines the tests find.

struct task {
  int id;
  long long runs;
  struct task *next;
};

int elf_ticks = 5;
int elf_zeros[300];
struct task elf_tasks[2] = {{3, 0, &elf_tasks[1]}, {4, 0, 0}};

__attribute__((noinline)) int elf_add(int a, int b) {
  int sum = a + b; // mark: add_sum
  elf_ticks += 1;
  return sum;
}

__attribute__((noinline)) int elf_run(struct task *t) {
  int total = 0;
  for (; t; t = t->next) {
    total = elf_add(total, t->id); // mark: run_call
    t->runs += 1;
  }
  return total;
}

__attribute__((noreturn)) void elf_main(void) {
  elf_zeros[0] = elf_run(elf_tasks); // mark: main_call
  for (;;) __asm__ volatile("hlt");
}

__asm__(".text\n"
        ".globl _start\n"
        ".type _start, @function\n"
        "_start:\n"
        "  .cfi_startproc\n"
        "  .cfi_undefined %rip\n"
        "  call elf_main\n"
        "  hlt\n"
        "  .cfi_endproc\n"
        ".size _start, . - _start\n");
