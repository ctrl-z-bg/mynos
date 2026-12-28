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

/* (i386 strand) 4.14's asmgen_i386.S for OCaml 5: the generated code
   reaches caml_state and caml_extra_params through TLS (%gs); weak
   definitions here, in case the runtime is not linked in. */

#define G(x) x
#define FUNCTION_ALIGN 16

        .globl  G(call_gen_code)
        .align  FUNCTION_ALIGN
G(call_gen_code):
        pushl %ebp
        movl %esp,%ebp
        pushl %ebx
        pushl %esi
        pushl %edi
        movl 12(%ebp),%eax
        movl 16(%ebp),%ebx
        movl 20(%ebp),%ecx
        movl 24(%ebp),%edx
        call *8(%ebp)
        popl %edi
        popl %esi
        popl %ebx
        popl %ebp
        ret

        .section .tbss,"awT",@nobits
        .weak   caml_extra_params
        .type   caml_extra_params, @object
        .size   caml_extra_params, 256
        .align  8
caml_extra_params:
        .zero   256
        .weak   caml_state
        .type   caml_state, @object
        .size   caml_state, 4
        .align  4
caml_state:
        .zero   4

    /* Mark stack as non-executable */
        .section .note.GNU-stack,"",%progbits
