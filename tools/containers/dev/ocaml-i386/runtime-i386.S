/**************************************************************************/
/*                                                                        */
/*                                 OCaml                                  */
/*                                                                        */
/*             Xavier Leroy, projet Cristal, INRIA Rocquencourt           */
/*                                                                        */
/*   Copyright 1996 Institut National de Recherche en Informatique et     */
/*     en Automatique.                                                    */
/*                                                                        */
/*   All rights reserved.  This file is distributed under the terms of    */
/*   the GNU Lesser General Public License version 2.1, with the          */
/*   special exception on linking described in the file LICENSE.          */
/*                                                                        */
/**************************************************************************/

/* Asm part of the runtime system, Intel 386 processor, OCaml 5.

   (i386 strand, outside the official sources: 4.14's i386.S rewritten
   after 5.x's amd64.S. Linux/ELF only so far.)

   OCaml code runs on its own stacks (fibers); C code on the system stack,
   Caml_state->c_stack, kept 16-aligned here for GCC and Clang. The domain
   state is the thread-local caml_state, reached with %gs (local-exec: the
   runtime is linked statically into executables). The allocation pointer
   stays in memory (Caml_state->young_ptr), as in 4.14's i386.

   Register use by OCaml code (i386/proc.ml): eax ebx ecx edx esi edi are
   the argument registers in this order, ebp is general too; all of them
   are caller-saved for OCaml calls. The gc_regs buckets hold them in that
   order: eax ebx ecx edx esi edi ebp (Wosize_gc_regs = 7). */

#include "caml/m.h"
#include "caml/asm.h"

#define CAMLSEP(x,y) caml_##x##.##y
#define LBL(x) .L##x
#define G(r) r
#if defined(FUNCTION_SECTIONS)
#define TEXT_SECTION(name) .section .text.caml.##name,"ax",%progbits
#else
#define TEXT_SECTION(name)
#endif
#define FUNCTION_ALIGN 4
#define FUNCTION(name) \
        TEXT_SECTION(G(name)); \
        .globl G(name); \
        TYPE_DIRECTIVE(G(name),@function); \
        .align FUNCTION_ALIGN; \
G(name):

#define OBJECT(name) \
        .globl G(name); \
        .align 4; \
G(name):

#define END_FUNCTION(name) \
        SIZE_DIRECTIVE(G(name))
#define END_OBJECT(name) \
        TYPE_DIRECTIVE(G(name),@object) \
        SIZE_DIRECTIVE(G(name))

/* struct stack_info */
#define Stack_sp                 0
#define Stack_exception          4
#define Stack_handler            8

/* struct stack_handler */
#define Handler_value(REG)       0(REG)
#define Handler_exception(REG)   4(REG)
#define Handler_effect(REG)      8(REG)
#define Handler_parent          12

/* struct c_stack_link */
#define Cstack_stack             0
#define Cstack_sp                4
#define Cstack_prev              8
#define SIZEOF_C_STACK_LINK     12

/******************************************************************************/
/* Access to the current domain state block. */
/******************************************************************************/

#define CAML_CONFIG_H_NO_TYPEDEFS
#include "../runtime/caml/config.h"     /* for caml_assert_stack_invariants */

        .set    domain_curr_field, 0
#define DOMAIN_STATE(c_type, name) \
        .equ    domain_field_caml_##name, domain_curr_field ; \
        .set    domain_curr_field, domain_curr_field + 1
#include "../runtime/caml/domain_state.tbl"
#undef DOMAIN_STATE

/* Every field takes 8 bytes (CAMLalign(8) in domain_state.h) */
#define Caml_state(var, reg) (8*domain_field_caml_##var)(reg)

/* The domain state of this thread */
#define LOAD_STATE(reg) movl %gs:caml_state@ntpoff, reg

/******************************************************************************/
/* Stack switching operations */
/******************************************************************************/

/* Switch from OCaml to C stack. %esp must point to the return address
   into OCaml code. S: the domain state; T1, T2 are clobbered. */
#define SWITCH_OCAML_TO_C(S, T1, T2)                       \
        movl    Caml_state(current_stack, S), T1;          \
        movl    %esp, Stack_sp(T1);                        \
        movl    Caml_state(c_stack, S), T2;                \
        movl    %esp, Cstack_sp(T2);                       \
        movl    T1, Cstack_stack(T2);                      \
        movl    T2, %esp

/* Switch from C to OCaml stack: %esp must be Caml_state->c_stack. The
   saved sp is read back, as a reallocation of the OCaml stack updates it. */
#define SWITCH_C_TO_OCAML                                  \
        movl    Cstack_sp(%esp), %esp

/* Save all the registers OCaml code may use into a free gc_regs bucket.
   Pushes nothing that stays. Returns: bucket in %eax, state in %ebp. */
#define SAVE_ALL_REGS                                      \
        pushl   %ebp;                                      \
        LOAD_STATE(%ebp);                                  \
        pushl   %eax;                                      \
        movl    Caml_state(gc_regs_buckets, %ebp), %eax;   \
        pushl   %ecx;                                      \
        movl    0(%eax), %ecx;  /* next bucket */          \
        movl    %ecx, Caml_state(gc_regs_buckets, %ebp);   \
        popl    %ecx;                                      \
        popl    0(%eax);        /* eax */                  \
        movl    %ebx, 4(%eax);                             \
        movl    %ecx, 8(%eax);                             \
        movl    %edx, 12(%eax);                            \
        movl    %esi, 16(%eax);                            \
        movl    %edi, 20(%eax);                            \
        popl    24(%eax)        /* ebp */

/* Restore them from the bucket in %eax and free the bucket. */
#define RESTORE_ALL_REGS                                   \
        pushl   0(%eax);                                   \
        LOAD_STATE(%ecx);                                  \
        movl    Caml_state(gc_regs_buckets, %ecx), %edx;   \
        movl    %edx, 0(%eax);  /* next bucket */          \
        movl    %eax, Caml_state(gc_regs_buckets, %ecx);   \
        movl    4(%eax), %ebx;                             \
        movl    8(%eax), %ecx;                             \
        movl    12(%eax), %edx;                            \
        movl    16(%eax), %esi;                            \
        movl    20(%eax), %edi;                            \
        movl    24(%eax), %ebp;                            \
        popl    %eax

/* Load Caml_state->exn_handler into %esp and restore the prior
   exn_handler. S: the domain state. */
#define RESTORE_EXN_HANDLER_OCAML(S)                       \
        movl    Caml_state(exn_handler, S), %esp;          \
        popl    Caml_state(exn_handler, S)

/* Registers saved by caml_start_program and the callbacks (C ABI) */
#define PUSH_CALLEE_SAVE_REGS                              \
        pushl   %ebx; CFI_ADJUST(4);                       \
        pushl   %esi; CFI_ADJUST(4);                       \
        pushl   %edi; CFI_ADJUST(4);                       \
        pushl   %ebp; CFI_ADJUST(4)
#define POP_CALLEE_SAVE_REGS                               \
        popl    %ebp; CFI_ADJUST(-4);                      \
        popl    %edi; CFI_ADJUST(-4);                      \
        popl    %esi; CFI_ADJUST(-4);                      \
        popl    %ebx; CFI_ADJUST(-4)

        .text

#if defined(FUNCTION_SECTIONS)
        TEXT_SECTION(caml_hot__code_begin)
        .globl  G(caml_hot__code_begin)
G(caml_hot__code_begin):

        TEXT_SECTION(caml_hot__code_end)
        .globl  G(caml_hot__code_end)
G(caml_hot__code_end):
#endif

        TEXT_SECTION(caml_system__code_begin)
        .globl  G(caml_system__code_begin)
G(caml_system__code_begin):
        ret  /* just one instruction, so that debuggers don't display
        caml_system__code_begin instead of caml_call_realloc_stack */

/******************************************************************************/
/* Stack reallocation, called from a function prologue with the wanted size
   (words) pushed on the OCaml stack */
/******************************************************************************/

FUNCTION(caml_call_realloc_stack)
CFI_STARTPROC
        CFI_SIGNAL_FRAME
        SAVE_ALL_REGS
        movl    %eax, %esi              /* bucket, preserved by C */
        movl    4(%esp), %edx           /* argument */
        SWITCH_OCAML_TO_C(%ebp, %ecx, %edi)
        subl    $16, %esp
        movl    %edx, 0(%esp)
        call    G(caml_try_realloc_stack)
        movl    Caml_state(c_stack, %ebp), %esp
        SWITCH_C_TO_OCAML
        testl   %eax, %eax
        movl    %esi, %eax
        jz      1f
        RESTORE_ALL_REGS
        ret
1:      RESTORE_ALL_REGS
        movl    $G(caml_exn_Stack_overflow), %eax
        addl    $8, %esp                /* pop retaddr, argument */
        jmp     LBL(caml_raise_exn)
CFI_ENDPROC
END_FUNCTION(caml_call_realloc_stack)

/******************************************************************************/
/* Allocation and the GC: young_ptr in memory; caml_call_gc and the
   caml_alloc* return the new young_ptr in %eax. eax, ebx destroyed. */
/******************************************************************************/

FUNCTION(caml_call_gc)
CFI_STARTPROC
        CFI_SIGNAL_FRAME
LBL(caml_call_gc):
        SAVE_ALL_REGS
        movl    %eax, Caml_state(gc_regs, %ebp)
        SWITCH_OCAML_TO_C(%ebp, %ecx, %edx)
        call    G(caml_garbage_collection)
        movl    Caml_state(c_stack, %ebp), %esp
        SWITCH_C_TO_OCAML
        movl    Caml_state(gc_regs, %ebp), %eax
        RESTORE_ALL_REGS
        LOAD_STATE(%eax)
        movl    Caml_state(young_ptr, %eax), %eax
        ret
CFI_ENDPROC
END_FUNCTION(caml_call_gc)

FUNCTION(caml_alloc1)
CFI_STARTPROC
        LOAD_STATE(%ebx)
        movl    Caml_state(young_ptr, %ebx), %eax
        subl    $8, %eax
        movl    %eax, Caml_state(young_ptr, %ebx)
        cmpl    Caml_state(young_limit, %ebx), %eax
        jb      LBL(caml_call_gc)
        ret
CFI_ENDPROC
END_FUNCTION(caml_alloc1)

FUNCTION(caml_alloc2)
CFI_STARTPROC
        LOAD_STATE(%ebx)
        movl    Caml_state(young_ptr, %ebx), %eax
        subl    $12, %eax
        movl    %eax, Caml_state(young_ptr, %ebx)
        cmpl    Caml_state(young_limit, %ebx), %eax
        jb      LBL(caml_call_gc)
        ret
CFI_ENDPROC
END_FUNCTION(caml_alloc2)

FUNCTION(caml_alloc3)
CFI_STARTPROC
        LOAD_STATE(%ebx)
        movl    Caml_state(young_ptr, %ebx), %eax
        subl    $16, %eax
        movl    %eax, Caml_state(young_ptr, %ebx)
        cmpl    Caml_state(young_limit, %ebx), %eax
        jb      LBL(caml_call_gc)
        ret
CFI_ENDPROC
END_FUNCTION(caml_alloc3)

FUNCTION(caml_allocN)
CFI_STARTPROC
    /* %eax: size in bytes */
        LOAD_STATE(%ebx)
        subl    Caml_state(young_ptr, %ebx), %eax
        negl    %eax                    /* eax = young_ptr - size */
        movl    %eax, Caml_state(young_ptr, %ebx)
        cmpl    Caml_state(young_limit, %ebx), %eax
        jb      LBL(caml_call_gc)
        ret
CFI_ENDPROC
END_FUNCTION(caml_allocN)

/******************************************************************************/
/* Call a C function from OCaml */
/******************************************************************************/

/* Update [young_limit] when returning from non-noalloc extern calls. */
#define RET_FROM_C_CALL(S)                              \
        cmpb    $0, Caml_state(action_pending, S);      \
        jne     1f;                                     \
        ret;                                            \
1:      movl    $-1, Caml_state(young_limit, S);        \
        ret

FUNCTION(caml_c_call)
CFI_STARTPROC
        CFI_SIGNAL_FRAME
LBL(caml_c_call):
    /* %eax: the C function; %ecx: size in bytes of its arguments, at
       4(%esp) on the OCaml stack (cdecl order). All registers are free. */
        LOAD_STATE(%ebx)                /* ebx: preserved by C */
        SWITCH_OCAML_TO_C(%ebx, %edx, %esi)
        movl    Cstack_sp(%esp), %edi
        addl    $4, %edi                /* the arguments */
        subl    %ecx, %esp
        andl    $-16, %esp
        testl   %ecx, %ecx
        jz      2f
1:      subl    $4, %ecx
        movl    (%edi,%ecx), %edx
        movl    %edx, (%esp,%ecx)
        jnz     1b
2:      call    *%eax
        movl    Caml_state(c_stack, %ebx), %esp
        SWITCH_C_TO_OCAML
        RET_FROM_C_CALL(%ebx)
CFI_ENDPROC
END_FUNCTION(caml_c_call)

/* For the runtime's own calls: %eax: the C function, %edx: its single
   argument; the OCaml return address is at (%esp). */
FUNCTION(caml_c_call_1)
CFI_STARTPROC
        CFI_SIGNAL_FRAME
LBL(caml_c_call_1):
        LOAD_STATE(%ebx)
        SWITCH_OCAML_TO_C(%ebx, %ecx, %esi)
        subl    $16, %esp
        movl    %edx, 0(%esp)
        call    *%eax
        movl    Caml_state(c_stack, %ebx), %esp
        SWITCH_C_TO_OCAML
        RET_FROM_C_CALL(%ebx)
CFI_ENDPROC
END_FUNCTION(caml_c_call_1)

/******************************************************************************/
/* Start the OCaml program, and callbacks from C */
/******************************************************************************/

FUNCTION(caml_start_program)
CFI_STARTPROC
        CFI_SIGNAL_FRAME
    /* (caml_domain_state *) argument ignored: the state is in TLS */
        PUSH_CALLEE_SAVE_REGS
        movl    $G(caml_program), %esi
    /* Common code for caml_start_program and caml_callback*.
       %esi: code to call; eax, ebx, ecx, edx: its arguments */
LBL(caml_start_program):
        LOAD_STATE(%ebp)
    /* Build struct c_stack_link on the C stack, 16-aligned, with the
       stack pointer to restore at 12(link) */
        movl    %esp, %edi
        subl    $16, %esp
        andl    $-16, %esp
        movl    %edi, 12(%esp)
        movl    $0, Cstack_stack(%esp)
        movl    $0, Cstack_sp(%esp)
        movl    Caml_state(c_stack, %ebp), %edi
        movl    %edi, Cstack_prev(%esp)
        movl    %esp, Caml_state(c_stack, %ebp)
    /* Load the OCaml stack. */
        movl    Caml_state(current_stack, %ebp), %edi
        movl    Stack_sp(%edi), %edi
    /* Store the C stack pointer (for DWARF unwinding) and gc_regs */
        subl    $8, %edi
        movl    %esp, 0(%edi)
        pushl   Caml_state(gc_regs, %ebp)
        popl    4(%edi)
    /* Build a handler for exceptions raised in OCaml on the OCaml stack. */
        subl    $8, %edi
        movl    $LBL(109), 4(%edi)
    /* link in the previous exn_handler so that copying stacks works */
        pushl   Caml_state(exn_handler, %ebp)
        popl    0(%edi)
        movl    %edi, Caml_state(exn_handler, %ebp)
    /* Switch stacks and call the OCaml code */
        movl    %edi, %esp
        call    *%esi
LBL(108):
        LOAD_STATE(%ebp)
    /* pop exn handler */
        movl    0(%esp), %edi
        movl    %edi, Caml_state(exn_handler, %ebp)
        leal    8(%esp), %edi
1:  /* restore GC regs; %edi: the DWARF pointer and gc_regs */
        movl    4(%edi), %ecx
        movl    %ecx, Caml_state(gc_regs, %ebp)
        addl    $8, %edi
    /* Return to C stack. */
        movl    Caml_state(current_stack, %ebp), %ecx
        movl    %edi, Stack_sp(%ecx)
        movl    Caml_state(c_stack, %ebp), %esp
    /* Pop the struct c_stack_link */
        movl    Cstack_prev(%esp), %ecx
        movl    %ecx, Caml_state(c_stack, %ebp)
        movl    12(%esp), %esp
    /* Restore callee-save registers. */
        POP_CALLEE_SAVE_REGS
        ret
LBL(109):
    /* Exception handler: mark the bucket as an exception result */
        orl     $2, %eax
        LOAD_STATE(%ebp)
        movl    %esp, %edi
        jmp     1b
CFI_ENDPROC
END_FUNCTION(caml_start_program)

/* value caml_callback_asm(caml_domain_state *, value closure, value *args) */
FUNCTION(caml_callback_asm)
CFI_STARTPROC
        PUSH_CALLEE_SAVE_REGS
        movl    24(%esp), %ebx          /* closure */
        movl    28(%esp), %eax          /* args */
        movl    0(%eax), %eax           /* argument */
        movl    0(%ebx), %esi           /* code pointer */
        jmp     LBL(caml_start_program)
CFI_ENDPROC
END_FUNCTION(caml_callback_asm)

FUNCTION(caml_callback2_asm)
CFI_STARTPROC
        PUSH_CALLEE_SAVE_REGS
        movl    24(%esp), %ecx          /* closure */
        movl    28(%esp), %edx          /* args */
        movl    0(%edx), %eax           /* first argument */
        movl    4(%edx), %ebx           /* second argument */
        movl    $G(caml_apply2), %esi
        jmp     LBL(caml_start_program)
CFI_ENDPROC
END_FUNCTION(caml_callback2_asm)

FUNCTION(caml_callback3_asm)
CFI_STARTPROC
        PUSH_CALLEE_SAVE_REGS
        movl    28(%esp), %esi          /* args */
        movl    0(%esi), %eax           /* first argument */
        movl    4(%esi), %ebx           /* second argument */
        movl    8(%esi), %ecx           /* third argument */
        movl    24(%esp), %edx          /* closure */
        movl    $G(caml_apply3), %esi
        jmp     LBL(caml_start_program)
CFI_ENDPROC
END_FUNCTION(caml_callback3_asm)

/******************************************************************************/
/* Exceptions */
/******************************************************************************/

/* Raise an exception from OCaml: bucket in %eax */
FUNCTION(caml_raise_exn)
CFI_STARTPROC
LBL(caml_raise_exn):
        LOAD_STATE(%ebx)
        testl   $1, Caml_state(backtrace_active, %ebx)
        jne     LBL(116)
LBL(raise_restore):
        RESTORE_EXN_HANDLER_OCAML(%ebx)
        ret
LBL(116):
        movl    $0, Caml_state(backtrace_pos, %ebx)
LBL(117):
        movl    %esp, %esi              /* OCaml stack pointer */
        movl    %eax, %edi              /* exception bucket */
        movl    Caml_state(c_stack, %ebx), %esp
        subl    $16, %esp
        movl    %eax, 0(%esp)           /* arg 1: exception bucket */
        movl    0(%esi), %ecx
        movl    %ecx, 4(%esp)           /* arg 2: pc of raise */
        leal    4(%esi), %ecx
        movl    %ecx, 8(%esp)           /* arg 3: sp at raise */
        movl    Caml_state(exn_handler, %ebx), %ecx
        movl    %ecx, 12(%esp)          /* arg 4: sp of handler */
        call    G(caml_stash_backtrace)
        movl    %edi, %eax
        jmp     LBL(raise_restore)
CFI_ENDPROC
END_FUNCTION(caml_raise_exn)

FUNCTION(caml_reraise_exn)
CFI_STARTPROC
        LOAD_STATE(%ebx)
        testl   $1, Caml_state(backtrace_active, %ebx)
        jne     LBL(117)
        RESTORE_EXN_HANDLER_OCAML(%ebx)
        ret
CFI_ENDPROC
END_FUNCTION(caml_reraise_exn)

/* Raise an exception from C: void caml_raise_exception(caml_domain_state *,
   value bucket) */
FUNCTION(caml_raise_exception)
CFI_STARTPROC
        movl    8(%esp), %eax
        LOAD_STATE(%ebx)
    /* Discard the C stack pointer and reset to ocaml stack */
        movl    Caml_state(current_stack, %ebx), %ecx
        movl    Stack_sp(%ecx), %esp
        jmp     LBL(caml_raise_exn)
CFI_ENDPROC
END_FUNCTION(caml_raise_exception)

/******************************************************************************/
/* Fibers and effects. Arguments as amd64's, mapped to the i386 argument
   registers: rax rbx rdi rsi -> eax ebx ecx edx */
/******************************************************************************/

/* Switch to another OCaml stack. %edx: old stack, %esi: new stack,
   %ebp: domain state. Preserves edi, edx, eax, ebx, ecx. */
#define SWITCH_OCAML_STACKS                                \
        movl    %esp, Stack_sp(%edx);                      \
        pushl   Caml_state(exn_handler, %ebp);             \
        popl    Stack_exception(%edx);                     \
        movl    %esi, Caml_state(current_stack, %ebp);     \
        movl    Stack_sp(%esi), %esp;                      \
        pushl   Stack_exception(%esi);                     \
        popl    Caml_state(exn_handler, %ebp)

FUNCTION(caml_perform)
CFI_STARTPROC
    /*  %eax: effect to perform
        %ebx: freshly allocated continuation */
        LOAD_STATE(%ebp)
        movl    Caml_state(current_stack, %ebp), %edx  /* old stack */
        leal    1(%edx), %ecx       /* last_fiber := Val_ptr(old stack) */
        movl    %ecx, 0(%ebx)       /* Initialise continuation */
LBL(do_perform):
    /*  %ecx: last_fiber
        %edx: old stack
        %ebp: domain state */
        movl    %ecx, 4(%ebx)       /* Set the last fiber field */
        movl    Stack_handler(%edx), %edi    /* old stack -> handler */
        movl    Handler_parent(%edi), %esi   /* parent stack */
        testl   %esi, %esi
        je      LBL(112)
        SWITCH_OCAML_STACKS
     /* We have to null the Handler_parent after the switch because the
        Handler_parent is needed to unwind the stack for backtraces */
        movl    $0, Handler_parent(%edi)  /* Set parent of performer to NULL */
        movl    Handler_effect(%edi), %edx   /* effect handler */
        jmp     G(caml_apply3)
LBL(112):
    /* Switch back to original performer before raising Effect.Unhandled
       (no-op unless this is a reperform) */
        movl    0(%ebx), %esi       /* performer stack from continuation */
        subl    $1, %esi            /* Ptr_val */
        movl    Caml_state(current_stack, %ebp), %edx
        SWITCH_OCAML_STACKS
    /* No parent stack. Raise Effect.Unhandled. */
        movl    %eax, %edx
        movl    $G(caml_raise_unhandled_effect), %eax
        jmp     LBL(caml_c_call_1)
CFI_ENDPROC
END_FUNCTION(caml_perform)

FUNCTION(caml_reperform)
CFI_STARTPROC
    /*  %eax: effect to reperform
        %ebx: continuation
        %ecx: last_fiber */
        LOAD_STATE(%ebp)
        movl    Caml_state(current_stack, %ebp), %edx  /* old stack */
        movl    (Stack_handler-1)(%ecx), %esi
        movl    %edx, Handler_parent(%esi)   /* Append to last_fiber */
        leal    1(%edx), %ecx       /* last_fiber := Val_ptr(old stack) */
        jmp     LBL(do_perform)
CFI_ENDPROC
END_FUNCTION(caml_reperform)

FUNCTION(caml_resume)
CFI_STARTPROC
    /* %eax -> fiber, %ebx -> fun, %ecx -> arg, %edx -> last_fiber */
        leal    -1(%eax), %esi      /* new stack = Ptr_val(fiber) */
        movl    %ecx, %eax          /* argument to the function in %ebx */
    /*  check if stack null, then already used */
        testl   %esi, %esi
        jz      1f
        LOAD_STATE(%ebp)
    /* Add current stack to the last fiber */
        movl    (Stack_handler-1)(%edx), %ecx
        movl    Caml_state(current_stack, %ebp), %edx
        movl    %edx, Handler_parent(%ecx)
        SWITCH_OCAML_STACKS
        jmp     *(%ebx)
1:      movl    $G(caml_raise_continuation_already_resumed), %eax
        xorl    %ecx, %ecx
        jmp     LBL(caml_c_call)
CFI_ENDPROC
END_FUNCTION(caml_resume)

/* Run a function on a new stack,
   then invoke either the value or exception handler */
FUNCTION(caml_runstack)
CFI_STARTPROC
        CFI_SIGNAL_FRAME
    /* %eax -> fiber, %ebx -> fun, %ecx -> arg */
        andl    $-2, %eax           /* %eax = Ptr_val(%eax) */
        LOAD_STATE(%ebp)
    /* save old stack pointer and exception handler */
        movl    Caml_state(current_stack, %ebp), %edx
        movl    %esp, Stack_sp(%edx)
        pushl   Caml_state(exn_handler, %ebp)
        popl    Stack_exception(%edx)
    /* Load new stack pointer and set parent */
        movl    Stack_handler(%eax), %esi
        movl    %edx, Handler_parent(%esi)
        movl    %eax, Caml_state(current_stack, %ebp)
        movl    Stack_sp(%eax), %esi
    /* Create an exception handler on the target stack
       after 8byte DWARF & gc_regs block (which is unused here) */
        subl    $16, %esi
        movl    $LBL(fiber_exn_handler), 4(%esi)
    /* link the previous exn_handler so that copying stacks works */
        movl    Stack_exception(%eax), %edi
        movl    %edi, 0(%esi)
        movl    %esi, Caml_state(exn_handler, %ebp)
    /* Switch to the new stack */
        movl    %esi, %esp
        movl    %ecx, %eax          /* first argument */
        call    *(%ebx)             /* closure in %ebx (second argument) */
LBL(frame_runstack):
        leal    16(%esp), %esi      /* SP with exn handler popped */
        movl    Handler_value(%esi), %ebx
1:      LOAD_STATE(%ebp)
        movl    Caml_state(current_stack, %ebp), %ecx /* arg to caml_free_stack */
    /* restore parent stack and exn_handler into Caml_state */
        movl    Handler_parent(%esi), %edx
        movl    Stack_exception(%edx), %edi
        movl    %edx, Caml_state(current_stack, %ebp)
        movl    %edi, Caml_state(exn_handler, %ebp)
    /* free old stack by switching directly to c_stack; is a no-alloc call */
        movl    Stack_sp(%edx), %edi    /* saved across C call */
        movl    %eax, %esi              /* save %eax across C call */
        movl    Caml_state(c_stack, %ebp), %esp
        subl    $16, %esp
        movl    %ecx, 0(%esp)
        call    G(caml_free_stack)
    /* switch directly to parent stack with correct return */
        movl    %edi, %esp
        movl    %esi, %eax
    /* Invoke handle_value (or handle_exn) */
        jmp     *(%ebx)
LBL(fiber_exn_handler):
        leal    8(%esp), %esi
        movl    Handler_exception(%esi), %ebx
        jmp     1b
CFI_ENDPROC
END_FUNCTION(caml_runstack)

/******************************************************************************/
/* Miscellaneous */
/******************************************************************************/

FUNCTION(caml_ml_array_bound_error)
CFI_STARTPROC
        movl    $G(caml_array_bound_error_asm), %eax
        xorl    %ecx, %ecx
        jmp     LBL(caml_c_call)
CFI_ENDPROC
END_FUNCTION(caml_ml_array_bound_error)

/* Called at function entry when -runtime-variant d: arguments live in
   eax..edi, %ebp is free */
FUNCTION(caml_assert_stack_invariants)
CFI_STARTPROC
        pushl   %eax
        LOAD_STATE(%ebp)
        movl    Caml_state(current_stack, %ebp), %ebp
        movl    %esp, %eax
        subl    %ebp, %eax      /* %eax: number of bytes left on stack */
        /* can be three words over: the return addresses, %eax */
        cmpl    $((Stack_threshold_words + Stack_ctx_words - 3)*4), %eax
        popl    %eax
        jge     1f
        int3
1:      ret
CFI_ENDPROC
END_FUNCTION(caml_assert_stack_invariants)

        TEXT_SECTION(caml_system__code_end)
        .globl  G(caml_system__code_end)
G(caml_system__code_end):

/******************************************************************************/
/* Frametable - GC roots for callback */
/******************************************************************************/

/* Uses the same naming convention as ocamlopt generated modules. */
        .data
OBJECT(CAMLSEP(system,frametable))
        .long   2           /* two descriptors */
        .long   LBL(108)    /* return address into callback */
        .value  -1          /* negative frame size => use callback link */
        .value  0           /* no roots here */
        .align  4
        .long   LBL(frame_runstack) /* return address into fiber_val_handler */
        .value  -1          /* negative frame size => use callback link */
        .value  0           /* no roots here */
END_OBJECT(CAMLSEP(system,frametable))

/* Slots for the arguments of OCaml calls beyond the registers (proc.ml,
   "Domainstate" locations), one array per thread. */
        .section .tbss,"awT",@nobits
        .globl  caml_extra_params
        .type   caml_extra_params, @object
        .size   caml_extra_params, 256
        .align  8
caml_extra_params:
        .zero   256

        NONEXECSTACK_NOTE
