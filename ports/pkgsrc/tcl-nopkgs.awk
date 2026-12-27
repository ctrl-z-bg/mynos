# pkgsrc's PLIST of lang/tcl without the packages Tcl bundles (itcl, tdbc,
# thread, its sqlite): they are modules loaded at run time, which MyNOS
# has not, and mk.conf.mynos does not build them (PKGS_DIR)
/^bin\/sqlite3_analyzer$/ { next }
/^include\/(itcl|tdbc)/ { next }
/^lib\/(itcl|sqlite|tdbc|thread)[^\/]*\// { next }
/^lib\/tcl8\/[^\/]*\/tdbc\// { next }
/^man\/mann\/(itcl|tdbc|sqlite3\.n)/ { next }
/^include\/(fake(mysql|pq|sql)|mysqlStubs|odbcStubs|pqStubs|tclThread)\.h$/ { next }
/^man\/man3\/Tdbc_/ { next }
/^man\/mann\/(body|class|code|configbody|delete|ensemble|find|is|local|scope|thread|tpool|tsv|ttrace)\.n$/ { next }
