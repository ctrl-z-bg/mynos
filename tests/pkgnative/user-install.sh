# pkguser's install script: the service it needs, started again
echo "pkguser: installing $PKG_NAME $PKG_VERSION in $PKG_DIR (before: $PKG_OLD_VERSION)"
service restart pkgsvc || exit 1
