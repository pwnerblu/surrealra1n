CC = clang
CFLAGS = -std=c11 -O2 -Wall -Wextra -Werror

all: keybag_ios17

keybag_ios17: keybag_ios17.c patterns.h payloads.h
	$(CC) $(CFLAGS) -o $@ keybag_ios17.c

clean:
	rm -f keybag_ios17

.PHONY: all clean
