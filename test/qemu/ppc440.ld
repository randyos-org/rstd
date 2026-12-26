/* bamboo (QEMU's hw/ppc/ppc440_bamboo.c) loads the ELF at its addresses, maps the 32-bit space and enters at the entry; its device
 * tree is at 0x1800000 and an initrd at 0x1900000, so the image starts past them. */
ENTRY(_start)
SECTIONS
{
    . = 0x2000000;
    .text : { *(.text.boot) *(.text .text.*) }
    .rodata : { *(.rodata .rodata.*) }
    .data : { *(.data .data.*) *(.sdata .sdata.*) *(.got .got2) }
    . = ALIGN(8);
    .bss : {
        __bss_start = .;
        *(.bss .bss.*) *(.sbss .sbss.*) *(COMMON)
        . = ALIGN(8);
        __bss_end = .;
    }
    . = ALIGN(16);
    __stack_bottom = .;
    . += 0x100000;
    __stack_top = .;
}
