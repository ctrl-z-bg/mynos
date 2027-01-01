$NetBSD$

MyNOS: 32-bit programs (WoW64) with their 32-bit code segment and each
thread's 32-bit TEB in the LDT, as on macOS (WINE_MYNOS), through the
kernel's 64-bit modify_ldt; no int 0x80, no set_thread_area; a WoW64 thread's
own FS recorded (pthread_teb) for the dispatcher to put back (mynos-m3mx.31).

--- dlls/ntdll/unix/signal_x86_64.c.orig
+++ dlls/ntdll/unix/signal_x86_64.c
@@ -141,6 +141,16 @@
 };
 
 extern int modify_ldt( struct modify_ldt_s *ldt );
+#ifdef WINE_MYNOS
+/* MyNOS: its kernel's 64-bit modify_ldt (154), the same struct; no int 0x80 */
+__ASM_GLOBAL_FUNC( modify_ldt,
+                   "movq %rdi,%rsi\n\t"    /* ldt_ptr */
+                   "movl $0x11,%edi\n\t"   /* func */
+                   "movl $0x10,%edx\n\t"   /* sizeof(*ldt_ptr) */
+                   "movl $154,%eax\n\t"    /* SYS_modify_ldt */
+                   "syscall\n\t"
+                   "ret" );
+#else
 __ASM_GLOBAL_FUNC( modify_ldt,
                    /* switch to 32-bit stack */
                    "pushq %rbx\n\t"
@@ -162,6 +172,7 @@
                    "popq %r12\n\t"
                    "popq %rbx\n\t"
                    "ret" );
+#endif
 
 #ifndef FP_XSTATE_MAGIC1
 #define FP_XSTATE_MAGIC1 0x46505853
@@ -2849,10 +2860,12 @@
 
     if (wow_teb)
     {
-#ifdef __linux__
+#if defined(__linux__) && !defined(WINE_MYNOS)
         cs32_sel = 0x23;
         fs32_sel = alloc_fs_sel( -1, wow_teb );
-#elif defined(__APPLE__)
+#elif defined(__APPLE__) || defined(WINE_MYNOS)
+        /* (MyNOS: in the LDT, as on macOS; each thread's 32-bit TEB too,
+           signal_alloc_thread, fs32_sel 0) */
         cs32_sel = ldt_alloc_entry( ldt_make_cs32_entry() );
 #endif
     }
@@ -2911,6 +2924,11 @@
         arch_prctl( ARCH_GET_FS, &thread_data->pthread_teb );
         alloc_fs_sel( fs32_sel >> 3, get_wow_teb( teb ));
     }
+#ifdef WINE_MYNOS
+    /* (MyNOS: the 32-bit FS in the LDT, fs32_sel 0: its own FS, put back by
+       the syscall dispatcher, recorded all the same) */
+    else if (get_wow_teb( teb )) arch_prctl( ARCH_GET_FS, &thread_data->pthread_teb );
+#endif
 #elif defined (__FreeBSD__) || defined (__FreeBSD_kernel__)
     amd64_set_gsbase( teb );
 #elif defined(__NetBSD__)
