# pkguser's remove script: what it needs is still there
echo "pkguser: removing $PKG_NAME $PKG_VERSION"
service restart pkgsvc || exit 1
