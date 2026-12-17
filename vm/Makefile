CC ?= cc
CFLAGS ?= -std=c11 -O2 -Wall -Wextra -s

all: turboqs turboqs_vm rvm pevm

turboqs: turboqs.c
	$(CC) $(CFLAGS) -o $@ turboqs.c

turboqs_vm: vm.c stdlib_data.h
	$(CC) $(CFLAGS) -o $@ vm.c

rvm: rvm.c vm.c stdlib_data.h
	$(CC) $(CFLAGS) -pthread -o $@ rvm.c

pevm: pevm.c vm.c stdlib_data.h
	$(CC) $(CFLAGS) -o $@ pevm.c

clean:
	rm -f turboqs turboqs_vm rvm pevm

.PHONY: all clean
