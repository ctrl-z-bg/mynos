/* Spliced into musl 1.2.5's ldso/dynlink.c by build-libc.sh, before
   install_new_tls (with its call in __dls3, before decode_dyn(&app), and
   builtin_tls made larger) */
/* MyNOS (mynos-7wqy.39): libc.mynos.2.so has thread-local data of its own,
 * libmynos's __thread variables, which musl's libc never has. It becomes a
 * module of the static TLS after the program's, as a library loaded at
 * start is; its module id, which its own relocation (stage 2) took for 0,
 * is written in; and the thread pointer is made again with it, for what
 * loading the libraries runs (a symbolic link followed by open) */
static void mynos_ldso_tls(void)
{
	size_t i, dyn[DYN_CNT], *rel, n, stride, k;
	for (i=0; i<ldso.phnum; i++) {
		Phdr *ph = (void *)((char *)ldso.phdr + i*ldso.phentsize);
		if (ph->p_type != PT_TLS) continue;
		ldso.tls.image = laddr(&ldso, ph->p_vaddr);
		ldso.tls.len = ph->p_filesz;
		ldso.tls.size = ph->p_memsz;
		ldso.tls.align = ph->p_align;
	}
	if (!ldso.tls.size) return;
	ldso.tls_id = ++tls_cnt;
	tls_align = MAXP2(tls_align, ldso.tls.align);
#ifdef TLS_ABOVE_TP
	ldso.tls.offset = tls_offset + ( (ldso.tls.align-1) &
		(-tls_offset + (uintptr_t)ldso.tls.image) );
	tls_offset = ldso.tls.offset + ldso.tls.size;
#else
	tls_offset += ldso.tls.size + ldso.tls.align - 1;
	tls_offset -= (tls_offset + (uintptr_t)ldso.tls.image)
		& (ldso.tls.align-1);
	ldso.tls.offset = tls_offset;
#endif
	if (tls_tail) tls_tail->next = &ldso.tls;
	else libc.tls_head = &ldso.tls;
	tls_tail = &ldso.tls;
	/* its own relocations of its TLS (no symbol, or one of its own), made
	 * in stage 2 for module 0 at offset 0, made again for its module:
	 * x86-64 DTPMOD64; i386 DTPMOD32, and TPOFF, TPOFF32 if a library has
	 * them; AArch64 TLSDESC (gcc's model there), static: its offset added
	 * (TPOFF on AArch64 the same) */
	decode_vec(ldso.dynv, dyn, DYN_CNT);
	for (k=0; k<2; k++) {
		if (!dyn[k ? DT_REL : DT_RELA]) continue;
		rel = laddr(&ldso, dyn[k ? DT_REL : DT_RELA]);
		n = dyn[k ? DT_RELSZ : DT_RELASZ];
		stride = k ? 2 : 3;
		for (; n; rel += stride, n -= stride*sizeof(size_t)) {
			size_t *at = laddr(&ldso, rel[0]), type = R_TYPE(rel[1]);
			if (R_SYM(rel[1]) && ldso.syms[R_SYM(rel[1])].st_shndx == SHN_UNDEF) continue;
			if (type == REL_DTPMOD) *at = ldso.tls_id;
#ifdef TLS_ABOVE_TP
			else if (type == REL_TPOFF) *at += ldso.tls.offset;
#else
			else if (type == REL_TPOFF) *at -= ldso.tls.offset;
			else if (type == REL_TPOFF_NEG) *at += ldso.tls.offset;
#endif
#ifdef REL_TLSDESC
			else if (type == REL_TLSDESC) {
				size_t *d = at + (TLSDESC_BACKWARDS ? -1 : 0);
#ifdef TLS_ABOVE_TP
				d[1] += ldso.tls.offset;
#else
				d[1] -= ldso.tls.offset;
#endif
			}
#endif
		}
	}
	update_tls_size();
	if (libc.tls_size <= sizeof builtin_tls && tls_align <= MIN_TLS_ALIGN) {
		size_t keep = libc.tls_size;
		pthread_t self = __pthread_self();
		libc.tls_size = sizeof builtin_tls;
		if (__copy_tls((void*)builtin_tls) != self) a_crash();
		libc.tls_size = keep;
	} else {
		/* a program with much of its own (a C++ one with its library
		 * inside: CMake, 2.5 KB, too much for the i386's builtin_tls):
		 * memory of its own, till the loader makes the last one, once
		 * the libraries are known. Left as it was, the libc's module
		 * had no place, and the first library that was a symbolic link
		 * ended the program (mynos-8724) */
		void *m = mmap(0, libc.tls_size, PROT_READ|PROT_WRITE,
			MAP_ANONYMOUS|MAP_PRIVATE, -1, 0);
		if (m == MAP_FAILED || __init_tp(__copy_tls(m)) < 0) a_crash();
	}
}

