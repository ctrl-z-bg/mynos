/* dav1d's config.h for MyNOS (meson's, written by hand: README.mynos):
   8-bit pictures only; the architecture's own code (its assembly: x86's
   SSE, AVX2 and AVX-512, AArch64's NEON and the dot product and i8mm
   ones, chosen at run time; not SVE, which MyNOS does not keep) where the
   build gives DAV1D_ASM (services/media/Makefile), plain C elsewhere */
#if defined(DAV1D_ASM) && defined(__x86_64__)
#define DAV1D_X86_64_ASM 1
#else
#define DAV1D_X86_64_ASM 0
#endif
#if defined(DAV1D_ASM) && defined(__i386__)
#define DAV1D_X86_32_ASM 1
#else
#define DAV1D_X86_32_ASM 0
#endif
#if defined(DAV1D_ASM) && defined(__aarch64__)
#define DAV1D_AARCH64_ASM 1
#else
#define DAV1D_AARCH64_ASM 0
#endif
#define ARCH_AARCH64 DAV1D_AARCH64_ASM
#define ARCH_ARM 0
#define ARCH_LOONGARCH 0
#define ARCH_LOONGARCH32 0
#define ARCH_LOONGARCH64 0
#define ARCH_PPC64LE 0
#define ARCH_RISCV 0
#define ARCH_RV32 0
#define ARCH_RV64 0
#define ARCH_X86 (DAV1D_X86_64_ASM || DAV1D_X86_32_ASM)
#define ARCH_X86_32 DAV1D_X86_32_ASM
#define ARCH_X86_64 DAV1D_X86_64_ASM
#define CONFIG_16BPC 0
#define CONFIG_8BPC 1
#define CONFIG_ASM_DEBUG 0
#define CONFIG_LOG 1
#define ENDIANNESS_BIG 0
#define HAVE_ALIGNED_ALLOC 1
#define HAVE_ASM (DAV1D_X86_64_ASM || DAV1D_X86_32_ASM || DAV1D_AARCH64_ASM)
#define HAVE_AS_FUNC 0
#define HAVE_AS_ARCH_DIRECTIVE 0
#define HAVE_AS_ARCHEXT_DOTPROD_DIRECTIVE DAV1D_AARCH64_ASM
#define HAVE_AS_ARCHEXT_I8MM_DIRECTIVE DAV1D_AARCH64_ASM
#define HAVE_AS_ARCHEXT_SVE_DIRECTIVE 0
#define HAVE_AS_ARCHEXT_SVE2_DIRECTIVE 0
#define HAVE_DOTPROD DAV1D_AARCH64_ASM
#define HAVE_I8MM DAV1D_AARCH64_ASM
#define HAVE_SVE 0
#define HAVE_SVE2 0
#define HAVE_C11_GENERIC 1
#define HAVE_CLOCK_GETTIME 1
#define HAVE_DLSYM 0
#define HAVE_ELF_AUX_INFO 0
#define HAVE_GETAUXVAL DAV1D_AARCH64_ASM
#define HAVE_IO_H 0
#define HAVE_MEMALIGN 0
#define HAVE_POSIX_MEMALIGN 1
#define HAVE_PTHREAD_GETAFFINITY_NP 0
#define HAVE_PTHREAD_NP_H 0
#define HAVE_PTHREAD_SETAFFINITY_NP 0
#define HAVE_PTHREAD_SETNAME_NP 0
#define HAVE_PTHREAD_SET_NAME_NP 0
#define HAVE_SIGACTION 0
#define HAVE_SYS_TYPES_H 1
#define HAVE_UNISTD_H 1
#define TRIM_DSP_FUNCTIONS 0
