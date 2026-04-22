#!/bin/sh
# Build native dsdgen + pack tools into target/lib/dsdgen.jar (invoked from Makefile).
set -e
MYOS="$(uname -s)"
cd "$(dirname "$0")"

test -d target/tools/ || (
	cd target
	unzip -q tpcds_kit.zip
	cd tools
	cat ../../patches/all/*.patch | patch -p0 -f
)
cd target/tools
if ls "../../patches/${MYOS}"/*.patch >/dev/null 2>&1; then
	cat "../../patches/${MYOS}"/*.patch | patch -p1 -f
fi
make clean
make dsdgen
