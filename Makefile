CC ?= cc
CFLAGS ?= -std=c11 -O2 -Wall -Wextra -s
PREFIX ?= /usr/local

all: vm-tools

vm-tools:
	$(MAKE) -C vm CC="$(CC)" CFLAGS="$(CFLAGS)"

test: vm-tools
	mkdir -p out
	./vm/rvm examples/hello_std.sld
	./vm/rvm examples/fizzbuzz.sld > /dev/null
	./vm/turboqs examples/hello_world.sld -o out/hello_world.out
	./vm/pevm examples/hello_world.sld -o out/hello_world.exe
	@echo "all smoke tests passed"

install: vm-tools
	mkdir -p $(DESTDIR)$(PREFIX)/bin
	cp vm/rvm vm/turboqs_vm vm/turboqs vm/pevm $(DESTDIR)$(PREFIX)/bin/

clean:
	$(MAKE) -C vm clean
	rm -rf out

.PHONY: all vm-tools test install clean
