PREFIX ?= /usr/local
PACKAGE_DIR = $(DESTDIR)$(PREFIX)/lib/ttrek-web-address-book0.3.1

.PHONY: install
install:
	install -d "$(PACKAGE_DIR)"
	cp -R app.json pkgIndex.tcl LICENSE assets library templates sql data i18n README.md "$(PACKAGE_DIR)/"
