# System-supplied tools of MyNOX, for pkgsrc's builds in it (mynos-7wqy.51).
# BusyBox's, but awk and sed (bootstrap makes NetBSD's: need_awk, need_sed),
# GNU make, curl; gcc's strip. What is not named here pkgsrc builds
# (patch, m4, GNU tar, sed...).

.for _path in /bin /usr/bin /sbin /usr/sbin
.  for _t in awk basename bzcat bzip2 cat chgrp chmod chown cmp cp curl cut \
	date diff dirname env expr find grep head hostname id install ln ls \
	mktemp mv nice printf pwd readlink realpath rm rmdir sed sh sleep \
	sort tail tar tee touch tr tsort uniq unzip wc xzcat
.    if exists(${_path}/${_t})
TOOLS_PLATFORM.${_t}?=		${_path}/${_t}
.    endif
.  endfor
.  if exists(${_path}/gunzip)
TOOLS_PLATFORM.gunzip?=		${_path}/gunzip -f
.  endif
.  if exists(${_path}/zcat)
TOOLS_PLATFORM.gzcat?=		${_path}/zcat
TOOLS_PLATFORM.zcat?=		${_path}/zcat
.  endif
.  if exists(${_path}/gzip)
TOOLS_PLATFORM.gzip?=		${_path}/gzip -nf ${GZIP}
.  endif
.  if exists(${_path}/make)
TOOLS_PLATFORM.gmake?=		${_path}/make
.  endif
.  if exists(${_path}/mkdir)
TOOLS_PLATFORM.mkdir?=		${_path}/mkdir -p
.  endif
.  if exists(${_path}/xargs)
TOOLS_PLATFORM.xargs?=		${_path}/xargs -r
.  endif
.endfor

TOOLS_PLATFORM.[?=		[		# shell builtins
TOOLS_PLATFORM.echo?=		echo
TOOLS_PLATFORM.false?=		false
TOOLS_PLATFORM.test?=		test
TOOLS_PLATFORM.true?=		true
TOOLS_PLATFORM.egrep?=		${TOOLS_PLATFORM.grep} -E
TOOLS_PLATFORM.fgrep?=		${TOOLS_PLATFORM.grep} -F
TOOLS_PLATFORM.ggrep?=		${TOOLS_PLATFORM.grep}
TOOLS_PLATFORM.gegrep?=		${TOOLS_PLATFORM.egrep}
TOOLS_PLATFORM.gfgrep?=		${TOOLS_PLATFORM.fgrep}
.if exists(/usr/local/gcc/bin/strip)
TOOLS_PLATFORM.strip?=		/usr/local/gcc/bin/strip
TOOLS_PLATFORM.gstrip?=		/usr/local/gcc/bin/strip
.endif
