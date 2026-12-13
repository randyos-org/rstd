ENTRY(_start)
SECTIONS
{
    /* QEMU loads a flat `-kernel` image at 0x4000, where OpenBIOS enters it */
    . = 0x4000;
    .text : { *(.text.boot) *(.text .text.*) }
    .rodata : { *(.rodata .rodata.*) }
    .data : { *(.data .data.*) }
    . = ALIGN(8);
    .bss : {
        __bss_start = .;
        *(.bss .bss.*) *(COMMON)
        . = ALIGN(8);
        __bss_end = .;
    }
    . = ALIGN(16);
    __stack_bottom = .;
    . += 0x80000;
    __stack_top = .;
}
